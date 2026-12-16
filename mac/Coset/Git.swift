import Combine
import Foundation

struct GitFile: Identifiable, Hashable {
    let path: String
    let status: String
    var id: String { path }
    var staged: Bool { !status.hasPrefix(" ") && !status.hasPrefix("?") }
    var description: String {
        if status == "??" { return "New" }
        switch status.trimmingCharacters(in: .whitespaces).first {
        case "M": return "Modified"
        case "A": return "Added"
        case "D": return "Deleted"
        case "U": return "Conflict"
        default: return status
        }
    }
}
struct Revision: Identifiable, Hashable {
    let id: String
    let title: String
    let author: String
    let when: String
}
struct GitState {
    var repository = false
    var nested = false
    var branch = ""
    var head = ""
    var tracking = ""
    var remote = ""
    var ahead = 0
    var behind = 0
    var changes: [GitFile] = []
    var history: [Revision] = []
    var identity = ""
    var indexIdentity = ""
    var blocksCommit: Bool { changes.contains { $0.status.contains("U") || ["DD", "AA"].contains($0.status) } }
}
struct GitRunner {
    let folder: URL
    @discardableResult
    func run(_ args: [String], accept: Set<Int32> = [0], extra: [String: String] = [:], trim: Bool = true) throws
        -> String
    {
        let task = Process()
        let stdout = Pipe()
        let stderr = Pipe()
        task.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        task.currentDirectoryURL = folder
        task.arguments =
            ["--no-pager", "--literal-pathspecs", "-c", "core.fsmonitor=false", "-c", "color.ui=false"] + args
        var env = ProcessInfo.processInfo.environment.filter { !$0.key.hasPrefix("GIT_") }
        env["GIT_TERMINAL_PROMPT"] = "0"
        env["GIT_OPTIONAL_LOCKS"] = "0"
        env["LC_ALL"] = "C"
        env["GIT_SSH_COMMAND"] = "/usr/bin/ssh -o BatchMode=yes"
        env.merge(extra) { _, v in v }
        task.environment = env
        task.standardInput = FileHandle.nullDevice
        task.standardOutput = stdout
        task.standardError = stderr
        try task.run()
        let timeout = DispatchWorkItem { [weak task] in if let t = task, t.isRunning { t.terminate() } }
        DispatchQueue.global().asyncAfter(deadline: .now() + 60, execute: timeout)
        defer { timeout.cancel() }
        let err = DispatchGroup()
        let errorData = NSMutableData()
        err.enter()
        DispatchQueue.global()
            .async {
                let d = stderr.fileHandleForReading.readDataToEndOfFile()
                errorData.append(d)
                err.leave()
            }
        let output = stdout.fileHandleForReading.readDataToEndOfFile()
        task.waitUntilExit()
        err.wait()
        guard accept.contains(task.terminationStatus) else {
            var reason = String(decoding: errorData as Data, as: UTF8.self)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if reason.isEmpty { reason = "Git exited with code \(task.terminationStatus)." }
            throw CosetError(String(reason.prefix(2000)))
        }
        let result = String(decoding: output, as: UTF8.self)
        return trim ? result.trimmingCharacters(in: .whitespacesAndNewlines) : result
    }
    func inspect() throws -> GitState {
        var state = GitState()
        guard FileManager.default.fileExists(atPath: folder.appendingPathComponent(".git").path) else {
            // A commit from this directory could include files staged outside
            // the paper. Keep the Git panel scoped to project-root checkouts.
            var parent = folder.standardizedFileURL.deletingLastPathComponent()
            while parent.path != "/" && !parent.path.isEmpty {
                if FileManager.default.fileExists(atPath: parent.appendingPathComponent(".git").path) {
                    state.nested = true
                    break
                }
                parent.deleteLastPathComponent()
            }
            return state
        }
        guard try run(["rev-parse", "--is-inside-work-tree"]) == "true" else { return state }
        state.repository = true
        state.branch = (try? run(["symbolic-ref", "--short", "HEAD"])) ?? "Detached HEAD"
        state.head = (try? run(["rev-parse", "--verify", "HEAD"])) ?? ""
        state.remote = (try? run(["remote"]).components(separatedBy: "\n").first) ?? ""
        state.tracking = (try? run(["rev-parse", "--abbrev-ref", "@{upstream}"])) ?? ""
        if !state.tracking.isEmpty, let s = try? run(["rev-list", "--left-right", "--count", "HEAD...@{upstream}"])
        {
            let counts = s.split(whereSeparator: \.isWhitespace).compactMap { Int($0) }
            if counts.count == 2 {
                state.ahead = counts[0]
                state.behind = counts[1]
            }
        }
        let raw = try run(["status", "--porcelain=v1", "-z", "--no-renames", "--untracked-files=all"], trim: false)
        state.changes = raw.split(separator: "\0")
            .compactMap { row in
                guard row.count > 3 else { return nil }
                return GitFile(path: String(row.dropFirst(3)), status: String(row.prefix(2)))
            }
        if state.changes.contains(where: \.staged) {
            state.indexIdentity = try run(
                ["diff", "--cached", "--no-ext-diff", "--no-textconv", "--raw", "--no-abbrev", "-z"], trim: false)
        }
        if !state.head.isEmpty {
            let log = try run(["log", "-40", "--pretty=format:%H%x00%s%x00%an%x00%ar"])
            state.history = log.split(separator: "\n")
                .compactMap { row in
                    let c = row.split(separator: "\0", omittingEmptySubsequences: false).map(String.init)
                    guard c.count == 4 else { return nil }
                    return Revision(id: c[0], title: c[1], author: c[2], when: c[3])
                }
        }
        state.identity = (try? run(["config", "user.email"])) ?? ""
        return state
    }
    func diff(_ file: GitFile, head: String) throws -> String {
        let opts = ["--no-ext-diff", "--no-textconv", "--no-color"]
        let result: String
        if file.status == "??" {
            result = try run(
                ["diff", "--no-index"] + opts + ["--", "/dev/null", file.path], accept: [0, 1], trim: false)
        } else if file.staged || head.isEmpty {
            result = try run(["diff", "--cached"] + opts + ["--", file.path], trim: false)
        } else {
            result = try run(["diff"] + opts + [head, "--", file.path], trim: false)
        }
        return String(result.prefix(350_000))
    }
    func commit(_ message: String, files: [String], against base: GitState, identity: (String, String)?) throws {
        let current = try inspect()
        guard current.repository, current.head == base.head, current.branch == base.branch, !current.blocksCommit else {
            throw CosetError("The branch or merge state changed. Refresh the review first.")
        }
        guard current.indexIdentity == base.indexIdentity else {
            throw CosetError("Staged content changed. Reopen the review to see the new version.")
        }
        guard !message.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, !files.isEmpty else {
            throw CosetError("Select files and enter a commit message.")
        }
        let staged = current.changes.filter(\.staged).map(\.path)
        var prefix = [String]()
        if let (name, email) = identity, !name.isEmpty, !email.isEmpty {
            prefix = ["-c", "user.name=" + name, "-c", "user.email=" + email]
        }
        if !staged.isEmpty {
            guard Set(staged) == Set(files) else {
                throw CosetError("The staged selection changed. Review the index again.")
            }
            try run(prefix + ["commit", "-m", message])
            return
        }
        let chosen = files.sorted()
        guard Set(chosen).isSubset(of: Set(current.changes.map(\.path))) else {
            throw CosetError("The selection is out of date. Refresh and retry.")
        }
        // Build a temporary index from HEAD and the exact selected files. Edits
        // arriving during Git hooks stay in the working tree for the next commit.
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("Coset-index-" + UUID().uuidString)
        let env = ["GIT_INDEX_FILE": tmp.path]
        defer { try? FileManager.default.removeItem(at: tmp) }
        try run(["read-tree", current.head.isEmpty ? "--empty" : "HEAD"], extra: env)
        try run(["add", "-A", "--"] + chosen, extra: env)
        try run(prefix + ["commit", "-m", message], extra: env)
        try run(["restore", "--source=HEAD", "--staged", "--"] + chosen)
    }
}

