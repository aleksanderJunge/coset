import Foundation

@main struct CitationSmoke {
    static func check(_ yes: Bool, _ why: String, line: UInt = #line) {
        if !yes {
            print("FAIL citation check \(line): \(why)")
            exit(1)
        }
    }

    static func input(
        _ sources: [String: String], master: String = "main.tex",
        proposals: [String: ReviewText] = [:], original: Bool = false
    ) -> ReferenceIndex.Input {
        .init(
            master: master, files: sources.keys.map { ProjectFile(["id": $0, "path": $0]) },
            sources: sources, proposals: proposals, originalOnly: original)
    }

    static func replace(_ before: String, _ expected: String, key: String = "judson") {
        let p = (before as NSString).range(of: "|").location
        let text = before.replacingOccurrences(of: "|", with: "")
        check(ReferenceArgument.possible(text as NSString, at: p), "gate missed " + before)
        let doc = TeXReferences(text)
        guard let arg = doc.argument(at: p) else {
            check(false, "slot " + before)
            return
        }
        check(TeXReferences.citations.contains(arg.command), "wrong command " + before)
        let (edit, caret) = arg.completion(key)
        let result = (text as NSString).replacingCharacters(in: edit.range, with: edit.text)
        let marked = (result as NSString).replacingCharacters(in: NSRange(location: caret, length: 0), with: "|")
        check(marked == expected, "wanted \(expected), got \(marked)")
    }

