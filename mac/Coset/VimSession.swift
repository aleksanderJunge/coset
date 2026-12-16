import AppKit
import Combine

final class VimStatus: ObservableObject {
    @Published var mode = VimMode.normal
    @Published var input = ""
}

/// Interprets keys for one source view. Never owns the text. All edits reenter
/// SourceView.replace or the native text input system, just like ordinary typing.
final class VimSession {
    unowned let editor: SourceView
    private var settings: VimSettings { .shared }
    private var config: VimConfig { settings.config }
    var options: VimOptions { overrides ?? config.options }
    private var overrides: VimOptions?
    var enabled: Bool { settings.enabled && editor.isEditable }
    private var project: Project? { editor.project }
    private var buffer: VimText { VimText(text: editor.textStorage!.mutableString, starts: editor.starts) }
    private(set) var mode = VimMode.normal
    private var head = 0, anchor = 0
    private var desiredColumn: Int?
    private var moving = false

    private var op = ""
    private var priorCount = 1
    private var digits = ""
    private var hasCount: Bool { !digits.isEmpty || priorCount > 1 }
    private var count: Int { min(9999, priorCount * (Int(digits) ?? 1)) }
    private var prefix = ""
    private var strokes: [String] = []
    private var register = ""
    private struct Clip {
        var value: String
        var linewise: Bool
    }
    private var registers = [String: Clip]()
    private var find: (key: String, char: String)?
    private var search: (pattern: String, forward: Bool, word: Bool)?
    private var prompt = ""
    private var mapping = [String]()
    private var pendingWork: DispatchWorkItem?
    private var group: UndoManager?
    private struct Change {
        let keys: [String]
        var insertion: String?
    }
    private var lastChange: Change?
    private var inserting: Change?
    private var insertOrigin = 0
    private var replaying = false

    init(_ editor: SourceView) { self.editor = editor }
    func configure() {
        flushMapping()
        if !settings.enabled || mode != .insert {
            reset()
        } else {
            clear()
        }
        overrides = nil
        update()
    }
    func reset() {
        flushMapping()
        finishGroup()
        clear()
        mode = .normal
        inserting = nil
        desiredColumn = nil
        update()
    }
    private func clear() {
        op = ""
        digits = ""
        priorCount = 1
        prefix = ""
        strokes.removeAll(keepingCapacity: true)
        register = ""
        prompt = ""
    }
    private func update() {
        let status = project?.vimStatus
        if status?.mode != mode { status?.mode = mode }
        let label = prompt.isEmpty ? (strokes + mapping).joined() : prompt
        if status?.input != label { status?.input = label }
        editor.needsDisplay = true
    }
    private func notify(_ text: String) { project?.notify(text) }
    private func move(_ location: Int, scroll: Bool = true) {
        let b = buffer
        head = mode == .insert ? max(0, min(location, b.length)) : b.point(location)
        let range: NSRange
        if mode == .visualLine {
            range = b.lineRange(b.row(anchor), b.row(head))
        } else if mode == .visual {
            let start = min(anchor, head)
            let end = b.next(max(anchor, head))
            range = NSRange(location: start, length: end - start)
        } else {
            range = NSRange(location: head, length: 0)
        }
        moving = true
        editor.setSelectedRange(range)
        if scroll { editor.scrollRangeToVisible(NSRange(location: head, length: 0)) }
        moving = false
    }
    /// Mouse selections and selections transformed by Automerge may arrive
    /// between keystrokes. Do not retain absolute endpoints across such edits.
    func selectionChanged(remote: Bool = false) {
        guard enabled, !moving else { return }
        let selected = editor.selectedRange()
        if remote {
            desiredColumn = nil
            if mode == .insert { inserting = nil }
        }
        if selected.length > 0 && mode != .insert {
            if !mode.selecting { mode = .visual }
            let backward = remote && head < anchor
            let last = buffer.previous(NSMaxRange(selected))
            anchor = backward ? last : selected.location
            head = backward ? selected.location : last
        } else {
            head = selected.location
            if mode.selecting { mode = .normal }
        }
        if !remote { desiredColumn = nil }
        update()
    }
    func leaveFocus() {
        flushMapping()
        if mode == .insert { finishInsert(moveBack: false) }
        clear()
        update()
    }

