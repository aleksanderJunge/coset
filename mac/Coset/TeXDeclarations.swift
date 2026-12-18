import Foundation

/// Literal public declarations, not macro expansion. The same reader runs
/// on the project snapshot and on the package sources available to pdfTeX.
struct TeXDeclarations: Equatable {
    struct Condition: Equatable {
        let file: String?
        let option: String?
        var inverse = false
        func enabled(for path: String, files: Set<String>, options: [String: Set<String>]) -> Bool {
            let resource = file ?? (path as NSString).lastPathComponent
            let present =
                files.contains(resource) && (option.map { options[resource]?.contains($0) == true } ?? true)
            return present != inverse
        }
    }

    /// The groups guarded by these literal package tests are common in
    /// compatibility code. No attempt is made to evaluate TeX conditionals.
    static func condition(_ directive: String, after: Int, units: [UInt16]) -> (start: Int, value: Condition)? {
        let ext: String
        switch directive {
        case "DeclareOption": ext = ""
        case "@ifpackageloaded", "IfPackageLoadedTF", "@ifpackagewith": ext = ".sty"
        case "@ifclassloaded", "IfClassLoadedTF", "@ifclasswith": ext = ".cls"
        default: return nil
        }
        var reader = Reader(units: units, pos: after)
        guard let name = reader.group(), literalPath(name) else { return nil }
        var option: String? = ext.isEmpty ? name : nil
        if directive.hasSuffix("with") {
            guard let argument = reader.group(), !argument.isEmpty else { return nil }
            option = argument
        }
        reader.space()
        guard reader.here == 123 else { return nil }
        return (reader.pos, Condition(file: ext.isEmpty ? nil : name + ext, option: option))
    }

    struct Symbol: Equatable {
        let name: String
        let environment: Bool
        let arguments: Int?
        let title: String
        let line: Int
        let strength: Int
        let conditions: [Condition]
    }
    var symbols = [Symbol]()
    var imports = [String]()
    // Options are part of the cache key even when the package names do not change.
    private(set) var options = [String: Set<String>]()
    private mutating func record(_ value: String, for name: String) {
        guard !value.isEmpty && options.count < 192 else { return }
        let fields = value.split(separator: ",").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        options[name, default: []].formUnion(fields)
    }

    // These are installed by a macro when the surrounding environment opens.
    static let pictureCommands: Set<String> = [
        "scope", "endscope", "scoped", "startscope", "stopscope", "path", "againpath",
        "draw", "pattern", "fill", "filldraw", "shade", "shadedraw", "clip", "graph",
        "useasboundingbox", "node", "pic", "coordinate", "matrix", "nodepart",
    ]
    static let axes: Set<String> = [
        "axis", "semilogxaxis", "semilogyaxis", "loglogaxis", "polaraxis", "smithchart", "groupplot",
    ]
    static let axisCommands: Set<String> = [
        "addplot", "addplotthree", "addlegendentry", "addlegendimage", "legend", "closedcycle",
        "addlegendentryexpanded", "pgfplotsextra", "addplotplus",
    ]

    private static let packages: Set<String> = ["usepackage", "RequirePackage", "RequirePackageWithOptions"]
    private static let classes: Set<String> = ["documentclass", "LoadClass", "LoadClassWithOptions"]
    private static let latex: Set<String> = [
        "newcommand", "providecommand", "renewcommand", "DeclareRobustCommand", "newrobustcmd",
        "renewrobustcmd", "providerobustcmd", "newenvironment", "renewenvironment",
    ]
    private static let document: Set<String> = [
        "NewDocumentCommand", "RenewDocumentCommand", "DeclareDocumentCommand", "ProvideDocumentCommand",
        "NewDocumentEnvironment", "RenewDocumentEnvironment", "DeclareDocumentEnvironment",
        "ProvideDocumentEnvironment",
        "NewExpandableDocumentCommand", "RenewExpandableDocumentCommand", "DeclareExpandableDocumentCommand",
        "ProvideExpandableDocumentCommand",
    ]
    private static let primitives: Set<String> = ["def", "edef", "gdef", "xdef", "let"]
    private static let unary: Set<String> = [
        "DeclareMathAlphabet", "DeclareSymbolFontAlphabet", "DeclareTextFontCommand",
        "DeclarePairedDelimiter", "DeclareMathAccent", "DeclareTextAccent",
    ]
    static let recognized: Set<String> = packages.union(classes).union(latex).union(document).union(primitives)
        .union(unary)
        .union([
            "newtheorem", "DeclareMathOperator", "DeclareMathSymbol", "DeclareMathDelimiter",
            "DeclarePairedDelimiterX", "DeclarePairedDelimiterXPP", "DeclareTextSymbol",
            "DeclareTextCommand", "ProvideTextCommand", "DeclareTextCommandDefault",
            "tikzaddtikzonlycommandshortcutlet", "DeclareCiteCommand", "DeclareMultiCiteCommand", "letcs",
            "PassOptionsToPackage", "PassOptionsToClass",
        ])