    static func main() throws {
        let demo = ["main.tex", "sections/counting.tex", "references.bib"]
        var files = Dictionary(
            uniqueKeysWithValues: try demo.map { path in
                (path, try String(contentsOfFile: "demo/" + path, encoding: .utf8))
            })
        let cache = ReferenceIndex.Cache()
        let example = cache.build(input(files))
        let judson = example.citations.targets.first
        check(judson?.key == "judson" && judson?.location == "references.bib · 1", "demo key and location")
        check(
            judson?.title == "Abstract Algebra: Theory and Applications"
                && judson?.citation?.authors == "Thomas W. Judson" && judson?.citation?.year == "2025",
            "demo details")
        for q in [
            "", "jud", "JUDSON", "Thomas", "W. jud", "Abstract Alge", "algebra theory", "2025",
            "Applications", "judson    202", "Thomas algebra", "Judson 2025 abstract",
        ] {
            check(example.matches(q, command: "cite").map(\.key) == ["judson"], "demo query “\(q)”")
        }
        check(example.matches("judson", command: "ref").isEmpty, "no citations in label search")
        check(example.matches("thm:lagrange", command: "cite").isEmpty, "no labels or notes in citations")
        check(example.documents["references.bib"] == nil && cache.bibliographyScans == 1, "parse bibliography once")
        for prefix in ["", "A", "Abstract ", "Abstract A", "Abstract Algebra"] {
            let start = "\\cite{" + prefix
            files["main.tex"] = start + "\n\\bibliography{references}\n"
            let index = cache.build(input(files), focus: ("main.tex", start.utf16.count))
            let arg = index.documents["main.tex"]?.argument(at: start.utf16.count)
            check(arg?.query(at: start.utf16.count) == prefix.trimmingCharacters(in: .whitespaces), "phrase")
            check(cache.bibliographyScans == 1, "writing in main rebuilt bibliography")
        }
        replace(#"\cite{|"#, #"\cite{judson}|"#)
        replace(#"🧮 See \cite{Abstract Al| in this paragraph."#, #"🧮 See \cite{judson}| in this paragraph."#)
        replace(#"\citet*{Ju|d}"#, #"\citet*{judson}|"#)
        replace(#"\citep[Ch. 6]{other,jud|}"#, #"\citep[Ch. 6]{other,judson}|"#)
        replace(#"\citep[see][p.~3]{abc,   Thomas J| , next}"#, #"\citep[see][p.~3]{abc,   judson| , next}"#)
        replace(#"\cite[see {\S~2}][pp. 3--5]{other, Abstract A|"#, #"\cite[see {\S~2}][pp. 3--5]{other, judson}|"#)
        replace(#"\parencite[compare \ref{ex}]{Tho|}"#, #"\parencite[compare \ref{ex}]{judson}|"#)
        replace("\\textcite[see][p. 7]{old,\n  Judson|}", "\\textcite[see][p. 7]{old,\n  judson}|")
        replace(#"\nocite{Ju|}"#, #"\nocite{judson}|"#)
        for command in TeXReferences.citations {
            replace("\\" + command + "{Thom|}", "\\" + command + "{judson}|")
        }
        for text in [
            #"\nocite{*}"#, #"\verb|\cite{a}|"#, #"\cite{a\key}"#, #"\cite[see {x}]"#,
            #"\mycite{jud}"#, #"\\cite{jud}"#, #"% \cite{jud}"#, #"\begin{minted}{tex}\cite{a}\end{minted}"#,
        ] {
            check(TeXReferences(text).argument(at: max(0, text.utf16.count - 1)) == nil, "ignored command " + text)
        }
        print("PASS  Demo author, title, year, acronym, multiword queries, optional notes, lists and cursors")

        let records = #"""
            % @article{notHere, title="Caption"}
            @comment{Example @article{ignore, title={False start}}}
            @preamble{"Do not use as an entry"}
            @String{series = "Finite "}
            @ARTICLE{G:31,
                AUTHOR = {G{\"o}del, Kurt and Noether, Emmy and {A and B Group}},
                TITLE = series # "{G}roups and {S}ets",
                year = 1931,
                url = {https://invalid.example/a#b}
            }
            @book( other,
                title = "The {Art} of {Algebra} and \emph{Logic}",
                editor = {von Neumann, John and M{\"u}ller, Anna},
                date = {2024-01-03}
            )
            @inproceedings{emoji-🌻,
              author = "Ren{\'e} Descartes and {\v S}imek, Jan",
              title = {Computation
                   with {nested {groups}}, \LaTeX{} and $x^2$}
            }
            @misc{bare, howpublished = "somewhere"}
            @article{bad key, title={Skip me}}
            @article{still-in-progress, title={Not finished
            @book{following, title={Following the broken record}}
            """#
        let bib = BibTeX(records)
        check(
            bib.entries.map(\.label.key) == ["G:31", "other", "emoji-🌻", "bare", "following"],
            "entry boundaries \(bib.entries.map(\.label.key))")
        check(
            bib.entries[0].credit.authors == "Kurt Gödel, Emmy Noether, A and B Group",
            "names \(bib.entries[0].credit.authors)")
        check(bib.entries[0].label.detail == "Finite Groups and Sets", "string concatenation")
        check(
            bib.entries[1].credit.year == "2024"
                && bib.entries[1].credit.authors == "John von Neumann, Anna Müller", "editor and date")
        check(
            bib.entries[2].credit.authors == "René Descartes, Jan Šimek",
            "braced accents \(bib.entries[2].credit.authors)")
        for source in [records, "🌞\r\n" + records.replacingOccurrences(of: "\n", with: "\r\n")] {
            let doc = BibTeX(source)
            for item in doc.entries {
                let key = item.label
                let prefix = (source as NSString).substring(to: key.range.location)
                check((source as NSString).substring(with: key.range) == key.key, "UTF-16 key")
                check(key.line == 1 + prefix.filter(\.isNewline).count, "line for \(key.key)")
            }
        }
        let complete = "@article{example, title={The Title},author={Anonymous, A}, year=2020}"
        for n in 0...complete.count {
            let source = String(complete.prefix(n)) + "\r\n   @book{next, title={Next entry}}\n"
            check(BibTeX(source).entries.last?.label.key == "next", "lost next record after character \(n)")
        }
        let wrapped = TeXReferences("\\bibliography{%\n  books, % selected authors\n  articles.bib\n}")
        check(wrapped.bibliographies == ["books", "articles.bib"], "line comments in bibliography declarations")
        for value in ["Gödel", "René D ", "given an", "O'Ne", ""] {
            let before = #"\citep[Ch. 6]{other, Ju,next}\ref{res}"#
            let changed = before.replacingOccurrences(of: "Ju", with: value)
            let at = (changed as NSString).range(of: ",next").location
            let fast = TeXReferences(before).updatingKey(in: changed, caret: at)
            check(fast?.arguments == TeXReferences(changed).arguments, "comma slot update " + value)
        }
        let graph = [
            "paper/main.tex":
                #"\input{sec/intro}\label{other}\bibliography{../shared/all, local.bib, ../shared/all}\end{document}\bibliography{unused}"#,
            "paper/sec/intro.tex": #"""
            % \bibliography{unused}
            \verb|\bibliography{unused}|
            \begin{verbatim}\addbibresource{unused.bib}\end{verbatim}
            \newcommand{\fiction}{\bibliography{unused}}
            \addbibresource[location=local]{regional.bib}
            \bibliography{\unknown}\input{../main}
            """#,
            "shared/all.bib": records,
            "paper/local.bib": #"@misc{other, title={Two locations}}"#,
            "paper/sec/regional.bib": #"@book{fisher, author="Fisher, Alicia", title="A theory of diagrams"}"#,
            "paper/unused.bib": "@misc{inactive, title={Unused}}",
            "other.tex": #"\bibliography{paper/unused}"#,
            "paper/notes.tex": #"\bibliography{unused}"#,
        ]
        let active = cache.build(input(graph, master: "paper/main.tex"))
        check(
            active.citations.documents.count == 3 && active.citations.targets.count == 7,
            "only linked files once \(active.citations.documents.keys)")
        check(
            active.definitions("other").count == 1 && active.definitions("other", command: "cite").count == 2,
            "key namespaces and duplicate keys")
        for (q, key) in [
            ("godel", "G:31"), ("Gödel", "G:31"), ("kurt noether", "G:31"), ("Finite Emmy 193", "G:31"),
            ("von neumann", "other"), ("MULLER", "other"), ("logic art 2024", "other"), ("descartes", "emoji-🌻"),
            ("simek", "emoji-🌻"), ("Fisher", "fisher"), ("LaTeX", "emoji-🌻"), ("2024", "other"),
        ] {
            check(active.matches(q, command: "citet").first?.key == key, "bibliographic match " + q)
        }
        let alternate = cache.build(input(graph, master: "other.tex"))
        check(alternate.citations.targets.map(\.key) == ["inactive"], "changing master")
        print(
            "PASS  Nested BibTeX, quotes, comments, macros, Unicode, diacritics, organization, broken records, scope and duplicates"
        )

        let plain = #"@book{key1, author = "Knuth, Donald", title={Title}}"#
        let addition = "\n@book{pending, title={Forthcoming}, author={Jane Researcher}}"
        let sources = [
            "main.tex": #"\bibliography{refs}"#, "refs.bib": plain, "extra.bib": #"@misc{extra, title = "Essays"}"#,
        ]
        func patch(_ tag: String, _ start: Int, _ length: Int, _ replacement: String) -> ProposedEdit {
            ProposedEdit(
                id: tag, range: NSRange(location: start, length: length), replacement: replacement, author: "A",
                editable: true, hasDiscussion: false)
        }
        let proposed = [
            "main.tex": ReviewText(sources["main.tex"]!, [patch("extra", 0, 0, #"\bibliography{extra}"#)]),
            "refs.bib": ReviewText(
                plain,
                [
                    patch("metadata", (plain as NSString).range(of: "Title").location, 5, "New title"),
                    patch("new", plain.utf16.count, 0, addition),
                ]),
        ]
        let shared = cache.build(input(sources, proposals: proposed))
        check(shared.citations.targets.map(\.key) == ["extra", "key1", "pending"], "visible citation order")
        check(
            shared.citations.targets.map(\.proposed) == [true, false, true],
            "new sources, changes to metadata, pending key")
        let approved = cache.build(input(sources, proposals: proposed, original: true))
        check(
            approved.citations.targets.map(\.key) == ["key1"] && approved.citations.targets[0].title == "Title",
            "approved only")
        let renamed = ["refs.bib": ReviewText(plain, [patch("rename", 6, 4, "renamed")])]
        let edited = cache.build(input(sources, proposals: renamed))
        check(
            edited.citations.targets.first?.key == "renamed" && edited.citations.targets.first?.proposed == true,
            "renamed key")
        var changes = sources
        changes["refs.bib"] = plain.replacingOccurrences(of: "Donald", with: "Duncan")
        let refreshed = cache.build(input(changes))
        check(
            refreshed.matches("donald", command: "cite").isEmpty
                && refreshed.matches("Duncan", command: "cite").first?.key == "key1", "metadata invalidation")
        changes["refs.bib"] = nil
        let absent = cache.build(input(changes))
        check(absent.citations.targets.isEmpty && absent.citations.documents.isEmpty, "no deleted files")
        print("PASS  Citation scope and visibility follow additions, edits, renames, original text and deletion")
    }
}