    private func beginGroup() {
        let history = editor.history
        guard group == nil, !history.isUndoing, !history.isRedoing, history.groupingLevel == 0 else { return }
        history.beginUndoGrouping()
        group = history
    }
    private func finishGroup() {
        guard let history = group else { return }
        group = nil
        if history.groupingLevel > 0 { history.endUndoGrouping() }
    }
    func didEdit(range: NSRange, replacement: String) {
        guard mode == .insert, let prior = inserting?.insertion else { return }
        let length = (prior as NSString).length
        guard range.location >= insertOrigin, NSMaxRange(range) <= insertOrigin + length else {
            inserting = nil
            return
        }
        let local = NSRange(location: range.location - insertOrigin, length: range.length)
        inserting?.insertion = (prior as NSString).replacingCharacters(in: local, with: replacement)
    }
    private func insert(at location: Int, replacing range: NSRange? = nil, with value: String = "") {
        beginGroup()
        if let range { replace(range, with: value, at: location) }
        mode = .insert
        move(location)
        insertOrigin = head
        inserting = Change(keys: strokes, insertion: "")
        clear()
    }
    private func finishInsert(moveBack: Bool = true) {
        if let change = inserting, !replaying, let value = change.insertion,
            !value.isEmpty || !["i", "a", "A", "I"].contains(change.keys.last ?? "")
        {
            lastChange = change
        }
        inserting = nil
        finishGroup()
        let at = editor.selectedRange().location
        mode = .normal
        if moveBack {
            let b = buffer
            let lineStart = at == b.length && b.starts.last == at ? at : b.begin(b.row(at))
            move(at > lineStart ? b.previous(at) : at)
        }
        clear()
        desiredColumn = nil
    }
    private func replace(_ range: NSRange, with replacement: String, at cursor: Int) {
        guard NSMaxRange(range) <= buffer.length else { return }
        moving = true
        editor.replace(range, with: replacement, select: NSRange(location: cursor, length: 0))
        moving = false
    }
    private func edit(_ range: NSRange, with replacement: String, at cursor: Int) {
        if !replaying && !mode.selecting && !strokes.isEmpty { lastChange = Change(keys: strokes) }
        mode = .normal
        replace(range, with: replacement, at: cursor)
        move(editor.selectedRange().location)
        desiredColumn = nil
        clear()
    }
    private func repeatChange() {
        guard let change = lastChange, !replaying else {
            clear()
            return
        }
        let times = min(count, 100)
        clear()
        replaying = true
        defer { replaying = false }
        for _ in 0..<times {
            for key in change.keys { run(key) }
            if mode == .insert {
                if let text = change.insertion, !text.isEmpty { editor.replace(editor.selectedRange(), with: text) }
                finishInsert()
            }
            clear()
        }
    }

