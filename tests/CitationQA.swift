import AppKit

extension QA {
    @MainActor static func checkCitations(
        _ alice: Project, _ bob: Project, _ writer: SourceView, _ guest: SourceView, press: (String) -> Void
    ) async throws {
        let home = alice.masterID
        let refs = alice.references
        let original = writer.string
        let at = (original as NSString).range(of: "\n\\input{sections/counting}").location
        guard at != NSNotFound, let bib = alice.byPath("references.bib")?.id, let records = alice.sources[bib],
            let window = writer.window, let scroll = writer.enclosingScrollView
        else { throw CosetError("Missing bibliography fixture") }
        func caret(_ offset: Int) -> NSRange { NSRange(location: offset, length: 0) }
        func put(_ text: String) {
            writer.scrollRangeToVisible(caret(at))
            writer.replace(caret(at), with: text)
        }
        func clear(_ text: String) throws {
            let range = NSRange(location: at, length: text.utf16.count)
            try require(
                NSMaxRange(range) <= writer.string.utf16.count
                    && (writer.string as NSString).substring(with: range) == text, "Unexpected citation text")
            writer.replace(range, with: "")
            try require(writer.string == original, "A citation changed the surrounding paper")
        }
        func expect(_ key: String) async throws {
            try await wait("citation “\(key)”") {
                refs.picker != nil && refs.index != nil && refs.matches.first?.key == key
                    && refs.matches.allSatisfy { $0.citation != nil }
            }
        }
        func shot(_ name: String) {
            scroll.layoutSubtreeIfNeeded()
            capture(scroll, in: scroll.bounds, name)
        }
        try require(window.makeFirstResponder(writer), "Lost citation editor")
        let trial = #"\cite{Abstract Al"#
        let completed = #"\cite{judson}"#
        put(#"\cite{"#)
        try await expect("judson")
        func typeAndMeasure(_ phrase: String, sample: String) async throws {
            var times = [Double]()
            for ch in phrase {
                let start = Date()
                writer.insertText(String(ch), replacementRange: writer.selectedRange())
                while (refs.index == nil || refs.picker == nil) && Date().timeIntervalSince(start) < 3 {
                    try await Task.sleep(nanoseconds: 200_000)
                }
                try require(
                    refs.picker != nil && refs.index != nil && refs.matches.first?.key == "judson",
                    "Citation search stopped at “\(ch)”")
                refs.picker?.displayIfNeeded()
                times.append(1000 * Date().timeIntervalSince(start))
            }
            output(
                "Visible citation updates including local edit on \(sample) (ms): "
                    + times.map { String(format: "%.1f", $0) }.joined(separator: ", "))
        }
        try await typeAndMeasure("Abstract Al", sample: "the example")
        try require(
            refs.matches.first?.title == "Abstract Algebra: Theory and Applications"
                && refs.matches.first?.citation?.authors == "Thomas W. Judson"
                && refs.matches.first?.citation?.year == "2025", "Wrong citation details")
        shot("CitationByTitle")
        press("<Tab>")
        let after = at + completed.utf16.count
        try require(
            writer.string.contains(completed) && writer.selectedRange() == caret(after),
            "Citation completion did not advance past the brace")
        refs.definition()
        try await wait("go to the selected BibTeX entry") { writer.fileID == bib }
        let position = (records as NSString).range(of: "judson").location
        try require(writer.selectedRange() == caret(position), "Jump missed the key")
        refs.back()
        try require(writer.fileID == home && writer.selectedRange() == caret(after), "Return from bibliography")
        writer.history.undo()
        try require(writer.string.contains(trial), "Citation completion was not one undo step")
        try clear(trial)
        output("PASS  Citation by title, space, Tab, BibTeX jump, return and one-step undo")

        let multi = #"\citep[see][Ch. 6]{first,   Judson, last}"#
        let finished = #"\citep[see][Ch. 6]{first,   judson, last}"#
        put(multi)
        let middle = at + NSMaxRange((multi as NSString).range(of: "Judson"))
        writer.setSelectedRange(caret(middle))
        writer.complete(nil)
        try await expect("judson")
        press("<Tab>")
        try require(
            writer.string.contains(finished) && writer.selectedRange() == caret(middle),
            "Citation overwrote the optional note, spaces or adjacent keys")
        try clear(finished)
        let extra = #"""

            @book{emmy21,
                title = {Idealtheorie in Ringbereichen},
                author = {Noether, Emmy}, year = 1921
            }
            @article{witt,
                title = {Lectures on the Theory of Groups},
                author = {Witt, Ernst and Noether, Emmy}, year = 1932
            }
            @article{finite,
                title = {Finite Groups and Symmetry},
                author = {G{\"o}del, Kurt and Noether, Emmy}, year = 1930
            }

            """#
        bob.select(bib)
        guest.replace(caret(records.utf16.count), with: extra)
        try await wait("new BibTeX entries from the other writer") {
            refs.index?.citations.targets.count == 4 && alice.synced && bob.synced
        }
        let query = #"\cite{Noeth"#
        put(query)
        try await expect("emmy21")
        try require(refs.matches.count == 3, "Missing a secondary author")
        shot("CitationByAuthor")
        try checkPickerDrawing(refs, press)
        let priorLook = scroll.appearance
        scroll.appearance = NSAppearance(named: .darkAqua)
        shot("CitationDark")
        scroll.appearance = priorLook
        press("<Down>")
        try require(refs.selected == 1, "Could not choose a different citation")
        guest.replace((guest.string as NSString).range(of: "witt"), with: "lectures")
        try await wait("a stale citation loses selection") {
            refs.matches.contains { $0.key == "lectures" } && refs.selected == nil
        }
        let pending = writer.string
        press("<Tab>")
        try require(writer.string == pending, "A changed citation was inserted automatically")
        press("<Down><Down><Tab>")
        try require(writer.string.contains(#"\cite{lectures}"#), "Could not explicitly choose the renamed citation")
        try clear(#"\cite{lectures}"#)
        let byName = #"\cite{godel"#
        put(byName)
        try await expect("finite")
        refs.definition()
        try await wait("inspect before inserting") { writer.fileID == bib }
        try require(
            writer.selectedRange().location == (writer.string as NSString).range(of: "finite").location,
            "Uncommitted citation opened the wrong entry")
        refs.back()
        try clear(byName)
        guest.history.undo()
        guest.history.undo()
        try await wait("clear shared bibliography edits") {
            refs.index?.citations.targets.count == 1 && guest.string == records && alice.sources[bib] == records
        }
        output(
            "PASS  Page notes, comma list, matching a second author, LaTeX accents, preview and live rename protection"
        )

        bob.setSuggesting(true)
        guest.replace(caret(records.utf16.count), with: extra)
        try await wait("proposed bibliography entry") {
            refs.index?.definitions("emmy21", command: "cite").first?.proposed == true
        }
        alice.setReviewView(.original)
        try await wait("hide suggested references in Original") { refs.index?.citations.targets.count == 1 }
        alice.setReviewView(.suggestions)
        put(query)
        try await expect("emmy21")
        shot("CitationProposal")
        let prior = writer.string
        press("<Tab>")
        try require(writer.string == prior && refs.picker != nil, "Approved source depended on a proposed entry")
        press("<Esc>")
        alice.notice = ""
        try clear(query)
        alice.setSuggesting(true)
        put(query)
        try await expect("emmy21")
        press("<Tab>")
        try await wait("both proposed citation and BibTeX entry") {
            writer.string.contains(#"\cite{emmy21}"#) && alice.sources[home] == original
                && alice.sources[bib] == records && bob.openSuggestionsCount == 2
        }
        writer.history.undo()
        writer.history.undo()
        alice.setSuggesting(false)
        guest.history.undo()
        bob.setSuggesting(false)
        bob.select(bob.masterID)
        try await wait("clean up both proposed changes") {
            writer.string == original && guest.string == original && alice.openSuggestionsCount == 0
                && bob.openSuggestionsCount == 0 && refs.index?.citations.targets.count == 1
        }
        output("PASS  Proposed citation dependencies, Original and Suggesting protect approved text")

        // An open bibliography frequently has its insertion point at EOF.
        // Confirm it follows the actual end across both edits and undo.
        bob.select(bib)
        guest.setSelectedRange(caret(records.utf16.count))
        alice.select(bib)
        let tail = "\n% A bibliography note 🧮\n"
        writer.replace(caret(records.utf16.count), with: tail)
        try await wait("follow a coauthor append at the end of the bibliography") {
            guest.string == records + tail && guest.selectedRange() == caret((records + tail).utf16.count)
        }
        writer.history.undo()
        try await wait("follow deletion at the end of the bibliography") {
            guest.string == records && guest.selectedRange() == caret(records.utf16.count)
        }
        alice.select(home)
        bob.select(bob.masterID)
        try require(window.makeFirstResponder(writer), "Lost the main editor after returning from BibTeX")
        output("PASS  A bibliography caret at the end follows a remote Unicode append and undo")

        if ProcessInfo.processInfo.environment["COSET_TEST_CITATION_SCALE"] == "1" {
            let library = (1..<10_000)
                .map {
                    "\n@book{test-\($0), title={Abstract Algebra \($0)},author={A. Researcher},year=2000}"
                }
                .joined()
            bob.select(bib)
            let began = Date()
            guest.replace(caret(records.utf16.count), with: library)
            try await wait("10,000 shared citations", timeout: 60) {
                refs.index?.citations.targets.count == 10_000 && alice.synced && bob.synced
            }
            output(
                "Shared 10,000-entry bibliography including sync (ms): \(Int(Date().timeIntervalSince(began) * 1000))"
            )
            try require(window.makeFirstResponder(writer), "Lost the large bibliography editor")
            put(#"\cite{"#)
            try await expect("judson")
            try await typeAndMeasure("Abstract Algebra", sample: "10,000 entries")
            press("<Tab>")
            try clear(completed)
            guest.history.undo()
            bob.select(bob.masterID)
            try await wait("remove large bibliography", timeout: 60) {
                refs.index?.citations.targets.count == 1 && alice.sources[bib] == records
                    && writer.string == original && guest.string == original && alice.synced && bob.synced
            }
            output("PASS  Remote 10,000-entry bibliography, live multiword typing, Tab and removal")
        }

        let vim = VimSettings.shared
        vim.activate(true)
        defer { vim.activate(false) }
        writer.setSelectedRange(caret(at))
        press(#"qbi\cite{Thomas Jud"#)
        try await expect("judson")
        press("<Tab><Esc>q")
        try require(writer.vim.mode == .normal && writer.string.contains(completed), "Vim Insert citation")
        press("<C-]>")
        try await wait("Vim citation definition") { writer.fileID == bib }
        press("<C-t>")
        try require(writer.fileID == home && writer.selectedRange() == caret(after - 1), "Vim citation return")
        press("u")
        try require(writer.string == original, "Vim did not undo citation typing as a group")
        writer.setSelectedRange(caret(at))
        press("@b")
        try require(writer.string.contains(completed) && refs.picker == nil, "Vim replay chose another key")
        press("u")
        try await wait("restore the demo after citing") {
            writer.string == original && guest.string == original && alice.synced && bob.synced
                && alice.sources[bib] == records && bob.sources[bib] == records
        }
        output("PASS  Vim citation, definition, back, grouped undo and deterministic macro replay")
    }
}
