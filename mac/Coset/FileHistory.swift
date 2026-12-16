import AppKit
import Foundation

/// The author lives on the edit. The service may also have an independent
/// receipt for the account that uploaded it, including on a later recovery.
struct ChangeAuthor: Equatable {
    let username: String
    let session: String
    let uploader: String
    let local: Bool

    init(_ record: JSON) {
        username = record.str("author")
        session = record.str("session")
        uploader = record.str("uploader")
        local = record.flag("local")
    }

    var title: String {
        if !username.isEmpty { return "@\(username)" }
        if !session.isEmpty { return "Session \(session)" }
        return local ? "This Mac" : "Unknown author"
    }
    var label: String {
        if uploader.isEmpty || uploader == username { return title }
        return "\(title) · via @\(uploader)"
    }
    var help: String {
        var explanation: String
        if !username.isEmpty {
            explanation = "Written as @\(username)."
        } else if !session.isEmpty {
            explanation = "Session \(session) has no recorded username. One person can have several sessions."
        } else {
            explanation = "This revision has no single recorded author."
        }
        if local { explanation += " Recorded locally on this Mac." }
        if !uploader.isEmpty { explanation += " Uploaded by @\(uploader)." }
        return explanation
    }
    var ink: NSColor {
        if username.isEmpty && session.isEmpty { return .secondaryLabelColor }
        return Peer.ink(for: username.isEmpty ? session : username)
    }
}

struct FileRevision: Identifiable {
    let seq: Int
    let first: Int
    let count: Int
    let recorded: Date?
    let origin: String
    let operation: String
    let author: ChangeAuthor
    let token: String
    let fileID: String
    let path: String
    let unchangedSince: Int?
    let members: [FileRevision]

    init(_ record: JSON) {
        seq = record.int("seq")
        first = record.int("first")
        count = record.int("count")
        token = record.str("token")
        origin = token.isEmpty ? record.str("origin") : "review"
        operation = record.str("operation").isEmpty ? origin : record.str("operation")
        author = ChangeAuthor(record)
        fileID = record.str("id")
        path = record.str("path")
        recorded = (record["recorded"] as? Int).map { Date(timeIntervalSince1970: Double($0) / 1000) }
        unchangedSince = record["unchangedSince"] as? Int
        let rows = record.array("members")
        members = rows.map { member in
            var value = member
            value["first"] = member.int("seq")
            value["count"] = 1
            value["path"] = record.str("path")
            value["origin"] = record.str("origin")
            return FileRevision(value)
        }
    }
    var id: String {
        if held { return token }
        return count > 1 ? "group-\(first)-\(seq)" : "revision-\(seq)"
    }
    var held: Bool { !token.isEmpty }
    var label: String {
        if unchangedSince != nil { return "No net change" }
        switch operation {
        case "review": return "Review external save"
        case "external": return "External save"
        case "local": return "Edited on this Mac"
        case "remote": return "Received from sync"
        case "restore": return "Restored content"
        default: return count > 1 ? "Revisions \(first)–\(seq)" : "Revision \(seq)"
        }
    }
    var symbol: String {
        switch operation {
        case "review": return "exclamationmark.triangle"
        case "external": return "square.and.arrow.down"
        case "local": return "pencil"
        case "remote": return "icloud.and.arrow.down"
        case "restore": return "arrow.uturn.backward"
        default: return "clock"
        }
    }
}

final class FileHistory: ObservableObject {
    enum Display { case changes, version, current, result }
    enum Basis {
        case previous, current
    }

    struct Proposal {
        let changes: [SourceEdit]
        let result: String
        static func prepare(_ diff: HistoryDiff, current: String, chosen: Set<Int>) -> Proposal? {
            let edits = diff.changes.filter { chosen.contains($0.id) }.map(\.edit)
            guard !edits.isEmpty,
                let plan = SourceEdit.plan(edits, in: current as NSString), !plan.changes.isEmpty
            else { return nil }
            return Proposal(changes: plan.changes, result: plan.result)
        }
        var packet: [JSON] {
            changes.map { ["start": $0.range.location, "delete": $0.range.length, "text": $0.text] }
        }
        var highlights: [NSRange] { HistoryDiff.resultRanges(for: changes) }
    }