    /// Keep Command shortcuts, IME composition and ordinary Insert typing in
    /// AppKit. Normal-mode key comparisons use the user's keyboard layout.
    func handle(_ event: NSEvent) -> Bool {
        guard enabled, !editor.hasMarkedText() else { return false }
        let flags = event.modifierFlags
        guard !flags.contains(.command) else {
            flushMapping()
            return false
        }
        let key: String
        switch event.keyCode {
        case 53: key = "<Esc>"
        case 36, 76: key = "<CR>"
        case 48: key = "<Tab>"
        case 51: key = "<BS>"
        case 117: key = "<Del>"
        case 123: key = "<Left>"
        case 124: key = "<Right>"
        case 125: key = "<Down>"
        case 126: key = "<Up>"
        case 115: key = "<Home>"
        case 119: key = "<End>"
        default:
            if flags.contains(.control) {
                guard let c = event.charactersIgnoringModifiers?.lowercased(), c.count == 1 else { return false }
                key = c == "[" ? "<Esc>" : "<C-" + c + ">"
            } else {
                guard let s = event.characters, !s.isEmpty else { return mode != .insert }
                key = s
            }
        }
        if key == "<Esc>" || key == "<C-c>" {
            flushMapping()
            run("<Esc>")
            return true
        }
        if !prompt.isEmpty {
            run(key)
            return true
        }
        if mode == .insert
            && (flags.contains(.option) || flags.contains(.control) || flags.contains(.shift) && key.count > 1)
        {
            flushMapping()
            return false
        }
        if !mapping.isEmpty || config.mappings[mode.mappingMode]?.contains(where: { $0.keys.first == key }) == true
        {
            feed(key)
            return true
        }
        if mode == .insert { return false }
        run(key)
        return true
    }
    func flushMapping() {
        pendingWork?.cancel()
        pendingWork = nil
        let buffered = mapping
        mapping.removeAll()
        for key in buffered { run(key) }
        if !buffered.isEmpty { update() }
    }
    private func feed(_ key: String) {
        pendingWork?.cancel()
        pendingWork = nil
        mapping.append(key)
        while !mapping.isEmpty {
            let candidates = config.mappings[mode.mappingMode] ?? []
            if let exact = candidates.first(where: { $0.keys == mapping }) {
                mapping.removeAll()
                for output in exact.output { run(output) }
                break
            } else if candidates.contains(where: { $0.keys.starts(with: mapping) }) {
                let work = DispatchWorkItem { [weak self] in self?.flushMapping() }
                pendingWork = work
                DispatchQueue.main.asyncAfter(deadline: .now() + Double(options.timeout) / 1000, execute: work)
                break
            } else {
                run(mapping.removeFirst())
            }
        }
        update()
    }
    private func literal(_ key: String) {
        switch key {
        case "<BS>", "<C-h>": editor.deleteBackward(nil)
        case "<Del>": editor.deleteForward(nil)
        case "<Tab>": editor.insertTab(nil)
        case "<CR>": editor.insertNewline(nil)
        case "<Left>": editor.moveLeft(nil)
        case "<Right>": editor.moveRight(nil)
        case "<Up>": editor.moveUp(nil)
        case "<Down>": editor.moveDown(nil)
        case "<Home>": editor.moveToBeginningOfLine(nil)
        case "<End>": editor.moveToEndOfLine(nil)
        default:
            if key.count == 1 { editor.insertText(key, replacementRange: editor.selectedRange()) }
        }
    }

