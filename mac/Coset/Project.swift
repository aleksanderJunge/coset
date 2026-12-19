import AppKit
import CosetTypeset
import PDFKit
import SwiftUI

enum NavigationPane { case files, search, references, git }
enum WorkspaceMode { case split, source, paper }
enum PresentedSheet: String, Identifiable {
    case share, log, git, branches, newFile, rename, delete, settings, marks, history, projectHistory, addLabel
    var id: String { rawValue }
}
struct Peer: Identifiable, Equatable {
    let id: String
    let name: String
    let file: String
    let mark: AnchorPair
    let seq: Int
    let seen: Date
    let replacing: Bool
    var initials: String {
        name.split(separator: " ").prefix(2).compactMap { $0.first }.map(String.init).joined().uppercased()
    }
}
struct Location: Identifiable, Equatable {
    let id: String
    let file: String
    let line: Int
    let title: String
    let level: Int
}

final class Project: ObservableObject {
    let root: URL
    let name: String
    private(set) var replica = Replica()
    private(set) var undoPositions = UndoPositions()
    let service: ServiceClient
    private static func makeTypesetter() -> Typesetter {
        let worker = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/coset-tex")
        return Typesetter(pageEngine: worker, assetDigest: { $0.cosetHash })
    }
    private(set) var typesetter = Project.makeTypesetter()
    let references = ReferenceNavigation()
    let vimStatus = VimStatus()
    private(set) lazy var vimMarks = VimMarks(defaults: defaults, projectKey: draftKey)
    let git: GitController
    let session = UUID().uuidString
    let key: String
    let defaults = UserDefaults.standard
    private(set) var state: URL?
    private var outbox: [String: String] = [:]
    private var pendingOrder = [String]()
    private var presenceCounter = 0
    private var presencePending = false
    private var deferred: [JSON] = []
    private var deferredWork: DispatchWorkItem?
    private let indexQueue = DispatchQueue(label: "studio.coset.outline", qos: .utility)
    private var indexWork: DispatchWorkItem?
    private var indexRevision = 0
    private var typesetWork: DispatchWorkItem?
    private enum HeldPreview { case local, incoming }
    private var heldPreview: HeldPreview?
    private var heartbeat: Timer?
    private var buildTiming = BuildTiming()
    private var lastLocalTyping = -Double.infinity
    private var syncIssue = ""
    @Published private var journalIssue = ""
    private var buildSerial = 0
    private var latestApplied = 0
    // These track unscheduled source edits too. An older full PDF must
    // never paint over a newer visible page while a writer is typing.
    private(set) var pageVersion = 0
    private(set) var pdfVersion = 0
    @Published var pageMilliseconds: Int?
    private var paper: PaperStack? { preview?.superview as? PaperStack }
    private var verifiedPDF: Data?
    private(set) var exporting = false
    private var assetRetries = 0
    private var gitRefresh: DispatchWorkItem?
    private var desiredPath: String?
    private var pendingAccess: FolderAccess?
    let remote: WorkspaceProject?
    private(set) var sources = [String: String]()
    private var histories = [String: UndoManager]()
    private var savedMarks = [String: AnchorPair]()
    private var savedPositions = [String: NSRange]()
    private struct DraftView {
        let openIDs: [String]
        let marks: [String: AnchorPair]
        let positions: [String: NSRange]
        let scroll: [String: CGPoint]
    }
    private var draftViews = [String: DraftView]()
    func history(for id: String) -> UndoManager {
        if let prior = histories[id] { return prior }
        let h = UndoManager()
        // Commands may span several event-loop turns, and a single key mapping
        // may perform more than one edit. SourceView sets explicit boundaries.
        h.groupsByEvent = false
        h.levelsOfUndo = 500
        histories[id] = h
        return h
    }
    func savedPosition(_ id: String) -> NSRange? {
        resolve(id, savedMarks[id]) ?? savedPositions[id]
    }
    var scrollPositions = [String: CGPoint]()
    weak var editor: SourceView?
    weak var reviewInputArea: NSView?
    weak var preview: PaperView?
    weak var window: NSWindow?

    @Published var displayName: String
    @Published var ready = false
    @Published var files = [ProjectFile]()
    @Published var openIDs = [String]()
    @Published var activeID = ""
    @Published var masterID = ""
    @Published var sidebar = true
    @Published var showLineAuthors = false
    @Published var suggesting = false
    @Published var reviewView: ReviewView = .suggestions
    var reviewTexts = [String: ReviewText]()
    @Published var suggestions = [Suggestion]()
    let reviewInbox = ReviewInbox()
    @Published var unreadReviewIDs = Set<String>()
    @Published var replyFocusID: String?
    var revealReplyID: String?
    @Published var reviewFilter = ReviewFilter()
    @Published var reviewingVersion: String?
    var reviewIndex: [String: ReviewLocation]?
    lazy var reviewNotebook: ReviewNotebook = {
        let account = ProjectLibrary.shared.account
        let signedIn = remote != nil && account?.username == sync.str("username") && !sync.str("username").isEmpty
        return ReviewNotebook(account: signedIn ? account : nil, scope: (remote?.id ?? "") + "/" + key)
    }()
    @Published var suggestionPanel: SuggestionPanelMode? {
        didSet {
            reviewingVersion = currentSuggestion?.version
            replyFocusID = nil
            revealReplyID = nil
            editor?.needsDisplay = true
        }
    }
    @Published var pane: NavigationPane = .files
    @Published var layout: WorkspaceMode = .split {
        didSet { if layout != oldValue { references.dismiss() } }
    }
    private(set) var historyBrowser: FileHistory?
    private(set) var timeline: ProjectTimeline?
    var labelDraft: ReferenceLabelDraft?
    @Published var branchComparison: BranchComparison?
    @Published var branchReturn: BranchReading?
    @Published var sheet: PresentedSheet? {
        didSet {
            if sheet != nil { references.dismiss() }
            if sheet != .addLabel { labelDraft = nil }
            if sheet != .branches { branchComparison = nil }
            if sheet != .history { historyBrowser = nil }
            if sheet != .projectHistory { timeline = nil }
        }
    }
    @Published var targetID = ""
    @Published var issue = ""
    @Published var notice = ""
    @Published var status = JSON() {
        didSet {
            let registered = status.obj("sync").str("username")
            if !registered.isEmpty && registered != displayName { displayName = registered }
            if status.obj("sync").flag("background") && !oldValue.obj("sync").flag("background") {
                CosetApp.shared.showBackgroundMenu()
            }
        }
    }
    @Published var isConnected = false
    @Published var unsent = 0
    @Published var peers = [Peer]()
    @Published var line = 1
    @Published var column = 1
    @Published var words = 0
    @Published var outline = [Location]()
    @Published var result: TypesetResult?
    @Published var lastPDF: Data?
    @Published var building = false
    @Published var live = true
    @Published var page = 1
    @Published var pageCount = 0
    @Published var zoom = 100
    @Published var fontSize: Double = 14
    @Published var search = ""
    @Published var matches = [Location]()
    @Published var lineNumbers = true
    @Published var softWrap = true
    @Published var linkEnvironments = true
    @Published var automaticCommands = true
    @Published var continueLists = true
    @Published var assetRevision = 0
    @Published var joinInProgress = false
    @Published private(set) var switchingBranch = false