    struct Comparison {
        let version: FileRevision
        let basis: Basis
        let previous: FileRevision?
        let baseline: String
        let selected: String
        let diff: HistoryDiff
        let seq: Int
        let stamp: String
        var readOnly: Bool { basis == .previous }
        var first: Bool { readOnly && previous == nil }
        var missing: Bool { !readOnly && stamp.isEmpty }
        var overview: String {
            if let previous { return "Revision \(previous.seq) → \(version.seq)" }
            if first { return "First available revision · \(version.seq)" }
            return "Current → Revision \(version.seq)"
        }
    }

    private weak var project: Project?
    let fileID: String
    let path: String
    // A reply may arrive after a second selection or after dismissing the sheet.
    private var ticket = 0
    private var listedStamp: String?
    private let queue = DispatchQueue(label: "studio.coset.history", qos: .userInitiated)
    @Published private(set) var revisions = [FileRevision]()
    @Published private(set) var more = false
    @Published private(set) var expanded = false
    @Published private(set) var focusedRevision: Int?
    @Published private(set) var openGroups = Set<String>()
    @Published private(set) var selection = ""
    @Published private(set) var basis = Basis.previous
    @Published private(set) var comparison: Comparison?
    @Published var display = Display.changes
    @Published var chosen = Set<Int>() {
        didSet { cachedProposal = nil }
    }
    private var cachedProposal: Proposal?
    @Published private(set) var loading = false
    @Published private(set) var applying = false
    @Published private(set) var problem = ""
    @Published private(set) var saved: URL?
    @Published private(set) var copying = false
    var pending: [FileRevision] { project?.reviews.filter { $0.fileID == fileID } ?? [] }
    var unreadableSave: FileRevision? {
        guard !loading, comparison == nil, !problem.isEmpty else { return nil }
        return pending.first { $0.id == selection }
    }
    var listCurrent: Bool {
        focusedRevision == nil && listedStamp != nil && project?.file(fileID)?.revision == listedStamp
    }
    var changed: Bool {
        guard let p = project, let pair = comparison, !pair.readOnly else { return false }
        let stamp = p.file(fileID)?.revision ?? ""
        return pair.stamp != stamp || (pair.version.held && !pending.contains { $0.id == pair.version.id })
    }
    var canApply: Bool {
        guard let p = project, let comparison, !comparison.readOnly, !comparison.missing else { return false }
        return !changed && !applying && !loading && !chosen.isEmpty && p.isConnected && p.unsent == 0
            && p.syncError.isEmpty && problem.isEmpty
    }

    init(project: Project, file: String, path: String, revision: Int? = nil) {
        self.project = project
        fileID = file
        self.path = path
        focusedRevision = revision
        expanded = revision != nil
    }

    /// Preview and apply use the same validated UTF-16 edits. Avoid rebuilding
    /// the result when a presence message redraws the sheet.
    var proposal: Proposal? {
        guard let pair = comparison, !pair.readOnly, !changed, !chosen.isEmpty else { return nil }
        if let cachedProposal { return cachedProposal }
        let preview = Proposal.prepare(pair.diff, current: pair.baseline, chosen: chosen)
        cachedProposal = preview
        return preview
    }

    func toggleGrouping() {
        focusedRevision = nil
        expanded.toggle()
        load()
    }

    func showAll() {
        focusedRevision = nil
        expanded = false
        load()
    }

    func toggleMembers(_ group: FileRevision) {
        guard !applying, !group.members.isEmpty else { return }
        if openGroups.remove(group.id) != nil {
            if group.members.contains(where: { $0.id == selection }) { select(group) }
        } else {
            openGroups.insert(group.id)
        }
    }

