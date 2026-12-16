import Darwin
import Foundation

/// A one-shot pdfTeX invocation can read up to the likely edit while the
/// writer is thinking. Only the focused file in this job's private copy is
/// a pipe. TeX sees the normal path, job name, bytes, and source line numbers.
/// No macros are injected. Nothing in the user's directory is ever replaced.
final class ReadAhead {
    struct Boundary: Equatable {
        let path: String
        let count: Int

        init(path: String, count: Int) {
            self.path = path
            self.count = count
        }

        init?(_ focus: TypesetFocus, in input: BuildInput) {
            guard focus.line > 0, focus.path.lowercased().hasSuffix(".tex"),
                BuildInput.validPath(focus.path), let source = input.source[focus.path]
            else { return nil }
            path = focus.path
            // Stop before the current line. This also covers backspacing and
            // replacing text to the left of the cursor.
            count = source.withUnsafeBytes { bytes in
                var line = 1
                for index in bytes.indices {
                    if line == focus.line { return index }
                    if bytes[index] == 10 { line += 1 }
                }
                return bytes.count
            }
        }
    }

    let workspace: Scratch
    let snapshot: BuildInput
    let boundary: Boundary
    private let feed: Feed
    private let tool: Tool.Running
    private let age = Stopwatch()
    private var done = false
    var live: Bool { !done && age.milliseconds < 8000 && tool.isRunning }

    init(_ input: BuildInput, at boundary: Boundary, workspace: Scratch, arguments: [String]) throws {
        self.workspace = workspace
        self.snapshot = input
        self.boundary = boundary
        let file = workspace.url.appendingPathComponent(boundary.path)
        feed = try Feed(file)
        tool = try Tool.start(
            "pdflatex", arguments, folder: workspace.url, timeout: 10, environment: PreviewFiles.environment)
        feed.begin(input.source[boundary.path]!, count: boundary.count)
    }

    /// Check every input, including files TeX might have read indirectly.
    /// The new suffix may have any length. An earlier edit, another source,
    /// or a changed asset requires a new job.
    static func canResume(_ old: BuildInput, _ next: BuildInput, at boundary: Boundary) -> Bool {
        guard !next.full, next.root == old.root, next.master == old.master, old.assets == next.assets,
            next.source.count == old.source.count,
            let original = old.source[boundary.path], let changed = next.source[boundary.path],
            changed.count >= boundary.count,
            original.prefix(boundary.count) == changed.prefix(boundary.count)
        else { return false }
        return old.source.allSatisfy { path, bytes in path == boundary.path || bytes == next.source[path] }
    }

    func finish(_ next: BuildInput, continuing: () -> Bool) throws -> (Int32, String) {
        guard live, Self.canResume(snapshot, next, at: boundary), let updated = next.source[boundary.path] else {
            throw TypesetError("The prepared input has changed.")
        }
        try feed.finish(updated, continuing: continuing)
        let result = try tool.result(continuing: continuing)
        done = true
        return result
    }

    deinit {
        if !done {
            feed.stop()
            tool.cancel()
        }
    }
}

/// Limit pipe writes to small non-blocking chunks. A job that never reads
/// this file (a conditional input, early error, or moved cursor) must be
/// discardable immediately, including when the pipe is full.
private final class Feed {
    private let url: URL
    private let queue = DispatchQueue(label: "studio.coset.typeset.prefix", qos: .userInitiated)
    private let lock = NSLock()
    private var stopping = false
    private var reader: Int32 = -1
    private var writer: Int32 = -1
    private var sent = 0
    private var noReader = false

    init(_ file: URL) throws {
        url = file
        guard unlink(file.path) == 0, mkfifo(file.path, 0o600) == 0 else {
            throw TypesetError("Cannot create the preview stream.")
        }
        // Keep the FIFO open through LaTeX's preliminary file-existence probes.
        reader = open(file.path, O_RDONLY | O_NONBLOCK | O_CLOEXEC)
        writer = open(file.path, O_WRONLY | O_NONBLOCK | O_CLOEXEC)
        guard reader >= 0, writer >= 0, fcntl(writer, F_SETNOSIGPIPE, 1) == 0 else {
            closeHandles()
            throw TypesetError("Cannot open the preview stream.")
        }
    }

    func begin(_ bytes: Data, count: Int) {
        queue.async { self.send(bytes, until: count, preparing: true) }
    }

    private func signal() {
        lock.lock()
        stopping = true
        lock.unlock()
    }

    private func send(_ bytes: Data, until end: Int, preparing: Bool, continuing: () -> Bool = { true }) {
        let timer = Stopwatch()
        bytes.withUnsafeBytes { raw in
            guard let start = raw.baseAddress else { return }
            while sent < end {
                if preparing {
                    lock.lock()
                    let stop = stopping
                    lock.unlock()
                    if stop { break }
                }
                guard timer.milliseconds < (preparing ? 8000 : 1500) else { break }
                let n = write(writer, start.advanced(by: sent), min(end - sent, 16384))
                if n > 0 {
                    sent += n
                } else if errno == EAGAIN {
                    if !continuing() { break }
                    var interest = pollfd(fd: writer, events: Int16(POLLOUT), revents: 0)
                    _ = poll(&interest, 1, 10)
                } else if errno != EINTR {
                    noReader = errno == EPIPE
                    break
                }
            }
        }
    }

    func finish(_ bytes: Data, continuing: () -> Bool) throws {
        signal()
        // Future opens (including \input of the same file a second time) see
        // the complete regular file. A reader already in the pipe receives
        // exactly the suffix after the last byte actually written.
        let replacement = url.deletingLastPathComponent().appendingPathComponent(UUID().uuidString)
        try bytes.write(to: replacement, options: .withoutOverwriting)
        guard rename(replacement.path, url.path) == 0 else {
            throw TypesetError("Cannot finish the preview stream.")
        }
        try queue.sync {
            close(reader)
            reader = -1
            defer { closeHandles() }
            send(bytes, until: bytes.count, preparing: false, continuing: continuing)
            // If TeX is still reading earlier chapters, the FIFO has no
            // readers. It will open the complete, atomically replaced file
            // instead. A timeout with a live reader is never a successful EOF.
            guard sent == bytes.count || noReader else { throw TypesetError("Incomplete preview stream.") }
        }
    }

    func stop() {
        signal()
        queue.sync { closeHandles() }
    }

    private func closeHandles() {
        if reader >= 0 {
            close(reader)
            reader = -1
        }
        if writer >= 0 {
            close(writer)
            writer = -1
        }
    }

    deinit { closeHandles() }
}
