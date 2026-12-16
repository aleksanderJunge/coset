import Foundation

@main struct VimSmoke {
    static func main() throws {
        func buffer(_ string: String) -> VimText {
            var offsets = [0]
            for (i, c) in string.utf16.enumerated() where c == 10 { offsets.append(i + 1) }
            return VimText(text: string as NSString, starts: offsets)
        }
        let tex = buffer("\\textbf{a {nested} proof} and $a+\\$b$.\n\n  Lemma.\n")
        let inside = tex.text.range(of: "nested").location
        func content(_ key: String, from n: Int, outer: Bool = false, count: Int = 1) -> String? {
            tex.object(key, at: n, around: outer, count: count).map { tex.text.substring(with: $0) }
        }
        precondition(content("{", from: inside) == "nested")
        precondition(content("B", from: inside, outer: true, count: 2) == "{a {nested} proof}")
        precondition(content("$", from: tex.text.range(of: "+").location) == "a+\\$b")
        precondition(tex.matchingPair(at: 0) == tex.text.range(of: "} and").location)
        precondition(tex.matchingPair(at: inside - 1) == inside + 6)
        precondition(tex.paragraph(from: inside, direction: 1, count: 1) == tex.starts[1])
        precondition(tex.lastRow == 2 && tex.indent(2) == "  ")
        let mixed = buffer("a👩🏽‍🔬e\u{301} βγ\r\nx\r\n")
        let start = mixed.text.range(of: "e\u{301}").location
        precondition(mixed.step(0, 2) == start && mixed.previous(start) == 1 && mixed.point(3) == 1)
        precondition(mixed.next(start) == start + 2)
        precondition(mixed.lastRow == 1 && mixed.newline == "\r\n")
        precondition(mixed.character(mixed.last(0)) == "γ")
        let words = buffer("one,two   β3\na\n\nthree")
        precondition(words.word("w", from: 0, count: 2) == 4 && words.word("W", from: 0, count: 1) == 10)
        precondition(words.word("b", from: 11, count: 2) == 4 && words.word("e", from: 4, count: 1) == 6)
        precondition(words.wordObject(at: 5, around: true, wide: false) == NSRange(location: 4, length: 6))
        precondition(words.word("w", from: 13, count: 1) == words.starts[2])
        for raw in ["", "a", "\n", "\n\n", "one\n\n", "𐐷𐐷", "α\r\nβ", "x\n👨‍👨‍👧‍👧 👏🏿\n\n"] {
            let b = buffer(raw)
            for i in 0...b.length {
                let p = b.point(i)
                precondition(p >= 0 && p <= b.length && b.point(p) == p)
                for key in ["w", "W", "e", "ge", "b", "B"] {
                    let target = b.word(key, from: p, count: 4)
                    precondition(target >= 0 && target <= b.length)
                }
                precondition(NSMaxRange(b.lineRange(b.row(i), b.lastRow)) <= b.length)
            }
        }
        print("PASS  Vim motions, nested TeX groups, math, Unicode and CRLF")
        let proof = #"""
            🌱 \begin{proof}[A proof]
              % \end{proof}
              \begin{proof}inner\end{proof}
              \verb*|\end{proof}| and \% \begin {align*}
                \left( a + b \right) = \langle x,y\rangle
              \end{align*}
              \begin{verbatim}
                \end{proof}
              \end{verbatim}
              \[ z \] and \(x\) and $$q\$$$ then $a$$b$.
            \end{proof}
            """#
        let paper = buffer(proof)
        let index = TeXPairs(proof)
        func find(_ s: String, last: Bool = false) -> Int {
            let at = paper.text.range(of: s, options: last ? .backwards : []).location
            precondition(at != NSNotFound)
            return at
        }
        let left = find(#"\begin{proof}"#)
        let right = find(#"\end{proof}"#, last: true)
        for at in left..<(left + 13) {
            precondition(index.match(at: at)?.close.location == right)
            precondition(paper.matchingPair(at: at, pairs: index) == right)
        }
        precondition(paper.matchingPair(at: right + 6, pairs: index) == left)
        precondition(index.match(at: find(#"\end{proof}"#)) == nil)
        precondition(index.match(at: find(#"\verb"#) + 8) == nil)
        precondition(index.match(at: find("verbatim}\n") + 14) == nil)
        precondition(index.match(at: find("align*"))?.close.location == find(#"\end{align*}"#))
        precondition(index.match(at: find("left"))?.close.location == find(#"\right"#))
        precondition(index.match(at: find("langle"))?.close.location == find(#"\rangle"#))
        let inner = find("inner")
        precondition(index.enclosing(.environment, at: inner)?.inside == NSRange(location: inner, length: 5))
        precondition(index.enclosing(.environment, at: inner, count: 2)?.open.location == left)
        precondition(
            paper.object("e", at: inner, around: true, count: 2, pairs: index) == index.match(at: left)?.outside)
        precondition(index.match(at: find(#"\["#))?.close.location == find(#"\]"#))
        precondition(index.match(at: find(#"\("#))?.close.location == find(#"\)"#))
        precondition(index.match(at: find("$$q"))?.close.length == 2)
        precondition(index.match(at: find("$a$"))?.close.location == find("$a$") + 2)
        precondition(TeXPairs(#"\begin{a}\begin{b}\end{a}\end{b}"#).match(at: 0) == nil)
        precondition(TeXPairs(#"\\begin{a}literal\\end{a}"#).match(at: 1) == nil)
        precondition(TeXPairs(#"\begin{unfinished}"#).match(at: 2) == nil)
        precondition(TeXPairs("").match(at: 0) == nil)
        let stray = #"\end{broken} \begin{proof}x\end{proof}"#
        precondition(TeXPairs(stray).jump(at: 5, before: stray.utf16.count) == nil)
        let tabbed = buffer("a🧩z\n\tZ\nx\naβz")
        let slices = tabbed.block(from: 1, through: tabbed.starts[3] + 1, tab: 4)
        precondition(slices.map { tabbed.text.substring(with: $0) } == ["🧩", "\t", "β"])
        print("PASS  Matched TeX environments, math, escaped input, comments and literal examples")
        var local = VimConfig()
        let templates = #"""
            set nosmoothscroll
            call SurroundRegister('g', 'qq', "\\textsc{\r}")
            call SurroundRegister('g', 'i', "<i>\r</i>")
            call SurroundUnregister('g', 'i')
            """#
        precondition(local.load(templates).isEmpty)
        precondition(local.surrounds == ["qq": .init("\\textsc{", "}")])
        precondition(!local.options.smoothScroll)
        precondition(local.load("call SurroundRegister('g','a', system('no'))").count == 1)
        precondition(local.load(#"call SurroundRegister('g','a', "bad\rbad\r")"#).count == 1)
        precondition(local.surrounds.count == 1)
        var input = VimSurround.Input()
        guard case .more = input.read("q", templates: local.surrounds),
            case .wrap(let wrapper) = input.read("q", templates: local.surrounds)
        else { fatalError("template prefix") }
        precondition(wrapper == local.surrounds["qq"])
        precondition(local.load(#"let g:surround_insert_tail = "<++>""#).isEmpty)
        precondition(local.surroundTail == "<++>")
        precondition(local.load(#"let g:surround_insert_tail = system("anything")"#).count == 1)
        var prompts = VimConfig()
        precondition(
            prompts.load(#"call SurroundRegister('g', 'qq', "\\begin{\1Environment \1}\r\\end{\1\1}")"#).isEmpty)
        let global = prompts.surrounds["qq"]
        precondition(prompts.load(#"call SurroundRegister('b', 'qq', "\\boldsymbol{\r}")"#).isEmpty)
        precondition(prompts.surrounds["qq"] != global)
        precondition(
            prompts.load(#"call SurroundUnregister('b', 'qq')"#).isEmpty && prompts.surrounds["qq"] == global)
        precondition(prompts.load(#"call SurroundRegister('g','no', "\1lost\r}")"#).count == 1)
        var ask = VimSurround.Input()
        for key in ["q", "q", "s", "e", "t"] {
            guard case .more = ask.read(key, templates: prompts.surrounds) else { fatalError("template prompt") }
        }
        precondition(ask.hint == "Environment ")
        guard case .wrap(let named) = ask.read("<CR>", templates: prompts.surrounds) else {
            fatalError("missing prompt result")
        }
        precondition(named == .init("\\begin{set}", "\\end{set}"))
        let innerCommand = buffer(#"\emph{one \textbf{nested} two}"#)
        let innerAt = innerCommand.text.range(of: "nested").location
        let outerCommand = VimSurround.customTarget(.init("\\emph{", "}"), in: innerCommand, at: innerAt, count: 1)
        precondition(outerCommand?.right.location == innerCommand.length - 1)

        let env = VimSurround.Prompt.environment
        precondition(env.wrapper("tabular}{lc") == .init("\\begin{tabular}{lc}", "\\end{tabular}"))
        precondition(env.wrapper("proof[Sketch]") == .init("\\begin{proof}[Sketch]", "\\end{proof}"))
        precondition(env.wrapper("proof}huh") == nil && env.wrapper("align*") != nil)
        precondition(VimSurround.Prompt.tag.wrapper("span title=\"A\"") == .init("<span title=\"A\">", "</span>"))
        precondition(VimSurround.Prompt.tag.wrapper("/invalid") == nil)
        func unwrap(_ s: String, _ key: String, _ n: String, _ count: Int = 1) -> String? {
            let b = buffer(s)
            guard
                let edges = VimSurround.target(
                    key, in: b, pairs: TeXPairs(s), at: b.text.range(of: n).location, count: count)
            else { return nil }
            let plan = VimSurround.plan(
                edges, wrapper: .empty, style: .inline, extraSpace: false, in: b, indent: "  ")
            return SourceEdit.plan(plan.edits, in: b.text)?.result
        }
        precondition(unwrap("(( x ))", "(", "x") == "(x)")
        precondition(unwrap("(( x ))", ")", "x") == "( x )")
        precondition(unwrap("(( x ))", "b", "x", 2) == "( x )")
        precondition(unwrap("<a><b>🌱</b></a>", "t", "🌱", 2) == "<b>🌱</b>")
        precondition(unwrap("<a><!-- <b> --><b p='>'>🌱</b></a>", "t", "🌱") == "<a><!-- <b> -->🌱</a>")
        precondition(unwrap("\\emph{\\textbf{Ω}}", "c", "Ω", 2) == "\\textbf{Ω}")
        precondition(unwrap("\\begin{proof}Ω\\end{proof}", "l", "Ω") == "Ω")
        precondition(unwrap("$$x+y$$", "$", "y") == "x+y")
        precondition(unwrap("\\emph{α}", "c", "\\") == "α")
        precondition(unwrap("sin(α)", "f", "s") == "α")
        precondition(unwrap("A /B/", "/", "B") == "A B")
        precondition(unwrap("x \\$5", "$", "x") == nil)
        let example = buffer("  🌱\r\n  z\r\n")
        let lines = VimSurround.Edges(wrapping: NSRange(location: 2, length: example.end(1) - 2))
        let multi = VimSurround.plan(
            lines, wrapper: .init("{", "}"), style: .indented, extraSpace: false, in: example, indent: "  ")
        precondition(SourceEdit.plan(multi.edits, in: example.text)?.result == "  {\r\n    🌱\r\n    z\r\n  }\r\n")
        precondition(SourceEdit.plan([.init(at: 3, "X")], in: example.text) == nil)
        precondition(SourceEdit.plan([.init(at: 0, "("), .init(at: 0, ")")], in: "")?.result == "()")
        precondition(
            SourceEdit.plan([.init(NSRange(location: 0, length: 2), ""), .init(at: 1, "!")], in: "ab") == nil)
        print("PASS  Surround targets, prompts, safe templates, Unicode boundaries and disjoint edits")

        let base = FileManager.default.temporaryDirectory.appendingPathComponent("VimSmoke-" + UUID().uuidString)
        let suite = "studio.coset.test." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: base)
        }
        let prefs = VimSettings(defaults: defaults, home: base)
        precondition(
            !prefs.enabled && prefs.files.isEmpty && !FileManager.default.fileExists(atPath: prefs.personal.path))
        try prefs.addPersonal()
        let custom = base.appendingPathComponent("paper.vim")
        let rc = #"""
            set nonu relativenumber ts=8 sw=4 noet ignorecase smartcase
            let mapleader = " "
            inoremap jk <Esc>
            nnoremap <silent> <leader>w :w<CR>
            vnoremap <leader>y "+y
            """#
        try rc.write(to: custom, atomically: true, encoding: .utf8)
        prefs.add([custom, custom])
        precondition(prefs.files.count == 2 && prefs.config == VimConfig())
        prefs.activate(true)
        precondition(prefs.issues.isEmpty && prefs.config.options.number == false)
        precondition(prefs.config.options.relativeNumber && prefs.config.options.indent == "\t")
        precondition(prefs.config.mappings[.normal]?.first == .init(keys: [" ", "w"], output: [":", "w", "<CR>"]))
        precondition(prefs.config.mappings[.visual]?.first?.output == ["\"", "+", "y"])
        precondition(prefs.config.mappings[.insert]?.first?.output == ["<Esc>"])
        prefs.set(prefs.files[1], enabled: false)
        precondition(prefs.config.options.number == true && prefs.config.mappings.isEmpty)
        let again = VimSettings(defaults: defaults, home: base)
        precondition(again.enabled && again.files == prefs.files && again.config == prefs.config)
        try
            ("set shiftwidth=6\nif 1\nset nowrap\nendif\nsource local.vim\n!touch ignored\nset ts=999\ninoremap <Esc> o")
            .write(to: custom, atomically: true, encoding: .utf8)
        again.set(again.files[1], enabled: true)
        precondition(again.config.options.shiftWidth == 6 && again.config.options.wrap == nil)
        precondition(again.issues[custom.path]?.count == 5 && again.config.mappings.isEmpty)
        try FileManager.default.removeItem(at: custom)
        again.reload()
        precondition(again.issues[custom.path]?.count == 1 && again.config.options.shiftWidth == 2)
        again.remove(again.files[0])
        precondition(FileManager.default.fileExists(atPath: prefs.personal.path))
        again.activate(false)
        precondition(!again.enabled && again.issues.isEmpty && again.config == VimConfig())
        print("PASS  Local Vim configuration, precedence, saved toggles, unsupported and missing files")
    }
}