    private func run(_ key: String) {
        defer { update() }
        if key == "<Nop>" { return }
        if key == "<Esc>" || key == "<C-c>" {
            if mode == .insert {
                finishInsert()
            } else {
                let at = mode.selecting ? head : editor.selectedRange().location
                mode = .normal
                clear()
                move(at)
            }
            return
        }
        if mode == .insert {
            literal(key)
            return
        }
        if !prompt.isEmpty {
            promptKey(key)
            return
        }
        let b = buffer
        if !mode.selecting { head = b.point(editor.selectedRange().location) }
        let line = b.row(head)
        let amount = count
        strokes.append(key)
        if !prefix.isEmpty {
            let waiting = prefix
            prefix = ""
            switch waiting {
            case "\"":
                if key.count == 1 && "abcdefghijklmnopqrstuvwxyz0123456789+*\"_".contains(key) {
                    register = key
                } else {
                    clear()
                }
            case "f", "F", "t", "T":
                guard key.count == 1 else {
                    clear()
                    return
                }
                find = (waiting, key)
                findChar(waiting, key, repeating: false)
            case "i", "a":
                guard let range = b.object(key, at: head, around: waiting == "a", count: amount) else {
                    clear()
                    return
                }
                if mode.selecting {
                    mode = .visual
                    anchor = range.location
                    move(range.length > 0 ? b.previous(NSMaxRange(range)) : range.location)
                    clear()
                } else {
                    apply(range)
                }
            case "r":
                let end = b.step(head, amount)
                let range = mode.selecting ? editor.selectedRange() : NSRange(location: head, length: end - head)
                guard range.length > 0, key.count == 1 || key == "<CR>" else {
                    clear()
                    return
                }
                let old = b.text.substring(with: range)
                guard mode.selecting || old.count == amount else {
                    clear()
                    return
                }
                let replacement = key == "<CR>" ? b.newline : old.map { $0.isNewline ? String($0) : key }.joined()
                edit(range, with: replacement, at: range.location)
            case "g":
                switch key {
                case "g", "e", "E", "j", "k", "_": motion("g" + key)
                case "c", "u", "U", "~": startOperator("g" + key)
                case "t", "T":
                    if let p = project, let i = p.openIDs.firstIndex(of: p.activeID) {
                        let total = p.openIDs.count
                        let next = (i + (key == "t" ? amount : -amount) % total + total) % total
                        clear()
                        p.select(p.openIDs[next])
                    }
                default: clear()
                }
            case "z":
                if ["z", "t", "b"].contains(key) { editor.vimScroll(to: head, align: key) }
                clear()
            default: clear()
            }
            return
        }
        if let digit = key.utf8.first, key.utf8.count == 1, (48...57).contains(digit), key != "0" || !digits.isEmpty
        {
            if digits.count < 4 { digits += key } else { clear() }
            return
        }
        if !op.isEmpty && (op == key || op == "g" + key) {
            apply(b.lineRange(line, line + amount - 1), linewise: true)
            return
        }
        switch key {
        case "\"", "f", "F", "t", "T", "g", "z":
            prefix = key
            return
        case "i" where !op.isEmpty || mode.selecting, "a" where !op.isEmpty || mode.selecting:
            prefix = key
            return
        case ";", ",":
            guard let find else {
                clear()
                return
            }
            let direction =
                key == ";"
                ? find.key : (find.key == find.key.uppercased() ? find.key.lowercased() : find.key.uppercased())
            findChar(direction, find.char, repeating: true)
            return
        case "/", "?", ":":
            prompt = key
            return
        case "n", "N":
            if let search {
                searchFor(search.pattern, forward: key == "n" ? search.forward : !search.forward, word: search.word)
            } else {
                clear()
            }
            return
        case "*", "#":
            if let range = b.wordObject(at: head, around: false, wide: false), b.kind(head) == 1 {
                let pattern = b.text.substring(with: range)
                search = (pattern, key == "*", true)
                searchFor(pattern, forward: key == "*", word: true)
            } else {
                clear()
            }
            return
        case "d", "c", "y", ">", "<":
            startOperator(key)
            return
        case "h", "j", "k", "l", "0", "^", "$", "_", "+", "-", "w", "W", "b", "B", "e", "E", "G", "%", "{", "}",
            "|", " ",
            "<Up>", "<Down>", "<Left>", "<Right>", "<Home>", "<End>", "<CR>", "<BS>", "<C-h>", "<C-u>", "<C-d>",
            "<C-b>", "<C-f>":
            motion(key)
            return
        default: break
        }
        guard op.isEmpty else {
            clear()
            return
        }
        desiredColumn = nil
        switch key {
        case "v", "V":
            let next: VimMode = key == "v" ? .visual : .visualLine
            if !mode.selecting { anchor = head }
            mode = mode == next ? .normal : next
            move(head)
            clear()
        case "o" where mode.selecting, "O" where mode.selecting:
            let old = anchor
            anchor = head
            move(old)
            clear()
        case "i": insert(at: head)
        case "a": insert(at: min(b.end(line), b.next(head)))
        case "A": insert(at: b.end(line))
        case "I": insert(at: b.first(line))
        case "o", "O":
            let indent = options.autoIndent ? b.indent(line) : ""
            let before = key == "O"
            let location = before ? b.begin(line) : b.end(line)
            let value = before ? indent + b.newline : b.newline + indent
            let cursor = location + (indent as NSString).length + (before ? 0 : b.newline.utf16.count)
            insert(at: cursor, replacing: NSRange(location: location, length: 0), with: value)
        case "x", "X", "s", "<Del>":
            if mode.selecting {
                startOperator(key == "s" ? "c" : "d")
            } else {
                let other = b.step(head, key == "X" ? -amount : amount)
                op = key == "s" ? "c" : "d"
                apply(NSRange(location: min(head, other), length: abs(head - other)))
            }
        case "D", "C", "Y", "S":
            op = key == "D" ? "d" : key == "Y" ? "y" : "c"
            if mode.selecting || key == "Y" || key == "S" {
                let first = mode.selecting ? b.row(anchor) : line + amount - 1
                apply(b.lineRange(first, line), linewise: true)
            } else {
                apply(NSRange(location: head, length: b.end(line + amount - 1) - head))
            }
        case "p", "P": put(after: key == "p")
        case "r": prefix = key
        case "J": join()
        case "u" where mode.selecting: startOperator("gu")
        case "U" where mode.selecting: startOperator("gU")
        case "~":
            if mode.selecting {
                startOperator("g~")
            } else {
                let limit = b.step(head, amount)
                op = "g~"
                apply(NSRange(location: head, length: limit - head))
            }
        case "u", "<C-r>":
            clear()
            let history = editor.history
            for _ in 0..<amount {
                if key == "u" {
                    if !history.canUndo { break }
                    history.undo()
                } else {
                    if !history.canRedo { break }
                    history.redo()
                }
            }
            move(editor.selectedRange().location)
        case ".": repeatChange()
        default: clear()
        }
    }