    var active: ProjectFile? { file(activeID) }
    var master: ProjectFile? { file(masterID) }
    var projectKey: String { "project." + key }
    var liveID: String { status.obj("live").str("id") }
    var liveName: String { status.obj("live").str("name") }
    var liveBranches: [LiveBranch] { status.obj("live").array("branches").map(LiveBranch.init) }
    var switchPending: Bool { status.flag("switchPending") }
    var canEdit: Bool {
        !checkoutBlocked && !switchingBranch && active?.isSource == true && !(suggesting && reviewView == .original)
    }
    private var draftKey: String { liveID.isEmpty ? projectKey : projectKey + ".branch." + liveID }
    private var journalFolder: URL?
    var sync: JSON { status.obj("sync") }
    var accessEnded: Bool {
        let reason = sync.array("links").first?.str("note") ?? ""
        return reason.contains("access has ended") || reason.contains("no longer has access")
    }
    var shared: Bool { !sync.str("mode").isEmpty && sync.str("mode") != "local" }
    var online: Bool { sync.flag("online") }
    var paused: Bool { sync.flag("paused") }
    var pendingUploads: Int { sync.int("pending") }
    var uploadCount: String { pendingUploads > 1000 ? "1,000+" : String(pendingUploads) }
    var checkoutBlocked: Bool { status.flag("checkoutBlocked") }
    var syncError: String {
        if !journalIssue.isEmpty { return journalIssue }
        if !isConnected {
            if syncIssue.contains("MissingOps") {
                return
                    "The folder service stopped while importing an external save. Coset will reconnect and retry your queued edits."
            }
            return syncIssue
        }
        return status.str("error")
    }
    var warnings: [String] { status["warnings"] as? [String] ?? [] }
    var reviews: [FileRevision] { status.array("reviews").map(FileRevision.init) }
    var synced: Bool {
        reviews.isEmpty && !dirty && syncError.isEmpty && isConnected && online && sync.flag("synced")
    }
    var dirty: Bool { unsent > 0 || status.str("disk") == "writing" }
    var saveLabel: String {
        if !journalIssue.isEmpty { return "Check local edits" }
        if switchingBranch { return "Switching branch…" }
        if switchPending { return "Finish branch switch" }
        if checkoutBlocked { return "Waiting for Git" }
        if !syncError.isEmpty { return isConnected ? "Folder sync issue" : "Reconnecting…" }
        if !isConnected { return ready ? "Reconnecting…" : "Opening project…" }
        if !reviews.isEmpty { return "Review external save" }
        if dirty { return "Saving…" }
        if !shared { return "Saved on Mac" }
        if paused { return pendingUploads > 0 ? "Paused · \(uploadCount) pending" : "Sync paused" }
        if accessEnded { return "Access ended · saved locally" }
        if !online { return pendingUploads > 0 ? "Offline · \(uploadCount) pending" : "Offline · saved" }
        if pendingUploads > 0 { return "Syncing \(uploadCount)…" }
        return synced ? "Up to date" : "Syncing…"
    }
    func file(_ id: String) -> ProjectFile? { files.first { $0.id == id } }
    func byPath(_ path: String) -> ProjectFile? { files.first { $0.path == path } }
    var activeText: String { visibleSource(activeID) ?? "" }
    var isPreviewStale: Bool { lastPDF != nil && (result?.pdf == nil || buildSerial > latestApplied) }
    init(root: URL, initialFile: String? = nil, remote: WorkspaceProject? = nil, access: FolderAccess? = nil) {
        self.root = root
        self.remote = remote
        self.name = remote?.name ?? root.lastPathComponent
        key = Data(root.path.utf8).base64EncodedString()
        service = ServiceClient(root: root)
        git = GitController(folder: root)
        desiredPath = initialFile
        pendingAccess = access
        displayName = access?.username ?? (NSFullUserName().isEmpty ? "Writer" : NSFullUserName())
        if let n = defaults.object(forKey: "editor.fontSize") as? Double { fontSize = n }
        lineNumbers = defaults.object(forKey: "editor.lines") as? Bool ?? true
        softWrap = defaults.object(forKey: "editor.wrap") as? Bool ?? true
        linkEnvironments = defaults.object(forKey: "editor.linkEnvironments") as? Bool ?? true
        automaticCommands = defaults.object(forKey: "editor.automaticCommands") as? Bool ?? true
        continueLists = defaults.object(forKey: "editor.continueLists") as? Bool ?? true
        suggesting = defaults.bool(forKey: projectKey + ".suggesting")
        live = defaults.object(forKey: projectKey + ".live") as? Bool ?? true
        service.received = { [weak self] v in self?.receive(v) }
        service.disconnected = { [weak self] why in
            self?.isConnected = false
            self?.syncIssue = why
        }
    }
    func start() {
        service.start()
        git.refresh()
        heartbeat = Timer.scheduledTimer(withTimeInterval: 3.0, repeats: true) { [weak self] _ in
            guard let self else { return }
            if self.peers.contains(where: { Date().timeIntervalSince($0.seen) > 12 }) {
                self.peers.removeAll { Date().timeIntervalSince($0.seen) > 12 }
                self.resumePreviewIfReady()
                self.redrawPeers()
            }
            self.announce()
        }
    }
    private var closed = false
    func close(_ completion: @escaping () -> Void = {}) {
        guard !closed else {
            completion()
            return
        }
        editor?.vim.reset()
        reviewNotebook.flush()
        closed = true
        resetPages()
        heartbeat?.invalidate()
        heartbeat = nil
        typesetWork?.cancel()
        cancelIndex()
        references.reset()
        gitRefresh?.cancel()
        deferredWork?.cancel()
        histories.values.forEach { $0.removeAllActions() }
        if let f = active { defaults.set(f.path, forKey: draftKey + ".active") }
        let pending = DispatchGroup()
        pending.enter()
        typesetter.close { pending.leave() }
        if service.connected {
            pending.enter()
            service.send(["op": "presence", "value": ["session": session, "leave": true] as JSON])
            service.send(["op": "flush"]) { _ in pending.leave() }
        }
        var done = false
        let finish = {
            guard !done else { return }
            done = true
            self.service.close()
            completion()
        }
        pending.notify(queue: .main, execute: finish)
        // The atomic recovery journal handles service crashes and sudden exits.
        DispatchQueue.main.asyncAfter(deadline: .now() + 2, execute: finish)
    }
    deinit { heartbeat?.invalidate() }
    func notify(_ message: String) {
        notice = message
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.8) { [weak self] in
            if self?.notice == message { self?.notice = "" }
        }
    }
    func error(_ error: Error) { issue = error.localizedDescription }
    private func receive(_ msg: JSON) {
        guard !closed else { return }
        do {
            switch msg.str("type") {
            case "hello":
                let newStatus = msg.obj("status")
                let destination = newStatus.obj("live").str("id")
                if destination != liveID {
                    // A snapshot from a different branch must never be merged
                    // into the replica currently in memory.
                    let fresh = Replica()
                    _ = try fresh.receive(msg.str("data"))
                    resetDraft(to: destination)
                    replica = fresh
                    status = newStatus
                    vimMarks = VimMarks(defaults: defaults, projectKey: draftKey)
                } else {
                    _ = try replica.receive(msg.str("data"))
                    status = newStatus
                }
                switchingBranch = false
                isConnected = true
                syncIssue = ""
                let draftHome = URL(fileURLWithPath: msg.str("state"))
                state = msg.str("projectState").isEmpty ? draftHome : URL(fileURLWithPath: msg.str("projectState"))
                journalFolder = draftHome.appendingPathComponent("Outbox", isDirectory: true)
                do {
                    if let journalFolder { try replayLocal(journalFolder) }
                    journalIssue = ""
                } catch {
                    journalIssue =
                        "Coset couldn’t restore all queued edits. Keep the existing folder and its recovery files. "
                        + error.localizedDescription
                    throw CosetError(journalIssue)
                }
                try refresh()
                ready = true
                editor?.isEditable = canEdit
                if let access = pendingAccess {
                    joinInProgress = true
                    sharing(access.request) { [weak self] _ in
                        guard let self else { return }
                        self.joinInProgress = false
                        self.pendingAccess = nil
                        MainActor.assumeIsolated {
                            ProjectLibrary.shared.bind(access.room, username: access.username, folder: self.root)
                        }
                        self.announce()
                    }
                } else if let remote, sync.str("room") != remote.id {
                    issue =
                        "This folder is no longer connected to this project. Open Projects to choose a new folder."
                }
                announce()
            case "status":
                guard msg.obj("live").str("id") == liveID else { return }
                let old = status
                status = msg
                if old.str("rules") != msg.str("rules") { try refresh() }
                if old.obj("sync").str("username") != sync.str("username")
                    || old.obj("sync").str("room") != sync.str("room")
                {
                    refreshReviewInbox()
                }
                if old.flag("checkoutBlocked") != checkoutBlocked {
                    editor?.isEditable = canEdit
                    git.refresh()
                }
                if journalIssue.isEmpty && !old.str("error").isEmpty && msg.str("error").isEmpty && !outbox.isEmpty
                {
                    for token in pendingOrder {
                        if let data = outbox[token] { deliver(data, token: token) }
                    }
                }
                if msg.str("disk") == "saved", old.str("disk") != "saved" || old.int("seq") != msg.int("seq") {
                    if result?.waitingForAsset == true { queueBuild() }
                    assetRevision += 1
                    if pane == .git || sheet == .git {
                        gitRefresh?.cancel()
                        let refresh = DispatchWorkItem { [weak self] in self?.git.refresh() }
                        gitRefresh = refresh
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.45, execute: refresh)
                    }
                }
                if !sync.flag("online") && old.obj("sync").flag("online") {
                    peers = []
                    resumePreviewIfReady()
                    redrawPeers()
                }
            case "presence": updatePeer(msg.obj("value"))
            case "change":
                deferred.append(msg)
                if deferredWork == nil {
                    let job = DispatchWorkItem { [weak self] in self?.flushDeferred() }
                    deferredWork = job
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.009, execute: job)
                }
            case "reply":
                if !msg.flag("ok") { issue = msg.str("error") }
            default: break
            }
        } catch { self.error(error) }
    }
    func flushDeferred() {
        guard !deferred.isEmpty else { return }
        deferredWork?.cancel()
        deferredWork = nil
        if editor?.hasMarkedText() == true {
            let item = DispatchWorkItem { [weak self] in self?.flushDeferred() }
            deferredWork = item
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.1, execute: item)
        } else {
            let batch = deferred
            deferred = []
            do { try applyIncoming(batch) } catch { self.error(error) }
        }
    }
    private func applyIncoming(_ events: [JSON]) throws {
        editor?.vim.flushMapping()
        let selected = editor?.selectedRange() ?? NSRange(location: 0, length: 0)
        // Automerge's end cursor follows the end of the file. Preserve
        // this position directly instead of scanning a large bibliography
        // for its UTF-16 length twice for every incoming keystroke. A caret
        // in a suggestion still needs its relative position in that draft.
        let followsEnd =
            selected.length == 0 && editor?.fileID == activeID
            && editor?.textStorage?.length == selected.location && activeReview == nil
            && sources[activeID]?.utf16.count == selected.location
        let saved = followsEnd ? nil : anchor(activeID, selected)
        var changed = false
        for e in events { if try replica.receive(e.str("data")) { changed = true } }
        if changed { try refresh(anchored: saved, incoming: true, followsEnd: followsEnd) }
    }
    private func replayLocal(_ dir: URL) throws {
        try FileManager.default.createDirectory(
            at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let files = try FileManager.default
            .contentsOfDirectory(
                at: dir,
                includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey, .contentModificationDateKey]
            )
            .filter { $0.pathExtension == "pending" }
        var dates = [String: Date]()
        for url in files {
            let token = url.deletingPathExtension().lastPathComponent
            let properties = try url.resourceValues(forKeys: [
                .isRegularFileKey, .isSymbolicLinkKey, .contentModificationDateKey,
            ])
            guard properties.isRegularFile == true, properties.isSymbolicLink != true else {
                throw CosetError("Unexpected file in the local edit queue.")
            }
            let s = try String(contentsOf: url, encoding: .utf8)
            var encoded = s.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
            encoded += String(repeating: "=", count: (4 - encoded.utf8.count % 4) % 4)
            guard let bytes = Data(base64Encoded: encoded), !bytes.isEmpty, bytes.cosetHash == token else {
                throw CosetError("An edit in the recovery journal failed its integrity check.")
            }
            dates[token] = properties.contentModificationDate
            outbox[token] = s
        }
        unsent = outbox.count
        let pending = outbox.sorted {
            (dates[$0.key] ?? .distantFuture, $0.key) < (dates[$1.key] ?? .distantFuture, $1.key)
        }
        pendingOrder = pending.map(\.key)
        for (_, delta) in pending { _ = try replica.receive(delta) }
        for (token, delta) in pending { deliver(delta, token: token) }
    }
    private func deliver(_ data: String, token: String) {
        guard service.connected else { return }
        let scope = liveID
        service.send(["op": "change", "data": data, "token": token]) { [weak self] response in
            guard let self, self.liveID == scope else { return }
            switch response {
            case .success(let value):
                guard value.str("token") == token else { return }
                self.outbox[token] = nil
                self.pendingOrder.removeAll { $0 == token }
                self.unsent = self.outbox.count
                if let folder = self.journalFolder {
                    try? FileManager.default.removeItem(
                        at: folder.appendingPathComponent(token + ".pending"))
                }
            case .failure(let e): if self.service.connected && !self.checkoutBlocked { self.error(e) }
            }
        }
    }
    @discardableResult func change(_ request: JSON) throws -> String {
        try changeResult(request).str("id")
    }

    private func changeResult(_ request: JSON) throws -> JSON {
        if switchingBranch { throw CosetError("Wait for the branch switch to finish.") }
        if checkoutBlocked { throw CosetError(status.str("error")) }
        try replica.setWriter(sync.str("username"))
        let result = try replica.call(request)
        let token = result.str("token")
        let delta = result.str("data")
        if !delta.isEmpty {
            if outbox[token] == nil { pendingOrder.append(token) }
            outbox[token] = delta
            unsent = outbox.count
            if let journalFolder {
                do {
                    try Data(delta.utf8)
                        .write(to: journalFolder.appendingPathComponent(token + ".pending"), options: .atomic)
                } catch { issue = "Cannot write the recovery journal. " + error.localizedDescription }
            }
            deliver(delta, token: token)
        }
        return result
    }

    func refresh(
        selection: NSRange? = nil, anchored: AnchorPair? = nil, incoming: Bool = false, followsEnd: Bool = false
    ) throws {
        let priorInput = visibleSources
        let hadDrafts = !reviewTexts.isEmpty
        let saved =
            anchored
            ?? (selection == nil && !followsEnd ? editor.flatMap { anchor(activeID, $0.selectedRange()) } : nil)
        let newFiles = try replica.entries(rules: status.str("rules"))
        let old = files
        if newFiles != files { files = newFiles }
        let prior = Dictionary(uniqueKeysWithValues: old.map { ($0.id, $0.revision) })
        var fresh = [String: String]()
        for f in newFiles where f.isSource {
            if !f.revision.isEmpty && prior[f.id] == f.revision, let cached = sources[f.id] {
                fresh[f.id] = cached
            } else {
                fresh[f.id] = try replica.text(f.id)
            }
        }
        sources = fresh
        try reloadSuggestions()
        let available = Set(files.map(\.id))
        openIDs.removeAll { !available.contains($0) }
        histories = histories.filter { available.contains($0.key) }
        if file(masterID) == nil {
            let saved = defaults.string(forKey: draftKey + ".master") ?? ""
            let candidate =
                byPath(saved) ?? byPath("main.tex")
                ?? files.first { $0.isTeX && sources[$0.id]?.contains("\\documentclass") == true }
            masterID = candidate?.id ?? files.first(where: \.isTeX)?.id ?? ""
        }
        if file(activeID) == nil {
            let target = desiredPath ?? defaults.string(forKey: draftKey + ".active") ?? ""
            let chosen = byPath(target) ?? master ?? files.first
            if let chosen {
                select(chosen.id)
                desiredPath = nil
            } else {
                activeID = ""
                editor?.display(id: "", text: "", selection: nil)
            }
        } else {
            let approved =
                followsEnd ? sources[activeID].map { NSRange(location: $0.utf16.count, length: 0) } : selection
            let mapped =
                approved.map { activeReview?.range($0, toOriginal: false) ?? $0 } ?? resolve(activeID, saved)
            editor?
                .display(id: activeID, text: activeText, selection: mapped, selectEvenIfUnchanged: selection != nil)
        }
        editor?.updateReviewDecorations(ifNeeded: true)
        if old.filter({ !$0.isSource }) != files.filter({ !$0.isSource }) { assetRevision += 1 }
        updateIndex()
        if hadDrafts || !reviewTexts.isEmpty {
            // Accepting an already visible suggestion often leaves every TeX
            // input unchanged. Keep both previews, zoom and scroll positions.
            let structural =
                old.map(\.path) != files.map(\.path)
                || old.filter { !$0.isSource } != files.filter { !$0.isSource }
            if !ready || structural
                || files.contains(where: { file in
                    guard file.isSource else { return false }
                    guard let prior = priorInput[file.id], let next = visibleSource(file.id) else { return true }
                    return !prior.sameSource(as: next)
                })
            {
                queueBuild(incoming: incoming)
            }
        } else if !incoming || old != newFiles {
            queueBuild(incoming: incoming)
        }
        redrawPeers()
    }

    /// Called only with approved-source offsets, including when undo runs
    /// after a view or writing mode change. Draft text never goes to disk.
    func writeApproved(_ edits: [SourceEdit], text: String, preview: String?) throws {
        guard let current = active, current.isSource, !switchingBranch, !checkoutBlocked, !edits.isEmpty else {
            throw CosetError("The source changed during editing.")
        }
        let deleting = edits.contains { $0.range.length >= 32 && $0.text.isEmpty }
        let started = preview.map { beginPageEdit(file: current.id, text: $0, removingPassage: deleting) }
        do {
            if edits.count == 1, let edit = edits.first {
                try change([
                    "op": "edit", "id": current.id, "start": edit.range.location,
                    "delete": edit.range.length, "text": edit.text,
                ])
            } else {
                let changes: [JSON] = edits.map {
                    ["start": $0.range.location, "delete": $0.range.length, "text": $0.text]
                }
                try change(["op": "batchEdit", "id": current.id, "edits": changes])
            }
        } catch {
            pageVersion += 1
            paper?.surface.committed(nil)
            throw error
        }
        sources[current.id] = text
        reviewIndex = nil
        if suggestions.contains(where: { $0.pending && !$0.isComment && $0.anchor.file == current.id }) {
            rebuildReviewText(current.id)
        }
        let exact = preview?.sameSource(as: activeText) == true
        queueBuild(removingPassage: deleting, startedPage: exact ? started : nil)
        scheduleIndex()
        redrawPeers()
    }

    /// The author gets the normal preview timing. All review metadata,
    /// including undo, uses the same durable journal as approved edits.
    func writeProposals(_ commands: [JSON], preview: String?, deleting: Bool) throws -> [String] {
        let started = preview.map { beginPageEdit(file: activeID, text: $0, removingPassage: deleting) }
        let before = activeText
        do {
            let response = try changeResult([
                "op": "track", "id": activeID, "edits": commands,
                "time": Int(Date().timeIntervalSince1970 * 1000),
            ])
            let changed = response["threads"] as? [String]
            try reloadSuggestions(tracked: changed)
            let exact = preview?.sameSource(as: activeText) == true
            if started != nil || !before.sameSource(as: activeText) {
                queueBuild(removingPassage: deleting, startedPage: exact ? started : nil)
                scheduleIndex()
            }
            redrawPeers()
            return changed ?? []
        } catch {
            pageVersion += 1
            paper?.surface.committed(nil)
            throw error
        }
    }

    /// One local journal record and one editor refresh for a reference
    /// and its definition. File IDs align with commands and the returned
    /// thread IDs, including on undo and redo in a different review view.
    @discardableResult
    func writeReference(_ files: [String], commands: [JSON], tracked: Bool, cursor: AnchorPair?) throws -> [String]
    {
        guard files.count == commands.count, !files.isEmpty, !switchingBranch, !checkoutBlocked,
            files.allSatisfy({ file($0)?.isTeX == true })
        else {
            throw CosetError("The reference or target file is no longer available.")
        }
        let now = Int(Date().timeIntervalSince1970 * 1000)
        var groups = [JSON]()
        var i = 0
        while i < files.count {
            let start = i
            repeat { i += 1 } while i < files.count && files[i] == files[start]
            groups.append(["id": files[start], "edits": Array(commands[start..<i]), "time": now])
        }
        let response = try changeResult(["op": tracked ? "trackFiles" : "editFiles", "files": groups])
        try refresh(anchored: cursor)
        return response["threads"] as? [String] ?? []
    }

    func changePreviewSource() {
        updateIndex()
        // An export fallback or a late result must never cross from the
        // proposed version to Original, or back, after a failed compilation.
        verifiedPDF = nil
        buildSerial += 1
        latestApplied = buildSerial
        building = false
        queueBuild()
    }

    func makeFile(_ path: String, text: String = "") throws {
        try validateName(path)
        guard text.utf8.count <= 4 * 1024 * 1024, !text.utf8.contains(0) else {
            throw CosetError("Use UTF-8 source files up to 4 MiB.")
        }
        let id = try change(["op": "create", "path": path, "text": text])
        try refresh()
        select(id)
    }
    func rename(_ id: String, to path: String) throws {
        try validateName(path, source: file(id)?.isSource ?? true)
        try change(["op": "rename", "id": id, "path": path])
        try refresh()
        if id == masterID { defaults.set(path, forKey: draftKey + ".master") }
    }
    func validateName(_ p: String, source: Bool = true) throws {
        _ = try replica.call(["op": "checkPath", "path": p, "asset": !source, "rules": status.str("rules")])
    }
    func remove(_ id: String) throws {
        try change(["op": "delete", "id": id])
        try refresh()
    }
    func select(_ id: String) {
        guard let f = file(id) else { return }
        if activeID != id {
            editor?.vim.reset()
            if let editor, !activeID.isEmpty {
                if editor.vim.enabled { vimMarks.set("\"", at: editor.selectedRange().location, in: self) }
                savedPositions[activeID] = editor.selectedRange()
                savedMarks[activeID] = anchor(activeID, editor.selectedRange())
                scrollPositions[activeID] = editor.visibleRect.origin
            }
            activeID = id
            if !openIDs.contains(id) { openIDs.append(id) }
            editor?.display(id: id, text: activeText, selection: savedPosition(id))
            if layout == .paper { layout = .split }
            redrawPeers()
            updateIndex()
        }
        defaults.set(f.path, forKey: draftKey + ".active")
        announce()
    }
    func closeTab(_ id: String) {
        guard openIDs.count > 1, let index = openIDs.firstIndex(of: id) else { return }
        openIDs.remove(at: index)
        if id == activeID { select(openIDs[min(openIDs.count - 1, index)]) }
    }
    func navigate(_ id: String, line: Int) {
        select(id)
        DispatchQueue.main.async { [weak self] in self?.editor?.jump(to: line) }
    }
    func setMaster(_ file: ProjectFile) {
        guard file.isTeX else { return }
        resetPages()
        masterID = file.id
        updateIndex()
        defaults.set(file.path, forKey: draftKey + ".master")
        lastPDF = nil
        verifiedPDF = nil
        result = nil
        build(full: true)
    }
    func choosePane(_ p: NavigationPane) {
        pane = p
        sidebar = true
        if p == .git { git.refresh() }
    }
    func reveal(_ f: ProjectFile? = nil) {
        if let f {
            NSWorkspace.shared.activateFileViewerSelecting([root.appendingPathComponent(f.path)])
        } else {
            NSWorkspace.shared.open(root)
        }
    }
    func showRecovery() {
        guard let state else { return }
        do {
            NSWorkspace.shared.open(try FileHistory.recoveryFolder(state))
        } catch { self.error(error) }
    }
    func showHistory(_ id: String, revision: Int? = nil) {
        guard sheet == nil, isConnected else { return }
        let draft = reviews.first { $0.fileID == id }
        guard let path = file(id).flatMap({ $0.isSource ? $0.path : nil }) ?? draft?.path else {
            notify("Select a source file to view its history.")
            return
        }
        guard prepareHistory() else { return }
        let browser = FileHistory(project: self, file: id, path: path, revision: revision)
        historyBrowser = browser
        sheet = .history
        browser.load()
    }
    func showProjectHistory() {
        guard sheet == nil, isConnected, prepareHistory() else { return }
        let browser = ProjectTimeline(project: self)
        timeline = browser
        sheet = .projectHistory
        browser.load()
    }
    private func prepareHistory() -> Bool {
        editor?.vim.flushMapping()
        flushDeferred()
        // Local typing updates the text cache immediately. Refresh the list's
        // revision markers before comparing one against the agent's stamp.
        do {
            let latest = try replica.entries(rules: status.str("rules"))
            if latest != files { files = latest }
        } catch {
            self.error(error)
            return false
        }
        return true
    }
    func saveNow(_ completion: (() -> Void)? = nil) {
        editor?.vim.flushMapping()
        guard service.connected else {
            notify("Waiting for the local service")
            return
        }
        service.send(["op": "flush"]) { [weak self] response in
            guard let self else { return }
            switch response {
            case .success(let s):
                self.status = s
                guard self.outbox.isEmpty else {
                    self.issue = "Some edits have not been accepted by the project service."
                    return
                }
                if let completion { completion() } else { self.notify("Saved to \(self.name)") }
            case .failure(let e): self.error(e)
            }
        }
    }
    func sharing(_ request: JSON, done: ((JSON) -> Void)? = nil) {
        service.send(request) { [weak self] response in
            guard let self else { return }
            switch response {
            case .success(let data): done?(data)
            case .failure(let e):
                self.joinInProgress = false
                self.error(e)
            }
        }
    }
}