    func inspect(_ group: FileRevision) {
        guard !applying, let step = group.members.first else { return }
        openGroups.insert(group.id)
        select(step)
    }

    func load(older: Bool = false) {
        guard let p = project, !applying else { return }
        ticket += 1
        let request = ticket
        problem = ""
        loading = true
        var command: JSON = ["op": "history", "id": fileID, "expanded": expanded, "members": !expanded]
        if older, let last = revisions.last { command["before"] = last.first }
        if !older {
            if let focusedRevision { command["before"] = focusedRevision + 1 }
            comparison = nil
            selection = ""
            saved = nil
            chosen = []
            revisions = []
            openGroups = []
            listedStamp = nil
            more = false
            if focusedRevision == nil, p.file(fileID) == nil, let draft = pending.first {
                select(draft)
                return
            }
        }
        p.service.send(command) { [weak self] result in
            guard let self, self.ticket == request else { return }
            self.loading = false
            do {
                let value = try result.get()
                self.more = value.flag("more")
                self.revisions += value.array("revisions").map(FileRevision.init)
                if !older {
                    self.listedStamp = value.str("stamp")
                    if let target = self.focusedRevision {
                        guard let row = self.revisions.first, row.seq == target else {
                            throw CosetError("That edit is no longer available on this Mac.")
                        }
                        self.select(row)
                        return
                    }
                    // Read the newest edit in context. Restoring instead
                    // starts with an earlier target and a live-file stamp.
                    let preferred =
                        self.basis == .previous
                        ? self.revisions.first { $0.unchangedSince == nil }
                        : self.revisions.dropFirst().first
                    if let row = self.pending.first ?? preferred ?? self.revisions.first { self.select(row) }
                }
            } catch { self.problem = error.localizedDescription }
        }
    }

    func compare(with basis: Basis) {
        guard let pair = comparison, !pair.version.held, !applying, !loading, basis != self.basis else { return }
        self.basis = basis
        select(pair.version)
    }

    func select(_ row: FileRevision) {
        guard let p = project, !applying else { return }
        ticket += 1
        let request = ticket
        let prior = comparison
        if row.id != selection { saved = nil }
        selection = row.id
        display = .changes
        comparison = nil
        chosen = []
        problem = ""
        loading = true
        // Stepping through adjacent revisions often reuses half the pair.
        // Never reuse a live file or an unverified external save.
        if !row.held, let prior, !prior.version.held {
            if prior.version.id == row.id {
                readBaseline(row, text: prior.selected, request: request)
                return
            }
            if prior.previous?.id == row.id {
                readBaseline(row, text: prior.baseline, request: request)
                return
            }
        }
        let command: JSON =
            row.held
            ? ["op": "review", "id": fileID, "review": row.token]
            : ["op": "revision", "id": fileID, "revision": row.seq]
        let reuse = !row.held && prior?.version.held == false && prior?.version.id == previousLoaded(for: row)?.id
        let earlier = reuse ? prior?.selected : nil
        p.service.send(command) { [weak self] response in
            guard let self, self.ticket == request, let p = self.project else { return }
            do {
                let value = try response.get()
                guard let text = value["text"] as? String else { throw CosetError("This version is unavailable.") }
                if p.file(self.fileID) == nil && row.held {
                    self.comparison = Comparison(
                        version: row, basis: .current, previous: nil, baseline: "", selected: text,
                        diff: HistoryDiff(current: text, selected: text), seq: value.int("seq"), stamp: "")
                    self.loading = false
                    return
                }
                self.readBaseline(row, text: text, request: request, reuse: earlier)
            } catch { self.fail(error) }
        }
    }

