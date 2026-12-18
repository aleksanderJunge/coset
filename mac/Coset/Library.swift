import AppKit
import SwiftUI

enum LibrarySection: String, CaseIterable {
    case projects = "Projects"
    case invitations = "Invitations"
    case local = "On This Mac"
    var symbol: String {
        switch self {
        case .projects: return "square.stack"
        case .invitations: return "tray"
        case .local: return "desktopcomputer"
        }
    }
}
enum LibrarySheet: Identifiable {
    case new, account
    case recovery(RecoveryMode)
    case people(WorkspaceProject)
    var id: String {
        switch self {
        case .new: return "new"
        case .account: return "account"
        case .recovery(let mode): return "recovery-" + mode.rawValue
        case .people(let p): return p.id
        }
    }
}

/// Bookmarks contain no project keys. The agent independently verifies the
/// directory identity and rejects a different directory at the same path.
struct WorkingFolder: Codable {
    let path: String
    let volume: UInt64
    let inode: UInt64
    init(_ url: URL) throws {
        let path = url.resolvingSymlinksInPath().standardizedFileURL.path
        let a = try FileManager.default.attributesOfItem(atPath: path)
        guard a[.type] as? FileAttributeType == .typeDirectory,
            let v = a[.systemNumber] as? NSNumber, let i = a[.systemFileNumber] as? NSNumber
        else {
            throw CosetError("Choose a local folder.")
        }
        self.path = path
        volume = v.uint64Value
        inode = i.uint64Value
    }
    var url: URL? {
        let u = URL(fileURLWithPath: path, isDirectory: true)
        guard let current = try? WorkingFolder(u), current.path == path, current.volume == volume,
            current.inode == inode
        else { return nil }
        return u
    }
}

final class ProjectLibrary: ObservableObject {
    static let shared = ProjectLibrary()
    @Published var section = LibrarySection.projects { didSet { if oldValue != section { search = "" } } }
    @Published var sheet: LibrarySheet?
    weak var recoverySession: RecoverySession?
    var recovering: Bool {
        if case .recovery = sheet { return true }
        return false
    }
    @Published var search = ""
    @Published var account: Account?
    @Published private(set) var projects = [WorkspaceProject]()
    @Published private(set) var locations = [String: WorkingFolder]()
    @Published private(set) var loaded = false
    @Published private(set) var refreshing = false
    @Published var busy = false
    @Published var issue = ""
    @Published var unavailable = ""
    @Published var lastUpdate: Date?
    @Published var info = ""
    private var generation = 0
    private var loading = false
    private var timer: Timer?
    private var newWhenReady = false
    private var needsRefresh = false
    private var prefs: UserDefaults {
        #if COSET_QA
            return UserDefaults(suiteName: "studio.coset.check.\(ProcessInfo.processInfo.processIdentifier)")!
        #elseif COSET_NIGHTLY
            // Use the existing folder bindings without changing editor preferences.
            return UserDefaults(suiteName: "studio.coset.editor") ?? .standard
        #else
            return .standard
        #endif
    }
    var active: Bool { !(account?.username ?? "").isEmpty }
    var accountStatus: String {
        if active { return "Account" }
        if !loaded { return issue.isEmpty ? "Checking Keychain…" : "Account unavailable" }
        return staged ? "Activation pending" : "Not activated"
    }
    var username: String { account?.username ?? "" }
    var canRestore: Bool { loaded && !loading && account == nil && !busy }
    var staged: Bool { !(account?.pendingKey ?? "").isEmpty }
    var pending: [WorkspaceProject] { projects.filter(\.pending).sorted { $0.invited > $1.invited } }
    var mine: [WorkspaceProject] { projects.filter { !$0.pending } }
    var client: DirectoryClient? {
        guard let a = account, active else { return nil }
        return DirectoryClient(a)
    }
    private var cacheKey: String { "directory.v2." + username }
    private func cache<T: Codable>(_ value: T, _ suffix: String) {
        if let data = try? JSONEncoder().encode(value) { prefs.set(data, forKey: cacheKey + suffix) }
    }
    private func cached<T: Codable>(_ suffix: String, _ fallback: T) -> T {
        guard let data = prefs.data(forKey: cacheKey + suffix) else { return fallback }
        return (try? JSONDecoder().decode(T.self, from: data)) ?? fallback
    }
    @MainActor func start() {
        guard !loading else { return }
        if loaded {
            refresh()
            return
        }
        loading = true
        issue = ""
        Task {
            defer { loading = false }
            do {
                let stored = try await Task.detached(priority: .userInitiated) { try AccountStore.read() }.value
                account = stored
                issue = ""
                loaded = true
                if active {
                    locations = cached(".locations", [:])
                    projects = cached(".projects", [])
                    refresh()
                    if newWhenReady {
                        sheet = .new
                        newWhenReady = false
                    }
                }
            } catch { issue = error.localizedDescription }
        }
        if timer == nil && !Application.testing {
            timer = Timer.scheduledTimer(withTimeInterval: 20, repeats: true) { _ in
                Task { @MainActor in
                    let model = ProjectLibrary.shared
                    guard NSApp.isActive, model.sheet == nil else { return }
                    model.refresh()
                }
            }
        }
    }