extension Project {
    func showLiveBranches() {
        guard sheet == nil, !switchingBranch, ready else { return }
        git.refresh()
        sheet = .branches
    }

    func createBranch(_ name: String) {
        changeBranch(["op": "createBranch", "name": name.trimmingCharacters(in: .whitespacesAndNewlines)])
    }

    func switchBranch(to id: String) {
        guard liveID != id else { return }
        changeBranch(["op": "switchBranch", "to": id])
    }

    func retryBranch() {
        guard switchPending else { return }
        changeBranch(["op": "retryBranch"])
    }

    private func changeBranch(_ request: JSON) {
        guard !closed, !switchingBranch, ready else { return }
        reviewNotebook.flush()
        guard !joinInProgress, isConnected, !git.busy, !exporting, editor?.hasMarkedText() != true else {
            issue = "Finish editing and wait for any active Git operation or export to complete."
            return
        }
        guard journalIssue.isEmpty, !checkoutBlocked || request.str("op") == "retryBranch" else {
            issue = syncError
            return
        }
        editor?.vim.reset()
        flushDeferred()
        references.dismiss()
        switchingBranch = true
        editor?.isEditable = false
        issue = ""
        func finish(_ response: Result<JSON, Error>) {
            guard !closed else { return }
            switch response {
            case .success(let snapshot):
                receive(snapshot)
                guard !switchingBranch else { return }
                git.didSwitchBranch()
                if sheet == .branches { sheet = nil }
                notify("On \(liveName)")
                window?.makeFirstResponder(editor)
            case .failure(let problem):
                // If the pipe broke after Git moved, the next hello tells us
                // which branch won. Keep editing paused until then.
                switchingBranch = !service.connected
                editor?.isEditable = canEdit
                if service.connected { error(problem) }
                announce()
            }
        }
        if request.str("op") == "retryBranch" {
            service.send(request, finish)
            return
        }
        // A flush also orders all edit acknowledgements before the switch.
        // Remote uploads may continue after we leave a draft.
        service.send(["op": "flush"]) { [weak self] result in
            guard let self, !self.closed else { return }
            if case .failure(let problem) = result { return finish(.failure(problem)) }
            guard self.outbox.isEmpty else {
                return finish(.failure(CosetError("Wait for the local service to save your edits.")))
            }
            self.service.send(["op": "presence", "value": ["session": self.session, "leave": true] as JSON])
            self.service.send(request, finish)
        }
    }

