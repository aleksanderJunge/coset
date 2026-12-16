import CoreGraphics
import CryptoKit
import Foundation

/// A speculative typeset, never used for a clean build or as the source of a
/// final export. Keep it physically separate from the canonical job. A cache
/// is admitted only after it matches the normal render on every page.
final class FastPreview {
    private let fm = FileManager.default
    let folder: URL
    private let baseline: BuildInput
    private let preamble: Data
    private let inputs: Set<String>
    private var previous: [String: Data]
    private let job: String
    private let flags = ["-no-shell-escape", "-no-parse-first-line", "-halt-on-error", "-interaction=nonstopmode"]
    private static let environment = Dictionary(
        uniqueKeysWithValues: [
            "TEXINPUTS", "TEXFORMATS", "TEXFONTMAPS", "TFMFONTS", "ENCFONTS", "T1FONTS", "VFFONTS", "TEXPSHEADERS",
            "TEXPOOL", "TEXCONFIG",
        ]
        .map { ($0, ".:CosetLookups") }
    )
    .merging(["TEXMFDBS": "/dev/null"]) { a, _ in a }

    private static func header(_ input: BuildInput) -> Data? {
        guard let data = input.source[input.master], let text = String(data: data, encoding: .utf8),
            let range = text.range(of: "\n\\begin{document}"),
            text[range.upperBound...].first?.isNewline == true
        else { return nil }
        return Data(text[..<range.upperBound].utf8)
    }
    static func key(_ input: BuildInput) -> Data {
        var hash = SHA256()
        hash.update(data: Data(input.master.utf8))
        hash.update(data: header(input) ?? Data())
        for path in input.source.keys.sorted() where path != input.master {
            hash.update(data: Data(path.utf8))
            if !path.hasSuffix(".tex") || path.lowercased().contains("preamble") {
                hash.update(data: input.source[path]!)
            }
        }
        for path in input.assets.keys.sorted() { hash.update(data: Data((path + "=" + input.assets[path]!).utf8)) }
        return Data(hash.finalize())
    }
    static func canAttempt(_ input: BuildInput) -> Bool {
        input.master.range(of: #"^[A-Za-z0-9_][A-Za-z0-9_-]*\.tex$"#, options: .regularExpression) != nil
            && input.master != "CosetPre.tex" && header(input) != nil
            && input.source.keys.allSatisfy { !$0.hasPrefix("CosetLookups/") && !$0.hasPrefix("CosetPre.") }
            && input.assets.keys.allSatisfy { !$0.hasPrefix("CosetLookups/") && !$0.hasPrefix("CosetPre.") }
    }
    static func recorder(_ url: URL) throws -> [String] {
        let log = try String(contentsOf: url, encoding: .utf8)
        return log.split(separator: "\n").filter { $0.hasPrefix("INPUT ") }.map { String($0.dropFirst(6)) }
    }

    init(input: BuildInput, from normal: URL, reference: Data) throws {
        guard Self.canAttempt(input), let head = Self.header(input) else { throw CosetError("Uncacheable header") }
        preamble = head
        baseline = input
        previous = input.source
        job = (input.master as NSString).deletingPathExtension
        let folder = fm.temporaryDirectory.appendingPathComponent(
            "Coset-fast-" + UUID().uuidString, isDirectory: true)
        self.folder = folder
        var valid = false
        defer { if !valid { try? FileManager.default.removeItem(at: folder) } }
        // Copy only regular inputs and compiler intermediates, never an editor database.
        try fm.copyItem(at: normal, to: folder)
        let (status, _) = try Tool.run(
            "pdflatex",
            flags + [
                "-ini", "-recorder", "-jobname=CosetPre", "&pdflatex", "mylatexformat.ltx", "./" + input.master,
            ], folder: folder)
        guard status == 0, fm.fileExists(atPath: folder.appendingPathComponent("CosetPre.fmt").path) else {
            throw CosetError("Format unavailable")
        }
        let deps = try Self.recorder(folder.appendingPathComponent("CosetPre.fls"))
        inputs = Set(deps.filter { !$0.hasPrefix("/") }.map { $0.hasPrefix("./") ? String($0.dropFirst(2)) : $0 })
        let lookups = folder.appendingPathComponent("CosetLookups")
        try fm.createDirectory(at: lookups, withIntermediateDirectories: false)
        let packageFiles = try Self.recorder(folder.appendingPathComponent(job + ".fls"))
        var seen = Set<String>()
        for item in packageFiles where item.hasPrefix("/usr/local/texlive/") {
            let file = URL(fileURLWithPath: item).resolvingSymlinksInPath()
            let name = file.lastPathComponent
            guard file.path.hasPrefix("/usr/local/texlive/"), !name.hasPrefix("."), name != "texmf.cnf",
                seen.insert(name).inserted,
                (try? file.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true
            else { continue }
            // Only symlink the system installation. TeX’s write sandbox excludes it.
            try fm.createSymbolicLink(at: lookups.appendingPathComponent(name), withDestinationURL: file)
        }
        let result = try pass(input)
        guard let pdf = result.pdf, Self.equivalent(reference, pdf) else {
            throw CosetError("Preview differs from the regular build")
        }
        valid = true
    }
    deinit { try? fm.removeItem(at: folder) }
    func matches(_ next: BuildInput) -> Bool {
        guard baseline.master == next.master, next.assets == baseline.assets,
            Set(next.source.keys) == Set(baseline.source.keys), Self.header(next) == preamble
        else { return false }
        for (path, data) in next.source where path != next.master && data != baseline.source[path] {
            if inputs.contains(path) || !path.hasSuffix(".tex") { return false }
        }
        return true
    }
    func pass(_ input: BuildInput) throws -> TypesetResult {
        let start = DispatchTime.now().uptimeNanoseconds
        for (path, data) in input.source where data != previous[path] {
            try data.write(to: folder.appendingPathComponent(path), options: .atomic)
        }
        previous = input.source
        let url = folder.appendingPathComponent(job + ".pdf")
        let (code, log) = try Tool.run(
            "pdflatex", flags + ["-synctex=1", "-fmt=./CosetPre", "./" + input.master],
            folder: folder, timeout: 10, environment: Self.environment)
        guard code == 0, log.contains("Output written on"), !log.contains("Rerun to get"),
            !log.contains("undefined references"),
            !log.contains("undefined citations"), !log.contains("Label(s) may have changed")
        else { throw CosetError("Normal typeset required") }
        let bytes = try Data(contentsOf: url)
        let duration = Int((DispatchTime.now().uptimeNanoseconds - start) / 1_000_000)
        return TypesetResult(
            pdf: bytes, log: "Fast preview\n" + log, duration: duration, passes: 1, bibliography: false,
            pdfFile: url, accelerated: true)
    }

    static func equivalent(_ reference: Data, _ preview: Data) -> Bool {
        guard let providerA = CGDataProvider(data: reference as CFData),
            let providerB = CGDataProvider(data: preview as CFData),
            let a = CGPDFDocument(providerA), let b = CGPDFDocument(providerB),
            a.numberOfPages == b.numberOfPages, a.numberOfPages > 0, a.numberOfPages <= 48
        else { return false }
        for index in 1...a.numberOfPages {
            guard let pageA = a.page(at: index), let pageB = b.page(at: index) else { return false }
            let bounds = pageA.getBoxRect(.mediaBox)
            guard bounds == pageB.getBoxRect(.mediaBox), bounds.width > 0, bounds.height > 0,
                bounds.width.isFinite, bounds.height.isFinite
            else { return false }
            let scale = min(1, 768 / max(bounds.height, bounds.width))
            let width = Int(ceil(bounds.width * scale))
            let height = Int(ceil(bounds.height * scale))
            func raster(_ page: CGPDFPage) -> Data? {
                guard
                    let ctx = CGContext(
                        data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                        space: CGColorSpaceCreateDeviceRGB(),
                        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
                else { return nil }
                ctx.setFillColor(red: 1, green: 1, blue: 1, alpha: 1)
                ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
                ctx.scaleBy(x: scale, y: scale)
                ctx.translateBy(x: -bounds.minX, y: -bounds.minY)
                ctx.drawPDFPage(page)
                guard let pixels = ctx.data else { return nil }
                return Data(bytes: pixels, count: height * width * 4)
            }
            guard let first = raster(pageA), first == raster(pageB) else { return false }
        }
        return true
    }
}