    @MainActor func requestNew() {
        guard !recovering else { return }
        section = .projects
        if active {
            sheet = .new
        } else {
            newWhenReady = true
            if !loaded { start() }
        }
    }
    @MainActor func register(name: String, key: String) async throws {
        var pending = account ?? Account()
        guard pending.username.isEmpty, loaded else { throw CosetError("Check your account in Coset.") }
        pending.pendingName = Account.canonical(name)
        pending.pendingKey = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard Account.valid(pending.pendingName), !pending.pendingKey.isEmpty else {
            throw CosetError("Use 3–24 letters, numbers or underscores, starting with a letter.")
        }
        let draft = pending
        try await Task.detached { try AccountStore.save(draft) }.value
        account = draft
        let result = try await DirectoryClient(draft).register()
        try await Task.detached { try AccountStore.save(result) }.value
        account = result
        loaded = true
        issue = ""
        section = .projects
        locations = cached(".locations", [:])
        projects = cached(".projects", [])
        if newWhenReady {
            sheet = .new
            newWhenReady = false
        }
    }
    /// An authenticated preview has no side effects. Check again at the
    /// point of explicit confirmation, then add a new Keychain item only.
    @MainActor func restoreAccount(_ candidate: Account) async throws {
        guard canRestore, candidate.activated else {
            throw CosetError("This Mac already has an account or a pending activation. Nothing was replaced.")
        }
        busy = true
        defer { busy = false }
        try await DirectoryClient(candidate).confirmRecovery()
        try Task.checkCancellation()
        guard account == nil, loaded else { throw CosetError("The account on this Mac changed. Reopen Projects.") }
        try await Task.detached(priority: .userInitiated) { try AccountStore.addRestored(candidate) }.value
        account = candidate
        issue = ""
        unavailable = ""
        info = ""
        search = ""
        section = .projects
        newWhenReady = false
        // Restore never opens or changes a working folder. Existing
        // bookmarks still have to pass the usual directory identity check.
        locations = cached(".locations", [:])
        projects = []
        markRecoveryVerified(candidate)
    }

    private var recoveryCheckKey: String? {
        guard let account, account.activated, let key = try? account.publicKey else { return nil }
        return "recovery.checked.v1." + Data(key.utf8).cosetHash
    }
    var recoveryChecked: Date? {
        recoveryCheckKey.flatMap { prefs.object(forKey: $0) as? Date }
    }
    func markRecoveryVerified(_ candidate: Account) {
        guard account?.matches(candidate) == true, let key = recoveryCheckKey else { return }
        prefs.set(Date(), forKey: key)
    }

