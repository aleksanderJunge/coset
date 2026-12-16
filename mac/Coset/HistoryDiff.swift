import Foundation

/// Compares a baseline with a selected revision. Baselines can be a previous
/// revision for reading, or the live file for a guarded restore. Every patch
/// uses UTF-16 coordinates relative to the unchanged baseline.
struct HistoryDiff {
    struct Change: Identifiable {
        let id: Int
        let line: Int
        let removed: String
        let inserted: String
        let before: String
        let after: String
        let edit: SourceEdit
        let unchangedPrefix: Int
        let removedCharacters: Int
        let insertedCharacters: Int
        var action: String {
            removed.isEmpty ? "Insert" : inserted.isEmpty ? "Remove" : "Replace"
        }
        var summary: String {
            if removedCharacters == 0 {
                return insertedCharacters == 1 ? "1 character added" : "\(insertedCharacters) characters added"
            }
            if insertedCharacters == 0 {
                return removedCharacters == 1 ? "1 character removed" : "\(removedCharacters) characters removed"
            }
            return "−\(removedCharacters)  +\(insertedCharacters) characters"
        }

        init(
            id: Int, line: Int, offset: Int, removed: String, inserted: String,
            before: String, after: String
        ) {
            self.id = id
            self.line = line
            self.removed = removed
            self.inserted = inserted
            self.before = before
            self.after = after
            // Preserve character anchors in the common prefix and suffix of
            // a changed line. Swift's canonical equality would hide NFC/NFD.
            var old = removed[...]
            var new = inserted[...]
            var start = offset
            while let a = old.first, let b = new.first, a.utf8.elementsEqual(b.utf8) {
                start += a.utf16.count
                old.removeFirst()
                new.removeFirst()
            }
            while let a = old.last, let b = new.last, a.utf8.elementsEqual(b.utf8) {
                old.removeLast()
                new.removeLast()
            }
            edit = SourceEdit(NSRange(location: start, length: old.utf16.count), String(new))
            unchangedPrefix = start - offset
            removedCharacters = old.count
            insertedCharacters = new.count
        }
    }

    private struct Line: Hashable {
        let text: Substring
        let units: Int
        init(_ text: Substring) {
            self.text = text
            units = text.utf16.count
        }
        static func == (a: Line, b: Line) -> Bool { a.text.utf8.elementsEqual(b.text.utf8) }
        func hash(into hasher: inout Hasher) { hasher.combine(text) }
        static func split(_ text: String) -> [Line]? {
            var result = [Line]()
            var start = text.startIndex
            for index in text.indices where text[index].isNewline {
                let end = text.index(after: index)
                result.append(Line(text[start..<end]))
                // Highly fragmented files remain available verbatim for export.
                if result.count > 60_000 { return nil }
                start = end
            }
            if start != text.endIndex { result.append(Line(text[start...])) }
            return result
        }
    }

    let changes: [Change]
    var beforeHighlights: [NSRange] { changes.map(\.edit.range) }
    var afterHighlights: [NSRange] { Self.resultRanges(for: changes.map(\.edit)) }

    static func resultRanges(for edits: [SourceEdit]) -> [NSRange] {
        var shift = 0
        return edits.map { edit in
            let range = NSRange(location: edit.range.location + shift, length: edit.text.utf16.count)
            shift += range.length - edit.range.length
            return range
        }
    }

    let tooLarge: Bool
    let additions: Int
    let deletions: Int
    init(current: String, selected: String) {
        let identical = current.utf8.elementsEqual(selected.utf8)
        guard !identical, let old = Line.split(current), let new = Line.split(selected) else {
            changes = []
            tooLarge = !identical
            additions = 0
            deletions = 0
            return
        }
        var offsets = [0]
        for line in old { offsets.append(offsets.last! + line.units) }
        var result = [Change]()
        var plus = 0
        var minus = 0
        var oversized = false
        func change(_ a: Range<Int>, _ b: Range<Int>) {
            guard !a.isEmpty || !b.isEmpty else { return }
            plus += b.count
            minus += a.count
            guard !oversized, result.count < 1500 else { return }
            if offsets[a.upperBound] - offsets[a.lowerBound] > 32768
                || new[b].reduce(0, { $0 + $1.units }) > 32768
            {
                oversized = true
                return
            }
            let start = a.lowerBound
            let end = a.upperBound
            result.append(
                Change(
                    id: result.count, line: start + 1, offset: offsets[start],
                    removed: old[a].map(\.text).joined(), inserted: new[b].map(\.text).joined(),
                    before: start == 0 ? "" : String(old[start - 1].text),
                    after: end == old.count ? "" : String(old[end].text)))
        }

        func compare(_ left: ArraySlice<Line>, _ right: ArraySlice<Line>, depth: Int) {
            var a = left
            var b = right
            while let x = a.first, x == b.first {
                a.removeFirst()
                b.removeFirst()
            }
            while let x = a.last, x == b.last {
                a.removeLast()
                b.removeLast()
            }
            if a.isEmpty || b.isEmpty {
                change(a.indices, b.indices)
                return
            }
            // Bound the general-purpose diff. Split long spans at a matching
            // distinctive line near the middle, or group a whole rewrite.
            if a.count + b.count > 900 || a.count * b.count > 120_000 {
                if depth < 16, let (i, j) = Self.anchor(a, b) {
                    compare(a[..<i], b[..<j], depth: depth + 1)
                    compare(a[(i + 1)...], b[(j + 1)...], depth: depth + 1)
                } else {
                    change(a.indices, b.indices)
                }
                return
            }
            let delta = b.difference(from: a)
            var removed = Set<Int>()
            var inserted = Set<Int>()
            for item in delta {
                switch item {
                case .remove(let i, _, _): removed.insert(i + a.startIndex)
                case .insert(let j, _, _): inserted.insert(j + b.startIndex)
                }
            }
            var i = a.startIndex
            var j = b.startIndex
            while i < a.endIndex || j < b.endIndex {
                let p = i
                let q = j
                while removed.contains(i) { i += 1 }
                while inserted.contains(j) { j += 1 }
                change(p..<i, q..<j)
                i += 1
                j += 1
            }
        }
        compare(old[...], new[...], depth: 0)
        // Do not offer a partial set of edits for an exceptionally large diff.
        tooLarge = oversized || result.count >= 1500
        changes = tooLarge ? [] : result
        additions = plus
        deletions = minus
    }

    private static func anchor(_ a: ArraySlice<Line>, _ b: ArraySlice<Line>) -> (Int, Int)? {
        var unique = [Line: Int]()
        for j in b.indices where b[j].units > 1 {
            unique[b[j]] = unique[b[j]] == nil ? j : -1
        }
        var best: (Int, Int)?
        var distance = Int.max
        for i in a.indices {
            if let j = unique[a[i]], j >= 0 {
                let score = abs(i - a.startIndex - a.count / 2) + abs(j - b.startIndex - b.count / 2)
                if score < distance {
                    best = (i, j)
                    distance = score
                }
            }
        }
        return best
    }
}
