import Foundation

struct CommandChoice: Equatable {
    let name: String
    let environment: Bool
    let arguments: Int?
    let title: String
    let origin: String
    let line: Int
    var proposed = false
    var fieldCount: Int {
        if let arguments, (1...9).contains(arguments) { return arguments }
        return 0
    }
    var key: String { environment ? name : "\\" + name }
    var location: String { line <= 0 ? origin : origin + " · " + String(line) }
}

/// A project-scoped set of visible commands. Build once per change to
/// imports or declarations. Filtering never opens a package or runs TeX.
struct CommandCatalog {
    private struct Entry {
        let item: CommandChoice
        let folded: String
        let title: String
        let local: Bool
    }
    private(set) var installedPackages: Set<String>?
    private var commands: [Entry] = []
    private var environments: [Entry] = []
    private var names: [String: Int] = [:]
    private var envNames: [String: Int] = [:]
    var count: Int { commands.count + environments.count }

    func lookup(_ name: String, environment: Bool) -> CommandChoice? {
        if environment { return envNames[name].map { environments[$0].item } }
        return names[name].map { commands[$0].item }
    }

    private mutating func add(_ choice: CommandChoice, local: Bool) {
        let entry = Entry(
            item: choice, folded: choice.name.lowercased(), title: choice.title.lowercased(), local: local)
        if choice.environment {
            guard envNames[choice.name] == nil else { return }
            envNames[choice.name] = environments.count
            environments.append(entry)
        } else {
            guard names[choice.name] == nil else { return }
            names[choice.name] = commands.count
            commands.append(entry)
        }
    }

    func search(_ query: String, environment: Bool) -> [CommandChoice] {
        let items = environment ? environments : commands
        if query.isEmpty { return items.map(\.item) }
        let folded = query.lowercased()
        var results = Array(repeating: [CommandChoice](), count: 6)
        for entry in items {
            let item = entry.item
            let rank: Int
            if item.name == query {
                rank = 0
            } else if item.name.hasPrefix(query) {
                rank = entry.local ? 1 : 2
            } else if entry.folded.hasPrefix(folded) {
                rank = 3
            } else if environment && entry.title.hasPrefix(folded) {
                rank = 4
            } else if query.utf8.count >= 3 && entry.folded.contains(folded) {
                rank = 5
            } else {
                continue
            }
            results[rank].append(item)
        }
        return results.flatMap { $0 }
    }

    private static let standard: [CommandChoice] = {
        var items = [CommandChoice]()
        func append(_ list: String, arguments: Int? = nil, environments: Bool = false) {
            for word in list.split(separator: " ") {
                items.append(
                    CommandChoice(
                        name: String(word), environment: environments, arguments: arguments,
                        title: "", origin: "LaTeX", line: 0))
            }
        }
        append(
            "begin end documentclass usepackage section section* subsection subsection* subsubsection subsubsection* paragraph title author date textbf textit texttt textrm textsc textsf textsl emph underline footnote label cite nocite ref pageref include input caption bibliography bibliographystyle sqrt overline hat bar vec dot ddot tilde mathbf mathrm mathsf mathit mathtt mathcal mathnormal phantom hspace vspace hbox mbox vbox",
            arguments: 1)
        append("frac stackrel", arguments: 2)
        append("multicolumn", arguments: 3)
        append(
            "overbrace underbrace subparagraph mathop mathbin mathrel mathord mathopen mathclose mathpunct mathinner fbox ensuremath vphantom hphantom",
            arguments: 1)
        append("hfill vfill smallskip medskip bigskip displaystyle textstyle scriptstyle scriptscriptstyle")
        append(
            "maketitle centering indent noindent newpage clearpage linebreak newline pagebreak tableofcontents item linewidth textwidth textheight newcommand renewcommand newenvironment newtheorem providecommand inputlineno today TeX LaTeX ldots cdots dots quad qquad left right big Big bigg Bigg bigl bigr cos sin tan cot log ln exp lim limsup liminf det max min sup inf prod sum int partial nabla times infty pm mp leq geq neq approx equiv sim simeq cong forall exists in ni notin emptyset subset subseteq supset supseteq cup cap bigcup bigcap mid wedge vee neg land lor oplus otimes circ cdot to mapsto leftarrow rightarrow leftrightarrow Leftarrow Rightarrow Leftrightarrow longrightarrow langle rangle lceil rceil lfloor rfloor"
        )
        append(
            "alpha beta gamma delta epsilon varepsilon zeta eta theta vartheta iota kappa lambda mu nu xi pi varpi rho varrho sigma varsigma tau upsilon phi varphi chi psi omega Gamma Delta Theta Lambda Xi Pi Sigma Upsilon Phi Psi Omega"
        )
        append(
            "equation itemize enumerate description figure figure* table table* center flushleft flushright quote quotation verse picture verbatim document",
            environments: true)
        append("tabular minipage array thebibliography", arguments: 1, environments: true)
        append("list", arguments: 2, environments: true)
        return items
    }()