    private func resetDraft(to id: String) {
        branchComparison = nil
        branchReturn = nil
        let nextKey = id.isEmpty ? projectKey : projectKey + ".branch." + id
        if ready {
            if let editor, !activeID.isEmpty {
                savedPositions[activeID] = editor.selectedRange()
                savedMarks[activeID] = anchor(activeID, editor.selectedRange())
                scrollPositions[activeID] = editor.visibleRect.origin
            }
            draftViews[liveID] = DraftView(
                openIDs: openIDs, marks: savedMarks, positions: savedPositions, scroll: scrollPositions)
            desiredPath = defaults.string(forKey: nextKey + ".active") ?? active?.path
            if defaults.string(forKey: nextKey + ".master") == nil, let master {
                defaults.set(master.path, forKey: nextKey + ".master")
            }
        }
        ready = false
        deferredWork?.cancel()
        deferredWork = nil
        deferred.removeAll()
        cancelIndex()
        references.reset()
        gitRefresh?.cancel()
        cancelBuildTimer()
        buildSerial += 1
        latestApplied = buildSerial
        building = false
        assetRetries = 0
        typesetter.close {}
        resetPages()
        typesetter = Self.makeTypesetter()
        result = nil
        lastPDF = nil
        verifiedPDF = nil
        page = 1
        pageCount = 0
        assetRevision += 1
        editor?.authorRuler?.synchronize(visible: false)
        editor?.display(id: "", text: "", selection: nil)
        histories.values.forEach { $0.removeAllActions() }
        histories.removeAll()
        undoPositions = UndoPositions()
        reviewTexts.removeAll()
        reviewIndex = nil
        reviewFilter = ReviewFilter()
        unreadReviewIDs = []
        suggestions = []
        suggestionPanel = nil
        peers = []
        outbox.removeAll()
        pendingOrder.removeAll()
        unsent = 0
        activeID = ""
        masterID = ""
        targetID = ""
        files = []
        sources = [:]
        let prior = draftViews[id]
        openIDs = prior?.openIDs ?? []
        savedMarks = prior?.marks ?? [:]
        savedPositions = prior?.positions ?? [:]
        scrollPositions = prior?.scroll ?? [:]
    }
}

