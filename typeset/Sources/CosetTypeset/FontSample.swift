import Foundation

/// LaTeX loads many font shapes only on first use. Learn the actual files for
/// this paper's families while the separate preamble job is running. Nothing
/// produced by the sample (PDF, counters, aux files) enters a document build.
final class FontSample {
    private let copy: Scratch
    private let task: Tool.Running
    private let recorder: URL

    init?(_ input: BuildInput, header: Data?, seed: Scratch) throws {
        guard var source = header else { return nil }
        copy = try Scratch(copying: seed.url, as: "font-sample")
        recorder = copy.url.appendingPathComponent(input.job + ".fls")
        // Use the paper's class and font packages, including local styles.
        // A space or an empty box won't force pdfTeX to embed the font.
        let body = #"""
            \begingroup\normalfont
            \def\cosetfaces{{\ttfamily T{\bfseries B}{\itshape I}}{\bfseries B}{\itshape I}}
            \cosetfaces {\bfseries\itshape I}{\scshape C}{\slshape S}
            {\sffamily S{\bfseries B}{\itshape I}}
            {\footnotesize\cosetfaces}{\small\cosetfaces}{\large\cosetfaces}{\Large\cosetfaces}
            $x+\mathbf{b}+\mathit{i}+\mathtt{m}$
            \endgroup
            \end{document}
            """#
        source.append(10)
        source.append(contentsOf: body.utf8)
        try source.write(to: copy.url.appendingPathComponent(input.master), options: .atomic)
        task = try Tool.start(
            "pdflatex", Tool.flags + ["-recorder", "./" + input.master], folder: copy.url, timeout: 2)
    }

    /// Use the worker’s two-second deadline on the background warming queue.
    /// A shorter wait here would discard valid fonts on busy Macs, especially
    /// with the system format where there is no concurrent preamble dump.
    /// PreviewFiles restricts the optional recorder hints to system files.
    func files(continuing: () -> Bool) -> [String] {
        guard let (status, _) = try? task.result(continuing: continuing),
            status == 0, let paths = try? PreviewFiles.recorder(recorder)
        else { return [] }
        let extensions = Set(["tfm", "fd", "vf", "enc", "pfb", "pfa", "ttf", "otf"])
        return paths.filter { extensions.contains(($0 as NSString).pathExtension.lowercased()) }
    }

    deinit { task.cancel() }
}