    /// Some commands take their parameters in another macro or a conditional.
    /// These well-known public signatures are hints only when that command
    /// actually occurs in a loaded package.
    private static func arity(_ symbol: TeXDeclarations.Symbol) -> Int? {
        if symbol.environment { return symbol.arguments }
        switch symbol.name {
        case "frac", "dfrac", "tfrac", "binom", "dbinom", "tbinom", "href", "textcolor",
            "colorbox", "overset", "underset", "stackrel":
            return 2
        case "url", "includegraphics", "color", "mathbb", "mathfrak", "mathscr", "bm", "boldsymbol",
            "operatorname", "text", "mathclap", "mathllap", "mathrlap", "tag":
            return 1
        default:
            if TeXReferences.commands.contains(symbol.name) || ParameterChoice.supports(symbol.name) { return 1 }
            return symbol.arguments
        }
    }

    final class Cache {
        private struct Unit: Equatable {
            let path: String
            let declarations: TeXDeclarations
        }
        private struct Local {
            let text: String
            let file: TeXPackages.Package
        }
        private struct ProjectResource {
            let path: String
            let approved: String
            let visible: String
            func same(_ rhs: Self) -> Bool {
                path == rhs.path && approved.sameSource(as: rhs.approved) && visible.sameSource(as: rhs.visible)
            }
        }

        private let packages: TeXPackages
        private var locals = [String: [Local]]()
        private var previous: (root: String, visible: [Unit], approved: [Unit], local: [ProjectResource])?
        private var value = CommandCatalog()
        private(set) var builds = 0
        var packageScans: Int { packages.scans }

        init(useInstalled: Bool = true) { packages = TeXPackages(useInstalled: useInstalled) }

