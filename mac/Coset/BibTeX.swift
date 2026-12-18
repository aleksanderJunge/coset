import Foundation

/// A local, read-only view of a BibTeX file. Keep the literal key and
/// its UTF-16 coordinates separate from human-readable search text.
struct BibTeX {
    final class Credit {
        let authors: String
        let year: String
        init(authors: String, year: String) {
            self.authors = authors
            self.year = year
        }
    }

    struct Entry {
        let label: TeXReferences.Label
        let credit: Credit
    }

    let text: String
    let entries: [Entry]

    init(_ text: String) {
        self.text = text
        var parser = Parser(units: Array(text.utf16))
        entries = parser.scan()
    }

    private struct Parser {
        let units: [UInt16]
        var pos = 0
        var line = 1
        var counted = 0
        var strings: [String: String] = [:]
        static let fields: Set<String> = ["title", "author", "editor", "year", "date"]
        static let ignored: Set<String> = ["preamble", "comment", "xdata"]

        var current: UInt16 { pos < units.count ? units[pos] : 0 }
        func slice(_ from: Int, _ to: Int) -> String {
            String(decoding: units[from..<to], as: UTF16.self)
        }
        mutating func location(_ end: Int) -> Int {
            while counted < end {
                if units[counted] == 10
                    || (units[counted] == 13 && (counted + 1 == units.count || units[counted + 1] != 10))
                {
                    line += 1
                }
                counted += 1
            }
            return line
        }
        mutating func space() {
            while pos < units.count {
                switch current {
                case 9...13, 32, 0xFEFF: pos += 1
                case 37:
                    while pos < units.count && current != 10 && current != 13 { pos += 1 }
                default: return
                }
            }
        }
        mutating func identifier() -> String {
            let from = pos
            while pos < units.count {
                switch current {
                case 65...90, 97...122, 48...57, 45, 46, 58, 95: pos += 1
                default: return slice(from, pos).lowercased()
                }
            }
            return slice(from, pos).lowercased()
        }

        /// An entry header at the start of a line is a recovery point.
        /// Ignore ordinary @ characters in address fields and URLs.
        private func startsRecord() -> Bool {
            guard current == 64 else { return false }
            var p = pos
            while p > 0 && (units[p - 1] == 32 || units[p - 1] == 9) { p -= 1 }
            guard p == 0 || units[p - 1] == 10 || units[p - 1] == 13 else { return false }
            p = pos + 1
            while p < units.count && TeXReferences.letter(units[p]) { p += 1 }
            guard p > pos + 1 else { return false }
            while p < units.count && (units[p] == 32 || units[p] == 9) { p += 1 }
            return p < units.count && (units[p] == 123 || units[p] == 40)
        }

        /// Skip balanced groups without evaluating commands. A quote in
        /// braces (including a TeX umlaut) cannot close a quoted field.
        /// Recover at a later entry if the writer left a value unfinished.
        mutating func group(_ close: UInt16, keep: Bool, recover: Bool = true) -> String? {
            let from = pos
            var depth = 0
            while pos < units.count {
                let c = current
                if c == 92 {
                    pos = min(pos + 2, units.count)
                    continue
                }
                if depth == 0 && c == close {
                    let end = pos
                    pos += 1
                    return keep ? slice(from, min(end, from + 8192)) : ""
                }
                if c == 123 { depth += 1 }
                if c == 125 {
                    if depth == 0 { break }
                    depth -= 1
                }
                if c == 64 && recover && startsRecord() { return nil }
                pos += 1
            }
            return nil
        }

        mutating func value(_ keep: Bool) -> String? {
            var result = ""
            repeat {
                pos += 1  // '=' or '#'
                space()
                let piece: String
                if current == 123 || current == 34 {
                    let close: UInt16 = current == 123 ? 125 : 34
                    pos += 1
                    guard let part = group(close, keep: keep) else { return nil }
                    piece = part
                } else {
                    let from = pos
                    while current > 32 && ![35, 37, 41, 44, 64, 123, 125].contains(current) { pos += 1 }
                    guard pos > from else { return nil }
                    let word = keep ? slice(from, min(pos, from + 8192)) : ""
                    piece = keep ? (strings[word.lowercased()] ?? word) : ""
                }
                if keep && result.utf8.count < 8192 { result += piece }
                space()
            } while current == 35
            return result
        }

