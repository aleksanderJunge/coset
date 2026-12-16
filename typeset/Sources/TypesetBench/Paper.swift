import CoreGraphics
import CosetTypeset
import Foundation

/// Deterministic research-paper workload. It uses only an isolated temporary
/// root and one generated vector graphic, with no editor or network access.
struct Paper {
    let root: URL
    let sections: Int
    let single: Bool
    var source = [String: Data]()
    var assets = [String: String]()

    init(root: URL, sections: Int, single: Bool, heavy: Bool) throws {
        self.root = root
        self.sections = sections
        self.single = single
        let image = Self.figure()
        try image.write(to: root.appendingPathComponent("action.pdf"))
        assets["action.pdf"] = BuildInput.digest(image)
        source["references.bib"] = Data(
            #"""
            @book{groups,author={Example, Alice}, title={Actions of finite groups},
              publisher={Example Press}, year={2026}}
            """#
            .utf8)
        let packages = #"""
            \usepackage[margin=1in]{geometry}
            \usepackage{amsmath,amssymb,amsthm,mathtools,graphicx,url,booktabs}
            \usepackage[T1]{fontenc}
            \usepackage{lmodern}
            \newtheorem{lemma}{Lemma}
            \usepackage[hidelinks]{hyperref}
            """# + "\n" + (heavy ? "\\usepackage{tikz,microtype,cleveref}\n" : "")
        source["preamble.tex"] = Data(packages.utf8)
        var master = #"""
            \documentclass[10pt]{article}
            \input{preamble}
            \begin{document}
            \title{Actions on finite groups}\author{Anonymous}
            \maketitle
            \begin{abstract}
            We count orbits using the stabilizer of an element. We follow \cite{groups}.
            The examples of Section~\ref{sec:\#(sections)} illustrate the argument.
            \end{abstract}

            """#
        for i in 1...sections {
            var body = #"""
                \section{The action on $X_{\#(i)}$}\label{sec:\#(i)}
                Marker\#(i). Pick $a \in X_{\#(i)}$ and write $H$ for the stabilizer of $a$. The formula in Lemma~\ref{lem:\#(i)} reduces the computation of the size of the orbit to an index.
                \begin{lemma}\label{lem:\#(i)}
                Suppose $G$ is finite and acts transitively on $X_{\#(i)}$. Then $|X_{\#(i)}|=[G:H]$.
                \end{lemma}
                \begin{proof}
                A pair $x,y\in G$ maps $a$ to the same point precisely when $y^{-1}x\in H$. Hence the function $xH\mapsto x\cdot a$ is well defined and injective. Transitivity supplies surjectivity.
                \end{proof}
                \begin{align}
                  \sum_{x\in X_{\#(i)}}|G_x| &= \sum_{g\in G} |\operatorname{Fix}(g)| \label{eq:\#(i)} \\
                                             &= |G| \cdot |X_{\#(i)}/G|. \nonumber
                \end{align}

                """#
            if i.isMultiple(of: 6) {
                body += #"""
                    \begin{figure}[h]
                    \centering\includegraphics[width=.46\linewidth]{action.pdf}
                    \caption{A partition into translates.}
                    \end{figure}

                    """#
            }
            let paragraph =
                #"The orbit of $x$ is the image of the map $g\mapsto gx$ on the finite group $G$. For two representatives of the same coset we obtain the same image. Conversely, if two elements send $x$ to the same point, multiplication by the inverse of the second gives an element fixing $x$. This proves that the fibres of the orbit map have equal cardinality. Summing over the distinct orbits now gives the identity in~\eqref{eq:\#(i)}. We apply this construction to products of finite sets with the diagonal action."#
            body += String(repeating: paragraph + "\n\n", count: i == 1 || i.isMultiple(of: 6) ? 4 : 6)
            if heavy && i.isMultiple(of: 4) {
                body +=
                    #"\begin{tikzpicture}\foreach \x in {0,...,12} \draw (0,0) -- (\x*0.2,0.5);\end{tikzpicture}"#
                    + "\n"
            }
            if single {
                master += body
            } else {
                source["sections/part\(i).tex"] = Data(body.utf8)
                master += "\\input{sections/part\(i).tex}\n"
            }
        }
        master += "\\bibliographystyle{plain}\n\\bibliography{references}\n\\end{document}\n"
        source["main.tex"] = Data(master.utf8)
    }

    var snapshot: BuildInput { BuildInput(root: root, master: "main.tex", source: source, assets: assets) }

    func focus(_ section: Int) -> TypesetFocus {
        let path = single ? "main.tex" : "sections/part\(section).tex"
        let bytes = source[path]!
        let start = bytes.range(of: Data("Marker\(section).".utf8))!.lowerBound
        return TypesetFocus(path: path, line: bytes[..<start].filter { $0 == 10 }.count + 1)
    }

    mutating func insert(_ text: String, in section: Int) {
        let whereTo = focus(section)
        var bytes = source[whereTo.path]!
        let marker = Data("Marker\(section).".utf8)
        let start = bytes.range(of: marker)!.lowerBound
        bytes.insert(contentsOf: text.utf8, at: start)
        source[whereTo.path] = bytes
    }

    private static func figure() -> Data {
        var box = CGRect(x: 0, y: 0, width: 200, height: 54)
        let bytes = NSMutableData()
        let ctx = CGContext(consumer: CGDataConsumer(data: bytes)!, mediaBox: &box, nil)!
        ctx.beginPDFPage(nil)
        for group in 0..<4 {
            let x = 5 + group * 49
            ctx.strokeEllipse(in: CGRect(x: x, y: 6, width: 42, height: 42))
            for i in [0, 1, 2] {
                ctx.fillEllipse(in: CGRect(x: x + 8 + 10 * i, y: 19 + (i % 2) * 11, width: 6, height: 6))
            }
        }
        ctx.endPDFPage()
        ctx.closePDF()
        return bytes as Data
    }
}