    private func findChar(_ key: String, _ ch: String, repeating: Bool) {
        let forward = key == "f" || key == "t"
        guard
            let target = buffer.find(
                ch, from: head, forward: forward, till: key.lowercased() == "t", count: count, repeating: repeating)
        else {
            clear()
            return
        }
        desiredColumn = nil
        finishMotion(target, inclusive: forward)
    }
    private func motion(_ key: String) {
        let b = buffer
        let line = b.row(head)
        let n = count
        var target = head
        var linewise = false
        var inclusive = false
        let retainColumn = ["j", "k", "<Up>", "<Down>", "<C-u>", "<C-d>", "<C-f>", "<C-b>"].contains(key)
        if !retainColumn { desiredColumn = nil }
        switch key {
        case "h", "<Left>", "<BS>", "<C-h>": target = b.step(head, -n)
        case "l", "<Right>", " ": target = b.step(head, n)
        case "0", "<Home>": target = b.begin(line)
        case "^": target = b.first(line)
        case "$", "<End>":
            target = b.last(line + n - 1)
            desiredColumn = Int.max
            inclusive = target < b.end(line + n - 1)
        case "g_":
            target = b.last(line + n - 1)
            while target > b.begin(line + n - 1) && b.kind(target) == 0 { target = b.previous(target) }
            inclusive = true
        case "|": target = b.atColumn(n - 1, line: line, tab: options.tabStop)
        case "j", "k", "<Up>", "<Down>", "<C-u>", "<C-d>", "<C-f>", "<C-b>":
            let direction = ["j", "<Down>", "<C-d>", "<C-f>"].contains(key) ? 1 : -1
            let rows = editor.vimVisibleRows
            let delta =
                !key.hasPrefix("<C-") || hasCount ? n : (["<C-u>", "<C-d>"].contains(key) ? rows / 2 : rows)
            let dest = max(0, min(b.lastRow, line + direction * max(1, delta)))
            if dest == line && !op.isEmpty {
                clear()
                return
            }
            let column = desiredColumn ?? b.column(head, tab: options.tabStop)
            desiredColumn = column
            target = b.atColumn(column, line: dest, tab: options.tabStop)
            linewise = true
        case "gj", "gk":
            target = editor.vimDisplayLine(from: head, direction: key == "gj" ? 1 : -1, count: n)
        case "+", "<CR>", "-", "_":
            target = b.first(line + (key == "-" ? -n : key == "_" ? n - 1 : n))
            linewise = true
        case "gg", "G":
            target = b.first(hasCount ? n - 1 : key == "G" ? b.lastRow : 0)
            linewise = true
        case "%":
            if hasCount && n <= 100 {
                target = b.first(max(0, ((b.lastRow + 1) * n + 99) / 100 - 1))
                linewise = true
            } else {
                guard let match = b.matchingPair(at: head) else {
                    clear()
                    return
                }
                target = match
                inclusive = true
            }
        case "{", "}": target = b.paragraph(from: head, direction: key == "}" ? 1 : -1, count: n)
        default:
            if op == "c" && (key == "w" || key == "W") && b.kind(head) > 0 {
                if n == 1 && b.kind(head, wide: key == "W") != b.kind(b.next(head), wide: key == "W") {
                    target = head
                } else {
                    target = b.word(key == "w" ? "e" : "E", from: head, count: n)
                }
                inclusive = true
            } else {
                target = b.word(key, from: head, count: n)
                inclusive = ["e", "E", "ge", "gE"].contains(key)
                if !op.isEmpty && (key == "w" || key == "W") && target > b.end(line) && n == 1 && head < b.end(line)
                {
                    target = b.end(line)
                }
            }
        }
        finishMotion(target, inclusive: inclusive, linewise: linewise)
    }
    private func finishMotion(_ target: Int, inclusive: Bool = false, linewise: Bool = false) {
        let b = buffer
        if op.isEmpty {
            move(target)
            clear()
        } else if linewise {
            apply(b.lineRange(b.row(head), b.row(target)), linewise: true)
        } else {
            let start = min(head, target)
            let end = max(head, target)
            let stop = inclusive ? b.next(end) : end
            if stop == start {
                clear()
                return
            }
            apply(NSRange(location: start, length: stop - start))
        }
    }

