import CryptoKit
import Foundation

struct BuildInput {
    let root: URL
    let master: String
    let source: [String: Data]
    let assets: [String: String]
    let full: Bool
}

struct Diagnostic: Identifiable {
    var id = UUID()
    var path: String
    var line: Int
    var message: String
}

struct TypesetResult {
    var pdf: Data?
    var log: String
    var problems: [Diagnostic] = []
    var duration: Int
    var passes: Int
    var bibliography: Bool
    var pdfFile: URL?
    var waitingForAsset = false
    var accelerated = false
    var previewDuration: Int?
    var elapsed: Int { previewDuration ?? duration }
}

enum Tool {
    static let directory = URL(fileURLWithPath: "/Library/TeX/texbin")
    static var profile: URL {
        if let file = ProcessInfo.processInfo.environment["COSET_PROFILE"] { return URL(fileURLWithPath: file) }
        return Bundle.main.resourceURL!.appendingPathComponent("Typeset.sb")
    }
    static func run(
        _ name: String, _ arguments: [String], folder: URL, timeout: Double = 18,
        environment: [String: String] = [:]
    ) throws -> (Int32, String) {
        let process = Process()
        let pipe = Pipe()
        let exe = directory.appendingPathComponent(name)
        guard FileManager.default.isExecutableFile(atPath: exe.path) else {
            throw CosetError("Install MacTeX to use \(name). You can keep editing and sharing without it.")
        }
        guard let canonical = realpath(folder.path, nil) else { throw CosetError("Missing typesetting folder.") }
        let path = String(cString: canonical)
        free(canonical)
        process.currentDirectoryURL = folder
        process.executableURL = URL(fileURLWithPath: "/usr/bin/sandbox-exec")
        process.arguments = ["-D", "BUILD_DIR=\(path)", "-f", profile.path, exe.path] + arguments
        process.environment = [
            "PATH": "/Library/TeX/texbin:/usr/bin:/bin", "HOME": path, "TMPDIR": path,
            "LANG": "en_US.UTF-8", "openin_any": "p", "openout_any": "p", "shell_escape": "f",
            "MKTEXPK": "0", "MKTEXMF": "0", "MKTEXTFM": "0", "MKTEXTEX": "0", "MKTEXFMT": "0",
            "max_print_line": "1000", "TEXMFOUTPUT": path,
        ]
        process.environment?.merge(environment) { _, v in v }
        process.standardOutput = pipe
        process.standardError = pipe
        process.standardInput = FileHandle.nullDevice
        try process.run()
        let timer = DispatchWorkItem { [weak process] in
            if let p = process, p.isRunning { kill(p.processIdentifier, SIGKILL) }
        }
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + timeout, execute: timer)
        defer { timer.cancel() }
        var data = Data()
        while true {
            let piece = pipe.fileHandleForReading.availableData
            if piece.isEmpty { break }
            if data.count < 2_000_000 { data.append(piece) }
        }
        process.waitUntilExit()
        if process.terminationReason == .uncaughtSignal {
            throw CosetError("The typesetter stopped or exceeded its time limit. Check the source and try again.")
        }
        return (process.terminationStatus, String(decoding: data, as: UTF8.self))
    }
}

