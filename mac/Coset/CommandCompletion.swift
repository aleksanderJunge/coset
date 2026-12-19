import Foundation

/// A single literal command or environment name under the insertion point.
/// Parsing the immediate prefix is cheap enough for the native typing gate.
/// The background source index decides whether the command is active.
struct CommandSlot: Equatable {
    enum Kind { case command, begin, end }
    let kind: Kind
    let start: Int
    let token: NSRange
    let fragment: String
    let query: String
    let hasBrace: Bool
    var prefix = ""
    var newline = "\n"
    var buildBlock = false
    var parent: String?
    var matched = false
    var inPicture = false
    var inAxis = false
    var beforeSpace = false

    static func parse(_ text: NSString, at pos: Int, automatic: Bool) -> Self? {
        guard pos > 0, pos <= text.length else { return nil }
        var a = pos
        let minIndex = max(0, pos - 128)
        while a > minIndex && EnvironmentLink.character(text.character(at: a - 1)) { a -= 1 }
        guard a > 0 else { return nil }
        let separator = text.character(at: a - 1)
        let kind: Kind
        let start: Int
        let query = text.substring(with: NSRange(location: a, length: pos - a))
        if separator == 92 {
            guard !automatic || pos - a >= 2, query.utf16.allSatisfy({ TeXReferences.letter($0) || $0 == 42 })
            else { return nil }
            kind = .command
            start = a - 1
        } else if separator == 123 {
            var j = a - 1
            while j > 0 && a - j < 128 && [9, 10, 13, 32].contains(text.character(at: j - 1)) { j -= 1 }
            if j >= 6 && text.substring(with: NSRange(location: j - 6, length: 6)) == "\\begin" {
                start = j - 6
                kind = .begin
            } else if j >= 4 && text.substring(with: NSRange(location: j - 4, length: 4)) == "\\end" {
                start = j - 4
                kind = .end
            } else {
                return nil
            }
        } else {
            return nil
        }
        var p = start
        while p > 0 && text.character(at: p - 1) == 92 { p -= 1 }
        guard (start - p) % 2 == 0 else { return nil }
        var end = pos
        while end < text.length && end - a < 128 {
            let unit = text.character(at: end)
            if kind == .command {
                if !TeXReferences.letter(unit) && unit != 42 { break }
            } else if !EnvironmentLink.character(unit) {
                break
            }
            end += 1
        }
        let hasBrace: Bool
        if kind == .command {
            var q = end
            while q < text.length && [9, 32].contains(text.character(at: q)) { q += 1 }
            hasBrace = q < text.length && [91, 123].contains(text.character(at: q))
        } else {
            hasBrace = end < text.length && text.character(at: end) == 125
            if !hasBrace {
                // In the middle of prose only consume the typed prefix.
                guard end == pos, end == text.length || [9, 10, 13, 32, 37].contains(text.character(at: end)) else {
                    return nil
                }
            }
        }
        let token = NSRange(location: a, length: end - a)
        return Self(
            kind: kind, start: start, token: token, fragment: text.substring(with: token), query: query,
            hasBrace: hasBrace)
    }

    static func find(_ doc: TeXReferences, at pos: Int, automatic: Bool) -> Self? {
        let text = doc.text as NSString
        guard var slot = parse(text, at: pos, automatic: automatic),
            !doc.ignored.contains(where: { NSLocationInRange(slot.start, $0) })
        else { return nil }

        // If a line contains anything but this new opening, leave the rest
        // alone. A later unpaired closing token also prevents a second end.
        var stack = [String]()
        var nested = [String]()
        var next: String?
        for event in doc.environments {
            if event.start < slot.start {
                if event.opening {
                    stack.append(event.name)
                } else if stack.last == event.name {
                    stack.removeLast()
                } else {
                    stack.removeAll()
                }
            } else if slot.kind == .command {
                break
            } else if event.start > slot.start {
                if event.opening {
                    nested.append(event.name)
                } else if nested.isEmpty {
                    next = event.name
                    break
                } else if nested.popLast() != event.name {
                    next = ""
                    break
                }
            }
        }
        slot.inAxis = stack.contains(where: TeXDeclarations.axes.contains)
        slot.inPicture = slot.inAxis || stack.contains("tikzpicture")
        if slot.kind == .command {
            slot.parent = stack.last
            let end = NSMaxRange(slot.token)
            slot.beforeSpace = end < text.length && [9, 32].contains(text.character(at: end))
            return slot
        }
        slot.parent = stack.last
        if slot.kind == .end { return slot.parent == nil ? nil : slot }
        slot.matched = slot.hasBrace && next == slot.fragment
        let line = text.lineRange(for: NSRange(location: slot.start, length: 0))
        let after = NSMaxRange(slot.token) + (slot.hasBrace ? 1 : 0)
        guard after <= NSMaxRange(line), !slot.matched, next == nil || next == slot.parent else { return slot }
        let left = text.substring(with: NSRange(location: line.location, length: slot.start - line.location))
        let right = text.substring(with: NSRange(location: after, length: NSMaxRange(line) - after))
        guard left.utf8.allSatisfy({ $0 == 32 || $0 == 9 }),
            right.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else { return slot }
        slot.prefix = left
        if right.hasSuffix("\r\n")
            || (right.isEmpty && line.location >= 2
                && text.substring(with: NSRange(location: line.location - 2, length: 2)) == "\r\n")
        {
            slot.newline = "\r\n"
        }
        slot.buildBlock = true
        return slot
    }

