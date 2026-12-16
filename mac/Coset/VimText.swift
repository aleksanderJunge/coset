import Foundation

/// A read-only view over the live TextKit buffer. Offsets and ranges use the
/// same UTF-16 coordinates as the source view and the collaboration engine.
/// No stale buffer survives an editing operation.
struct VimText {
    let text: NSString
    let starts: [Int]
    var length: Int { text.length }
    var lastRow: Int { max(0, starts.count - (length > 0 && starts.last == length ? 2 : 1)) }
    var newline: String {
        if starts.count > 1, starts[1] > 1, text.character(at: starts[1] - 2) == 13 { return "\r\n" }
        return "\n"
    }
    func row(_ offset: Int) -> Int {
        var low = 0
        var high = lastRow + 1
        while low + 1 < high {
            let mid = (low + high) / 2
            if starts[mid] <= offset { low = mid } else { high = mid }
        }
        return low
    }
    func begin(_ line: Int) -> Int { starts[min(lastRow, max(0, line))] }
    func end(_ line: Int) -> Int {
        let i = min(lastRow, max(0, line))
        guard i + 1 < starts.count else { return length }
        let lf = starts[i + 1] - 1
        return lf > starts[i] && text.character(at: lf - 1) == 13 ? lf - 1 : lf
    }
    func first(_ line: Int) -> Int {
        var n = begin(line)
        let limit = end(line)
        while n < limit && isBlank(n) { n += 1 }
        return n
    }
    func indent(_ line: Int) -> String { slice(begin(line), first(line)) }
    func last(_ line: Int) -> Int { max(begin(line), previous(end(line))) }
    func point(_ offset: Int) -> Int {
        let n = max(0, min(offset, length))
        let line = row(n)
        if n >= end(line) { return last(line) }
        return text.rangeOfComposedCharacterSequence(at: n).location
    }
    func lineRange(_ a: Int, _ b: Int, includeBreak: Bool = true) -> NSRange {
        let start = begin(min(a, b))
        let line = max(0, min(lastRow, max(a, b)))
        let stop = includeBreak && line + 1 < starts.count ? starts[line + 1] : end(line)
        return NSRange(location: start, length: stop - start)
    }
    func slice(_ from: Int, _ to: Int) -> String {
        text.substring(with: NSRange(location: from, length: max(0, to - from)))
    }
    func previous(_ n: Int) -> Int {
        guard n > 0 else { return 0 }
        return text.rangeOfComposedCharacterSequence(at: min(length, n) - 1).location
    }
    func next(_ n: Int) -> Int {
        guard n < length else { return length }
        return NSMaxRange(text.rangeOfComposedCharacterSequence(at: max(0, n)))
    }
    func character(_ n: Int) -> String {
        guard n >= 0, n < length else { return "" }
        return text.substring(with: text.rangeOfComposedCharacterSequence(at: n))
    }
    func step(_ n: Int, _ count: Int) -> Int {
        let line = row(n)
        var at = n
        if count < 0 {
            let start = begin(line)
            for _ in 0 ..< -count where at > start { at = previous(at) }
        } else {
            let stop = end(line)
            for _ in 0..<count where at < stop { at = next(at) }
        }
        return at
    }
    func column(_ n: Int, tab: Int) -> Int {
        var at = begin(row(n))
        var column = 0
        while at < n {
            column += text.character(at: at) == 9 ? tab - column % tab : 1
            at = next(at)
        }
        return column
    }
    func atColumn(_ col: Int, line: Int, tab: Int) -> Int {
        var at = begin(line)
        var column = 0
        let stop = end(line)
        while at < stop && column < col {
            column += text.character(at: at) == 9 ? tab - column % tab : 1
            if column > col { break }
            at = next(at)
        }
        return point(at)
    }
    /// One UTF-16 range per intersected line. Tabs and composed characters
    /// stay intact. A short line is never padded or joined to the next one.
    func block(from anchor: Int, through head: Int, tab: Int, toEnd: Bool = false, trim: Bool = false) -> [NSRange]
    {
        let a = column(anchor, tab: tab)
        let z = column(head, tab: tab)
        let left = toEnd ? a : min(a, z)
        let right = toEnd ? Int.max : max(a, z)
        var ranges = [NSRange]()
        for line in min(row(anchor), row(head))...max(row(anchor), row(head)) {
            var at = begin(line)
            var col = 0
            let stop = end(line)
            var start: Int?
            while at < stop && col <= right {
                let width = text.character(at: at) == 9 ? tab - col % tab : 1
                if start == nil && col + width > left { start = at }
                at = next(at)
                col += width
            }
            guard let start else { continue }
            if trim { while at > start && isBlank(previous(at)) { at = previous(at) } }
            if at > start { ranges.append(NSRange(location: start, length: at - start)) }
        }
        return ranges
    }
    private func isBlank(_ n: Int) -> Bool {
        let code = text.character(at: n)
        return code == 32 || code == 9
    }
    func kind(_ n: Int, wide: Bool = false) -> Int {
        guard n >= 0, n < length else { return -1 }
        let c = text.character(at: n)
        if c < 128 {
            if c == 32 || (9...13).contains(c) { return 0 }
            if wide || (65...90).contains(c) || (97...122).contains(c) || (48...57).contains(c) || c == 95 {
                return 1
            }
            return 2
        }
        guard let ch = character(n).first else { return -1 }
        return ch.isWhitespace ? 0 : (wide || ch.isLetter || ch.isNumber ? 1 : 2)
    }
    private func emptyLine(_ n: Int) -> Bool {
        n < length && (n == 0 || text.character(at: n - 1) == 10)
            && (text.character(at: n) == 10 || text.character(at: n) == 13)
    }
    func word(_ key: String, from n: Int, count: Int) -> Int {
        let wide = key.last?.isUppercase == true
        var at = n
        for _ in 0..<count {
            let start = at
            let type = kind(at, wide: wide)
            switch key.lowercased() {
            case "w":
                if type > 0 {
                    while at < length && kind(at, wide: wide) == type { at = next(at) }
                }
                while at < length && kind(at, wide: wide) == 0 {
                    if at != start && emptyLine(at) { break }
                    at = next(at)
                }
            case "b":
                if at == 0 { return 0 }
                at = previous(at)
                while at > 0 && kind(at, wide: wide) == 0 && !emptyLine(at) { at = previous(at) }
                let match = kind(at, wide: wide)
                if match > 0 {
                    while at > 0 && kind(previous(at), wide: wide) == match { at = previous(at) }
                }
            case "e":
                at = next(at)
                while at < length && kind(at, wide: wide) == 0 { at = next(at) }
                let match = kind(at, wide: wide)
                while at < length && kind(next(at), wide: wide) == match { at = next(at) }
            default:  // ge, gE
                if type > 0 {
                    while at > 0 && kind(previous(at), wide: wide) == type { at = previous(at) }
                }
                if at == 0 { return 0 }
                at = previous(at)
                while at > 0 && kind(at, wide: wide) == 0 && !emptyLine(at) { at = previous(at) }
            }
            if start == at || at == length { break }
        }
        return at
    }
    func wordObject(at n: Int, around: Bool, wide: Bool, count: Int = 1) -> NSRange? {
        let line = row(n)
        let start = begin(line)
        let stop = end(line)
        guard n < stop else { return nil }
        var a = n
        var b = n
        let type = kind(a, wide: wide)
        while a > start && kind(previous(a), wide: wide) == type { a = previous(a) }
        while b < stop && kind(b, wide: wide) == type { b = next(b) }
        if count > 1 {
            for _ in 1..<count {
                while b < stop && kind(b, wide: wide) == 0 { b = next(b) }
                if b == stop { break }
                let nextKind = kind(b, wide: wide)
                while b < stop && kind(b, wide: wide) == nextKind { b = next(b) }
            }
        }
        if around {
            let before = b
            while b < stop && kind(b, wide: wide) == 0 { b = next(b) }
            if type == 0 && b < stop {
                let target = kind(b, wide: wide)
                while b < stop && kind(b, wide: wide) == target { b = next(b) }
            } else if b == before {
                while a > start && kind(previous(a), wide: wide) == 0 { a = previous(a) }
            }
        }
        return NSRange(location: a, length: b - a)
    }
    func paragraph(from n: Int, direction: Int, count: Int) -> Int {
        var line = row(n)
        for _ in 0..<count {
            while line >= 0 && line <= lastRow && begin(line) == end(line) { line += direction }
            while line >= 0 && line <= lastRow && begin(line) < end(line) { line += direction }
            if line < 0 { return 0 }
            if line > lastRow { return length }
        }
        return begin(line)
    }
    func find(_ target: String, from n: Int, forward: Bool, till: Bool, count: Int, repeating: Bool = false) -> Int?
    {
        let line = row(n)
        let start = begin(line)
        let stop = end(line)
        var at = n
        if till && repeating { at = forward ? next(at) : previous(at) }
        for _ in 0..<count {
            repeat {
                if forward {
                    at = next(at)
                    if at >= stop { return nil }
                } else {
                    if at <= start { return nil }
                    at = previous(at)
                }
            } while character(at) != target
        }
        return till ? (forward ? previous(at) : next(at)) : at
    }

