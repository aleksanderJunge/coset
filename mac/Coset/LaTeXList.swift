import Foundation

/// A Return edit is planned against one immutable copy of the visible source.
/// Never expand on a prose continuation line, inside another environment,
/// in a literal example, or while editing an optional label.
enum LaTeXList {
    static let names: Set<String> = ["itemize", "enumerate", "description"]
    static func marker(_ name: String) -> String { name == "description" ? "\\item[] " : "\\item " }

    struct Insertion {
        let edit: SourceEdit
        let caret: Int
        var fields: [Int] = []
    }

    static func insertion(
        in source: String, at caret: Int, indent: String, newline: String, cached: TeXReferences? = nil
    ) -> Insertion? {
        let text = source as NSString
        guard caret > 0, caret <= text.length else { return nil }
        var start = 0
        var next = 0
        var end = 0
        text.getLineStart(&start, end: &next, contentsEnd: &end, for: NSRange(location: caret, length: 0))
        guard caret <= end else { return nil }
        func part(_ a: Int, _ b: Int) -> String {
            text.substring(with: NSRange(location: a, length: b - a))
        }
        let prior = part(start, caret)
        let margin = String(prior.prefix { $0 == " " || $0 == "\t" })
        let prefix = prior.dropFirst(margin.count)
        guard prefix.hasPrefix("\\item") || prefix.hasPrefix("\\begin") else { return nil }
        let doc = cached.flatMap { $0.text.sameSource(as: source) ? $0 : nil } ?? TeXReferences(source)
        let command = start + margin.utf16.count
        let tail = part(caret, end)
        let following = tail.drop(while: { $0 == " " || $0 == "\t" })
        let skip = tail.utf16.count - following.utf16.count
        let lineBreak = end < next ? part(end, next) : newline

        func appendItem(_ name: String, first: Bool) -> Insertion {
            let item = lineBreak + margin + (first ? indent : "") + marker(name)
            let after = caret + item.utf16.count
            let splitEnd = following.hasPrefix("\\end{\(name)}") ? lineBreak + margin : ""
            let fields = name == "description" ? [after - 2, after] : []
            return Insertion(
                edit: SourceEdit(NSRange(location: caret, length: skip), item + splitEnd),
                caret: fields.first ?? after, fields: fields)
        }

        if prefix.hasPrefix("\\begin") {
            guard let env = doc.environments.first(where: { $0.start == command }), env.opening,
                names.contains(env.name), following.isEmpty || following.hasPrefix("\\end{\(env.name)}"),
                let brace = prefix.firstIndex(of: "}"),
                let options = afterOption(prefix[prefix.index(after: brace)...]), options.isEmpty
            else { return nil }
            return appendItem(env.name, first: true)
        }

        guard let item = doc.listItems.first(where: { $0.start == command }),
            !doc.ignored.contains(where: {
                $0.location < caret
                    && (NSMaxRange($0) > caret
                        || NSMaxRange($0) == caret && text.character(at: $0.location) == 37)
            })
        else { return nil }
        // A newly inserted description puts the caret *inside* the
        // empty brackets. A second Return should leave this list too.
        let term =
            item.name == "description" && prefix.hasPrefix("\\item[")
            && tail.first == "]" && !prefix.contains("]")
        let emptyField = term && prefix == "\\item[" && tail.trimmingCharacters(in: .whitespaces) == "]"
        if term && (!emptyField || item.first) {
            let gap = tail.dropFirst().prefix(while: { $0 == " " || $0 == "\t" })
            let after = caret + 1
            return Insertion(
                edit: SourceEdit(at: after, gap.isEmpty ? " " : ""),
                caret: after + max(1, gap.utf16.count))
        }
        let raw = prefix.dropFirst(5).trimmingCharacters(in: .whitespaces)
        guard let body = afterOption(emptyField ? Substring() : prefix.dropFirst(5)) else { return nil }
        if body.isEmpty {
            // A second Return after the last item removes just its empty
            // marker and steps over the existing closer. Keep its bytes
            // (including trailing comments) and the next paragraph intact.
            guard (raw.isEmpty || raw == "[]") && following.isEmpty || emptyField, !item.first,
                next < text.length
            else {
                return nil
            }
            var close = 0
            text.getLineStart(nil, end: nil, contentsEnd: &close, for: NSRange(location: next, length: 0))
            let line = part(next, close)
            let closing = line.drop(while: { $0 == " " || $0 == "\t" })
            let token = "\\end{\(item.name)}"
            let rest = closing.dropFirst(token.count).drop(while: { $0 == " " || $0 == "\t" })
            guard closing.hasPrefix(token), rest.isEmpty || rest.first == "%",
                doc.environments.contains(where: {
                    !$0.opening && $0.name == item.name && $0.start == close - closing.utf16.count
                })
            else { return nil }
            return Insertion(
                edit: SourceEdit(NSRange(location: start, length: next - start), ""),
                caret: start + line.utf16.count - closing.utf16.count + token.utf16.count)
        }

        // Splitting at whitespace is useful. Splitting a word, a group,
        // an unfinished formula or an inline literal is almost always a typo.
        guard
            following.isEmpty || skip > 0 || prior.last?.isWhitespace == true
                || following.hasPrefix("\\end{\(item.name)}"),
            balanced(body)
        else { return nil }
        return appendItem(item.name, first: false)
    }

    private static func afterOption(_ raw: Substring) -> Substring? {
        let rest = raw.drop(while: { $0 == " " || $0 == "\t" })
        guard rest.first == "[" else { return rest }
        var braces = 0
        var escaped = false
        for i in rest.indices {
            let c = rest[i]
            if escaped {
                escaped = false
                continue
            }
            if c == "\\" { escaped = true }
            if c == "{" { braces += 1 }
            if c == "}" { braces -= 1 }
            if c == "]", braces == 0 { return rest[rest.index(after: i)...].drop(while: \.isWhitespace) }
        }
        return nil
    }

    private static func balanced(_ body: Substring) -> Bool {
        guard !body.contains("\\begin"), !body.contains("\\end"), !body.contains("\\item"),
            !body.contains("\\verb"), !body.contains("\\Verb"), !body.contains("\\lstinline")
        else { return false }
        var braces = 0
        var math = 0
        var escaped = false
        var dollars = false
        for c in body {
            if escaped {
                if c == "(" || c == "[" { math += 1 }
                if c == ")" || c == "]" { math -= 1 }
                escaped = false
            } else {
                if c == "\\" { escaped = true }
                if c == "{" { braces += 1 }
                if c == "}" { braces -= 1 }
                if c == "$" { dollars.toggle() }
            }
        }
        return braces == 0 && math == 0 && !escaped && !dollars
    }
}