    private struct Reader {
        let units: [UInt16]
        var pos: Int
        var here: UInt16 { pos < units.count ? units[pos] : 0 }
        mutating func space() {
            while pos < units.count {
                switch here {
                case 9...13, 32: pos += 1
                case 37:
                    while pos < units.count && here != 10 && here != 13 { pos += 1 }
                default: return
                }
            }
        }
        mutating func group(optional: Bool = false) -> String? {
            space()
            guard here == (optional ? 91 : 123) else { return nil }
            let close: UInt16 = optional ? 93 : 125
            pos += 1
            var depth = 0
            let limit = min(units.count, pos + 4096)
            var buffer = [UInt16]()
            while pos < limit {
                let c = here
                pos += 1
                if c == 37 {
                    while pos < limit && here != 10 && here != 13 { pos += 1 }
                    continue
                }
                if depth == 0 && c == close {
                    return String(decoding: buffer, as: UTF16.self).trimmingCharacters(in: .whitespacesAndNewlines)
                }
                if c == 123 { depth += 1 }
                if c == 125 {
                    guard depth > 0 else { return nil }
                    depth -= 1
                }
                buffer.append(c)
                if c == 92 && pos < limit {
                    buffer.append(here)
                    pos += 1
                }
            }
            return nil
        }
        mutating func macro() -> String? {
            space()
            if let value = group() {
                guard value.first == "\\" else { return nil }
                return String(value.dropFirst())
            }
            guard here == 92 else { return nil }
            pos += 1
            let start = pos
            while TeXReferences.letter(here) { pos += 1 }
            guard here != 95 && here != 58, (1...96).contains(pos - start) else { return nil }
            return String(decoding: units[start..<pos], as: UTF16.self)
        }
        mutating func primitiveCount() -> Int? {
            space()
            var count = 0
            while here == 35 && count < 9 {
                pos += 1
                count += 1
                guard here == 48 + count else { return nil }
                pos += 1
            }
            return here == 123 ? count : nil
        }
        mutating func documentCount() -> Int? {
            guard let pattern = group() else { return nil }
            var arg = Reader(units: Array(pattern.utf16), pos: 0)
            var count = 0
            while arg.pos < arg.units.count {
                switch arg.here {
                case 9...13, 32, 43, 33, 115, 111: arg.pos += 1  // modifiers, s and o
                case 109:
                    count += 1
                    arg.pos += 1  // m
                case 79, 62:  // O{default} or >{argument processor}
                    arg.pos += 1
                    if arg.group() == nil { return nil }
                default: return nil
                }
            }
            return count <= 9 ? count : nil
        }
    }

    /// A declaration can itself contain an example \usepackage, \label
    /// or a pair of environments. Those aren't part of the live document.
    static func templateEnd(_ directive: String, after: Int, units: [UInt16]) -> Int? {
        guard
            latex.contains(directive) || document.contains(directive)
                || (primitives.contains(directive) && directive != "let")
        else { return nil }
        var reader = Reader(units: units, pos: after)
        let environment = directive.hasSuffix("environment") || directive.hasSuffix("Environment")
        guard (environment ? reader.group() : reader.macro()) != nil else { return nil }
        if latex.contains(directive) {
            _ = reader.group(optional: true)
            _ = reader.group(optional: true)
        } else if document.contains(directive) {
            guard reader.group() != nil else { return nil }
        } else {
            guard reader.primitiveCount() != nil else { return nil }
        }
        guard reader.group() != nil else { return nil }
        if environment { _ = reader.group() }
        return reader.pos
    }

    /// Keep names in the project graph as data. A paper cannot supply
    /// command-line arguments, absolute paths or package lookup roots.
    static func literalPath(_ name: String) -> Bool {
        guard (1...220).contains(name.utf8.count), !name.hasPrefix("/"), !name.hasPrefix("~"),
            !name.split(separator: "/").contains("..")
        else { return false }
        return name.utf8.allSatisfy {
            switch $0 {
            case 65...90, 97...122, 48...57, 43, 45, 46, 47, 95: return true
            default: return false
            }
        }
    }