    private func proseObject(_ key: String, at n: Int, around: Bool, count: Int) -> NSRange? {
        guard length > 0 else { return nil }
        var first = row(n)
        while first < lastRow && begin(first) == end(first) { first += 1 }
        while first > 0 && begin(first - 1) < end(first - 1) { first -= 1 }
        var last = first
        while last < lastRow && begin(last + 1) < end(last + 1) { last += 1 }
        if key == "p" {
            for _ in 1..<count where last < lastRow {
                while last < lastRow && begin(last + 1) == end(last + 1) { last += 1 }
                while last < lastRow && begin(last + 1) < end(last + 1) { last += 1 }
            }
            if around { while last < lastRow && begin(last + 1) == end(last + 1) { last += 1 } }
            return lineRange(first, last, includeBreak: around)
        }
        let limit = end(last)
        var a = self.first(first)
        var z = a
        var left = count
        while z < limit {
            let c = character(z)
            z = next(z)
            if ![".", "!", "?"].contains(c) { continue }
            while z < limit && ["\"", "'", "]", ")", "}"].contains(character(z)) { z = next(z) }
            if z < limit && kind(z) != 0 { continue }
            var after = z
            while after < limit && kind(after) == 0 { after = next(after) }
            if n < after || after == limit {
                left -= 1
                if left == 0 {
                    if around { z = after }
                    break
                }
            } else {
                a = after
            }
            z = after
        }
        return z > a ? NSRange(location: a, length: z - a) : nil
    }