    private func startOperator(_ command: String) {
        guard op.isEmpty else {
            clear()
            return
        }
        op = command
        if mode.selecting {
            apply(editor.selectedRange(), linewise: mode == .visualLine)
        } else {
            priorCount = count
            digits = ""
        }
    }

    private func store(_ value: String, linewise: Bool) {
        if register == "_" || value.isEmpty { return }
        let clip = Clip(value: value, linewise: linewise)
        registers[""] = clip
        if op == "y" { registers["0"] = clip }
        if !register.isEmpty { registers[register] = clip }
        if register == "+" || register == "*" || (register.isEmpty && options.clipboard) {
            let pasteboard = NSPasteboard.general
            pasteboard.clearContents()
            pasteboard.setString(value, forType: .string)
        }
    }
    private func apply(_ range: NSRange, linewise: Bool = false) {
        let b = buffer
        guard NSMaxRange(range) <= b.length else {
            clear()
            return
        }
        let first = b.row(range.location)
        let last = b.row(range.length > 0 ? NSMaxRange(range) - 1 : range.location)
        let before = b.text.substring(with: range)
        switch op {
        case "y", "d", "c":
            let clip = linewise && before.last?.isNewline != true ? before + b.newline : before
            store(clip, linewise: linewise)
            if op == "y" {
                let position = mode.selecting ? range.location : head
                mode = .normal
                move(position)
                clear()
            } else if op == "c" {
                let target = linewise ? b.lineRange(first, last, includeBreak: false) : range
                let pad = linewise && options.autoIndent ? b.indent(first) : ""
                insert(at: target.location + pad.utf16.count, replacing: target, with: pad)
            } else {
                var target = range
                if linewise && NSMaxRange(range) == b.length && before.last?.isNewline != true && first > 0 {
                    let start = b.end(first - 1)
                    target = NSRange(location: start, length: b.length - start)
                }
                guard target.length > 0 else {
                    clear()
                    return
                }
                edit(target, with: "", at: target.location)
                if linewise { move(buffer.first(buffer.row(editor.selectedRange().location))) }
            }
        case "<", ">", "gc":
            let target = b.lineRange(first, last, includeBreak: false)
            var lines = (first...last).map { b.slice(b.begin($0), b.end($0)) }
            let strip = lines.allSatisfy { $0.trimmingCharacters(in: .whitespaces).hasPrefix("%") || $0.isEmpty }
            let width = min(32, mode.selecting ? count : 1)
            for i in lines.indices where !lines[i].isEmpty {
                let pad = b.indent(first + i)
                switch op {
                case ">":
                    lines[i] = String(repeating: options.indent, count: width) + lines[i]
                case "<":
                    for _ in 0..<width {
                        if lines[i].hasPrefix("\t") {
                            lines[i].removeFirst()
                        } else {
                            let remove = lines[i].prefix(options.shiftWidth).prefix(while: { $0 == " " }).count
                            lines[i].removeFirst(remove)
                        }
                    }
                default:
                    let content = lines[i].dropFirst(pad.count)
                    lines[i] =
                        pad + (strip ? String(content.dropFirst(content.hasPrefix("% ") ? 2 : 1)) : "% " + content)
                }
            }
            edit(target, with: lines.joined(separator: b.newline), at: target.location)
            move(buffer.first(first))
        case "gu", "gU", "g~":
            let changed: String
            if op == "gu" {
                changed = before.lowercased()
            } else if op == "gU" {
                changed = before.uppercased()
            } else {
                changed = before.map { $0.isUppercase ? $0.lowercased() : $0.uppercased() }.joined()
            }
            let target = range.location + (strokes.last == "~" && !mode.selecting ? changed.utf16.count : 0)
            edit(range, with: changed, at: target)
        default: clear()
        }
        desiredColumn = nil
    }
    private func put(after: Bool) {
        let b = buffer
        var clip = registers[register == "\"" ? "" : register]
        if register == "+" || register == "*" || (register.isEmpty && options.clipboard) {
            if let value = NSPasteboard.general.string(forType: .string) {
                clip = Clip(value: value, linewise: value.last?.isNewline == true)
            } else {
                clip = nil
            }
        }
        guard let clip, !clip.value.isEmpty, clip.value.utf8.count <= 4 * 1024 * 1024 / count else {
            clear()
            notify("The register is empty or the paste is too large.")
            return
        }
        var value = String(repeating: clip.value, count: count)
        if mode.selecting {
            let range = editor.selectedRange()
            if mode == .visualLine && value.last?.isNewline != true && NSMaxRange(range) != b.length {
                value += b.newline
            }
            edit(range, with: value, at: range.location)
        } else if clip.linewise {
            let line = b.row(head)
            let slot = after && b.length > 0 ? NSMaxRange(b.lineRange(line, line)) : b.begin(line)
            let needsBreak = after && slot == b.length && slot > 0 && b.text.character(at: slot - 1) != 10
            if needsBreak {
                if value.last?.isNewline == true { value.removeLast() }
                value = b.newline + value
            }
            edit(
                NSRange(location: slot, length: 0), with: value, at: slot + (needsBreak ? b.newline.utf16.count : 0)
            )
            move(buffer.first(buffer.row(head)))
        } else {
            let slot = after ? min(b.next(head), b.end(b.row(head))) : head
            let cursor =
                value.contains(where: \.isNewline)
                ? slot : slot + value.utf16.count - (value.last.map { String($0).utf16.count } ?? 0)
            edit(NSRange(location: slot, length: 0), with: value, at: cursor)
        }
    }
    private func join() {
        let b = buffer
        let first = b.row(mode.selecting ? min(head, anchor) : head)
        let last = min(b.lastRow, mode.selecting ? b.row(max(head, anchor)) : first + max(1, count - 1))
        guard first < last else {
            clear()
            return
        }
        var value = b.slice(b.begin(first), b.end(first))
        let cursor = b.end(first)
        for next in (first + 1)...last {
            let rest = b.slice(b.first(next), b.end(next))
            if !value.isEmpty && !rest.isEmpty && value.last?.isWhitespace == false && !rest.hasPrefix(")") {
                value += " "
            }
            value += rest
        }
        edit(b.lineRange(first, last, includeBreak: false), with: value, at: cursor)
    }

