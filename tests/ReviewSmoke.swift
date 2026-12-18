import Foundation

@main
struct ReviewSmoke {
    static func main() throws {
        func change(_ key: String, _ x: Int, _ n: Int, _ next: String, own: Bool = true, comments: Bool = false)
            -> ProposedEdit
        {
            ProposedEdit(
                id: key, range: NSRange(location: x, length: n), replacement: next, author: "@reader",
                editable: own, hasDiscussion: comments)
        }
        for (old, new, part) in [
            ("A long proof", "A short proof", "short"), ("$𝒜$", "$𝒞$", "𝒞"), ("the x", "the xy", "y"),
            ("α", "α", ""), ("a\u{301}", "á", "á"),
        ] {
            let comparison = ReviewDifference(before: old, after: new)
            precondition(comparison.changed.utf8.elementsEqual(part.utf8))
            precondition((comparison.prefix + comparison.changed + comparison.suffix).utf8.elementsEqual(new.utf8))
        }
        for s in ["", "α", "😎", "\u{212B}", "\u{00C5}", "a\u{301}", "á", " x ", "\u{0000}"] {
            let foundation = NSMutableString(string: s)
            for t in ["", "α", "\u{212B}", "\u{00C5}", "a\u{301}", "á", "😎", " x ", "\u{0000}"] {
                precondition((foundation as String).sameSource(as: t) == s.utf8.elementsEqual(t.utf8))
                let prefix = String(repeating: "Aϕ😀. ", count: 94)
                let long = NSMutableString(string: prefix + s)
                let snapshot = long.substring(with: NSRange(location: 0, length: long.length))
                let expect = s.utf8.elementsEqual(t.utf8)
                precondition(snapshot.sameSource(as: prefix + t) == expect)
                precondition((prefix + t).sameSource(as: snapshot) == expect)
            }
        }
        let proof = #"We claim $aH=bH$ for all representatives. This is obvious."#
        let revision = #"We prove $aH=bH$ for all representatives. This is immediate."#
        let segments = ReviewDifference.parts(before: proof, after: revision)
        precondition(segments.filter(\.changed).map(\.text) == ["prove", "immediate"])
        precondition(segments.contains { !$0.changed && $0.text.contains("$aH=bH$") })
        for (a, b) in [
            (proof, revision), (revision, proof), ("α 😀 a\u{301}", "β 😀 á"), ("", " \n"), ("foo", "f oo"),
            ("x\ny", "x\n\ny"), (#"\textbf{a}"#, #"\textit{a}"#), ("abc", ""),
            ("a", String(repeating: "b ", count: 4100)),
        ] {
            let runs = ReviewDifference.parts(before: a, after: b)
            precondition(runs.map(\.text).joined().utf8.elementsEqual(b.utf8))
        }
        precondition(ReviewDifference.spacing("\t \n\n") == "1 space, 1 tab, 2 line breaks")
        precondition(ReviewDifference.spacing(" x") == nil)
        let source = "0123456789"
        let replacement = change("one", 2, 3, "X")
        let view = ReviewText(source, [replacement, change("two", 7, 1, ""), change("three", 9, 0, "++")])
        precondition(view.text == "01X568++9")
        let actual = try view.approvedEdits([SourceEdit(at: 4, "!")])
        precondition(actual[0].range.location == 6)
        func check(_ view: ReviewText, edit: SourceEdit, expected: [SourceEdit]) throws {
            let patches = try view.track([edit])
            precondition(
                patches.compactMap(\.replacement) == expected, "\(edit) yielded \(patches), expected \(expected)")
            let superseded = Set(patches.compactMap(\.thread))
            var others = view.spans.filter { !superseded.contains($0.id) }.map(\.edit)
            others += expected.enumerated()
                .map {
                    change("next\($0.offset)", $0.element.range.location, $0.element.range.length, $0.element.text)
                }
            let after = ReviewText(view.original, others)
            let planned = SourceEdit.plan([edit], in: view.text as NSString)!
            precondition(
                after.text.utf8.elementsEqual(planned.result.utf8), "Projection differs from actual typing")
        }
        func edit(_ start: Int, _ length: Int, _ text: String) -> SourceEdit {
            SourceEdit(NSRange(location: start, length: length), text)
        }
        try check(view, edit: .init(at: 3, "X"), expected: [edit(2, 3, "XX")])
        try check(view, edit: edit(2, 1, "234"), expected: [])
        try check(view, edit: edit(2, 1, ""), expected: [edit(2, 3, "")])
        try check(view, edit: edit(3, 1, ""), expected: [edit(2, 4, "X")])
        try check(view, edit: .init(at: 5, "new"), expected: [edit(7, 1, "new")])
        try check(view, edit: edit(4, 1, ""), expected: [edit(6, 2, "")])
        try check(view, edit: edit(7, 1, ""), expected: [edit(9, 0, "+")])
        try check(view, edit: edit(1, 7, "😀"), expected: [edit(1, 8, "😀")])
        let edges = try view.track([SourceEdit(at: 0, "("), SourceEdit(at: view.text.utf16.count, ")")])
        precondition(edges.count == 2)
        let other = ReviewText(source, [change("a", 2, 3, "𝒳 other", own: false)])
        precondition((try? other.track([edit(4, 2, "my")])) == nil)
        precondition((try? other.approvedEdits([edit(4, 2, "my")])) == nil)
        let conflict = ReviewText(source, [replacement, change("second", 4, 3, "item", own: false)])
        precondition(conflict.text == source && conflict.conflicts.count == 2)
        precondition(other.resolve(ReviewPin(thread: "a", offset: 1), fallback: 0) == 2)
        // A collapsed removal separates the writers even though the next
        // visible character touches the end of our draft. Exercise both
        // directions and a pair of collapsed deletions at a single caret.
        for value in ["", "a", "new"] {
            let mine = change("my first", 0, 1, value)
            let theirs = change("their deletion", 1, 1, "", own: false)
            let left = ReviewText(source, [mine, theirs])
            try check(left, edit: edit(value.utf16.count, 1, "z"), expected: [edit(2, 1, "z")])
            let right = ReviewText(source, [theirs, change("my second", 2, 1, value)])
            try check(right, edit: edit(0, 1, "z"), expected: [edit(0, 1, "z")])
        }
        let adjacent = ReviewText(source, [change("their removal", 1, 1, "", own: false)])
        let sides = try adjacent.track([edit(0, 1, "A"), edit(1, 1, "B")])
        precondition(sides.compactMap(\.replacement) == [edit(0, 1, "A"), edit(2, 1, "B")])
        let joined = ReviewText(
            source,
            [
                change("theirs", 0, 1, "", own: false), change("mine", 1, 0, "XYZ"),
            ])
        let within = try joined.track([SourceEdit(at: 1, "("), SourceEdit(at: 2, ")")])
        precondition(within.count == 1 && within.first?.thread == "mine")
        precondition(within.first?.replacement == edit(1, 0, "X(Y)Z"))
        let words = "A🪻 + β"
        let plants = ReviewText(words, [change("flower", 1, 2, "🦚🌷")])
        try check(plants, edit: edit(1, 2, ""), expected: [edit(1, 2, "🌷")])
        try check(plants, edit: edit(3, 2, "🦋"), expected: [edit(1, 2, "🦚🦋")])
        // Every possible single edit of a short projected source must
        // reproduce the exact string seen in TextKit. Includes adjacent
        // removals, repeated text, whole-document and end-of-file changes.
        for start in 0...4 {
            for length in 0...(4 - start) {
                for value in ["", "xyz"] where length > 0 || !value.isEmpty {
                    let p = ReviewText("AABC", [change("first", start, length, value)])
                    for a in 0...p.text.utf16.count {
                        for b in a...p.text.utf16.count {
                            for text in ["", "z"] where a < b || !text.isEmpty {
                                let change = edit(a, b - a, text)
                                let tracked = try p.track([change])
                                try check(p, edit: change, expected: tracked.compactMap(\.replacement))
                            }
                        }
                    }
                }
            }
        }
        // Exercise every pair of non-overlapping edits of a short source.
        // In the projected text, two deletions can share a caret. A successful
        // change must reproduce exactly what the writer typed without
        // withdrawing or overriding someone else's proposal.
        let small = "abcde"
        var choices = [ProposedEdit]()
        for a in 0...5 {
            for b in a...5 {
                for value in ["", "X", "YZ"] where a != b || !value.isEmpty {
                    for own in [true, false] { choices.append(change("first", a, b - a, value, own: own)) }
                }
            }
        }
        var allowed = 0
        var blocked = 0
        func verify(_ view: ReviewText, _ edits: [SourceEdit]) throws {
            guard let plan = SourceEdit.plan(edits, in: view.text as NSString), !plan.changes.isEmpty else {
                return
            }
            let changes: [ReviewPatch]
            do { changes = try view.track(plan.changes) } catch is CosetError {
                blocked += 1
                return
            }
            allowed += 1
            let revised = Set(changes.compactMap(\.thread))
            precondition(!view.spans.contains { !$0.edit.editable && revised.contains($0.id) })
            var candidates = view.spans.filter { !revised.contains($0.id) }.map(\.edit)
            for (i, p) in changes.enumerated() {
                if let r = p.replacement {
                    candidates.append(change("new\(i)", r.range.location, r.range.length, r.text))
                }
            }
            let result = ReviewText(small, candidates)
            precondition(result.conflicts.isEmpty && result.text.utf8.elementsEqual(plan.result.utf8))
        }
        for left in choices {
            for right in choices where NSMaxRange(left.range) <= right.range.location {
                let b = change(
                    "second", right.range.location, right.range.length, right.replacement, own: right.editable)
                let pair = ReviewText(small, [left, b])
                guard pair.conflicts.isEmpty else { continue }
                let length = pair.text.utf16.count
                for a in 0...length {
                    for b in a...length {
                        try verify(pair, [edit(a, b - a, "x")])
                        if a < b {
                            try verify(pair, [edit(a, b - a, "")])
                            try verify(pair, [.init(at: a, "{"), .init(at: b, "}")])
                        }
                    }
                }
            }
        }
        precondition(allowed > 80000 && blocked > 60000)
        print(
            "PASS  Adjacent proposals and disjoint edits, \(allowed) exact results and \(blocked) protected edits")
        print(
            "PASS  Approved and proposed coordinates, grouped edits, protected alternatives, disjoint commands and Unicode"
        )
    }
}
