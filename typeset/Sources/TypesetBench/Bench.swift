import CoreGraphics
import CosetTypeset
import Foundation

@main
struct Bench {
    struct Failure: Error, CustomStringConvertible {
        let description: String
        init(_ text: String) { description = text }
    }

    static func main() async {
        setbuf(stdout, nil)
        do {
            try await run()
        } catch {
            FileHandle.standardError.write(Data("Benchmark failed. \(error)\n".utf8))
            exit(1)
        }
    }

    static func run() async throws {
        let args = CommandLine.arguments
        if args.contains("--help") {
            print("coset-bench [--sections 29] [--edits 6] [--heavy] [--single-file] [--typing] [--pages | --no-read-ahead]")
            return
        }
        func option(_ flag: String, _ fallback: Int, maximum: Int) throws -> Int {
            guard let index = args.firstIndex(of: flag) else { return fallback }
            guard args.indices.contains(index + 1), let n = Int(args[index + 1]), (1...maximum).contains(n) else {
                throw Failure("\(flag) expects an integer from 1 to \(maximum).")
            }
            return n
        }
        let count = try option("--sections", 29, maximum: 200)
        let edits = try option("--edits", 6, maximum: 100)
        let readAhead = !args.contains("--no-read-ahead")
        let native = args.contains("--pages")
        let typing = args.contains("--typing")
        let helper = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent(".build/native/coset-tex")
        if native && (!readAhead || !FileManager.default.isExecutableFile(atPath: helper.path)) {
            throw Failure("Run Native/build.sh before using --pages and leave read-ahead enabled.")
        }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("coset-bench-\(UUID())")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        var paper = try Paper(
            root: root, sections: count, single: args.contains("--single-file"),
            heavy: args.contains("--heavy"))
        let engine = Typesetter(pageEngine: native ? helper : nil)
        let initial = try await render(engine, paper.snapshot)
        guard let pdf = initial.output.pdf, let provider = CGDataProvider(data: pdf as CFData),
            let document = CGPDFDocument(provider), initial.output.bibliography
        else {
            throw Failure("Expected a PDF and bibliography.")
        }
        print(
            "First PDF   \(initial.first) ms   \(document.numberOfPages) pages   \(initial.output.passes) passes with BibTeX"
        )
        let began = ProcessInfo.processInfo.systemUptime
        while !engine.isReadyForPreview && ProcessInfo.processInfo.systemUptime - began < 10 {
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        guard engine.isReadyForPreview else {
            throw Failure("No supported fast preview for this TeX installation.")
        }
        print("Cache ready in \(Int(1000 * (ProcessInfo.processInfo.systemUptime - began))) ms after the first PDF")
        var samples = [Int]()
        var prior = pdf
        let positions = [0.1, 0.48, 0.93, 0.2, 0.55, 0.82]
        for edit in 0..<edits {
            let section = max(1, Int((Double(count) * positions[edit % positions.count]).rounded()))
            let focus = readAhead ? paper.focus(section) : nil
            if native { engine.anticipate(nil) }
            engine.anticipate(focus)
            // Measure edit latency separately from the time spent reading.
            if readAhead { try await Task.sleep(nanoseconds: 700_000_000) }
            var visible: ClosedRange<Int>?
            if native {
                let start = ProcessInfo.processInfo.systemUptime
                while !engine.canResumeDocument && ProcessInfo.processInfo.systemUptime - start < 8 {
                    try await Task.sleep(nanoseconds: 20_000_000)
                }
                guard let range = engine.preparedPages, engine.canResumeDocument else {
                    throw Failure("No verified document checkpoint for section \(section).")
                }
                visible = range.lowerBound...min(range.upperBound, range.lowerBound + 1)
            }
            if typing {
                for letter in "A quick edit" {
                    paper.insert(String(letter), in: section)
                    if let visible {
                        engine.previewPages(paper.snapshot, visible: visible) { _ in }
                    } else {
                        engine.submit(paper.snapshot, focus: focus) { _ in }
                    }
                    try await Task.sleep(nanoseconds: 70_000_000)
                }
            }
            paper.insert(typing ? " " : "Update\(edit) ", in: section)
            let page: (PagePreview, Int)?
            if let visible {
                page = try await requestPage(engine, paper.snapshot, visible: visible)
            } else {
                page = nil
            }
            let result = try await render(engine, paper.snapshot, focus: focus)
            guard result.verified else { throw Failure("The preview failed verification on edit \(edit + 1).") }
            if let (frame, elapsed) = page {
                guard result.output.fromCheckpoint else { throw Failure("A full preview fell back on edit \(edit + 1).") }
                guard frame.matches(result.reference), !frame.matches(prior) else {
                    throw Failure("Unchanged or incorrect visible pages on edit \(edit + 1).")
                }
                print(
                    "Section \(section)   \(elapsed) ms to pages \(frame.pages)   \(result.first) ms for the full preview   matched MacTeX"
                )
                prior = result.reference
                samples.append(elapsed)
                continue
            }
            let kind = result.output.resumed ? "resumed" : (result.output.accelerated ? "cached" : "regular")
            print(
                "Section \(section)   \(result.first) ms to PDF   \(kind)   \(result.finalTime) ms to verified result"
            )
            samples.append(result.first)
        }
        await withCheckedContinuation { c in engine.close { c.resume() } }
        let ordered = samples.sorted()
        let median = (ordered[(ordered.count - 1) / 2] + ordered[ordered.count / 2]) / 2
        let start = typing ? "last keystroke" : "submission"
        let destination = native ? "visible page data" : "first PDF"
        print("Median \(median) ms from \(start) to \(destination) across \(edits) edits. All verified.")
    }

    static func requestPage(_ engine: Typesetter, _ input: BuildInput, visible: ClosedRange<Int>) async throws
        -> (PagePreview, Int)
    {
        let start = ProcessInfo.processInfo.systemUptime
        let stream = AsyncStream<PagePreview>.makeStream()
        let timeout = Task {
            try await Task.sleep(nanoseconds: 4_000_000_000)
            stream.continuation.finish()
        }
        defer { timeout.cancel() }
        let accepted = engine.previewPages(input, visible: visible) { page in
            if let page { stream.continuation.yield(page) }
            stream.continuation.finish()
        }
        guard accepted else { throw Failure("Unable to resume the last checkpoint.") }
        for await page in stream.stream {
            return (page, Int(1000 * (ProcessInfo.processInfo.systemUptime - start)))
        }
        throw Failure("No visible pages returned.")
    }

    struct Measurement {
        let output: TypesetResult
        let first: Int
        let finalTime: Int
        let verified: Bool
        let reference: Data
    }

    static func render(_ engine: Typesetter, _ input: BuildInput, focus: TypesetFocus? = nil) async throws
        -> Measurement
    {
        let start = ProcessInfo.processInfo.systemUptime
        let stream = AsyncStream<TypesetResult> { continuation in
            engine.submit(input, focus: focus) { result in
                continuation.yield(result)
                if !result.accelerated { continuation.finish() }
            }
        }
        var first: (TypesetResult, Int)?
        for await result in stream {
            let time = Int((ProcessInfo.processInfo.systemUptime - start) * 1000)
            guard result.pdf != nil, result.problems.isEmpty else { throw Failure(String(result.log.suffix(900))) }
            if result.accelerated {
                first = (result, time)
            } else {
                return Measurement(
                    output: first?.0 ?? result, first: first?.1 ?? time, finalTime: time,
                    verified: first == nil || result.previewDuration != nil, reference: result.pdf!)
            }
        }
        throw Failure("No result from the compiler.")
    }
}