        func build(
            _ input: ReferenceIndex.Input, base: String, paths: [String: String],
            visible: [String], docs: [String: TeXReferences], approved: [String], originals: [String: TeXReferences]
        ) -> CommandCatalog {
            func unit(_ ids: [String], _ sources: [String: TeXReferences]) -> [Unit] {
                ids.compactMap { id in
                    guard let info = sources[id]?.declarations,
                        !info.symbols.isEmpty || !info.imports.isEmpty || !info.options.isEmpty,
                        let path = paths[id]
                    else { return nil }
                    return Unit(path: path, declarations: info)
                }
            }
            let shown = unit(visible, docs)
            let original = input.proposals.isEmpty || input.originalOnly ? shown : unit(approved, originals)
            let resources = input.files.compactMap { f -> ProjectResource? in
                guard ["sty", "cls", "def", "cbx"].contains(f.ext), f.isSource, let text = input.sources[f.id]
                else { return nil }
                let view = input.originalOnly ? text : input.proposals[f.id]?.text ?? text
                return ProjectResource(path: f.path, approved: text, visible: view)
            }
            // A trace belongs only to these imports, options and local
            // declarations. Ordinary body edits keep it. A changed preamble,
            // master or proposal immediately falls back to literal imports.
            let same =
                previous.map {
                    $0.root == base && $0.visible == shown && $0.approved == original
                        && $0.local.elementsEqual(resources, by: { $0.same($1) })
                } ?? false
            let review = original != shown || resources.contains { !$0.approved.sameSource(as: $0.visible) }
            let measured = review ? nil : (input.installedPackages ?? (same ? value.installedPackages : nil))
            if same && measured == value.installedPackages { return value }

            var next = [String: [Local]]()
            func package(_ path: String, proposed: Bool) -> (String, TeXPackages.Package, Bool)? {
                let name = path.hasPrefix("./") ? String(path.dropFirst(2)) : path
                guard TeXDeclarations.literalPath(name) else { return nil }
                let localPath = base.isEmpty ? name : base + "/" + name
                if let file = resources.first(where: { $0.path == localPath }) {
                    let text = proposed ? file.visible : file.approved
                    guard text.utf8.count <= 4 * 1024 * 1024 else { return nil }
                    if let match = next[localPath]?.first(where: { $0.text.sameSource(as: text) }) {
                        return (localPath, match.file, true)
                    }
                    let node =
                        locals[localPath]?.first(where: { $0.text.sameSource(as: text) })
                        ?? Local(text: text, file: TeXPackages.Package(text))
                    next[localPath, default: []].append(node)
                    return (localPath, node.file, true)
                }
                return packages.read(name).map { (name, $0, false) }
            }
            func collect(_ units: [Unit], proposed: Bool) -> CommandCatalog {
                var catalog = CommandCatalog()
                catalog.installedPackages = measured
                var seen = Set<String>()
                var pending = ArraySlice(units.flatMap { $0.declarations.imports })
                if let measured { pending.append(contentsOf: measured.sorted()) }
                var decoded = 0
                var sources = [(Unit, Bool)]()
                for file in units { sources.append((file, true)) }
                // Follow direct imports before dependencies. A loop between
                // two local packages can never walk outside this project.
                while let path = pending.popFirst(), seen.count < 192 && decoded < 10 * 1024 * 1024 {
                    guard seen.insert(path).inserted, let (name, file, local) = package(path, proposed: proposed)
                    else { continue }
                    if let measured, !local && !measured.contains(name) { continue }
                    decoded += file.bytes
                    sources.append((Unit(path: name, declarations: file.declarations), local))
                    if local || measured == nil { pending.append(contentsOf: file.declarations.imports) }
                }
                let files = Set(sources.map { ($0.0.path as NSString).lastPathComponent })
                var options = [String: Set<String>]()
                for (file, _) in sources {
                    for (name, flags) in file.declarations.options {
                        options[name, default: []].formUnion(flags)
                    }
                }
                func append(_ item: Unit, local: Bool) {
                    var direct = [String: TeXDeclarations.Symbol]()
                    var order = [String]()
                    for symbol in item.declarations.symbols {
                        guard
                            symbol.conditions.allSatisfy({
                                $0.enabled(for: item.path, files: files, options: options)
                            })
                        else { continue }
                        let key = (symbol.environment ? "" : "\\") + symbol.name
                        if let prior = direct[key] {
                            guard symbol.strength > prior.strength else { continue }
                        } else {
                            order.append(key)
                        }
                        direct[key] = symbol
                    }
                    for key in order {
                        guard let symbol = direct[key] else { continue }
                        let pair = !symbol.environment && direct["\\end" + symbol.name] != nil
                        let name = symbol.name
                        if !symbol.environment && name.hasPrefix("end")
                            && direct["\\" + String(name.dropFirst(3))] != nil
                        {
                            continue
                        }
                        if pair && direct[name] != nil { continue }
                        if !local && !pair && !symbol.environment && name.count < 2 { continue }
                        let item = CommandChoice(
                            name: name, environment: symbol.environment || pair,
                            arguments: local ? symbol.arguments : CommandCatalog.arity(symbol), title: symbol.title,
                            origin: item.path, line: symbol.line)
                        catalog.add(item, local: local)
                    }
                }
                for (file, local) in sources where local { append(file, local: true) }
                for standard in CommandCatalog.standard { catalog.add(standard, local: false) }
                for (file, local) in sources where !local { append(file, local: false) }
                return catalog
            }
            var built = collect(shown, proposed: true)
            if review {
                let safe = collect(original, proposed: false)
                func mark(_ row: Entry) -> Entry {
                    var choice = row.item
                    if let old = safe.lookup(choice.name, environment: choice.environment),
                        old.arguments == choice.arguments
                    {
                        return row
                    }
                    choice.proposed = true
                    return Entry(item: choice, folded: row.folded, title: row.title, local: row.local)
                }
                built.commands = built.commands.map(mark)
                built.environments = built.environments.map(mark)
            }
            builds += 1
            previous = (base, shown, original, resources)
            locals = next
            value = built
            return value
        }
    }
}