/// One serial worker per window. Inputs are exact editor snapshots, separate
/// from the user's directory. Stable auxiliary files make most builds one pass.
final class Typesetter {
    private let queue = DispatchQueue(label: "studio.coset.typeset", qos: .userInitiated)
    private let fm = FileManager.default
    let folder: URL
    private var previous: BuildInput?
    private var bibSignature: Data?
    private let lock = NSLock()
    private var wanted = 0
    private var accelerated: FastPreview?
    private var rejected: Data?
    private var lastPublished = Date.distantPast
    init() {
        folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("Coset-" + UUID().uuidString, isDirectory: true).resolvingSymlinksInPath()
    }
    deinit { try? fm.removeItem(at: folder) }
    func close(_ completion: @escaping () -> Void) {
        lock.lock()
        wanted += 1
        lock.unlock()
        queue.async {
            self.accelerated = nil
            try? self.fm.removeItem(at: self.folder)
            DispatchQueue.main.async { completion() }
        }
    }
    func submit(_ input: BuildInput, completion: @escaping (TypesetResult) -> Void) {
        lock.lock()
        wanted += 1
        let ticket = wanted
        lock.unlock()
        queue.async { [weak self] in
            guard let self, self.current(ticket) else { return }
            if input.full {
                self.accelerated = nil
                self.rejected = nil
            }
            if let cache = self.accelerated, !cache.matches(input) { self.accelerated = nil }
            func deliver(_ result: TypesetResult) {
                DispatchQueue.main.async { [weak self] in
                    guard let self else { return }
                    // Keep the PDF moving even under a continuous stream of edits.
                    if self.current(ticket)
                        || (result.pdf != nil && Date().timeIntervalSince(self.lastPublished) > 0.55)
                    {
                        self.lastPublished = Date()
                        completion(result)
                    }
                }
            }
            if let cache = self.accelerated, let quick = try? cache.pass(input), let preview = quick.pdf {
                deliver(quick)
                self.queue.asyncAfter(deadline: .now() + 0.75) { [weak self] in
                    guard let self, self.current(ticket) else { return }
                    var verified = self.build(input)
                    if let regular = verified.pdf, FastPreview.equivalent(regular, preview) {
                        verified.previewDuration = quick.duration
                        verified.log =
                            "Preview in \(quick.duration) ms. Matched the regular build in \(verified.duration) ms.\n"
                            + verified.log
                    } else {
                        self.rejected = FastPreview.key(input)
                        self.accelerated = nil
                        verified.log = "Precompiled preview disabled for this preamble.\n" + verified.log
                    }
                    if self.current(ticket) { deliver(verified) }
                }
                return
            }
            // A failed preview can leave incomplete auxiliary files.
            self.accelerated = nil
            let regular = self.build(input)
            deliver(regular)
            guard self.current(ticket), let reference = regular.pdf, regular.problems.isEmpty,
                FastPreview.canAttempt(input), self.accelerated == nil,
                self.rejected != FastPreview.key(input)
            else { return }
            self.queue.asyncAfter(deadline: .now() + 0.65) { [weak self] in
                guard let self, self.current(ticket) else { return }
                do {
                    self.accelerated = try FastPreview(input: input, from: self.folder, reference: reference)
                } catch { self.rejected = FastPreview.key(input) }
            }
        }
    }
    func current(_ id: Int) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return wanted == id
    }

    private func local(_ name: String) throws -> URL {
        guard !name.isEmpty, !name.hasPrefix("/"),
            !name.split(separator: "/").contains(where: { $0.hasPrefix(".") })
        else { throw CosetError("Invalid source path.") }
        let dest = folder.appendingPathComponent(name)
        try fm.createDirectory(at: dest.deletingLastPathComponent(), withIntermediateDirectories: true)
        return dest
    }
    private func prepare(_ input: BuildInput) throws {
        if input.full || input.master != previous?.master {
            if fm.fileExists(atPath: folder.path) { try fm.removeItem(at: folder) }
            previous = nil
            bibSignature = nil
        }
        try fm.createDirectory(
            at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        if let old = previous {
            for key in Array(old.source.keys) + Array(old.assets.keys)
            where input.source[key] == nil && input.assets[key] == nil {
                try? fm.removeItem(at: try local(key))
            }
        }
        for (name, data) in input.source where previous?.source[name] != data {
            try data.write(to: local(name), options: .atomic)
        }
        for (name, hash) in input.assets where previous?.assets[name] != hash {
            let from = input.root.appendingPathComponent(name)
            let path = from.resolvingSymlinksInPath().path
            guard fm.fileExists(atPath: path) else { throw CosetError("Waiting for the local copy of \(name).") }
            let meta = try from.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
            guard path.hasPrefix(input.root.resolvingSymlinksInPath().path + "/"), meta.isRegularFile == true,
                meta.isSymbolicLink != true, (meta.fileSize ?? 0) <= 24 * 1024 * 1024
            else { throw CosetError("Check the project asset \(name).") }
            let bytes = try Data(contentsOf: from)
            guard bytes.cosetHash == hash else { throw CosetError("Waiting for the local copy of \(name).") }
            try bytes.write(to: local(name), options: .atomic)
        }
        previous = input
    }
    private func bibKey(_ input: BuildInput, _ aux: String) -> Data? {
        var tex = aux
        if let paths = fm.enumerator(atPath: folder.path) {
            for case let path as String in paths where path.hasSuffix(".aux") && path != job(input) + ".aux" {
                tex +=
                    "\n" + ((try? String(contentsOf: folder.appendingPathComponent(path), encoding: .utf8)) ?? "")
            }
        }
        guard tex.contains("\\bibdata{"), tex.contains("\\citation{") else { return nil }
        var hash = SHA256()
        for line in tex.components(separatedBy: "\n")
            .filter({ $0.hasPrefix("\\citation{") || $0.hasPrefix("\\bibdata{") || $0.hasPrefix("\\bibstyle{") })
            .sorted()
        {
            hash.update(data: Data((line + "\n").utf8))
        }
        for file in input.source.keys.sorted() where file.hasSuffix(".bib") || file.hasSuffix(".bst") {
            hash.update(data: input.source[file]!)
        }
        return Data(hash.finalize())
    }
    private func job(_ input: BuildInput) -> String {
        ((input.master as NSString).lastPathComponent as NSString).deletingPathExtension
    }
    func build(_ input: BuildInput) -> TypesetResult {
        var output = ""
        var passes = 0
        var ranBib = false
        let start = DispatchTime.now().uptimeNanoseconds
        func result(_ pdf: Data?, file: URL? = nil, _ problems: [Diagnostic] = []) -> TypesetResult {
            TypesetResult(
                pdf: pdf, log: output, problems: problems,
                duration: Int((DispatchTime.now().uptimeNanoseconds - start) / 1_000_000), passes: passes,
                bibliography: ranBib, pdfFile: file)
        }
        do {
            try prepare(input)
            let jobname = job(input)
            guard !jobname.hasPrefix("-"), !jobname.isEmpty, input.source[input.master] != nil else {
                throw CosetError("Choose a main .tex file to typeset.")
            }
            let pdf = folder.appendingPathComponent(jobname + ".pdf")
            var last = ""
            var rerun = true
            while rerun && passes < 4 {
                passes += 1
                let (status, log) = try Tool.run(
                    "pdflatex",
                    [
                        "-no-shell-escape", "-no-parse-first-line", "-halt-on-error", "-interaction=nonstopmode",
                        "-file-line-error", "-synctex=1", "-recorder", "./" + input.master,
                    ], folder: folder)
                last = log
                output += "\n— pdfLaTeX · pass \(passes) —\n" + log
                guard status == 0 else {
                    return result(nil, Self.parse(log, file: input.master, success: false))
                }
                rerun =
                    log.contains("Rerun to get") || log.contains("Please rerun LaTeX")
                    || log.contains("Label(s) may have changed")
                if passes == 1 {
                    let aux = try? String(
                        contentsOf: folder.appendingPathComponent(jobname + ".aux"), encoding: .utf8)
                    if let key = bibKey(input, aux ?? ""),
                        key != bibSignature
                            || !fm.fileExists(atPath: folder.appendingPathComponent(jobname + ".bbl").path)
                    {
                        let (bibStatus, bibLog) = try Tool.run("bibtex", [jobname], folder: folder)
                        output += "\n— BibTeX —\n" + bibLog
                        ranBib = true
                        guard bibStatus == 0 else {
                            return result(
                                nil,
                                [
                                    Diagnostic(
                                        path: input.source.keys.first(where: { $0.hasSuffix(".bib") })
                                            ?? input.master, line: 1,
                                        message:
                                            "BibTeX could not build the bibliography. Open the log for details.")
                                ])
                        }
                        bibSignature = key
                        rerun = true
                    }
                }
                if ranBib && passes == 2
                    && (log.contains("undefined citations") || log.contains("undefined references"))
                {
                    rerun = true
                }
            }
            guard last.contains("Output written on"), fm.fileExists(atPath: pdf.path) else {
                throw CosetError("No pages were produced. Check the main document.")
            }
            let data = try Data(contentsOf: pdf)
            guard data.starts(with: [37, 80, 68, 70]) else { throw CosetError("Invalid typesetter output.") }
            return result(data, file: pdf, Self.parse(last, file: input.master, success: true))
        } catch {
            output += "\n" + error.localizedDescription
            var failure = result(
                nil, [Diagnostic(path: input.master, line: 1, message: error.localizedDescription)])
            failure.waitingForAsset = error.localizedDescription.hasPrefix("Waiting for the local copy of ")
            return failure
        }
    }
    static func parse(_ log: String, file: String, success: Bool) -> [Diagnostic] {
        let lines = log.components(separatedBy: "\n")
        var issues = [Diagnostic]()
        let re = try! NSRegularExpression(pattern: #"^(?:\./)?(.+?\.(?:tex|bib|cls|sty|ltx|bbl)):(\d+):\s*(.+)"#)
        let warning = try! NSRegularExpression(pattern: #"^(?:LaTeX|Package \S+) Warning: (.+)"#)
        for raw in lines {
            let s = raw as NSString
            let r = NSRange(location: 0, length: s.length)
            if let m = re.firstMatch(in: raw, range: r) {
                let msg = s.substring(with: m.range(at: 3))
                if !msg.contains("Fatal error") {
                    issues.append(
                        Diagnostic(
                            path: s.substring(with: m.range(at: 1)),
                            line: Int(s.substring(with: m.range(at: 2))) ?? 1, message: msg))
                }
            } else if success, let m = warning.firstMatch(in: raw, range: r) {
                let msg = s.substring(with: m.range(at: 1))
                if msg.contains("undefined") || msg.contains("multiply defined") {
                    issues.append(Diagnostic(path: file, line: 1, message: msg))
                }
            }
        }
        if !success && issues.isEmpty {
            let reason =
                lines.first(where: { $0.hasPrefix("!") }) ?? lines.last(where: { !$0.isEmpty })
                ?? "The typesetter failed. Check the log."
            issues.append(Diagnostic(path: file, line: 1, message: reason))
        }
        return issues
    }
    func synctex(_ args: [String], in directory: URL, completion: @escaping ([String: String]) -> Void) {
        queue.async { [weak self] in
            guard let self else { return }
            let job =
                directory.path == self.folder.path || directory.path == self.accelerated?.folder.path
                ? directory : self.folder
            let log = (try? Tool.run("synctex", args, folder: job, timeout: 5).1) ?? ""
            var info = [String: String]()
            for line in log.components(separatedBy: "\n") {
                guard let colon = line.firstIndex(of: ":") else { continue }
                let name = String(line[..<colon])
                if info[name] == nil { info[name] = String(line[line.index(after: colon)...]) }
            }
            let result = info
            DispatchQueue.main.async { completion(result) }
        }
    }
}

/// Incoming edits sync immediately. Only their typesetting waits for a pause.
/// Local input takes priority, and both paths make progress during long bursts.
struct BuildTiming {
    private var first: TimeInterval?
    private var local = false
    mutating func delay(
        remote: Bool, removingPassage: Bool = false, now: TimeInterval = ProcessInfo.processInfo.systemUptime
    ) -> TimeInterval? {
        if remote && local { return nil }  // Keep the earlier local timer.
        if !remote { local = true }
        let start = first ?? now
        first = start
        // A separate delete and paste has no Vim change boundary. Give a
        // large deletion a short grace period. A paste immediately restores
        // the normal typing delay, including during a stream of edits.
        let idle: TimeInterval = local && !removingPassage ? 0.095 : 0.62
        let maximum: TimeInterval = local ? (removingPassage ? 0.9 : 0.42) : 2
        return min(idle, max(0, maximum - (now - start)))
    }
}