    private func previousLoaded(for row: FileRevision) -> FileRevision? {
        // A disclosed step compares to its actual predecessor, even when
        // the enclosing group's final text exactly matches its starting text.
        if row.count == 1, !expanded,
            let group = revisions.first(where: { $0.first <= row.seq && row.seq <= $0.seq }),
            let prior = group.members.first(where: { $0.seq < row.seq })
        {
            return prior
        }
        return revisions.first { $0.seq < row.first }
    }

    // File revisions can be many project events apart. Use the previous
    // included revision of this file, before the entire selected group.
    private func readBaseline(_ row: FileRevision, text: String, request: Int, reuse: String? = nil) {
        guard let p = project else { return }
        if row.held || basis == .current {
            p.service.send(["op": "text", "id": fileID]) { [weak self] response in
                guard let self, self.ticket == request else { return }
                do {
                    let live = try response.get()
                    guard let body = live["text"] as? String, !live.str("stamp").isEmpty else {
                        throw CosetError("Reopen the project to update the folder service.")
                    }
                    self.finish(
                        row, text, against: body, request: request, previous: nil,
                        seq: live.int("seq"), stamp: live.str("stamp"))
                } catch { self.fail(error) }
            }
        } else if let earlier = previousLoaded(for: row) {
            if let reuse {
                finish(row, text, against: reuse, request: request, previous: earlier)
            } else {
                readPrevious(earlier, for: row, text: text, request: request)
            }
        } else if more {
            // The oldest visible row may have its predecessor on the next
            // page. Look it up without moving the user's place in the list.
            p.service.send(["op": "history", "id": fileID, "before": row.first, "expanded": true]) {
                [weak self] response in
                guard let self, self.ticket == request else { return }
                do {
                    let earlier = try response.get().array("revisions").first.map(FileRevision.init)
                    self.readPrevious(earlier, for: row, text: text, request: request)
                } catch { self.fail(error) }
            }
        } else {
            readPrevious(nil, for: row, text: text, request: request)
        }
    }

    private func readPrevious(_ earlier: FileRevision?, for row: FileRevision, text: String, request: Int) {
        guard let earlier else {
            // There is nothing to compare with at the start of the journal.
            // Show the original source instead of a file-sized addition.
            comparison = Comparison(
                version: row, basis: .previous, previous: nil, baseline: text, selected: text,
                diff: HistoryDiff(current: text, selected: text), seq: 0, stamp: "")
            display = .version
            loading = false
            return
        }
        project?.service
            .send(["op": "revision", "id": fileID, "revision": earlier.seq]) { [weak self] response in
                guard let self, self.ticket == request else { return }
                do {
                    let reply = try response.get()
                    guard reply.int("revision") == earlier.seq, let before = reply["text"] as? String else {
                        throw CosetError("The previous revision is unavailable.")
                    }
                    self.finish(row, text, against: before, request: request, previous: earlier)
                } catch { self.fail(error) }
            }
    }

    private func finish(
        _ row: FileRevision, _ selected: String, against baseline: String, request: Int,
        previous: FileRevision?, seq: Int = 0, stamp: String = ""
    ) {
        queue.async { [weak self] in
            let diff = HistoryDiff(current: baseline, selected: selected)
            DispatchQueue.main.async { [weak self] in
                guard let self, self.ticket == request else { return }
                self.comparison = Comparison(
                    version: row, basis: previous == nil ? .current : .previous, previous: previous,
                    baseline: baseline, selected: selected, diff: diff, seq: seq, stamp: stamp)
                self.loading = false
            }
        }
    }

    func compareAgain() {
        if let pair = comparison, !pair.version.held || pending.contains(where: { $0.id == selection }) {
            select(pair.version)
        } else {
            load()
        }
    }

    private func fail(_ error: Error) {
        loading = false
        applying = false
        problem = error.localizedDescription
    }