    private static let pairs: [String: String] = ["(": ")", "[": "]", "{": "}", "<": ">"]
    private func escaped(_ n: Int) -> Bool {
        var i = n
        while i > 0 && text.character(at: i - 1) == 92 { i -= 1 }
        return !(n - i).isMultiple(of: 2)
    }
    private func match(_ n: Int, open: String, close: String, forward: Bool) -> Int? {
        let left = open.utf16.first!
        let right = close.utf16.first!
        var depth = 1
        var at = n
        while true {
            at += forward ? 1 : -1
            if at < 0 || at >= length { return nil }
            let c = text.character(at: at)
            if (c == left || c == right) && !escaped(at) {
                depth += (c == left) == forward ? 1 : -1
                if depth == 0 { return at }
            }
        }
    }
    func matchingPair(at n: Int, pairs: TeXPairs? = nil) -> Int? {
        let index = pairs ?? TeXPairs(text as String)
        return index.jump(at: n, before: end(row(n)))?.other(at: n).location
    }
    /// Inner and around objects include unescaped $…$ math as well as Vim's
    /// usual delimiters. Nested groups are resolved from the inside out.
    func object(_ key: String, at n: Int, around: Bool, count: Int, pairs: TeXPairs? = nil) -> NSRange? {
        if key == "w" || key == "W" { return wordObject(at: n, around: around, wide: key == "W", count: count) }
        if key == "p" || key == "s" { return proseObject(key, at: n, around: around, count: count) }
        if key == "t" {
            guard let tag = VimSurround.tag(in: self, at: n, count: count) else { return nil }
            return around ? NSUnionRange(tag.left, tag.right) : tag.inside
        }
        if key == "e" || key == "E" || key == "$" {
            let matches = pairs ?? TeXPairs(text as String)
            let pair: TeXPairs.Pair?
            if key == "$" {
                pair =
                    matches.enclosing(.dollar, at: n, count: count)
                    ?? matches.enclosing(.doubleDollar, at: n, count: count)
            } else {
                pair = matches.enclosing(.environment, at: n, count: count)
            }
            if let pair { return around ? pair.outside : pair.inside }
            if key != "$" { return nil }
        }
        let a: Int
        let b: Int
        if ["\"", "'", "`", "$"].contains(key) {
            var at = begin(row(n))
            var left: Int?
            var pair: (Int, Int)?
            let stop = end(row(n))
            while at < stop {
                if character(at) == key && !escaped(at) {
                    if let begin = left {
                        if at >= n {
                            pair = (begin, at)
                            break
                        }
                        left = nil
                    } else {
                        left = at
                    }
                }
                at = next(at)
            }
            guard let found = pair else { return nil }
            (a, b) = found
        } else {
            let alias = ["b": "(", "B": "{", "r": "[", "a": "<"][key] ?? key
            let open = Self.pairs.first(where: { $0.value == alias })?.key ?? alias
            guard let close = Self.pairs[open] else { return nil }
            var left = n
            if character(n) != open || escaped(n) {
                guard let match = match(n, open: open, close: close, forward: false) else { return nil }
                left = match
            }
            if count > 1 {
                for _ in 1..<count {
                    guard let outer = match(left, open: open, close: close, forward: false) else { return nil }
                    left = outer
                }
            }
            guard let right = match(left, open: open, close: close, forward: true), right >= n else { return nil }
            (a, b) = (left, right)
        }
        return around ? NSRange(location: a, length: b - a + 1) : NSRange(location: a + 1, length: b - a - 1)
    }
}