    private func promptKey(_ key: String) {
        switch key {
        case "<BS>", "<C-h>":
            prompt.removeLast()
            if prompt.isEmpty { clear() }
        case "<C-u>": prompt = String(prompt.prefix(1))
        case "<C-w>":
            while prompt.count > 1 && prompt.last?.isWhitespace == true { prompt.removeLast() }
            while prompt.count > 1 && prompt.last?.isWhitespace == false { prompt.removeLast() }
        case "<CR>":
            let type = prompt.first
            let body = String(prompt.dropFirst())
            if type == ":" {
                clear()
                command(body.trimmingCharacters(in: .whitespaces))
            } else {
                let pattern = body.isEmpty ? search?.pattern ?? "" : body
                if pattern.isEmpty {
                    clear()
                    return
                }
                search = (pattern, type == "/", false)
                searchFor(pattern, forward: type == "/", word: false)
            }
        default: if key.count == 1 && prompt.utf16.count < 1024 { prompt += key }
        }
    }

    private func searchFor(_ pattern: String, forward: Bool, word: Bool) {
        let b = buffer
        var flags: NSString.CompareOptions = forward ? [.literal] : [.literal, .backwards]
        if options.ignoreCase && (!options.smartCase || !pattern.contains(where: \.isUppercase)) {
            flags.insert(.caseInsensitive)
        }
        func find(_ start: Int, _ stop: Int) -> Int? {
            var a = start
            var z = stop
            while a < z {
                let hit = b.text.range(of: pattern, options: flags, range: NSRange(location: a, length: z - a))
                if hit.location == NSNotFound || hit.length == 0 { break }
                if !word
                    || ((hit.location == 0 || b.kind(b.previous(hit.location)) != 1)
                        && b.kind(NSMaxRange(hit)) != 1)
                {
                    return hit.location
                }
                if forward { a = NSMaxRange(hit) } else { z = hit.location }
            }
            return nil
        }
        var result = head
        for _ in 0..<count {
            let at = forward ? b.next(result) : result
            let found = forward ? (find(at, b.length) ?? find(0, b.length)) : (find(0, at) ?? find(0, b.length))
            guard let found else {
                notify("Pattern not found")
                clear()
                return
            }
            result = found
        }
        desiredColumn = nil
        finishMotion(result)
        if let match = search, match.pattern == pattern && mode == .normal && !replaying {
            let range = NSRange(location: result, length: pattern.utf16.count)
            if NSMaxRange(range) <= buffer.length { editor.showFindIndicator(for: range) }
        }
    }

