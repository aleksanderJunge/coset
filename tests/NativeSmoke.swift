import Foundation

@testable import CosetTypeset

@main
struct NativeSmoke {
    static func main() {
        setbuf(stdout, nil)
        do { try runChecks() } catch {
            print(error)
            exit(1)
        }
    }
    static func runChecks() throws {
        let doc = Replica()
        let created = try doc.call(["op": "create", "text": "Hello 🎶", "path": "voice.tex"])
        let id = created.str("id")
        let b = Replica()
        _ = try b.receive(created.str("data"))
        let anchor = b.anchor(id, NSRange(location: 6, length: 2))
        let edit = try doc.call(["op": "edit", "id": id, "start": 0, "delete": 0, "text": "First. "])
        _ = try b.receive(edit.str("data"))
        let text = try b.text(id)
        precondition(text == "First. Hello 🎶")
        guard b.resolve(id, anchor) == NSRange(location: 13, length: 2) else {
            throw CosetError("Invalid UTF-16 end anchor")
        }
        print("Native editor replica and UTF-16 cursors passed")
        let directory = URL(fileURLWithPath: "demo").standardizedFileURL
        let paths = ["main.tex", "preamble.tex", "references.bib", "sections/counting.tex"]
        var source = [String: Data]()
        for path in paths { source[path] = try Data(contentsOf: directory.appendingPathComponent(path)) }
        let tool = Typesetter(assetDigest: { $0.cosetHash })
        let hash = try Data(contentsOf: directory.appendingPathComponent("figures/cosets.pdf")).cosetHash
        func snapshot(_ clean: Bool = false) -> BuildInput {
            BuildInput(
                root: directory, master: "main.tex", source: source, assets: ["figures/cosets.pdf": hash],
                full: clean)
        }
        func typeset(_ clean: Bool = false) -> TypesetResult {
            let result = tool.build(snapshot(clean))
            if result.pdf == nil { print(result.log.suffix(1600)) }
            print(
                "pdfLaTeX", result.duration, "ms", result.passes, "pass(es)",
                result.bibliography ? "with BibTeX" : "")
            return result
        }
        let first = typeset(true)
        guard first.pdf != nil, first.problems.isEmpty, first.bibliography else {
            throw CosetError("Initial bibliography failed")
        }
        let quick = try FastPreview(input: snapshot(), from: tool.folder, reference: first.pdf!)
        let saved = source["main.tex"]!
        source["main.tex"] = Data(
            String(decoding: saved, as: UTF8.self)
                .replacingOccurrences(of: "a positive integer", with: "a positive whole number").utf8)
        guard quick.matches(snapshot()) else { throw CosetError("Cache should accept a body edit") }
        let fast = try quick.pass(snapshot())
        print("Cached preview", fast.duration, "ms")
        let reference = typeset()
        guard let good = reference.pdf, let early = fast.pdf, FastPreview.equivalent(good, early),
            !FastPreview.equivalent(first.pdf!, early)
        else { throw CosetError("Cached page comparison failed") }
        let fromFast = try Tool.run(
            "synctex", ["view", "-i", "21:1:./main.tex", "-o", "main.pdf"], folder: quick.folder)
        let fromRegular = try Tool.run(
            "synctex", ["view", "-i", "21:1:./main.tex", "-o", "main.pdf"], folder: tool.folder)
        guard fromFast.1.contains("Page:1"), fromFast.1 == fromRegular.1 else {
            throw CosetError("Preview source location differs")
        }
        let chapter = "sections/counting.tex"
        let command = try Tool.run("synctex", ["view", "-i", "37:5:./" + chapter, "-o", "main.pdf"],
            folder: tool.folder)
        guard let raw = command.1.split(separator: "\n").first(where: { $0.hasPrefix("y:") }),
            let y = Double(raw.dropFirst(2)) else { throw CosetError("Missing proof baseline") }
        for result in [first, fast, reference] {
            guard let map = result.navigation, let hit = map.forward(chapter, line: 37),
                hit.page == 2, abs(hit.y - y) < 1,
                map.reverse(page: hit.page, x: hit.x + 30, y: y, within: 4) == hit,
                let range = map.range(chapter, line: hit.line),
                map.line(chapter, at: range.location + 1) == hit.line,
                map.forward("main.tex", line: 47)?.page == 1,
                map.forward("counting.tex", line: 37) == nil,
                map.reverse(page: 1, x: 0, y: 0, within: 4) == nil
            else { throw CosetError("No matching indexed chapter on a clean, live or accelerated pass") }
        }
        print("Clean, live and fast PDF maps agree with SyncTeX at the proof")
        let pre = source["preamble.tex"]!
        source["preamble.tex"] = pre + Data("\n% a change".utf8)
        guard !quick.matches(snapshot()) else { throw CosetError("Stale preamble dependency") }
        source["preamble.tex"] = pre
        source["main.tex"] = Data(
            String(decoding: source["main.tex"]!, as: UTF8.self)
                .replacingOccurrences(of: "Cosets and index", with: "Cosets and partitions").utf8)
        guard !quick.matches(snapshot()) else { throw CosetError("Stale master header") }
        let updated = typeset()
        guard updated.pdf != nil, updated.passes == 1, !updated.bibliography else {
            throw CosetError("Warm build failed")
        }
        let original = source["sections/counting.tex"]
        source["sections/counting.tex"] = Data("\\undefinedControlSequence".utf8)
        let failure = typeset()
        guard failure.pdf == nil, failure.navigation == nil,
            first.navigation?.forward(chapter, line: 37)?.page == 2, failure.problems.first?.line == 1,
            failure.problems.first?.path == "sections/counting.tex"
        else { throw CosetError("Expected navigable error: \(failure.problems)") }
        source["sections/counting.tex"] = original
        guard typeset().pdf != nil else { throw CosetError("Expected recovery") }
        let fwd = try Tool.run("synctex", ["view", "-i", "21:1:./main.tex", "-o", "main.pdf"], folder: tool.folder)
        print(fwd.1.prefix(330))
        guard fwd.1.contains("Page:1") else { throw CosetError("No matching SyncTeX anchor") }
    }
}
