import Foundation

extension String {
    /// Compare exact source. Swift equality folds canonically equivalent
    /// characters. Avoid transcoding an entire TextKit UTF-16 buffer just
    /// to compare it with another immutable string.
    func sameSource(as other: String) -> Bool {
        if !isContiguousUTF8 || !other.isContiguousUTF8 {
            return (self as NSString).isEqual(to: other)
        }
        var a = self
        var b = other
        return a.withUTF8 { left in
            b.withUTF8 { right in
                guard left.count == right.count else { return false }
                if left.isEmpty { return true }
                return memcmp(left.baseAddress!, right.baseAddress!, left.count) == 0
            }
        }
    }
}

/// Disjoint replacements expressed in the UTF-16 coordinates of one revision.
struct SourceEdit: Equatable {
    let range: NSRange
    let text: String
    init(_ range: NSRange, _ text: String) {
        self.range = range
        self.text = text
    }
    init(at offset: Int, _ text: String) {
        self.init(NSRange(location: offset, length: 0), text)
    }

    /// Reject overlaps up front. Equal insertion points are kept in input
    /// order, e.g. an empty pair with the insertion point between its ends.
    static func plan(_ edits: [Self], in original: NSString) -> (changes: [Self], result: String)? {
        var previous = 0
        var changes = [Self]()
        var size = (original as String).utf8.count
        func boundary(_ at: Int) -> Bool {
            at == original.length || !UTF16.isTrailSurrogate(original.character(at: at))
        }
        for item in edits {
            let r = item.range
            guard r.location >= previous, r.location <= original.length, r.length >= 0,
                r.length <= original.length - r.location,
                boundary(r.location), boundary(NSMaxRange(r)), !item.text.utf8.contains(0)
            else { return nil }
            previous = NSMaxRange(r)
            let value = original.substring(with: r)
            if value.sameSource(as: item.text) { continue }
            size += item.text.utf8.count - value.utf8.count
            changes.append(item)
        }
        guard size <= 4 * 1024 * 1024 else { return nil }
        let result = NSMutableString(string: original as String)
        for edit in changes.reversed() { result.replaceCharacters(in: edit.range, with: edit.text) }
        return (changes, result as String)
    }
}

/// A local undo that reinserts text gives it fresh Automerge character IDs.
/// Older undo entries that started at that exact text must follow the new ID.
/// Only an explicit inverse may rebind a point. Remote edits never do this,
/// even if an adjacent character happens to spell the same delimiter.
final class UndoPositions {
    final class Point {
        fileprivate(set) var mark: AnchorPair
        fileprivate init(_ mark: AnchorPair) { self.mark = mark }
    }
    // The corresponding UndoManager entries own the points.
    private let points = NSMapTable<NSString, Point>.strongToWeakObjects()
    private func key(_ file: String, _ mark: AnchorPair) -> NSString { (file + "." + mark.a) as NSString }
    func displaced(by range: NSRange, file: String, replica: Replica) -> Point? {
        guard range.length > 0, let old = replica.anchor(file, NSRange(location: range.location, length: 0)) else {
            return nil
        }
        return points.object(forKey: key(file, old))
    }
    func remember(_ mark: AnchorPair, file: String, restoring old: Point? = nil) -> Point {
        let id = key(file, mark)
        if let old {
            points.removeObject(forKey: key(file, old.mark))
            old.mark = mark
            points.setObject(old, forKey: id)
            return old
        }
        if let existing = points.object(forKey: id) { return existing }
        let point = Point(mark)
        points.setObject(point, forKey: id)
        return point
    }
}
