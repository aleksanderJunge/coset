import Foundation

/// A surround operation edits the two boundaries of a passage. The middle
/// remains live while a writer is typing a replacement or environment name.
enum VimSurround {
    struct Edges: Equatable {
        var left: NSRange
        var right: NSRange
        init(_ left: NSRange, _ right: NSRange) {
            self.left = left
            self.right = right
        }
        init(wrapping range: NSRange) {
            left = NSRange(location: range.location, length: 0)
            right = NSRange(location: NSMaxRange(range), length: 0)
        }
        var inside: NSRange { NSRange(location: NSMaxRange(left), length: right.location - NSMaxRange(left)) }
        func trimmed(in b: VimText) -> Edges {
            var a = NSMaxRange(left)
            var z = right.location
            while a < z && b.kind(a) == 0 { a = b.next(a) }
            while z > a && b.kind(b.previous(z)) == 0 { z = b.previous(z) }
            return Edges(
                NSRange(location: left.location, length: a - left.location),
                NSRange(location: z, length: NSMaxRange(right) - z))
        }
    }
    struct Wrapper: Equatable {
        let left: String
        let right: String
        init(_ left: String, _ right: String) {
            self.left = left
            self.right = right
        }
        /// Kana's numbered fields are literal substitutions. Answers are never
        /// interpreted as template syntax, regular expressions or commands.
        func expansion(_ answers: [UInt8: String]) -> (wrapper: Wrapper, field: (number: UInt8, label: String)?)? {
            var question: (number: UInt8, label: String)?
            func expand(_ text: String) -> String? {
                var out = ""
                var rest = text[...]
                while let c = rest.popFirst() {
                    guard let number = c.asciiValue, (1...7).contains(number) else {
                        out.append(c)
                        continue
                    }
                    guard let end = rest.firstIndex(of: c) else { return nil }
                    let label = String(rest[..<end])
                    if label.unicodeScalars.contains(where: { $0.value < 8 }) { return nil }
                    rest = rest[rest.index(after: end)...]
                    if let answer = answers[number] {
                        out += answer
                    } else if question == nil {
                        question = (number, label.isEmpty ? "Value " : label)
                    }
                }
                return out
            }
            guard let a = expand(left), let z = expand(right) else { return nil }
            return (Wrapper(a, z), question)
        }
        static let empty = Wrapper("", "")
    }
    enum Style: Equatable { case inline, lines, indented }
    enum Prompt {
        case tag, environment, command, function, paddedFunction
        var label: String {
            switch self {
            case .tag: return "<"
            case .environment: return "\\begin{"
            case .command: return "\\"
            case .function, .paddedFunction: return "function "
            }
        }
        func wrapper(_ input: String) -> Wrapper? {
            let name = input.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty else { return nil }
            switch self {
            case .tag:
                let tag = name.split(whereSeparator: \.isWhitespace).first.map(String.init) ?? ""
                guard !name.contains("<"), !name.contains(">"),
                    tag.range(of: #"^[A-Za-z_:][A-Za-z0-9_:.-]*$"#, options: .regularExpression) != nil
                else { return nil }
                return Wrapper("<" + name + ">", "</" + tag + ">")
            case .environment:
                // Accept "proof", "proof[Sketch]" and Kana's "tabular}{lc".
                let base = String(name.prefix { !"}[{".contains($0) })
                guard base.range(of: #"^[\p{L}@][\p{L}\d@*_.:-]*$"#, options: .regularExpression) != nil else {
                    return nil
                }
                var args = String(name.dropFirst(base.count))
                if args.first == "}" { args.removeFirst() }
                guard args.isEmpty || args.first == "[" || args.first == "{" else { return nil }
                var depth = 0
                for c in args {
                    if c == "{" { depth += 1 }
                    if c == "}" { depth -= 1 }
                    if depth < 0 { return nil }
                }
                args += String(repeating: "}", count: depth)
                return Wrapper("\\begin{" + base + "}" + args, "\\end{" + base + "}")
            case .command:
                let symbol = String(name.drop(while: { $0 == "\\" }))
                guard symbol.range(of: #"^[A-Za-z@]+\*?$"#, options: .regularExpression) != nil else { return nil }
                return Wrapper("\\" + symbol + "{", "}")
            case .function, .paddedFunction:
                let fn = String(name.dropLast(name.last == "(" ? 1 : 0))
                guard !fn.isEmpty else { return nil }
                return self == .function ? Wrapper(fn + "(", ")") : Wrapper(fn + "( ", " )")
            }
        }
    }
    static func prompt(_ key: String) -> Prompt? {
        switch key {
        case "<", "t", "T", ",", "<C-t>": return .tag
        case "l", "\\": return .environment
        case "c": return .command
        case "f": return .function
        case "F": return .paddedFunction
        default: return nil
        }
    }
    static func wrapper(_ key: String) -> Wrapper? {
        switch key {
        case "b", ")": return Wrapper("(", ")")
        case "B", "}": return Wrapper("{", "}")
        case "r", "]": return Wrapper("[", "]")
        case "a", ">": return Wrapper("<", ">")
        case "(": return Wrapper("( ", " )")
        case "[": return Wrapper("[ ", " ]")
        case "{": return Wrapper("{ ", " }")
        case "<C-]>": return Wrapper("{", "}")
        case "p": return Wrapper("\n", "\n\n")
        case " ": return .empty
        default:
            guard key.count == 1, let c = key.first, !c.isLetter, !c.isWhitespace else { return nil }
            return Wrapper(key, key)
        }
    }
    private static let tags = try! NSRegularExpression(
        pattern: #"<!--[\s\S]*?-->|<(/?)([A-Za-z_:][A-Za-z0-9_:.-]*)(?=\s|/?>)(?:[^"'<>\x00]|"[^"]*"|'[^']*')*>"#)
    static func tag(in b: VimText, at n: Int, count: Int) -> Edges? {
        var stack = [(String, NSRange)]()
        var level = count
        var found: Edges?
        tags.enumerateMatches(in: b.text as String, range: NSRange(location: 0, length: b.length)) {
            match, _, stop in
            guard let match, match.range(at: 2).location != NSNotFound else { return }
            let name = b.text.substring(with: match.range(at: 2))
            if match.range(at: 1).length > 0 {
                guard let last = stack.last, last.0 == name else { return }
                stack.removeLast()
                if last.1.location <= n && NSMaxRange(match.range) > n {
                    level -= 1
                    if level == 0 {
                        found = Edges(last.1, match.range)
                        stop.pointee = true
                    }
                }
            } else if b.text.character(at: NSMaxRange(match.range) - 2) != 47 {
                stack.append((name, match.range))
            }
        }
        return found
    }
    static func customTarget(_ pair: Wrapper, in b: VimText, at n: Int, count: Int, pairs: TeXPairs? = nil)
        -> Edges?
    {
        guard !pair.left.isEmpty, !pair.right.isEmpty else { return nil }
        // A registered TeX command can itself contain arbitrarily many
        // nested groups, all ending with the same closing brace.
        if pair.left.hasSuffix("{"), pair.right == "}" {
            let index = pairs ?? TeXPairs(b.text as String)
            let prefix = pair.left.utf16.count
            var candidate: Edges?
            var scan = 0
            let limit = min(b.length, n + prefix)
            while scan < limit {
                let found = b.text.range(
                    of: pair.left, options: .literal, range: NSRange(location: scan, length: limit - scan))
                guard found.location != NSNotFound, found.location <= n else { break }
                scan = NSMaxRange(found)
                if let hit = index.match(at: scan - 1), hit.kind == .brace, hit.open.location == scan - 1,
                    NSMaxRange(hit.close) > n
                {
                    candidate = Edges(found, hit.close)
                }
            }
            guard let candidate else { return nil }
            if count == 1 { return candidate }
            let outer = index.enclosing(
                .brace, at: candidate.left.location, count: count - 1,
                matching: { token in
                    let end = NSMaxRange(token.open)
                    return end >= prefix && b.slice(end - prefix, end) == pair.left
                })
            return outer.map { Edges(NSRange(location: NSMaxRange($0.open) - prefix, length: prefix), $0.close) }
        }
        var stack = [NSRange]()
        var level = count
        var start = 0
        var lhs = NSRange(location: -1, length: 0)
        var rhs = lhs
        while start < b.length {
            let search = NSRange(location: start, length: b.length - start)
            if lhs.location < start { lhs = b.text.range(of: pair.left, options: .literal, range: search) }
            if rhs.location < start { rhs = b.text.range(of: pair.right, options: .literal, range: search) }
            if lhs.location == NSNotFound && rhs.location == NSNotFound { break }
            if rhs.location < lhs.location || rhs.location == lhs.location && !stack.isEmpty {
                start = NSMaxRange(rhs)
                if let left = stack.popLast(), left.location <= n, start > n {
                    level -= 1
                    if level == 0 { return Edges(left, rhs) }
                }
            } else {
                stack.append(lhs)
                start = NSMaxRange(lhs)
            }
        }
        return nil
    }
    static func target(_ key: String, in b: VimText, pairs: TeXPairs, at n: Int, count: Int) -> Edges? {
        if key == "t" || key == "T" { return tag(in: b, at: n, count: count) }
        if ["w", "W", "s", "p"].contains(key) {
            return b.object(key, at: n, around: false, count: count, pairs: pairs).map(Edges.init(wrapping:))
        }
        if ["l", "\\", "e", "E"].contains(key) {
            guard let pair = pairs.enclosing(.environment, at: n, count: count) else { return nil }
            return Edges(pair.open, pair.close)
        }
        if key == "c" || key == "f" {
            let kind: TeXPairs.Kind = key == "c" ? .brace : .round
            func prefix(_ pair: TeXPairs.Pair) -> Int? {
                var i = pair.open.location
                if key == "c" {
                    if i > 0 && b.text.character(at: i - 1) == 42 { i -= 1 }
                    let end = i
                    while i > 0 {
                        let c = b.text.character(at: i - 1)
                        if !(65...90).contains(c) && !(97...122).contains(c) && c != 64 { break }
                        i -= 1
                    }
                    guard i < end, i > 0, b.text.character(at: i - 1) == 92 else { return nil }
                    return i - 1
                }
                while i > 0 {
                    let before = b.previous(i)
                    guard let c = b.character(before).first, c.isLetter || c.isNumber || "_.:".contains(c) else {
                        break
                    }
                    i = before
                }
                guard i < pair.open.location, let c = b.character(i).first, c.isLetter || c == "_" else {
                    return nil
                }
                return i
            }
            // After adding a wrapper the cursor is on the function name or
            // backslash, just before the pair's opening brace.
            var at = n
            if let next = pairs.jump(at: n, before: b.end(b.row(n))), next.kind == kind, next.open.location > n,
                let first = prefix(next), first <= n
            {
                at = next.open.location
            }
            guard let pair = pairs.enclosing(kind, at: at, count: count, matching: { prefix($0) != nil }),
                let start = prefix(pair)
            else { return nil }
            return Edges(NSRange(location: start, length: NSMaxRange(pair.open) - start), pair.close)
        }
        let delimiters: [String: TeXPairs.Kind] = [
            "(": .round, ")": .round, "b": .round, "[": .square, "]": .square, "r": .square,
            "{": .brace, "}": .brace, "B": .brace, "<": .chevron, ">": .chevron, "a": .chevron,
        ]
        let edges: Edges
        if let kind = delimiters[key] {
            guard let pair = pairs.enclosing(kind, at: n, count: count) else { return nil }
            edges = Edges(pair.open, pair.close)
        } else if key == "$", let math = pairs.enclosing(.doubleDollar, at: n, count: count) {
            edges = Edges(math.open, math.close)
        } else if let range = b.object(key, at: n, around: true, count: count, pairs: pairs), range.length >= 2 {
            edges = Edges(
                NSRange(location: range.location, length: 1), NSRange(location: NSMaxRange(range) - 1, length: 1))
        } else if key.count == 1, let c = key.first, !c.isLetter, !c.isNumber, !c.isWhitespace,
            !["$", "'", "\"", "`"].contains(key)
        {
            return customTarget(Wrapper(key, key), in: b, at: n, count: count)
        } else {
            return nil
        }
        return ["(", "[", "{", "<"].contains(key) ? edges.trimmed(in: b) : edges
    }

    /// When both delimiters occupy their own lines, remove those lines as a
    /// unit. Unindent one step only if every nonblank line has that prefix.
    private static func removeBlock(_ edges: Edges, in b: VimText, indent: String) -> [SourceEdit]? {
        let first = b.row(edges.left.location)
        let last = b.row(edges.right.location)
        guard first + 1 < last, edges.left.location == b.first(first), NSMaxRange(edges.left) == b.end(first),
            edges.right.location == b.first(last), NSMaxRange(edges.right) == b.end(last),
            b.indent(first) == b.indent(last)
        else { return nil }
        let base = b.indent(first)
        let body = (first + 1)..<last
        let removeStep = body.allSatisfy { b.first($0) == b.end($0) || b.indent($0).hasPrefix(base + indent) }
        let prefix = base + (removeStep ? indent : "")
        guard b.indent(first + 1).hasPrefix(prefix) else { return nil }
        let content = b.begin(first + 1) + prefix.utf16.count
        var edits = [SourceEdit(NSRange(location: edges.left.location, length: content - edges.left.location), "")]
        if removeStep {
            for line in body.dropFirst() where b.indent(line).hasPrefix(prefix) {
                edits.append(
                    SourceEdit(NSRange(location: b.begin(line) + base.utf16.count, length: indent.utf16.count), ""))
            }
        }
        let end = b.end(last - 1)
        edits.append(SourceEdit(NSRange(location: end, length: NSMaxRange(edges.right) - end), ""))
        return edits
    }
    static func plan(
        _ edges: Edges, wrapper: Wrapper, style: Style, extraSpace: Bool, in b: VimText, indent: String
    )
        -> (edits: [SourceEdit], inside: Int)
    {
        let a = edges.left.location
        if wrapper == .empty, style == .inline, let removal = removeBlock(edges, in: b, indent: indent) {
            return (removal, a)
        }
        var before = wrapper.left
        var after = wrapper.right
        var middle = [SourceEdit]()
        if style != .inline {
            let first = b.row(NSMaxRange(edges.left))
            let last = b.row(max(NSMaxRange(edges.left), edges.right.location - 1))
            let base = b.indent(first)
            let unit = style == .indented ? indent : ""
            before = before.trimmingCharacters(in: .whitespaces) + b.newline + base + unit
            after = b.newline + base + after.trimmingCharacters(in: .whitespaces)
            if !unit.isEmpty && first < last {
                for line in (first + 1)...last where b.begin(line) < b.end(line) {
                    middle.append(SourceEdit(at: b.begin(line), unit))
                }
            }
        } else if extraSpace {
            before += " "
            after = " " + after
        }
        return (
            [SourceEdit(edges.left, before)] + middle + [SourceEdit(edges.right, after)], a + before.utf16.count
        )
    }
}

/// Normal, Visual and Insert all use the same small input grammar. Keep it
/// independent of key codes so mappings and dot-repeat take the same path.
extension VimSurround {
    struct Input {
        enum Action {
            case more
            case target(String, Int, Wrapper?)
            case wrap(Wrapper)
            case cancel
        }
        var style: Style = .inline
        var takingTarget = false
        var amount = 1
        var fromInsert = false
        var extraSpace = false
        private var prompt: Prompt?
        private var custom: Wrapper?
        private var answers = [UInt8: String]()
        private var field: (number: UInt8, label: String)?
        var hint: String? { prompt?.label ?? field?.label }
        private(set) var entered = ""
        private var digits = ""
        private var spelling = ""
        init(style: Style = .inline, target: Bool = false, amount: Int = 1, inserting: Bool = false) {
            self.style = style
            self.takingTarget = target
            self.amount = amount
            self.fromInsert = inserting
        }
        mutating func read(_ key: String, templates: [String: Wrapper]) -> Action {
            if hint != nil {
                if key == "<CR>" || (prompt == .tag && key == ">") {
                    if let field, let custom {
                        answers[field.number] = entered
                        entered = ""
                        return fill(custom)
                    }
                    guard let wrapper = prompt?.wrapper(entered) else { return .cancel }
                    return .wrap(wrapper)
                }
                switch key {
                case "<BS>", "<C-h>":
                    if entered.isEmpty { return .cancel }
                    entered.removeLast()
                case "<C-u>": entered = ""
                case "<C-w>":
                    while entered.last?.isWhitespace == true { entered.removeLast() }
                    while let c = entered.last, !c.isWhitespace { entered.removeLast() }
                default:
                    if key.count == 1, entered.utf8.count + key.utf8.count <= 1024 { entered += key }
                }
                return .more
            }
            if spelling.isEmpty {
                if takingTarget, key.count == 1, let c = key.first, c.isASCII, c.isNumber,
                    key != "0" || !digits.isEmpty
                {
                    if digits.count == 4 { return .cancel }
                    digits += key
                    return .more
                }
                if fromInsert && (key == "<C-s>" || key == "<CR>") {
                    style = .indented
                    return .more
                }
                if key == " " && !extraSpace && !takingTarget {
                    extraSpace = true
                    return .more
                }
            }
            spelling += key
            let name = spelling
            let custom = templates[name]
            if custom == nil && templates.keys.contains(where: { $0.hasPrefix(name) }) { return .more }
            spelling = ""
            if let custom { return fill(custom) }
            if takingTarget {
                takingTarget = false
                return .target(name, min(9999, amount * (Int(digits) ?? 1)), nil)
            }
            if ["<C-t>", "<C-]>"].contains(name) { style = .indented }
            if let ask = VimSurround.prompt(name) {
                prompt = ask
                return .more
            }
            guard let wrapper = VimSurround.wrapper(name) else { return .cancel }
            return .wrap(wrapper)
        }

        private mutating func fill(_ template: Wrapper) -> Action {
            guard let result = template.expansion(answers) else { return .cancel }
            if let pending = result.field {
                custom = template
                field = pending
                return .more
            }
            field = nil
            custom = nil
            answers.removeAll()
            if takingTarget {
                takingTarget = false
                return .target("", min(9999, amount * (Int(digits) ?? 1)), result.wrapper)
            }
            return .wrap(result.wrapper)
        }
    }

    /// Pin only the two delimiters, never the text between them. Resolve both
    /// after the prompt and cancel if either delimiter has been edited.
    struct Passage {
        let file: String
        let left: AnchorPair
        let right: AnchorPair
        let expected: Wrapper
        init?(_ edges: Edges, in b: VimText, file: String, replica: SourcePositions) {
            guard NSMaxRange(edges.left) <= edges.right.location, NSMaxRange(edges.right) <= b.length,
                let a = replica.anchor(file, NSRange(location: edges.left.location, length: 0)),
                let z = replica.anchor(file, NSRange(location: edges.right.location, length: 0))
            else { return nil }
            self.file = file
            left = a
            right = z
            expected = Wrapper(b.text.substring(with: edges.left), b.text.substring(with: edges.right))
        }
        func resolve(in b: VimText, file: String, replica: SourcePositions) -> Edges? {
            guard file == self.file, let a = replica.resolve(file, left)?.location,
                let z = replica.resolve(file, right)?.location
            else { return nil }
            let edges = Edges(
                NSRange(location: a, length: expected.left.utf16.count),
                NSRange(location: z, length: expected.right.utf16.count))
            guard NSMaxRange(edges.left) <= z, NSMaxRange(edges.right) <= b.length,
                expected.left.isEmpty || replica.anchor(file, NSRange(location: a, length: 0)) == left,
                expected.right.isEmpty || replica.anchor(file, NSRange(location: z, length: 0)) == right,
                b.text.substring(with: edges.left).utf8.elementsEqual(expected.left.utf8),
                b.text.substring(with: edges.right).utf8.elementsEqual(expected.right.utf8)
            else { return nil }
            return edges
        }
    }
}
