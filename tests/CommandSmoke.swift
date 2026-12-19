import Foundation

@main struct CommandSmoke {
    static func main() {
        let base = #"""
            \newtheorem{prop}{Proposition}
            \newenvironment{demo}{}{}
            \newcommand{\coordinate}[2]{(#1,#2)}
            \begin{document}
            """#
        let index = ReferenceIndex.Cache(useInstalled: false)
            .build(
                .init(
                    master: "m", files: [ProjectFile(["id": "m", "path": "paper.tex"])],
                    sources: ["m": base], proposals: [:]))
        let catalog = index.catalog
        func tryIt(_ marked: String, name: String, expected: String?, line: UInt = #line) {
            let at = (marked as NSString).range(of: "|").location
            let text = marked.replacingOccurrences(of: "|", with: "")
            var result: String?
            if let slot = CommandSlot.find(TeXReferences(text), at: at, automatic: true),
                let item = slot.choices(catalog).first(where: { $0.name == name })
            {
                let proposal = slot.expansion(item, indent: "  ")
                let changed = (text as NSString)
                    .replacingCharacters(in: proposal.edit.range, with: proposal.edit.text)
                result = (changed as NSString)
                    .replacingCharacters(in: NSRange(location: proposal.caret, length: 0), with: "|")
            }
            guard result == expected else {
                print(
                    "FAIL  Command \(line) expected \(String(describing:expected)) for \(marked) got \(String(describing:result))"
                )
                exit(1)
            }
        }
        tryIt(#"\beg|"#, name: "begin", expected: #"\begin{|}"#)
        tryIt(#"\beg|{proof}"#, name: "begin", expected: #"\begin|{proof}"#)
        tryIt(#"\sec|[Short]{Long}"#, name: "section", expected: #"\section|[Short]{Long}"#)
        tryIt(#"A \coor|."#, name: "coordinate", expected: #"A \coordinate{|}{}."#)
        tryIt(#"\begin{prop|"#, name: "prop", expected: "\\begin{prop}\n  |\n\\end{prop}")
        tryIt("  \\begin{de|}\r\n", name: "demo", expected: "  \\begin{demo}\r\n    |\r\n  \\end{demo}\r\n")
        tryIt(#"Inline \begin{de|} body"#, name: "demo", expected: #"Inline \begin{demo}| body"#)
        tryIt(#"\begin{de|}[Title]"#, name: "demo", expected: #"\begin{demo}|[Title]"#)
        tryIt("\\begin{de|}\nbody\n\\end{demo}", name: "demo", expected: "\\begin{demo}|\nbody\n\\end{demo}")
        tryIt(
            "\\begin{prop}\n\\begin{demo}text\n\\end{|", name: "demo",
            expected: "\\begin{prop}\n\\begin{demo}text\n\\end{demo}|")
        tryIt(
            #"\begin{prop}\begin{demo}\end{demo}\end{|}"#, name: "prop",
            expected: #"\begin{prop}\begin{demo}\end{demo}\end{prop}|"#)
        tryIt(#"\begin{prop}\begin{demo}\end{prop}\end{|"#, name: "demo", expected: nil)
        tryIt(#"\begin{it|"#, name: "itemize", expected: "\\begin{itemize}\n  \\item |\n\\end{itemize}")
        tryIt(
            #"\begin{des|"#, name: "description", expected: "\\begin{description}\n  \\item[|] \n\\end{description}"
        )
        tryIt("\\begin{enumerate}\n  \\it|", name: "item", expected: "\\begin{enumerate}\n  \\item |")
        for trial in [
            #"A % \sec|"#, #"\\sec|"#, #"\verb+\sec|+"#, #"\begin{verbatim}\sec|\end{verbatim}"#,
            #"\begin{lstlisting}\sec|"#, #"\end{document}\sec|"#, #"\newcommand{\foo}{\sec|}"#,
            #"ordinary sec|"#, #"\s|"#,
        ] { tryIt(trial, name: "section", expected: nil) }
        tryIt(#"A \% \sec|"#, name: "section", expected: #"A \% \section{|}"#)
        let input = TeXReferences(#"\cite{a} \begin{prop} \verb+\sec+ \end{|}"#)
        let revised = input.text.replacingOccurrences(of: "{a}", with: "{many more}")
        let fast = input.updatingKey(in: revised, caret: (revised as NSString).range(of: "}").location)!
        let full = TeXReferences(revised)
        precondition(fast.ignored == full.ignored)
        precondition(fast.environments.map(\.start) == full.environments.map(\.start))
        var fields = CompletionFields([6, 8, 9])
        precondition(fields.apply(SourceEdit(at: 6, "abc")))
        precondition(fields.step(back: false)?.position == 11)
        precondition(fields.apply(SourceEdit(at: 11, "🐙")))
        precondition(fields.step(back: true)?.position == 9)
        precondition(fields.step(back: false)?.position == 13)
        precondition(fields.step(back: false)?.position == 14)
        print(
            "PASS  Command context, multiline expansion, existing closers, indentation, inactive examples and field positions"
        )
    }
}