extension Project {
    // MARK: Transient, session-scoped presence
    func cursorChanged(_ range: NSRange) {
        let text = activeText as NSString
        let n = min(text.length, range.location)
        let l: Int
        if let editor, editor.fileID == activeID {
            l = editor.row(containing: n) + 1
        } else {
            l = text.substring(to: n).utf8.lazy.filter { $0 == 10 }.count + 1
        }
        let start = text.lineRange(for: NSRange(location: n, length: 0)).location
        if line != l {
            line = l
            if live, !closed { typesetter.anticipate(typesetFocus) }
        }
        let col = n - start + 1
        if column != col { column = col }
        if presencePending { return }
        presencePending = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.04) { [weak self] in
            self?.presencePending = false
            self?.announce()
            if let self, self.live, !self.closed { self.typesetter.anticipate(self.typesetFocus) }
        }
    }
    func announce() {
        guard !closed, ready, !switchingBranch, service.connected, let f = active else { return }
        presenceCounter += 1
        var info: JSON = [
            "file": f.id, "name": String(displayName.prefix(50)), "session": session, "seq": presenceCounter,
        ]
        if editor?.vim.awaitingReplacement == true { info["replacing"] = true }
        if f.isSource, let mark = anchor(f.id, editor?.selectedRange() ?? NSRange(location: 0, length: 0)) {
            info["a"] = mark.a
            info["b"] = mark.b
            if let pin = mark.first { info["first"] = ["thread": pin.thread, "offset": pin.offset] as JSON }
            if let pin = mark.last { info["last"] = ["thread": pin.thread, "offset": pin.offset] as JSON }
        }
        service.send(["op": "presence", "value": info])
    }
    private func updatePeer(_ v: JSON) {
        let key = v.str("session")
        guard !key.isEmpty, key != session else { return }
        if v.flag("leave") {
            peers.removeAll { $0.id == key }
            resumePreviewIfReady()
            redrawPeers()
            return
        }
        let seq = v.int("seq")
        if peers.contains(where: { $0.id == key && $0.seq >= seq }) { return }
        let label = String(v.str("name").filter { !$0.isNewline }.prefix(50))
        let peer = Peer(
            id: key, name: label.isEmpty ? "Coauthor" : label, file: v.str("file"), mark: AnchorPair(v), seq: seq,
            seen: Date(), replacing: v.flag("replacing"))
        if let n = peers.firstIndex(where: { $0.id == key }) {
            peers[n] = peer
        } else {
            peers.append(peer)
            announce()
        }
        resumePreviewIfReady()
        redrawPeers()
    }
    func redrawPeers() {
        editor?.remoteSelections = peers.filter { $0.file == activeID }
            .compactMap { peer in
                guard let range = resolve(activeID, peer.mark) else { return nil }
                return (peer, range)
            }
    }
    func locate(_ p: Peer) {
        select(p.file)
        DispatchQueue.main.async { [weak self] in
            if let range = self?.resolve(p.file, p.mark) { self?.editor?.showRange(range, select: false) }
        }
    }

    // MARK: Live typesetting, log and source navigation
    private func resetPages() {
        pageVersion += 1
        paper?.surface.clear()
        if pageMilliseconds != nil { pageMilliseconds = nil }
    }
    func toggleLive() {
        live.toggle()
        defaults.set(live, forKey: projectKey + ".live")
        if live {
            build()
        } else {
            resetPages()
            cancelBuildTimer()
            typesetter.anticipate(nil)
        }
    }
    private func cancelBuildTimer() {
        typesetWork?.cancel()
        typesetWork = nil
        heldPreview = nil
        buildTiming = BuildTiming()
    }
    func replacementChanged() {
        // The presence hint is transient, just like a cursor. A client that
        // misses it still receives every source change in the usual order.
        announce()
        resumePreviewIfReady()
    }
    private func shouldHoldPreview(incoming: Bool) -> Bool {
        lastPDF != nil && (editor?.vim.awaitingReplacement == true || (incoming && peers.contains { $0.replacing }))
    }
    private func resumePreviewIfReady() {
        guard let heldPreview else { return }
        let incoming = heldPreview == .incoming
        guard !shouldHoldPreview(incoming: incoming) else { return }
        cancelBuildTimer()
        queueBuild(incoming: incoming)
    }
    /// Begin rendering the immutable proposed text while the main thread
    /// journals the edit. Publication waits on the main queue and checks
    /// this exact version. A rejected edit invalidates it synchronously.
    private func beginPageEdit(file: String, text: String, removingPassage: Bool = false) -> Bool {
        pageVersion += 1
        guard live, !closed, !removingPassage, lastPDF != nil, layout != .source, let paper,
            !shouldHoldPreview(incoming: false)
        else { return false }
        return paper.surface.request(self, in: paper, proposed: (file, text))
    }

    func queueBuild(incoming: Bool = false, removingPassage: Bool = false, startedPage: Bool? = nil) {
        if startedPage == nil { pageVersion += 1 }
        guard master != nil else {
            resetPages()
            cancelBuildTimer()
            lastPDF = nil
            verifiedPDF = nil
            result = nil
            building = false
            return
        }
        guard live else {
            buildSerial += 1
            return
        }
        if shouldHoldPreview(incoming: incoming) {
            paper?.surface.committed(nil)
            guard heldPreview == nil else { return }
            cancelBuildTimer()
            heldPreview = incoming ? .incoming : .local
            // A lost cursor update must not leave the reader waiting for a
            // coauthor indefinitely. Local change commands end explicitly.
            if incoming {
                let limit = DispatchWorkItem { [weak self] in self?.build() }
                typesetWork = limit
                DispatchQueue.main.asyncAfter(deadline: .now() + 4, execute: limit)
            }
            return
        }
        if heldPreview != nil { cancelBuildTimer() }
        var renderingPage = startedPage ?? false
        if startedPage == nil, !incoming, !removingPassage, lastPDF != nil, let paper, layout != .source {
            renderingPage = paper.surface.request(self, in: paper)
        }
        if !renderingPage, pageMilliseconds != nil { pageMilliseconds = nil }
        paper?.surface.committed(renderingPage ? pageVersion : nil)
        let now = ProcessInfo.processInfo.systemUptime
        let isolated = !incoming && now - lastLocalTyping > 0.35
        if !incoming { lastLocalTyping = now }
        guard
            let delay = buildTiming.delay(
                remote: incoming && lastPDF != nil, removingPassage: removingPassage,
                warm: typesetter.isReadyForPreview, busy: building,
                page: renderingPage && typesetter.preparedPages != nil,
                resumeNow: isolated && renderingPage && typesetter.canResumeDocument, now: now)
        else { return }
        if delay <= 0 {
            build()
            return
        }
        typesetWork?.cancel()
        let op = DispatchWorkItem { [weak self] in
            guard let self else { return }
            if self.shouldHoldPreview(incoming: incoming) {
                self.queueBuild(incoming: incoming)
            } else {
                self.build()
            }
        }
        typesetWork = op
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: op)
    }
    private var typesetFocus: TypesetFocus? {
        guard live, let active, active.isTeX else { return nil }
        return TypesetFocus(path: active.path, line: line)
    }
    func buildInput(
        full: Bool, proposed: (file: String, text: String)? = nil,
        edition: PDFEdition? = nil
    ) -> BuildInput? {
        guard let master else { return nil }
        var source = [String: Data]()
        var assets = [String: String]()
        for f in files {
            if f.isSource {
                let include = edition.map { $0 == .proposed } ?? (reviewView != .original)
                let preview = include ? reviewTexts[f.id]?.text : nil
                let text = proposed.flatMap { $0.file == f.id ? $0.text : nil } ?? preview ?? sources[f.id] ?? ""
                source[f.path] = Data(text.utf8)
            } else {
                assets[f.path] = f.asset
            }
        }
        return BuildInput(root: root, master: master.path, source: source, assets: assets, full: full)
    }
    func build(full: Bool = false) {
        guard !closed else { return }
        if full { resetPages() }
        let version = pageVersion
        cancelBuildTimer()
        guard let input = buildInput(full: full) else {
            if ready { notify("Add a .tex file to start typesetting") }
            return
        }
        building = true
        buildSerial += 1
        let serial = buildSerial
        let containsDrafts = showingProposals
        let sourceRevision = indexRevision
        typesetter.submit(input, focus: typesetFocus) { [weak self] result in
            guard let self, !self.closed, self.master?.path == input.master else { return }
            if serial == self.buildSerial { self.building = false }
            guard serial >= self.latestApplied else { return }
            // Avoid flashing an error from a partial remote edit already superseded by newer input.
            if !full && result.pdf == nil && self.lastPDF != nil && self.typesetWork != nil { return }
            if result.waitingForAsset && self.assetRetries < 3 && serial == self.buildSerial && self.live {
                self.assetRetries += 1
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.3 * Double(self.assetRetries)) { [weak self] in
                    guard let self, self.buildSerial == serial, self.live else { return }
                    self.build()
                }
                return
            }
            self.assetRetries = 0
            self.result = result
            if let pdf = result.pdf {
                if result.previewDuration == nil || self.latestApplied != serial {
                    self.pdfVersion = version
                    self.lastPDF = pdf
                }
                // A failed future export of approved text must never use
                // a PDF containing suggestions that were later rejected.
                if !result.accelerated && !containsDrafts {
                    self.verifiedPDF = pdf
                    if serial == self.buildSerial, sourceRevision == self.indexRevision,
                        let packages = result.installedPackages
                    {
                        self.references.compiled(with: packages)
                    }
                }
                self.latestApplied = serial
            } else if version == self.pageVersion {
                self.paper?.surface.clear()
                self.pageMilliseconds = nil
            }
            self.editor?.needsDisplay = true
        }
    }
    func jumpToPDF() {
        guard let f = active, let url = result?.pdfFile else {
            notify("Typeset successfully before jumping to the PDF")
            return
        }
        if layout == .source { layout = .split }
        typesetter.synctex(
            ["view", "-i", "\(line):\(max(1,column)):./\(f.path)", "-o", url.lastPathComponent],
            in: url.deletingLastPathComponent()
        ) { [weak self] info in
            guard let self, let page = Int(info["Page"] ?? ""), let y = Double(info["y"] ?? "") else {
                self?.notify("No typeset location for this line")
                return
            }
            self.preview?.reveal(page: page, y: y)
        }
    }
    func jumpToSource(page: Int, x: Double, y: Double) {
        guard let url = result?.pdfFile else { return }
        typesetter.synctex(
            ["edit", "-o", "\(page):\(x):\(y):\(url.lastPathComponent)"], in: url.deletingLastPathComponent()
        ) { [weak self] info in
            guard let self, let path = info["Input"], let line = Int(info["Line"] ?? "") else {
                self?.notify("No matching source here")
                return
            }
            let match = self.files.filter { path == $0.path || path.hasSuffix("/" + $0.path) }
                .max { $0.path.count < $1.path.count }
            if let match {
                self.navigate(match.id, line: line)
            } else {
                self.notify("That location is outside the project")
            }
        }
    }
    func export() {
        guard !exporting, let plan = ReviewExport(self) else { return }
        let choice = PDFExportChoice(plan)
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.pdf]
        panel.nameFieldStringValue = name + ".pdf"
        let fallback = result?.pdf == nil && !plan.hasEdits ? verifiedPDF : nil
        panel.title = fallback == nil ? "Export PDF" : "Export last successful PDF"
        if plan.proposed != nil {
            panel.message = "Choose which version of the paper to typeset."
            let options = NSHostingView(rootView: PDFExportOptions(choice: choice))
            options.frame = NSRect(x: 0, y: 0, width: 384, height: 94)
            panel.accessoryView = options
        } else if plan.held > 0 {
            panel.message = "Exporting the approved paper. All pending changes are held for review."
        } else {
            panel.message =
                fallback == nil
                ? "Coset will typeset a clean copy of this version."
                : "The current source has errors. This exports the previous successful build."
        }
        let done: (NSApplication.ModalResponse) -> Void = { [weak self] response in
            guard let self, response == .OK, let url = panel.url else { return }
            let input = plan.input(choice.edition)
            self.exporting = true
            self.notify(fallback == nil ? "Typesetting for export…" : "Exporting previous PDF…")
            DispatchQueue.global(qos: .userInitiated)
                .async {
                    let saved = Result {
                        let data: Data
                        if let fallback {
                            data = fallback
                        } else {
                            let clean = Typesetter(assetDigest: { $0.cosetHash }).build(input)
                            guard let pdf = clean.pdf else {
                                throw CosetError(
                                    "Export failed. " + (clean.problems.first?.message ?? "No PDF was produced."))
                            }
                            data = pdf
                        }
                        try data.write(to: url, options: .atomic)
                    }
                    DispatchQueue.main.async {
                        self.exporting = false
                        switch saved {
                        case .success: self.notify("PDF exported")
                        case .failure(let e): self.error(e)
                        }
                    }
                }
        }
        if let window {
            panel.beginSheetModal(for: window, completionHandler: done)
        } else {
            done(panel.runModal())
        }
    }

    // MARK: Source index
    private func cancelIndex() {
        indexRevision += 1
        indexWork?.cancel()
        indexWork = nil
    }
    private func updateIndex() { scheduleIndex(after: 0) }
    private func scheduleIndex(after delay: TimeInterval = 0.19) {
        cancelIndex()
        references.invalidate(self, after: delay)
        let revision = indexRevision
        let text = activeText
        let snapshot = visibleSources
        let order = files.filter { $0.id == masterID } + files.filter { $0.id != masterID }
        let work = DispatchWorkItem { [weak self] in
            let count = text.split(whereSeparator: \.isWhitespace).count
            let locations = Self.headings(in: order, sources: snapshot)
            DispatchQueue.main.async { [weak self] in
                guard let self, self.indexRevision == revision, !self.closed else { return }
                self.indexWork = nil
                if self.words != count { self.words = count }
                if self.outline != locations { self.outline = locations }
                if !self.search.isEmpty { self.searchAll() }
            }
        }
        indexWork = work
        indexQueue.asyncAfter(deadline: .now() + delay, execute: work)
    }
    static func headings(in order: [ProjectFile], sources: [String: String]) -> [Location] {
        let pattern =
            #"(?m)^[ \t]*\\(title|chapter|part|section|subsection|subsubsection)\*?(?:\[[^\]\n]*\])?\{([^}\n]+)\}"#
        let regex = try! NSRegularExpression(pattern: pattern)
        var locations = [Location]()
        for f in order where f.isTeX {
            let str = sources[f.id] ?? ""
            let ns = str as NSString
            var line = 1
            var offset = 0
            for m in regex.matches(in: str, range: NSRange(location: 0, length: ns.length)) {
                let gap = NSRange(location: offset, length: m.range.location - offset)
                line += ns.substring(with: gap).utf8.lazy.filter { $0 == 10 }.count
                offset = m.range.location
                let kind = ns.substring(with: m.range(at: 1))
                locations.append(
                    Location(
                        id: f.id + ":" + String(line), file: f.id, line: line,
                        title: ns.substring(with: m.range(at: 2)),
                        level: kind == "title" ? -1 : (kind == "subsection" ? 1 : (kind == "subsubsection" ? 2 : 0))
                    ))
            }
        }
        return locations
    }
    func searchAll() {
        guard !search.isEmpty else {
            matches = []
            return
        }
        var list = [Location]()
        for f in files where f.isSource {
            let rows = (visibleSource(f.id) ?? "").components(separatedBy: "\n")
            for (i, s) in rows.enumerated() where s.localizedCaseInsensitiveContains(search) {
                list.append(
                    Location(
                        id: f.id + ":" + String(i), file: f.id, line: i + 1,
                        title: String(s.trimmingCharacters(in: .whitespaces).prefix(180)), level: 0))
                if list.count >= 300 {
                    matches = list
                    return
                }
            }
        }
        matches = list
    }
}