    private func command(_ value: String) {
        guard let p = project else { return }
        if let line = Int(value), line > 0 {
            move(buffer.first(line - 1))
            return
        }
        switch value {
        case "w", "write": p.saveNow()
        case "q", "quit", "wq", "x":
            // Flush Coset's journal first. A failed save keeps the view open.
            let file = editor.fileID
            p.saveNow { [weak p] in
                guard let p, p.activeID == file else { return }
                if p.openIDs.count > 1 { p.closeTab(file) } else { p.window?.performClose(nil) }
            }
        case "build", "make": p.build(full: true)
        case "undo", "u": run("u")
        case "redo": run("<C-r>")
        case "set": notify("Use Settings → Vim Mode to manage your vimrc files.")
        case "reload", "vimreload":
            settings.reload(force: true)
            notify(
                settings.issues.isEmpty
                    ? "Vim configuration reloaded" : "Check Vim settings for configuration warnings.")
        case "help": CosetApp.shared.showGuide()
        case "$": move(buffer.first(buffer.lastRow))
        case "": return
        default:
            if value.hasPrefix("set ") {
                var changed = options
                for item in value.dropFirst(4).split(whereSeparator: \.isWhitespace) {
                    guard changed.set(String(item)) else {
                        notify("Unsupported option “\(item)”")
                        return
                    }
                }
                overrides = changed
                editor.configure()
            } else {
                notify("Unsupported Vim command “\(value.prefix(32))”")
            }
        }
    }
}