    func choices(_ catalog: CommandCatalog) -> [CommandChoice] {
        if kind == .end, let parent {
            guard parent.lowercased().hasPrefix(query.lowercased()) else { return [] }
            return [
                catalog.lookup(parent, environment: true)
                    ?? CommandChoice(
                        name: parent, environment: true, arguments: nil, title: "", origin: "Opening in this file",
                        line: 0)
            ]
        }
        return catalog.search(query, environment: kind == .begin)
            .filter { choice in
                if choice.origin == "tikz.code.tex", TeXDeclarations.pictureCommands.contains(choice.name) {
                    return inPicture
                }
                if choice.origin == "pgfplots.code.tex" {
                    if TeXDeclarations.axisCommands.contains(choice.name) { return inAxis }
                    if TeXDeclarations.axes.contains(choice.name) { return inPicture }
                }
                return true
            }
    }

    struct Expansion {
        let edit: SourceEdit
        let caret: Int
        var fields: [Int] = []
        var handoff = false
    }

    func expansion(_ item: CommandChoice, indent: String) -> Expansion {
        let n = item.name.utf16.count
        let afterName = token.location + n
        if kind == .command {
            if item.name == "item", !hasBrace, !beforeSpace, let parent, LaTeXList.names.contains(parent) {
                let marker = String(LaTeXList.marker(parent).dropFirst())
                let after = token.location + marker.utf16.count
                let fields = parent == "description" ? [after - 2, after] : []
                return Expansion(edit: SourceEdit(token, marker), caret: fields.first ?? after, fields: fields)
            }
            let count = hasBrace ? 0 : item.fieldCount
            let fields = (0..<count).map { afterName + 2 * $0 + 1 }
            let text = item.name + String(repeating: "{}", count: count)
            return Expansion(
                edit: SourceEdit(token, text), caret: fields.first ?? afterName,
                fields: count > 1 ? fields + [afterName + 2 * count] : [],
                handoff: count > 0
                    && (["begin", "end"].contains(item.name) || TeXReferences.commands.contains(item.name)
                        || ParameterChoice.supports(item.name))
            )
        }
        if kind == .end || !buildBlock {
            // An existing closing brace must stay out of the replacement
            // range so linked name editing can update its verified mate.
            return Expansion(edit: SourceEdit(token, item.name + (hasBrace ? "" : "}")), caret: afterName + 1)
        }
        let tokenAndBrace = NSRange(location: token.location, length: token.length + (hasBrace ? 1 : 0))
        let marker = LaTeXList.names.contains(item.name) ? LaTeXList.marker(item.name) : ""
        let body = prefix + (item.name == "document" ? "" : indent) + marker
        let arguments = String(repeating: "{}", count: item.fieldCount)
        let opening = item.name + "}"
        let content = opening + arguments + newline + body
        let insertion = content + newline + prefix + "\\end{" + item.name + "}"
        let bodyCaret = token.location + content.utf16.count
        var positions = (0..<(arguments.utf16.count / 2)).map { afterName + 2 + 2 * $0 }
        if item.name == "description" { positions.append(bodyCaret - 2) }
        return Expansion(
            edit: SourceEdit(tokenAndBrace, insertion), caret: positions.first ?? bodyCaret,
            fields: positions.isEmpty ? [] : positions + [bodyCaret])
    }
}

/// Fields are private ranges over real, empty TeX groups. Updating a
/// collaborator's source or leaving Insert ends the local navigation.
struct CompletionFields {
    private var ranges: [NSRange]
    private var index = 0

    init(_ positions: [Int]) {
        ranges = positions.map { NSRange(location: $0, length: 0) }
    }
    func contains(_ selection: NSRange) -> Bool {
        guard ranges.indices.contains(index), selection.location != NSNotFound else { return false }
        let r = ranges[index]
        return r.location <= selection.location && NSMaxRange(selection) <= NSMaxRange(r)
    }
    mutating func apply(_ edit: SourceEdit) -> Bool {
        guard contains(edit.range) else { return false }
        let delta = edit.text.utf16.count - edit.range.length
        ranges[index].length += delta
        for i in (index + 1)..<ranges.count { ranges[i].location += delta }
        return true
    }
    mutating func step(back: Bool) -> (position: Int, finished: Bool)? {
        let n = index + (back ? -1 : 1)
        guard ranges.indices.contains(n) else { return nil }
        index = n
        return (NSMaxRange(ranges[n]), n == ranges.count - 1)
    }
}