        mutating func entry() -> Entry? {
            pos += 1  // '@'
            space()
            let kind = identifier()
            space()
            guard !kind.isEmpty, kind.utf8.count <= 64, current == 123 || current == 40 else { return nil }
            let close: UInt16 = current == 123 ? 125 : 41
            pos += 1
            if Self.ignored.contains(kind) {
                _ = group(close, keep: false, recover: false)
                return nil
            }
            space()
            if kind == "string" {
                let name = identifier()
                space()
                if !name.isEmpty, current == 61, let contents = value(true) { strings[name] = contents }
                return nil
            }
            guard !startsRecord() else { return nil }
            let start = pos
            while current > 32 && current != close && current != 44 && current != 123 && current != 125 { pos += 1 }
            let range = NSRange(location: start, length: pos - start)
            guard (1...512).contains(range.length) else { return nil }
            let key = slice(start, pos)
            guard key != "*", !key.contains(where: { $0.isWhitespace || "\\{}%#$\"".contains($0) }) else {
                return nil
            }
            space()
            guard current == 44 || current == close else { return nil }
            var fields: [String: String] = [:]
            while current == 44 {
                pos += 1
                space()
                if current == close { break }
                let name = identifier()
                space()
                guard !name.isEmpty, current == 61,
                    let content = value(Self.fields.contains(name))
                else { return nil }
                if !content.isEmpty { fields[name] = content }
            }
            guard current == close else { return nil }
            pos += 1
            let title = BibTeX.display(fields["title"] ?? "")
            let authors = BibTeX.names(fields["author"] ?? fields["editor"] ?? "")
            let year = BibTeX.display(fields["year"] ?? String((fields["date"] ?? "").prefix(4)))
            let credit = Credit(authors: authors, year: year)
            let label = TeXReferences.Label(
                key: key, kind: kind.capitalized, detail: title, body: authors + " " + year,
                line: location(start), range: range, citation: true)
            return Entry(label: label, credit: credit)
        }

        mutating func scan() -> [Entry] {
            var results = [Entry]()
            while pos < units.count {
                if current == 64 {
                    if let item = entry() { results.append(item) }
                } else if current == 37 {
                    space()
                } else {
                    pos += 1
                }
            }
            return results
        }
    }

    /// Split only top-level "and" and commas. Braces protect corporate
    /// authors and names such as {Research and Development Group}.
    private static func names(_ raw: String) -> String {
        guard !raw.isEmpty else { return "" }
        let words = raw.split(whereSeparator: \.isWhitespace)
        var depth = 0
        var names = [String]()
        var pieces = [String]()
        var part = ""
        func finish() {
            if !part.isEmpty { pieces.append(part) }
            if pieces.count == 2 { pieces.swapAt(0, 1) }
            if pieces.count == 3 { pieces = [pieces[2], pieces[0], pieces[1]] }
            let name = display(pieces.joined(separator: " "))
            if !name.isEmpty { names.append(name) }
            part = ""
            pieces.removeAll(keepingCapacity: true)
        }
        for word in words {
            if depth == 0 && (word == "and" || word.count == 3 && word.lowercased() == "and") {
                finish()
                continue
            }
            if !part.isEmpty { part.append(" ") }
            for c in word {
                if c == "{" { depth += 1 }
                if c == "}" { depth = max(0, depth - 1) }
                if c == "," && depth == 0 {
                    pieces.append(part)
                    part = ""
                } else {
                    part.append(c)
                }
            }
        }
        finish()
        return names.joined(separator: ", ")
    }

    private static let accents = [
        "'": "\u{301}", "\"": "\u{308}", String(UnicodeScalar(96)): "\u{300}", "^": "\u{302}",
        "~": "\u{303}", "=": "\u{304}", ".": "\u{307}", "c": "\u{327}", "v": "\u{30c}",
        "u": "\u{306}", "H": "\u{30b}", "r": "\u{30a}", "k": "\u{328}", "d": "\u{323}",
    ]
    private static let symbols = [
        "ss": "ß", "o": "ø", "O": "Ø", "aa": "å", "AA": "Å", "ae": "æ", "AE": "Æ", "oe": "œ", "OE": "Œ",
        "l": "ł", "L": "Ł", "i": "i", "j": "j", "TeX": "TeX", "LaTeX": "LaTeX", "BibTeX": "BibTeX",
        "textendash": "–", "textemdash": "—", "ldots": "…", "dots": "…", "textasciitilde": "~",
        "&": "&", "%": "%", "#": "#", "_": "_", "$": "$", "{": "{", "}": "}", ",": " ", " ": " ",
    ]

    /// Decode common TeX accents and presentation commands for display
    /// and matching. The original BibTeX source is never modified.
    private static func display(_ input: String) -> String {
        if input.utf8.allSatisfy({ $0 > 31 && ![36, 92, 123, 125, 126].contains($0) }) { return input }
        let chars = Array(input)
        var result = ""
        var accent: String?
        var i = 0
        while i < chars.count {
            let c = chars[i]
            i += 1
            if c == "{" || c == "}" || c == "$" { continue }
            if c.isWhitespace || c == "~" {
                if accent == nil, !result.isEmpty, result.last != " " { result.append(" ") }
                continue
            }
            if c == "\\" && i < chars.count {
                let start = i
                if chars[i].isASCII && chars[i].isLetter {
                    while i < chars.count && chars[i].isASCII && chars[i].isLetter { i += 1 }
                } else {
                    i += 1
                }
                let command = String(chars[start..<i])
                if let marker = accents[command] {
                    accent = marker
                    continue
                }
                if let replacement = symbols[command] {
                    result += replacement
                } else if i < chars.count && chars[i] == "{" {
                    continue
                } else {
                    result += command
                }
            } else {
                result.append(c)
            }
            if let marker = accent {
                result += marker
                accent = nil
            }
        }
        return result.trimmingCharacters(in: .whitespacesAndNewlines).precomposedStringWithCanonicalMapping
    }
}
