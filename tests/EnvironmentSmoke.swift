import Foundation

@main struct EnvironmentSmoke {
    static func main() {
        func changes(_ source: String, _ replacement: String, expect: String?, line: UInt = #line) {
            let start = (source as NSString).range(of: "|").location
            let stop = (source as NSString).range(of: "|", options: .backwards).location
            let edit = SourceEdit(NSRange(location: start, length: max(0, stop - start - 1)), replacement)
            let clean = source.replacingOccurrences(of: "|", with: "")
            let pair = EnvironmentLink.update(edit, in: clean as NSString, continuing: nil, pairs: TeXPairs(clean))
            let result = pair.flatMap { SourceEdit.plan([edit, $0.mirror], in: clean as NSString)?.result }
            precondition(
                result == expect, "Bad environment link at \(line) for \(source) → \(String(describing: result))")
        }
        changes(
            #"\begin{|proof|}[Sketch] 📖 \begin{proof}x\end{proof}\end{proof}"#, "equation",
            expect: #"\begin{equation}[Sketch] 📖 \begin{proof}x\end{proof}\end{equation}"#)
        changes(
            "🌟 \\begin  {align|}\r\n😀\r\n\\end {align}", "*", expect: "🌟 \\begin  {align*}\r\n😀\r\n\\end {align*}")
        changes(#"\begin{x-|a|}a\end{x-a}"#, "hello", expect: #"\begin{x-hello}a\end{x-hello}"#)
        changes(#"|\begin{proof}| x\end{proof}"#, #"\begin{align*}"#, expect: #"\begin{align*} x\end{align*}"#)
        changes(
            #"\begin{|abc|}\begin{abc}🍎\end{abc}\end{abc}"#, "",
            expect: #"\begin{}\begin{abc}🍎\end{abc}\end{}"#)
        for text in [
            #"% \begin{|proof|}q\end{proof}"#, #"\verb+\begin{|proof|}q\end{proof}+"#,
            #"\lstinline[language=TeX]!\begin{|proof|}q\end{proof}!"#,
            #"\begin{verbatim}\begin{|proof|}q\end{proof}\end{verbatim}"#,
            #"\begin{|proof|}q\end{proposition}"#, #"\begin{|proof|}q"#,
            #"\begin{|proof|}x\end{wrong}q\end{proof}"#, #"\\begin{|proof|}q\end{proof}"#,
            #"\begin{|proof|}x\begin{a}q\end{proof}\end{a}"#, #"\begin{|document|}q\end{document}"#,
            #"\begin{|minted|}x\end{minted}"#, #"\begin{proof}q\end{|proof|}"#,
            #"\begin{proof}|body|\end{proof}"#, #"\begin{|proof}q|\end{proof}"#,
            #"\newcommand{\open}{\begin{|proof|}}\newcommand{\close}{\end{proof}}"#,
            #"\begin{|}a\end{}"#,
        ] { changes(text, "theorem", expect: nil) }
        changes(#"\begin{|proof|}x\end{proof}"#, #"custom\name"#, expect: nil)
        for word in ["theorem", "equation", "align*", "proof", "custom-name"] {
            var text = #"\begin{proof}x\end{proof}"#
            var linked: EnvironmentLink?
            var at = 7
            for key in [""] + word.map({ String($0) }) {
                let edit = SourceEdit(NSRange(location: at, length: key.isEmpty ? 5 : 0), key)
                let next = EnvironmentLink.update(
                    edit, in: text as NSString, continuing: linked, pairs: TeXPairs(text))!
                text = SourceEdit.plan([edit, next.mirror], in: text as NSString)!.result
                linked = next.next
                at += key.utf16.count
            }
            precondition(text == "\\begin{\(word)}x\\end{\(word)}")
        }
        print("PASS  Environment names, whole openings, partial edits, stars, Vim deletion and unsafe boundaries")
    }
}
