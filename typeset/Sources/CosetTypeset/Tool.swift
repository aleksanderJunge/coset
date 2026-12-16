import Foundation

/// Every engine invocation, including a parked job, runs in its own sandbox.
enum Tool {
    static let directory = URL(fileURLWithPath: "/Library/TeX/texbin")
    static var profile: URL {
        #if SWIFT_PACKAGE
            return Bundle.module.url(forResource: "Typeset", withExtension: "sb")!
        #else
            #if COSET_QA
                if let path = ProcessInfo.processInfo.environment["COSET_PROFILE"] {
                    return URL(fileURLWithPath: path)
                }
            #endif
            return Bundle.main.resourceURL!.appendingPathComponent("Typeset.sb")
        #endif
    }

    static let flags = [
        "-no-shell-escape", "-no-parse-first-line", "-halt-on-error",
        "-interaction=nonstopmode", "-file-line-error",
    ]

    /// Start draining output immediately, even when TeX is still working its
    /// way to an edit. Waiting for the process via its exit notification avoids
    /// a run-loop polling delay at the end of every pass.
    final class Running {
        private let process: Process
        private let timer: DispatchWorkItem
        private let finished = DispatchGroup()
        private var output = Data()
        var isRunning: Bool { process.isRunning }

        init(_ process: Process, timeout: Double) throws {
            self.process = process
            let pipe = Pipe()
            process.standardOutput = pipe
            process.standardError = pipe
            process.standardInput = FileHandle.nullDevice
            let timer = DispatchWorkItem { [weak process] in
                if let p = process, p.isRunning { kill(p.processIdentifier, SIGKILL) }
            }
            self.timer = timer
            let group = finished
            group.enter()
            process.terminationHandler = { _ in
                timer.cancel()
                group.leave()
            }
            do {
                try process.run()
            } catch {
                process.terminationHandler = nil
                group.leave()
                throw error
            }
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + timeout, execute: timer)
            DispatchQueue.global(qos: .userInitiated)
                .async(group: group) {
                    let reader = pipe.fileHandleForReading
                    while let data = try? reader.read(upToCount: 65536), !data.isEmpty {
                        if self.output.count < 2_000_000 { self.output.append(data) }
                    }
                }
        }

        func cancel() {
            if process.isRunning { kill(process.processIdentifier, SIGKILL) }
            finished.wait()
        }

        func result(continuing: () -> Bool = { true }) throws -> (Int32, String) {
            // The group wakes immediately on exit. During a long TeX pass
            // also observe a project switch, close, or superseding edit.
            while finished.wait(timeout: .now() + 0.1) == .timedOut {
                if !continuing() {
                    cancel()
                    throw TypesetError("Typesetting canceled.")
                }
            }
            guard process.terminationReason == .exit else {
                throw TypesetError(
                    "The typesetter stopped or exceeded its time limit. Check the source and try again.")
            }
            return (process.terminationStatus, String(decoding: output, as: UTF8.self))
        }
    }

    static func start(
        _ name: String, _ arguments: [String], folder: URL, timeout: Double = 18,
        environment: [String: String] = [:]
    ) throws -> Running {
        let process = Process()
        let exe = directory.appendingPathComponent(name)
        guard FileManager.default.isExecutableFile(atPath: exe.path) else {
            throw TypesetError("Install MacTeX to use \(name). You can keep editing and sharing without it.")
        }
        guard let canonical = realpath(folder.path, nil) else { throw TypesetError("Missing typesetting folder.") }
        let path = String(cString: canonical)
        free(canonical)
        process.currentDirectoryURL = folder
        process.executableURL = URL(fileURLWithPath: "/usr/bin/sandbox-exec")
        process.arguments = ["-D", "BUILD_DIR=\(path)", "-f", profile.path, exe.path] + arguments
        process.environment = Self.environment(directory: path).merging(environment) { _, value in value }
        return try Running(process, timeout: timeout)
    }

    static func environment(directory path: String) -> [String: String] {
        [
            "PATH": "/Library/TeX/texbin:/usr/bin:/bin", "HOME": path, "TMPDIR": path,
            "LANG": "en_US.UTF-8", "openin_any": "p", "openout_any": "p", "shell_escape": "f",
            "MKTEXPK": "0", "MKTEXMF": "0", "MKTEXTFM": "0", "MKTEXTEX": "0", "MKTEXFMT": "0",
            "max_print_line": "1000", "TEXMFOUTPUT": path,
        ]
    }

    static func run(
        _ name: String, _ arguments: [String], folder: URL, timeout: Double = 18,
        environment: [String: String] = [:], continuing: () -> Bool = { true }
    ) throws -> (Int32, String) {
        guard continuing() else { throw TypesetError("Typesetting canceled.") }
        return try start(name, arguments, folder: folder, timeout: timeout, environment: environment)
            .result(continuing: continuing)
    }
}
