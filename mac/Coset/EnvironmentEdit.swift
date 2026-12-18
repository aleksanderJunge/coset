import Foundation

/// A verified opening and closing *name* in one TextKit revision. Only a
/// local edit wholly inside the opening name is mirrored. Keeping these
/// ranges for consecutive edits also covers the empty step of Vim ciw.
struct EnvironmentLink: Equatable {
    let open: NSRange
    let close: NSRange
    let name: String

    struct Update {
        let mirror: SourceEdit
        let next: EnvironmentLink
    }

    static func character(_ unit: UInt16) -> Bool {
        switch unit {
        case 65...90, 97...122, 48...57, 42, 45, 46, 58, 64, 95: return true
        default: return false
        }
    }

    private static func opening(_ at: Int, in text: NSString) -> Int? {
        var i = at
        while i > 0 && at - i <= 128 && character(text.character(at: i - 1)) { i -= 1 }
        guard i > 0, text.character(at: i - 1) == 123 else { return nil }
        i -= 1
        while i > 0 && at - i < 256 && [9, 10, 13, 32].contains(text.character(at: i - 1)) { i -= 1 }
        guard i >= 6, text.substring(with: NSRange(location: i - 6, length: 6)) == "\\begin" else { return nil }
        return i - 6
    }

    static func locate(at atStart: Int, in text: NSString, pairs: TeXPairs) -> Self? {
        guard let pair = pairs.renameable(at: atStart) else { return nil }
        func argument(_ token: NSRange) -> NSRange? {
            guard NSMaxRange(token) <= text.length else { return nil }
            let start = text.range(of: "{", options: .literal, range: token).location
            guard start != NSNotFound else { return nil }
            let length = NSMaxRange(token) - start - 2
            guard (1...128).contains(length) else { return nil }
            return NSRange(location: start + 1, length: length)
        }
        guard let a = argument(pair.open), let b = argument(pair.close) else { return nil }
        let name = text.substring(with: a)
        guard name != "document", !TeXPairs.literal.contains(name), name.utf16.allSatisfy(character),
            name.sameSource(as: text.substring(with: b))
        else { return nil }
        return Self(open: a, close: b, name: name)
    }

    static func update(
        _ edit: SourceEdit, in text: NSString, continuing prior: Self?, pairs: @autoclosure () -> TeXPairs
    ) -> Update? {
        let r = edit.range
        guard r.location >= 0, r.location <= text.length, (0...256).contains(r.length),
            NSMaxRange(r) <= text.length, edit.text.utf16.count <= 256
        else { return nil }
        let link: Self
        let change: SourceEdit
        if let prior, prior.open.location <= r.location, NSMaxRange(r) <= NSMaxRange(prior.open) {
            link = prior
            change = edit
        } else if let start = opening(r.location, in: text) {
            guard let found = locate(at: start, in: text, pairs: pairs()) else { return nil }
            link = found
            change = edit
        } else if r.length > 7, edit.text.hasPrefix("\\begin{"), edit.text.last == "}",
            let found = locate(at: r.location, in: text, pairs: pairs()),
            NSMaxRange(found.open) + 1 == NSMaxRange(r)
        {
            // A paste may replace the whole opening command.
            link = found
            change = SourceEdit(found.open, String(edit.text.dropFirst(7).dropLast()))
        } else {
            return nil
        }
        guard link.open.location <= change.range.location, NSMaxRange(change.range) <= NSMaxRange(link.open),
            change.text.utf16.allSatisfy(character),
            NSMaxRange(link.close) < text.length, text.character(at: NSMaxRange(link.open)) == 125,
            text.character(at: NSMaxRange(link.close)) == 125,
            text.substring(with: link.open).sameSource(as: link.name),
            text.substring(with: link.close).sameSource(as: link.name)
        else { return nil }
        let offset = change.range.location - link.open.location
        let newName = (link.name as NSString)
            .replacingCharacters(
                in: NSRange(location: offset, length: change.range.length), with: change.text)
        let size = newName.utf16.count
        guard size <= 128, newName != link.name else { return nil }
        let mirror = SourceEdit(
            NSRange(location: link.close.location + offset, length: change.range.length), change.text)
        let next = Self(
            open: NSRange(
                location: r.location < link.open.location ? r.location + 7 : link.open.location, length: size),
            close: NSRange(location: link.close.location + edit.text.utf16.count - r.length, length: size),
            name: newName)
        return Update(mirror: mirror, next: next)
    }
}
