import CryptoKit
import Foundation

enum Bibliography {
    /// BibTeX processes child auxiliary files at their \@input position.
    /// Sorting citation lines would miss reordered entries in unsrt papers.
    static func signature(_ input: BuildInput, in folder: URL) -> Data? {
        var hash = SHA256()
        var visited = Set<String>()
        var citations = false
        var database = false
        func read(_ path: String, depth: Int) {
            guard depth < 64, path.hasSuffix(".aux"), BuildInput.validPath(path),
                visited.insert(path).inserted,
                let text = try? String(contentsOf: folder.appendingPathComponent(path), encoding: .utf8)
            else { return }
            for line in text.split(separator: "\n") {
                if line.hasPrefix("\\@input{"), let end = line.firstIndex(of: "}") {
                    let child = String(line[..<end].dropFirst(8))
                    read(child.hasPrefix("./") ? String(child.dropFirst(2)) : child, depth: depth + 1)
                    continue
                } else if line.hasPrefix("\\citation{") {
                    citations = true
                } else if line.hasPrefix("\\bibdata{") {
                    database = true
                } else if !line.hasPrefix("\\bibstyle{") {
                    continue
                }
                hash.update(data: Data(line.utf8))
                hash.update(data: Data([10]))
            }
        }
        read(input.job + ".aux", depth: 0)
        guard database && citations else { return nil }
        for file in input.source.keys.sorted() {
            let ext = (file as NSString).pathExtension.lowercased()
            guard ext == "bib" || ext == "bst" else { continue }
            hash.update(data: Data(file.utf8))
            hash.update(data: SHA256.hash(data: input.source[file]!).withUnsafeBytes { Data($0) })
        }
        return Data(hash.finalize())
    }
}