    mutating func read(
        _ directive: String, after: Int, line: Int, units: [UInt16], nested: Bool = false,
        library: String? = nil, conditions: [Condition] = []
    ) {
        var reader = Reader(units: units, pos: after)
        if directive == "PassOptionsToPackage" || directive == "PassOptionsToClass" {
            guard !nested, let option = reader.group(), let name = reader.group(), Self.literalPath(name) else {
                return
            }
            record(option, for: name + (directive == "PassOptionsToPackage" ? ".sty" : ".cls"))
            return
        }
        if Self.packages.contains(directive) || Self.classes.contains(directive) {
            guard !nested, imports.count < 192 else { return }
            let option = reader.group(optional: true) ?? ""
            guard let list = reader.group() else { return }
            let ext = Self.classes.contains(directive) ? ".cls" : ".sty"
            for element in list.split(separator: ",") where imports.count < 192 {
                let name = element.trimmingCharacters(in: .whitespacesAndNewlines)
                guard Self.literalPath(name) else { continue }
                let file = name.hasSuffix(ext) ? name : name + ext
                imports.append(file)
                record(option, for: (file as NSString).lastPathComponent)
                if name == "biblatex" && ext == ".sty" {
                    imports.append("biblatex.def")
                    // The style file declares \textcite, \parencite, etc.
                    let pairs = option.split(separator: ",")
                        .compactMap { part -> (String, String)? in
                            let fields = part.split(separator: "=", maxSplits: 1)
                                .map { $0.trimmingCharacters(in: .whitespaces) }
                            guard fields.count == 2 else { return nil }
                            return (fields[0], fields[1])
                        }
                    let style =
                        pairs.last { $0.0 == "citestyle" }?.1 ?? pairs.last { $0.0 == "style" }?.1 ?? "numeric"
                    if Self.literalPath(style) { imports.append(style + ".cbx") }
                }
            }
            return
        }
        guard symbols.count < 4096 else { return }
        let environment =
            directive.hasSuffix("environment") || directive.hasSuffix("Environment") || directive == "newtheorem"
        guard let name = environment ? reader.group() : reader.macro(), (1...96).contains(name.utf8.count) else {
            return
        }
        if environment {
            guard name.utf16.allSatisfy(EnvironmentLink.character) else { return }
        } else {
            guard name.utf8.allSatisfy({ (65...90).contains($0) || (97...122).contains($0) }),
                !["csname", "endcsname", "expandafter", "noexpand", "relax", "reserved", "protect"].contains(name)
            else { return }
        }
        // Primitive definitions in a macro body usually name local scratch
        // variables or provide a substitute for PDF bookmarks. They aren't
        // part of the package interface. Keep explicit LaTeX declarations.
        if nested && Self.primitives.contains(directive) {
            let picture = library == "tikz.code.tex" && Self.pictureCommands.contains(name)
            let plot = library == "pgfplots.code.tex" && Self.axisCommands.contains(name)
            guard picture || plot else { return }
        }
        if directive == "letcs" && !TeXReferences.citations.contains(name) { return }
        var title = ""
        var count: Int?
        if directive == "newtheorem" {
            _ = reader.group(optional: true)
            guard let value = reader.group() else { return }
            title = String(value.prefix(100)).split(whereSeparator: \.isWhitespace).joined(separator: " ")
            count = 0
        } else if Self.latex.contains(directive) {
            let number = reader.group(optional: true)
            let hasDefault = reader.group(optional: true) != nil
            if let number, let n = Int(number), (0...9).contains(n) {
                count = max(0, n - (hasDefault ? 1 : 0))
            }
        } else if Self.document.contains(directive) {
            count = reader.documentCount()
        } else if Self.primitives.contains(directive) {
            if directive != "let" { count = reader.primitiveCount() }
        } else if Self.unary.contains(directive) {
            count = 1
        } else if directive.hasPrefix("DeclarePairedDelimiterX") {
            if let arg = reader.group(optional: true), let n = Int(arg), (1...9).contains(n) { count = n }
        } else if directive == "DeclareMathOperator", let value = reader.group() {
            title = String(value.prefix(60))
        }
        if title.isEmpty {
            switch directive {
            case "DeclareCiteCommand", "DeclareMultiCiteCommand": title = "Citation"
            case "DeclareMathDelimiter", "DeclarePairedDelimiter", "DeclarePairedDelimiterX",
                "DeclarePairedDelimiterXPP":
                title = "Math delimiter"
            case "DeclareMathSymbol": title = "Math symbol"
            case "DeclareMathAlphabet", "DeclareSymbolFontAlphabet": title = "Math alphabet"
            case "DeclareMathAccent", "DeclareTextAccent": title = "Accent"
            case "DeclareTextSymbol": title = "Text symbol"
            default: break
            }
        }
        let strength = directive == "let" ? 0 : Self.primitives.contains(directive) ? 1 : 2
        symbols.append(
            Symbol(
                name: name, environment: environment, arguments: count, title: title, line: line,
                strength: strength, conditions: conditions
            ))
    }
}
