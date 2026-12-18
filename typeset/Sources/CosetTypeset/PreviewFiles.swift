import Foundation
import zlib

/// All generated inputs stay inside the private scratch copy. The normal
/// compiler never sees this environment, even on a failed preview.
enum PreviewFiles {
    static let environment = Dictionary(
        uniqueKeysWithValues: [
            "TEXINPUTS", "TEXFORMATS", "TEXFONTMAPS", "TFMFONTS", "ENCFONTS", "T1FONTS", "VFFONTS",
            "TEXPSHEADERS", "TEXPOOL", "TEXCONFIG",
        ]
        .map { ($0, ".:CosetLookups") }
    )
    .merging(["TEXMFDBS": "/dev/null"]) { first, _ in first }

    static func recorder(_ url: URL) throws -> [String] {
        let log = try String(contentsOf: url, encoding: .utf8)
        return log.split(separator: "\n").filter { $0.hasPrefix("INPUT ") }.map { String($0.dropFirst(6)) }
    }

    /// pdfTeX accepts a plain format file. Inflate the private format once
    /// instead of paying the gzip cost on every keystroke.
    static func unpack(_ url: URL) throws {
        guard let file = gzopen(url.path, "rb") else { throw TypesetError("Missing TeX format.") }
        defer { gzclose(file) }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 65536)
        while true {
            let count = gzread(file, &buffer, UInt32(buffer.count))
            guard count >= 0, data.count + Int(count) <= 64 * 1024 * 1024 else {
                throw TypesetError("Invalid or oversized TeX format.")
            }
            if count == 0 { break }
            data.append(buffer, count: Int(count))
        }
        guard !data.isEmpty else { throw TypesetError("Empty TeX format.") }
        try data.write(to: url, options: .atomic)
    }

    /// Keep the recorded inputs first. A font from the sample cannot shadow
    /// a dependency of the real paper, even on a case-insensitive volume.
    /// Never write through a link to the system TeX distribution.
    static func index(_ paths: [String], fonts: [String] = [], in folder: URL) throws {
        let fm = FileManager.default
        let lookups = folder.appendingPathComponent("CosetLookups")
        try fm.createDirectory(at: lookups, withIntermediateDirectories: false)
        var files: [String: URL] = [:]
        var names = Set<String>()
        let required = Set(paths)
        let extra = Set(fonts).subtracting(required)
        for path in Array(required) + extra.sorted() where path.hasPrefix("/usr/local/texlive/") {
            let file = URL(fileURLWithPath: path).resolvingSymlinksInPath()
            let name = file.lastPathComponent
            guard file.path.hasPrefix("/usr/local/texlive/"), !name.hasPrefix("."), name != "texmf.cnf",
                (try? file.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true
            else { continue }
            if !names.insert(name.lowercased()).inserted && extra.contains(path) { continue }
            if let other = files[name], file != other { throw TypesetError("Ambiguous TeX dependency.") }
            files[name] = file
        }
        for (name, file) in files {
            let target = lookups.appendingPathComponent(name)
            if name == "pdftex.map", let map = fontMap(file, names: Set(files.keys)) {
                try map.write(to: target, options: .withoutOverwriting)
            } else {
                try fm.createSymbolicLink(at: target, withDestinationURL: file)
            }
        }
    }

    /// The distribution's font map can be tens of thousands of entries. Keep
    /// every matching metric and all aliases of the embedded font programs,
    /// preserving order and the original byte encoding of each line.
    static func fontMap(_ file: URL, names: Set<String>) -> Data? {
        guard let data = try? Data(contentsOf: file, options: .mappedIfSafe), data.count <= 32 * 1024 * 1024 else {
            return nil
        }
        let metrics = Set(names.filter { $0.hasSuffix(".tfm") }.map { String($0.dropLast(4)) })
        let fonts = Set(names.filter { $0.hasSuffix(".pfb") || $0.hasSuffix(".ttf") || $0.hasSuffix(".otf") })
        var subset = Data()
        data.withUnsafeBytes { bytes in
            let bytes = bytes.bindMemory(to: UInt8.self)
            for line in bytes.split(separator: 10) {
                guard let first = line.first, first != 37, first != 35 else { continue }
                let key = line.prefix { $0 > 32 }
                let program = line.reversed().prefix { $0 > 32 && $0 != 60 }.reversed()
                if metrics.contains(String(decoding: key, as: UTF8.self))
                    || fonts.contains(String(decoding: program, as: UTF8.self))
                {
                    subset.append(contentsOf: line)
                    subset.append(10)
                }
            }
        }
        return subset.isEmpty ? nil : subset
    }
}