    @MainActor func refresh() {
        guard let api = client, !busy else { return }
        if refreshing {
            needsRefresh = true
            return
        }
        needsRefresh = false
        generation += 1
        let id = generation
        refreshing = true
        Task {
            defer {
                if id == generation { refreshing = false }
                if needsRefresh && !refreshing { refresh() }
            }
            do {
                let list = try await api.request("list")
                guard id == generation else { return }
                apply(list)
            } catch {
                guard id == generation else { return }
                unavailable = error.localizedDescription
            }
        }
    }
    @MainActor private func apply(_ value: JSON) {
        guard value.str("username") == username else { return }
        generation += 1
        refreshing = false
        projects = value.array("projects").map(WorkspaceProject.init)
        cache(projects, ".projects")
        lastUpdate = Date()
        unavailable = ""
    }
    func project(_ id: String) -> WorkspaceProject? { projects.first { $0.id == id && !$0.pending } }
    func project(at url: URL) -> WorkspaceProject? {
        let path = url.standardizedFileURL.resolvingSymlinksInPath().path
        return mine.first { locations[$0.id]?.path == path && locations[$0.id]?.url != nil }
    }
    @MainActor func create(name: String, body: String? = nil) async throws -> WorkspaceProject {
        guard let api = client else { throw CosetError("Activate Coset first.") }
        let (room, list) = try await api.create(name, text: body)
        apply(list)
        search = ""
        section = .projects
        guard let created = project(room) else { throw CosetError("Refresh Projects to open your new project.") }
        return created
    }
    @MainActor func respond(_ p: WorkspaceProject, accept: Bool) {
        guard let api = client, !busy else { return }
        busy = true
        issue = ""
        Task {
            defer { busy = false }
            do {
                let list = try await api.respond(p.id, accept: accept)
                apply(list)
                if accept {
                    section = .projects
                    search = ""
                    message("Joined “\(p.name)”. Open it to choose a folder.")
                }
            } catch { issue = error.localizedDescription }
        }
    }

    @MainActor func message(_ text: String) {
        info = text
        DispatchQueue.main.asyncAfter(deadline: .now() + 5) { [weak self] in
            if self?.info == text { self?.info = "" }
        }
    }
    @MainActor func bind(_ id: String, username: String, folder: URL) {
        guard self.username == username, active else { return }
        do {
            locations[id] = try WorkingFolder(folder)
            cache(locations, ".locations")
        } catch { issue = error.localizedDescription }
    }

    /// The directory commit is complete before this panel is shown. Cancelling
    /// leaves an unopened project in the account and no partial download.
    @MainActor func open(_ project: WorkspaceProject, chooseExisting: Bool = false) {
        guard !busy, !project.pending, self.project(project.id) != nil else { return }
        issue = ""
        info = ""
        if let existing = locations[project.id]?.url {
            CosetApp.shared.open(existing, remote: project)
            return
        }
        let target: URL?
        do {
            if chooseExisting {
                let panel = NSOpenPanel()
                panel.canCreateDirectories = true
                panel.canChooseDirectories = true
                panel.canChooseFiles = false
                panel.allowsMultipleSelection = false
                panel.message = "Choose an empty folder for “\(project.name)”."
                panel.prompt = "Use Folder"
                target = panel.runModal() == .OK ? panel.url : nil
            } else {
                target = try CosetApp.shared.createFolder(title: "Open “\(project.name)”", name: project.name)
            }
        } catch {
            issue = error.localizedDescription
            return
        }
        guard let folder = target else {
            message("“\(project.name)” is available in Projects.")
            return
        }
        busy = true
        Task {
            defer { busy = false }
            do { _ = try await attach(project, to: folder) } catch { issue = error.localizedDescription }
        }
    }

    @MainActor @discardableResult
    func attach(_ p: WorkspaceProject, to folder: URL) async throws -> Project {
        guard let api = client, project(p.id) != nil, !p.pending else {
            throw CosetError("Refresh your project list.")
        }
        let local = try WorkingFolder(folder)
        let localRoot = local.path + "/"
        let otherRoots =
            locations.values.compactMap { $0.url?.path }
            + CosetApp.shared.windows.filter { $0.project.shared }.map { $0.project.root.path }
        guard !otherRoots.contains(where: { localRoot.hasPrefix($0 + "/") || ($0 + "/").hasPrefix(localRoot) })
        else {
            throw CosetError(
                "Choose a separate folder outside existing projects so files don’t sync to two projects.")
        }
        guard let url = local.url, url.path != "/",
            url.path != FileManager.default.homeDirectoryForCurrentUser.path,
            !locations.contains(where: { $0.value.path == local.path && $0.key != p.id }),
            !CosetApp.shared.windows.contains(where: { $0.project.root.path == url.path })
        else {
            throw CosetError("Choose a separate folder for this project.")
        }
        guard try FileManager.default.contentsOfDirectory(atPath: local.path).allSatisfy({ $0 == ".DS_Store" })
        else {
            throw CosetError("That folder contains files. Choose a new or empty folder.")
        }
        let access = try await api.access(p.id)
        guard local.url != nil, let editor = CosetApp.shared.open(url, remote: p, access: access) else {
            throw CosetError("The destination changed. Choose a new folder.")
        }
        return editor
    }
}
