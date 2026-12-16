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