    /// The agent checks the reviewed version in the same serialized operation
    /// as the durable edit. Never fall back to replacing the file on disk.
    func apply(keepCurrent: Bool = false) {
        guard let pair = comparison, !pair.readOnly, !applying, !loading else { return }
        if changed {
            problem = "The file changed during review. Compare it again."
            return
        }
        var packet: JSON = ["op": keepCurrent ? "dismiss" : "restore", "seq": pair.seq, "id": fileID]
        if !pair.missing { packet["stamp"] = pair.stamp }
        if pair.version.held { packet["review"] = pair.version.token }
        if keepCurrent {
            guard pair.version.held else { return }
        } else {
            guard canApply else { return }
            guard let plan = proposal else {
                problem = "This selection cannot be applied. Save a private copy to review it separately."
                return
            }
            packet["edits"] = plan.packet
        }
        submit(
            packet,
            success: keepCurrent
                ? "Kept current file. External save is in Recovered Files." : "Applied selection as a new revision."
        )
    }

    /// The writer may have moved or changed a private copy in Finder. The
    /// notice is local metadata. Dismissing it must never import those bytes.
    func dismissUnreadableSave() {
        guard let p = project, let row = unreadableSave, !applying, p.isConnected else { return }
        var packet: JSON = ["op": "dismiss", "id": fileID, "seq": p.status.int("seq"), "review": row.token]
        if let file = p.file(fileID) { packet["stamp"] = file.revision }
        submit(packet, success: "Dismissed the notice. The project is unchanged.")
    }

    private func submit(_ packet: JSON, success: String) {
        guard let p = project else { return }
        applying = true
        p.service.send(packet) { [weak self] result in
            guard let self, let p = self.project else { return }
            self.applying = false
            do {
                _ = try result.get()
                p.flushDeferred()
                p.sheet = nil
                p.notify(success)
            } catch { self.fail(error) }
        }
    }

    func savePrivateCopy() {
        guard let p = project, let home = p.state, let pair = comparison, !copying else { return }
        copying = true
        let request = ticket
        let path = pair.version.path
        queue.async { [weak self] in
            let result = Result { try Self.writeCopy(pair.selected, path: path, home: home) }
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.copying = false
                guard self.ticket == request else { return }
                do { self.saved = try result.get() } catch { self.fail(error) }
            }
        }
    }

    /// Bind private writes to the actual directory, even if a Finder operation
    /// changes its name. Older versions could create this directory with 0755.
    private static func withRecoveryFolder<T>(_ home: URL, use: (Int32, URL) throws -> T) throws -> T {
        let flags = O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC
        let root = open(home.path, flags)
        let problem = CosetError("Check the permissions of Recovered Files before continuing.")
        guard root >= 0 else { throw problem }
        defer { close(root) }
        guard mkdirat(root, "Recovered", 0o700) == 0 || errno == EEXIST else { throw problem }
        let dir = openat(root, "Recovered", flags)
        guard dir >= 0 else { throw problem }
        defer { close(dir) }
        var info = stat()
        guard fstat(dir, &info) == 0, info.st_uid == geteuid(),
            info.st_mode & 0o777 == 0o700 || fchmod(dir, 0o700) == 0
        else { throw problem }
        return try use(dir, home.appendingPathComponent("Recovered", isDirectory: true))
    }

    static func recoveryFolder(_ home: URL) throws -> URL {
        try withRecoveryFolder(home) { _, url in url }
    }

    static func writeCopy(_ text: String, path: String, home: URL) throws -> URL {
        try withRecoveryFolder(home) { dir, folder in
            let name = "\(UUID().uuidString.prefix(8))-\((path as NSString).lastPathComponent)"
            let fd = openat(dir, name, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
            guard fd >= 0 else { throw CosetError("Couldn’t create a private copy. Check Recovered Files.") }
            let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
            do {
                try file.write(contentsOf: Data(text.utf8))
                try file.synchronize()
                try file.close()
            } catch {
                unlinkat(dir, name, 0)
                throw error
            }
            return folder.appendingPathComponent(name)
        }
    }
}
