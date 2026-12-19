import CoreGraphics
import Foundation
import Testing

@testable import CosetTypeset

/// Exercise the bundled worker protocol in its own sandbox. Build the
/// optional helper with Native/build.sh before running this suite.
@Suite(.serialized, .enabled(if: FileManager.default.isExecutableFile(atPath: pageEngine.path)))
struct PageTests {
    private let focus = TypesetFocus(path: "chapters/body.tex", line: 7)
    private func snapshot(
        _ text: String = "Only the original paragraph.", title: String = "Before", first: String = "Zero",
        clean: Bool = false
    ) -> BuildInput {
        let master = #"""
            \documentclass{article}
            \usepackage[T1]{fontenc}
            \usepackage{lmodern,amsmath,amssymb,hyperref}
            \begin{document}
            \#(title) \ref{lemma}.\newpage
            \input{chapters/body}
            \newpage
            The final pages are real but should never be part of a one-page request.
            \newpage Last page.
            \end{document}
            """#
        let body = #"""
            \section{Cosets}\label{lemma}
            \#(first)
            \newpage
            % A line for a warm checkpoint.
            % Another line.
            % A third line.
            \#(text)

            For $a\in G$, the left coset is $aH$.
            """#
        return BuildInput(
            root: URL(fileURLWithPath: "/tmp/virtual-pages"), master: "main.tex",
            source: ["main.tex": Data(master.utf8), focus.path: Data(body.utf8)], full: clean)
    }

    private func ready(_ session: Typesetter, input: BuildInput) async throws -> Data {
        let conventional = await withCheckedContinuation { c in
            session.submit(input, focus: focus) { result in c.resume(returning: result) }
        }
        let pdf = try #require(conventional.pdf)
        let timer = Stopwatch()
        while session.preparedPages == nil && timer.milliseconds < 12_000 {
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        try #require(session.preparedPages?.contains(3) == true)
        return pdf
    }

    private func render(_ input: BuildInput, in session: Typesetter) async throws -> PagePreview? {
        let pair = AsyncStream<PagePreview?>.makeStream()
        let timeout = Task {
            try await Task.sleep(nanoseconds: 4_000_000_000)
            pair.continuation.finish()
        }
        defer { timeout.cancel() }
        let accepted = session.previewPages(input, visible: 3...3) { frame in
            pair.continuation.yield(frame)
            pair.continuation.finish()
        }
        try #require(accepted)
        for await frame in pair.stream { return frame }
        throw TypesetError("No reply from the page worker.")
    }

    @Test func reusableCheckpointWithNewGlyphsAndBrokenInput() async throws {
        let session = Typesetter(pageEngine: pageEngine)
        let original = try await ready(session, input: snapshot())
        let document = try #require(CGPDFDocument(CGDataProvider(data: original as CFData)!))
        #expect(document.numberOfPages == 5)
        for text in [
            "The changed statement.", #"\unknowncontrolsequence"#, #"A valid $\mathbb{Z}$ and $G/H$."#,
            #"\texttt{unfinished"#, #"\texttt{first code}"#, #"\textbf{bold}"#, #"\textit{italic}"#,
            #"\textbf{\texttt{nested}} \emph{emphasis}"#, #"{\tt mono} {\bf bold} {\it italic}"#,
            #"Unclosed $x"# + "\n\n", "A third revision with Æ, é and ü.", "Only the original paragraph.",
        ] {
            let frame = try await render(snapshot(text), in: session)
            if text.contains("unknown") || text.contains("Unclosed") || text.contains("unfinished") {
                #expect(frame == nil)
                continue
            }
            let valid = try #require(frame, "No page preview for \(text)")
            let reference = try #require(Typesetter().build(snapshot(text, clean: true)).pdf)
            let prefix = try #require(CGPDFDocument(CGDataProvider(data: valid.pdf as CFData)!))
            #expect(prefix.numberOfPages == 3)
            #expect(valid.pages == 3...3)
            #expect(!FastPreview.equivalent(reference, valid.pdf))
            #expect(FastPreview.equivalent(reference, valid.pdf, pages: 1...3))
            #expect(!FastPreview.equivalent(reference, valid.pdf, pages: 2...5))
            #expect(!FastPreview.equivalent(reference, valid.pdf, pages: 0...2))
        }
        let canonical = try Data(contentsOf: session.folder.appendingPathComponent("main.pdf"))
        #expect(original == canonical)
        await withCheckedContinuation { c in session.close { c.resume() } }
        #expect(session.preparedPages == nil)
        #expect(!FileManager.default.fileExists(atPath: session.folder.path))
    }

    @Test func earlierChangesOtherFilesAndProjectSwitchCannotUseTheCheckpoint() async throws {
        let session = Typesetter(pageEngine: pageEngine)
        let input = snapshot()
        _ = try await ready(session, input: input)
        let differentRoot = BuildInput(
            root: URL(fileURLWithPath: "/tmp/other-root"), master: input.master, source: input.source)
        let differentFigure = BuildInput(
            root: input.root, master: input.master, source: input.source, assets: ["figure.pdf": "changed"])
        for edit in [
            snapshot(title: "Changed by a coauthor"), snapshot(first: "Earlier edit"), snapshot(clean: true),
            differentRoot, differentFigure,
        ] {
            #expect(!session.previewPages(edit, visible: 3...3) { _ in Issue.record("Stale reply.") })
        }
        #expect(!session.previewPages(input, visible: 1...1) { _ in Issue.record("Earlier page.") })
        #expect(!session.previewPages(input, visible: 2...20) { _ in Issue.record("Too many pages.") })
        session.anticipate(nil)
        #expect(session.preparedPages == nil)
        await withCheckedContinuation { c in session.close { c.resume() } }
    }

    @Test func cursorMovesReuseOnlyAnUnchangedBodyStart() throws {
        let input = snapshot()
        let regular = Typesetter()
        let pdf = try #require(regular.build(input).pdf)
        let cache = try FastPreview(input: input, from: regular.folder, reference: pdf)
        let start = try #require(cache.pageAnchor(input))
        let chapter = try #require(cache.pageBoundary(input, focus: focus))
        func copy() throws -> Scratch { try Scratch(copying: cache.folder, as: "movement") }
        let worker = try PageWorker(
            engine: pageEngine, copy: copy(), input: input, boundary: start,
            anchor: (cache.id, start), continuing: { true })
        #expect(worker.readyPages.lowerBound == 1)
        #expect(!worker.canMove(input, cache: UUID()))
        #expect(!worker.canMove(snapshot(first: "Other file"), cache: cache.id))
        var preamble = input.source
        preamble[input.master] = Data("% changed\n".utf8) + input.source[input.master]!
        let earlier = BuildInput(root: input.root, master: input.master, source: preamble)
        #expect(!worker.canMove(earlier, cache: cache.id))
        let asset = BuildInput(
            root: input.root, master: input.master, source: input.source, assets: ["figure.pdf": "changed"])
        #expect(!worker.canMove(asset, cache: cache.id))
        for title in ["After", "Before", "After another edit"] {
            let moved = snapshot(title: title)
            #expect(worker.canMove(moved, cache: cache.id))
            _ = try cache.pass(moved)
            try worker.move(moved, at: chapter, cache: cache.id, copy: copy(), continuing: { true })
            #expect(worker.readyPages.contains(3))
            let edit = snapshot("A new paragraph here.", title: title)
            let result = try worker.pass(edit, pages: 3...3, continuing: { true })
            let frame = try #require(result)
            let full = try #require(regular.build(edit).pdf)
            // Check the earlier page too. A stale copy of the master must
            // not slip through just because the current chapter is correct.
            #expect(FastPreview.equivalent(full, frame.pdf, pages: 1...3))
            try worker.move(moved, at: start, cache: cache.id, copy: copy(), continuing: { true })
            #expect(worker.readyPages.lowerBound == 1)
        }
    }

    @Test func editQueuedDuringMovementBelongsToTheNewFile() async throws {
        let input = snapshot()
        let regular = Typesetter()
        let pdf = try #require(regular.build(input).pdf)
        let cache = try FastPreview(input: input, from: regular.folder, reference: pdf)
        let pages = try #require(LivePages(pageEngine))
        let start = TypesetFocus(path: input.master, line: 1)
        try #require(pages.prepare(cache, input: input, focus: start))
        let timer = Stopwatch()
        while !pages.canFinishDocument && timer.milliseconds < 8000 {
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        try #require(pages.canFinishDocument)
        let edit = snapshot("A keystroke in the chapter.")
        let channel = AsyncStream<PagePreview?>.makeStream()
        let timeout = Task {
            try await Task.sleep(nanoseconds: 5_000_000_000)
            channel.continuation.finish()
        }
        defer { timeout.cancel() }
        try #require(pages.prepare(cache, input: input, focus: focus))
        let accepted = pages.request(edit, visible: 2...3, delivery: .main, progress: false) { frame in
            channel.continuation.yield(frame)
            channel.continuation.finish()
        }
        try #require(accepted)
        var result: PagePreview?
        for await frame in channel.stream { result = frame }
        let frame = try #require(result)
        let expected = try #require(regular.build(edit).pdf)
        #expect(frame.matches(expected))
        #expect(!frame.matches(pdf))
        pages.reset(closing: true)
        await withCheckedContinuation { c in pages.drain { c.resume() } }
    }

    @Test func latestEditWinsAndCloseDrains() async throws {
        let session = Typesetter(pageEngine: pageEngine)
        _ = try await ready(session, input: snapshot())
        for i in 1...50 { session.previewPages(snapshot("Typing \(i)"), visible: 3...3) { _ in } }
        let edit = snapshot("This last sentence is the one to show.")
        let result = try await render(edit, in: session)
        let actual = try #require(result)
        let expected = try #require(Typesetter().build(edit).pdf)
        #expect(FastPreview.equivalent(expected, actual.pdf, pages: actual.pages))
        #expect(session.previewPages(snapshot("One more"), visible: 3...3) { _ in })
        await withCheckedContinuation { c in session.close { c.resume() } }
        #expect(!session.previewPages(edit, visible: 3...3) { _ in Issue.record("Reply after close.") })
    }

    @Test func completeResumedDocumentKeepsNavigationAndRunsIndependently() async throws {
        let session = Typesetter(pageEngine: pageEngine)
        _ = try await ready(session, input: snapshot())
        let timer = Stopwatch()
        while !session.canResumeDocument && timer.milliseconds < 5000 {
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        try #require(session.canResumeDocument)
        let whole = snapshot(#"This sentence belongs to the \texttt{whole} document."#)
        let foreground = snapshot(#"The visible page has a \textit{different} and \textbf{more recent} sentence."#)
        let results = AsyncStream<TypesetResult> { stream in
            session.submit(whole, focus: focus) { result in
                stream.yield(result)
                if !result.accelerated { stream.finish() }
            }
        }
        let preview = try await render(foreground, in: session)
        let frame = try #require(preview)
        var updates = [TypesetResult]()
        for await result in results { updates.append(result) }
        try #require(updates.count == 2)
        try #require(updates[0].fromCheckpoint)
        let pdf = try #require(updates[0].pdf)
        let reference = try #require(updates[1].pdf)
        #expect(FastPreview.equivalent(pdf, reference))
        #expect(!frame.matches(reference))
        #expect(updates[1].previewDuration != nil)
        let fast = try #require(updates[0].pdfFile?.deletingLastPathComponent())
        let query = ["view", "-i", "7:1:./chapters/body.tex", "-o", "main.pdf"]
        let direct = try Tool.run("synctex", query, folder: session.folder)
        let resumed = try Tool.run("synctex", query, folder: fast)
        #expect(direct.1.contains("Page:3"))
        #expect(resumed.1 == direct.1)
        let first = try Tool.run("synctex", ["view", "-i", "5:1:./main.tex", "-o", "main.pdf"], folder: session.folder)
        let baseline = try #require(first.1.split(separator: "\n").first(where: { $0.hasPrefix("y:") }))
        let y = try #require(Double(baseline.dropFirst(2)))
        for update in updates {
            #expect(update.navigation?.forward("chapters/body.tex", line: 7)?.page == 3)
            let sentence = try #require(update.navigation?.forward("main.tex", line: 5))
            #expect(sentence.page == 1 && abs(sentence.y - y) < 1)
        }
        await withCheckedContinuation { c in session.close { c.resume() } }
        #expect(!FileManager.default.fileExists(atPath: fast.path))
    }

    @Test func unresolvedReferenceRemainsVisibleWhileEditingOtherText() async throws {
        let session = Typesetter(pageEngine: pageEngine)
        let title = #"See \ref{future-lemma} and"#
        _ = try await ready(session, input: snapshot(title: title))
        let text = "This proof is still being written."
        let draft = snapshot(text, title: title)
        let frame = try await render(draft, in: session)
        let actual = try #require(frame)
        let full = Typesetter().build(snapshot(text, title: title, clean: true))
        let reference = try #require(full.pdf)
        #expect(actual.matches(reference))
        #expect(full.problems.contains { $0.message.contains("future-lemma") })
        let results = AsyncStream<TypesetResult> { stream in
            session.submit(draft, focus: focus) { result in
                stream.yield(result)
                if !result.accelerated { stream.finish() }
            }
        }
        var updates = [TypesetResult]()
        for await result in results { updates.append(result) }
        try #require(updates.count == 2)
        #expect(updates[0].accelerated && updates[1].previewDuration != nil)
        #expect(updates.allSatisfy { $0.problems.contains { $0.message.contains("future-lemma") } })
        await withCheckedContinuation { c in session.close { c.resume() } }
    }

    @Test func missingHelperKeepsTheOrdinaryPath() {
        let missing = URL(fileURLWithPath: "/nonexistent/coset-tex")
        let session = Typesetter(pageEngine: missing)
        #expect(session.preparedPages == nil)
        #expect(!session.previewPages(snapshot(), visible: 1...1) { _ in })
        #expect(session.build(snapshot()).pdf != nil)
    }
}

private let pageEngine = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
    .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent(".build/native/coset-tex")
