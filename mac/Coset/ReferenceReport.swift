import Foundation

/// A TeX key is case- and byte-sensitive. A bibliography entry and a label
/// can have exactly the same spelling without being duplicates.
struct ReferenceKey: Hashable {
    let name: String
    let citation: Bool
    private let bytes: Data
    init(_ name: String, citation: Bool) {
        self.name = name
        self.citation = citation
        bytes = Data(name.utf8)
    }
    init(_ arg: ReferenceArgument) {
        self.init(arg.key, citation: TeXReferences.citations.contains(arg.command))
    }
    var kind: String { citation ? "Citation" : "Label" }
}

extension TeXReferences {
    /// A comma does not prove that the argument is complete. A trailing
    /// fragment, a computed key or an unfinished search invalidates the
    /// entire group for diagnostics, while completion can still use it.
    var completeUses: [ReferenceArgument] {
        let closed = Set(arguments.lazy.filter { $0.end == .brace }.map(\.start))
        let invalid = Set(
            arguments.lazy
                .filter {
                    $0.key.isEmpty || $0.key.contains(where: \.isWhitespace) || $0.end == .missing
                }
                .map(\.start))
        return arguments.filter {
            closed.contains($0.start) && !invalid.contains($0.start) && !($0.command == "nocite" && $0.key == "*")
        }
    }
}

extension ReferenceIndex {
    func symbol(in file: String, at caret: Int) -> ReferenceKey? {
        func under(_ r: NSRange) -> Bool { r.location <= caret && caret <= NSMaxRange(r) }
        if let doc = documents[file] {
            if let label = doc.labels.first(where: { under($0.range) }) {
                return ReferenceKey(label.key, citation: false)
            }
            if let entry = doc.bibItems.first(where: { under($0.range) }) {
                return ReferenceKey(entry.key, citation: true)
            }
            if let slot = doc.parameters.first(where: {
                $0.command == "label" && $0.end == .brace && $0.start <= caret && caret <= $0.closing + 1
            }), doc.labels.contains(where: { $0.range == slot.token }) {
                return ReferenceKey(slot.key, citation: false)
            }
            if let arg = doc.argument(at: caret, forNavigation: true), doc.completeUses.contains(arg) {
                return ReferenceKey(arg)
            }
        }
        if let bib = citations.documents[file], let entry = bib.entries.first(where: { under($0.label.range) }) {
            return ReferenceKey(entry.label.key, citation: true)
        }
        return nil
    }
}

/// Materialized off the main thread only while the References pane is open.
/// Each location points to a literal occurrence in the selected edition.
struct ReferenceReport {
    struct Location: Identifiable {
        struct ID: Hashable {
            let file: String
            let range: NSRange
        }
        let file: String
        let path: String
        let line: Int
        let range: NSRange
        let detail: String
        var proposed = false
        var id: ID { ID(file: file, range: range) }
    }
    struct Entry {
        var definitions = [Location]()
        var uses = [Location]()
        var duplicate: Bool { definitions.count > 1 }
        var unresolved: Bool { definitions.isEmpty && !uses.isEmpty }
    }
    private(set) var entries = [ReferenceKey: Entry]()
    private(set) var keys = [ReferenceKey]()
    private(set) var duplicates = [ReferenceKey]()
    private(set) var unresolved = [ReferenceKey]()
    var count: Int { duplicates.count + unresolved.count }
    let id = UUID()

    init(_ index: ReferenceIndex) {
        let paths = Dictionary(uniqueKeysWithValues: index.files.map { ($0.id, $0.path) })
        func define(_ label: TeXReferences.Label, file: String, citation: Bool, proposed: Bool) {
            let key = ReferenceKey(label.key, citation: citation)
            let place = Location(
                file: file, path: paths[file] ?? file, line: label.line, range: label.range,
                detail: label.detail.isEmpty ? label.kind : label.detail, proposed: proposed)
            if entries[key] == nil { keys.append(key) }
            entries[key, default: Entry()].definitions.append(place)
        }
        for item in index.targets { define(item.label, file: item.file, citation: false, proposed: item.proposed) }
        for item in index.citations.targets {
            define(item.label, file: item.file, citation: true, proposed: item.proposed)
        }
        for file in index.order {
            guard let doc = index.documents[file] else { continue }
            for item in doc.bibItems { define(item, file: file, citation: true, proposed: false) }
            let uses = doc.completeUses
            guard !uses.isEmpty else { continue }
            let text = doc.text as NSString
            let units = Array(doc.text.utf16)
            var cursor = 0
            var line = 1
            for arg in uses {
                let key = ReferenceKey(arg)
                let offset = arg.token.location
                while cursor < offset {
                    if units[cursor] == 10 || (units[cursor] == 13 && units[cursor + 1] != 10) { line += 1 }
                    cursor += 1
                }
                let row = text.lineRange(for: arg.token)
                var a = max(row.location, offset - 54)
                var b = min(NSMaxRange(row), NSMaxRange(arg.token) + 60)
                if a < units.count && UTF16.isTrailSurrogate(units[a]) { a -= 1 }
                if b < units.count && UTF16.isTrailSurrogate(units[b]) { b += 1 }
                let excerpt = text.substring(with: NSRange(location: a, length: b - a))
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                let place = Location(
                    file: file, path: paths[file] ?? file, line: line, range: arg.token, detail: excerpt)
                if entries[key] == nil { keys.append(key) }
                entries[key, default: Entry()].uses.append(place)
            }
        }
        duplicates = keys.filter { entries[$0]?.duplicate == true }
        unresolved = keys.filter { entries[$0]?.unresolved == true }
    }
}

/// Ask which newly introduced keys are defined only by *other* proposals.
/// Test the actual document after accepting this one edit, so a change that
/// introduces a reference and its definition together needs no warning.
extension ReferenceIndex {
    static func pendingDefinitions(_ input: Input, file: String, edit: SourceEdit) -> [ReferenceKey] {
        guard let source = input.sources[file],
            let plan = SourceEdit.plan([edit], in: source as NSString), !plan.changes.isEmpty
        else { return [] }
        let doc = TeXReferences(plan.result)
        let end = edit.range.location + edit.text.utf16.count
        var seen = Set<ReferenceKey>()
        let keys = doc.completeUses.compactMap { arg -> ReferenceKey? in
            guard arg.start < end, arg.closing >= edit.range.location else { return nil }
            let key = ReferenceKey(arg)
            return seen.insert(key).inserted ? key : nil
        }
        guard !keys.isEmpty else { return [] }
        var approved = input.sources
        approved[file] = plan.result
        let cache = Cache(useInstalled: false)
        let accepted = cache.build(
            Input(master: input.master, files: input.files, sources: approved, proposals: [:]))
        guard accepted.documents[file] != nil else { return [] }
        let missing = accepted.missing(keys)
        guard !missing.isEmpty else { return [] }
        var proposed = input
        proposed.originalOnly = false
        let unavailable = Set(cache.build(proposed).missing(missing))
        return missing.filter { !unavailable.contains($0) }
    }

    private func missing(_ keys: [ReferenceKey]) -> [ReferenceKey] {
        var unknown = Set(keys)
        for target in targets { unknown.remove(ReferenceKey(target.key, citation: false)) }
        if unknown.contains(where: \.citation) {
            for target in citations.targets { unknown.remove(ReferenceKey(target.key, citation: true)) }
            for doc in documents.values {
                for item in doc.bibItems { unknown.remove(ReferenceKey(item.key, citation: true)) }
            }
        }
        return keys.filter(unknown.contains)
    }
}
