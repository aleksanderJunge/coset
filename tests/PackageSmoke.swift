import Foundation

@main struct PackageSmoke {
    static func check(_ ok: Bool, _ why: String, line: UInt = #line) {
        if !ok {
            print("FAIL  Package check \(line): \(why)")
            exit(1)
        }
    }
    static func main() throws {
        let local = ReferenceIndex.Cache(useInstalled: false)
        func build(
            _ cache: ReferenceIndex.Cache, _ files: [String: String], _ proposals: [String: ReviewText] = [:],
            original: Bool = false, master: String = "paper.tex"
        ) -> CommandCatalog {
            cache.build(
                .init(
                    master: master, files: files.keys.map { ProjectFile(["id": $0, "path": $0]) }, sources: files,
                    proposals: proposals, originalOnly: original)
            )
            .catalog
        }
        let special = ReferenceIndex.Cache(useInstalled: false)
        var simple = [
            "paper.tex": #"\usepackage{addon}"#,
            "other.sty": #"\newcommand{\other}{}"#,
            "addon.sty": #"""
            \DeclareOption{inline}{\newenvironment{mylist*}{}{}}
            \@ifpackageloaded{other}{\newcommand{\optional}{}}
                {\newcommand{\fallback}{}}
            \def\bookmark{\def\hidden{}}
            \newcommand{\common}{x}
            """#,
        ]
        let normal = build(special, simple)
        check(
            normal.lookup("optional", environment: false) == nil
                && normal.lookup("fallback", environment: false) != nil
                && normal.lookup("mylist*", environment: true) == nil
                && normal.lookup("hidden", environment: false) == nil,
            "conditional names without options")
        simple["paper.tex"] = #"\usepackage[inline]{addon}\usepackage{other}"#
        let enabled = build(special, simple)
        check(
            enabled.lookup("optional", environment: false) != nil
                && enabled.lookup("fallback", environment: false) == nil
                && enabled.lookup("mylist*", environment: true) != nil
                && enabled.lookup("common", environment: false) != nil,
            "conditional names with options and dependency")
        simple["paper.tex"] = #"\PassOptionsToPackage{inline}{addon}\usepackage{addon}"#
        check(build(special, simple).lookup("mylist*", environment: true) != nil, "forwarded options")
        print("PASS  Explicit and forwarded options, package-loaded branches and private aliases")
        let source = #"""
            \documentclass{ownclass}
            \input{preamble}
            \newcommand{\myMap}[2]{#1\to #2}
            \newcommand{\alias}[2][0]{#1+#2}
            \newtheorem{prop}[thm]{Proposition}
            \newenvironment{customproof}{\begin{proof}}{\end{proof}}
            \DeclareMathOperator*{\argmax}{arg\,max}
            \newcommand{\fake}{\usepackage{inactive}}
            \newcommand\fakeAgain[1]{\usepackage{inactive}}
            \def\deferred#1{\usepackage{inactive}}
            \NewDocumentCommand{\unused}{m}{\usepackage{inactive}}
            % \usepackage{inactive}
            \begin{document}
            \verb+\usepackage{inactive}+
            \begin{verbatim}\usepackage{inactive}\end{verbatim}
            \end{document}\usepackage{inactive}
            """#
        let preamble = "\\usepackage[round, blue]{first, % rest\nsecond}\n"
        var group = [
            "paper.tex": source, "preamble.tex": preamble, "other.tex": "\\usepackage{inactive}",
            "ownclass.cls": #"\RequirePackage{first}\DeclareRobustCommand{\fromClass}{H}"#,
            "first.sty": #"\RequirePackage{loop}\NewDocumentCommand{\myColor}{s O{blue} m}{#3}"#,
            "loop.sty": #"\RequirePackage{first}\DeclarePairedDelimiter{\norm}{a}{b}"#,
            "second.sty": #"\newcommand\fromSecond[1]{#1}\def\internal@name{X}\def\simple#1#2{#1#2}"#,
            "inactive.sty": #"\newcommand{\absent}{Q}"#,
        ]
        let catalog = build(local, group)
        for (command, args) in [
            ("myMap", 2), ("alias", 1), ("fromSecond", 1), ("simple", 2), ("norm", 1), ("myColor", 1),
        ] {
            check(catalog.lookup(command, environment: false)?.arguments == args, "arity of \(command)")
        }
        for word in ["myMap", "fromClass", "fromSecond", "myColor", "norm", "argmax", "section"] {
            check(catalog.lookup(word, environment: false) != nil, "missing \(word)")
        }
        for word in ["absent", "internal", "internal@name", "proof", "prop"] {
            check(catalog.lookup(word, environment: false) == nil, "leaked \(word)")
        }
        check(catalog.search("proposition", environment: true).first?.name == "prop", "search by theorem title")
        check(catalog.lookup("customproof", environment: true) != nil, "environment")
        group["paper.tex"]! += " Ordinary typing"
        _ = build(local, group)
        check(local.commands.builds == 1, "rebuilt catalogue during typing")
        group["second.sty"] = #"\newcommand{\replacement}{x}"#
        let changed = build(local, group)
        check(
            changed.lookup("replacement", environment: false) != nil
                && changed.lookup("fromSecond", environment: false) == nil, "local package update")
        group["preamble.tex"] = ""
        check(build(local, group).lookup("replacement", environment: false) == nil, "import removal")
        let proposed = [
            "preamble.tex": ReviewText(
                "",
                [
                    ProposedEdit(
                        id: "p", range: NSRange(location: 0, length: 0),
                        replacement: preamble, author: "B", editable: false, hasDiscussion: false)
                ])
        ]
        let suggested = build(local, group, proposed)
        check(
            suggested.lookup("replacement", environment: false)?.proposed == true
                && suggested.lookup("myMap", environment: false)?.proposed == false, "proposed package")
        check(
            build(local, group, proposed, original: true).lookup("replacement", environment: false) == nil,
            "Original leaked a package")
        let switched = build(local, group, master: "other.tex")
        check(
            switched.lookup("absent", environment: false) != nil
                && switched.lookup("myMap", environment: false) == nil, "master change")
        check(
            !TeXDeclarations.literalPath("../danger") && !TeXDeclarations.literalPath("/external")
                && !TeXDeclarations.literalPath("\\macro"), "nonliteral paths")
        print(
            "PASS  Project macros, theorem titles, class and package dependencies, cycles, cache and proposal boundaries without MacTeX"
        )

        guard FileManager.default.fileExists(atPath: "/Library/TeX/Root/texmf-dist/ls-R") else { return }
        let packages = ReferenceIndex.Cache()
        let names = [
            "booktabs", "graphicx", "amssymb", "amsmath", "stmaryrd", "amsthm", "physics", "mathtools", "mathrsfs",
            "tikz",
        ]
        let imports = "\\usepackage{" + names.joined(separator: ",") + "}\n"
        var files = ["paper.tex": "\\input{preamble}\n", "preamble.tex": imports]
        let time = Date()
        let loaded = build(packages, files)
        let system = TeXPackages()
        for (command, package) in [
            ("toprule", "booktabs"), ("includegraphics", "graphicx"), ("mathbb", "amssymb"), ("boxdot", "amssymb"),
            ("llbracket", "stmaryrd"), ("qedhere", "amsthm"), ("ket", "physics"), ("mathclap", "mathtools"),
            ("mathscr", "mathrsfs"),
        ] where system.read(package + ".sty") != nil {
            guard let match = loaded.lookup(command, environment: false) else {
                check(false, "missing \\“\(command)” from \(package)")
                return
            }
            check(match.line > 0 && !match.proposed, "missing source location")
            print("  \\" + command, match.location)
        }
        for (env, package) in [("align*", "amsmath"), ("proof", "amsthm"), ("tikzpicture", "tikz")]
        where system.read(package + ".sty") != nil {
            check(loaded.lookup(env, environment: true) != nil, "missing \(env)")
        }
        print(
            "  Loaded \(loaded.count) choices across \(packages.commands.packageScans) external files in \(Int(-time.timeIntervalSinceNow * 1000)) ms"
        )
        let scans = packages.commands.packageScans
        for n in 1...30 {
            files["paper.tex"]! += "a"
            let same = build(packages, files)
            check(
                same.count == loaded.count && packages.commands.packageScans == scans
                    && packages.commands.builds == 1, "reloaded during key \(n)")
        }
        files["preamble.tex"] = ""
        let removed = build(packages, files)
        check(
            removed.lookup("toprule", environment: false) == nil
                && removed.lookup("llbracket", environment: false) == nil
                && removed.lookup("proof", environment: true) == nil, "package removal")
        files["preamble.tex"] = imports
        files["booktabs.sty"] = #"\newcommand{\localOnly}{}"#
        let shadow = build(packages, files)
        check(
            shadow.lookup("localOnly", environment: false) != nil
                && shadow.lookup("toprule", environment: false) == nil, "local package precedence")
        print("PASS  MacTeX command and environment lookup, dependencies, caching, removal and local overrides")

        let actual = ReferenceIndex.Cache()
        let main = ProjectFile(["id": "m", "path": "paper.tex"])
        func compiled(_ text: String, _ names: Set<String>? = nil) -> CommandCatalog {
            actual.build(
                .init(
                    master: "m", files: [main], sources: ["m": text],
                    proposals: [:], installedPackages: names)
            )
            .catalog
        }
        let base = #"\documentclass{article}\usepackage{xcolor}"#
        let trace: Set<String> = ["article.cls", "xcolor.sty", "booktabs.sty"]
        let first = compiled(base, trace)
        if system.read("booktabs.sty") != nil {
            check(first.lookup("toprule", environment: false) != nil, "indirect dependency")
            check(
                compiled(base + "\nHello").lookup("toprule", environment: false) != nil,
                "body edit discarded verified imports")
            let changed = compiled(#"\documentclass{article}\usepackage[table]{xcolor}"#)
            check(
                changed.installedPackages == nil && changed.lookup("toprule", environment: false) == nil,
                "stale packages after option change")
            _ = compiled(base, trace)
            let refreshed = compiled(base, ["article.cls", "xcolor.sty"])
            check(
                refreshed.lookup("toprule", environment: false) == nil,
                "new pass did not replace indirect dependencies")
        }
        let links = compiled(#"\documentclass{article}\usepackage{hyperref,cleveref}"#)
        if system.read("hyperref.sty") != nil {
            check(links.lookup("href", environment: false)?.arguments == 2, "missing hyperlink")
            check(
                links.lookup("textcolor", environment: false) == nil, "bookmark substitute escaped into the paper")
            check(
                !links.search("", environment: false).contains { $0.origin == "psdextra.def" },
                "optional PDF encodings")
        }
        if system.read("biblatex.sty") != nil && system.read("numeric.cbx") != nil {
            let refs = compiled(#"\usepackage[style=numeric]{biblatex}"#)
            check(refs.lookup("textcite", environment: false)?.arguments == 1, "citation style")
            check(refs.lookup("citeauthor", environment: false)?.arguments == 1, "biblatex public command")
        }
        if system.read("enumitem.sty") != nil {
            check(
                compiled(#"\usepackage{enumitem}"#).lookup("enumerate*", environment: true) == nil,
                "inline list without option")
            check(
                compiled(#"\usepackage[inline]{enumitem}"#).lookup("enumerate*", environment: true) != nil,
                "inline list with option")
        }
        if system.read("siunitx.sty") != nil {
            let numbers = compiled(#"\usepackage{siunitx}"#)
            if let quantity = numbers.lookup("qty", environment: false) {
                check(quantity.arguments == 2, "argument processors in siunitx")
            }
        }
        print(
            "PASS  Compiled dependencies, option changes, PDF bookmark aliases, citation styles and package arguments"
        )

        if system.read("tikz.sty") != nil {
            let diagram = compiled(#"\usepackage{tikz,pgfplots}"#)
            func offers(_ input: String, _ name: String) -> Bool {
                let slot = CommandSlot.find(TeXReferences(input), at: input.utf16.count, automatic: true)
                return slot?.choices(diagram).contains { $0.name == name } ?? false
            }
            check(!offers(#"\dra"#, "draw"), "drawing command outside picture")
            check(offers(#"\begin{tikzpicture}\dra"#, "draw"), "drawing command inside picture")
            check(offers(#"\begin{tikzpicture}\begin{scope}\no"#, "node"), "node inside nested picture")
            check(!offers(#"\begin{tikzpicture}\end{tikzpicture}\no"#, "node"), "node after picture")
            if system.read("pgfplots.sty") != nil {
                check(offers(#"\begin{tikzpicture}\begin{ax"#, "axis"), "axis environment")
                check(offers(#"\begin{tikzpicture}\begin{axis}\addpl"#, "addplot"), "plot inside axis")
                check(!offers(#"\begin{tikzpicture}\addpl"#, "addplot"), "plot outside axis")
            }
            print("PASS  TikZ and pgfplots commands follow the enclosing environment")
        }
    }
}