final class GitController: ObservableObject {
    let runner: GitRunner
    let queue = DispatchQueue(label: "studio.coset.git", qos: .userInitiated)
    @Published var state = GitState()
    @Published var busy = false
    @Published var problem = ""
    @Published var diffText = ""
    @Published var viewing = ""
    @Published var info = ""
    private var diffToken = 0
    private var loading = false
    private var reloadAfterSwitch = false
    init(folder: URL) { runner = GitRunner(folder: folder) }
    func didSwitchBranch() {
        diffToken += 1
        diffText = ""
        viewing = ""
        info = ""
        problem = ""
        if loading { reloadAfterSwitch = true } else { refresh() }
    }
    func refresh() {
        guard !loading, !busy else { return }
        loading = true
        queue.async { [weak self] in
            guard let self else { return }
            let result = Result { try self.runner.inspect() }
            DispatchQueue.main.async {
                self.loading = false
                if self.reloadAfterSwitch {
                    self.reloadAfterSwitch = false
                    self.refresh()
                    return
                }
                switch result {
                case .success(let state): self.state = state
                case .failure(let e): self.problem = e.localizedDescription
                }
            }
        }
    }
    func execute(_ success: String, work: @escaping (GitRunner) throws -> Void, done: (() -> Void)? = nil) {
        guard !busy else { return }
        busy = true
        problem = ""
        info = ""
        queue.async { [weak self] in
            guard let self else { return }
            let result = Result {
                try work(self.runner)
                return try self.runner.inspect()
            }
            DispatchQueue.main.async {
                self.busy = false
                switch result {
                case .success(let state):
                    self.state = state
                    self.info = success
                    done?()
                case .failure(let e):
                    self.problem = e.localizedDescription
                    self.refresh()
                }
            }
        }
    }
    func view(file: GitFile? = nil, revision: Revision? = nil) {
        diffToken += 1
        let token = diffToken
        let head = state.head
        viewing = file?.path ?? revision?.title ?? ""
        diffText = ""
        queue.async { [weak self] in
            guard let self else { return }
            let content: String
            do {
                if let file {
                    content = try self.runner.diff(file, head: head)
                } else if let r = revision {
                    content = String(
                        try self.runner
                            .run([
                                "show", "--no-ext-diff", "--no-textconv", "--stat", "--patch", "--format=medium",
                                r.id,
                            ])
                            .prefix(350_000))
                } else {
                    content = ""
                }
            } catch { content = error.localizedDescription }
            DispatchQueue.main.async { if self.diffToken == token { self.diffText = content } }
        }
    }
}
