import AppKit
import SwiftUI

extension NSColor {
    convenience init(hex: Int, alpha: CGFloat = 1) {
        self.init(
            srgbRed: CGFloat((hex >> 16) & 255) / 255, green: CGFloat((hex >> 8) & 255) / 255,
            blue: CGFloat(hex & 255) / 255, alpha: alpha)
    }
    static func pair(_ day: Int, _ night: Int) -> NSColor {
        NSColor(name: nil) { look in
            look.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? NSColor(hex: night) : NSColor(hex: day)
        }
    }
    static let editorPaper = pair(0xffffff, 0x1e2228)
    static let sourceInk = pair(0x263344, 0xe2e6ef)
    static let numberInk = pair(0x95a0ad, 0x798497)
    static let coset = pair(0x10736e, 0x71d5c7)
}
extension Peer {
    var nsColor: NSColor {
        let shades: [NSColor] = [
            .pair(0xaf4880, 0xec99c0), .pair(0x2466c7, 0x81b3ff), .pair(0xbe591d, 0xffac78),
            .pair(0x8650c6, 0xc0a1ff), .pair(0x227e5d, 0x61d7a3), .pair(0xb24b46, 0xff9a95),
        ]
        return shades[colorIndex % shades.count]
    }
}

/// A plain AppKit text view with TextKit decorations. Syntax and coauthor
/// highlights are drawing attributes only, never part of document content.
final class SourceView: NSTextView, NSTextViewDelegate {
    weak var project: Project?
    private(set) var fileID = ""
    private var applying = false
    private var modelText = ""
    private var codeFont = NSFont.monospacedSystemFont(ofSize: 14, weight: .regular)
    private var paragraph = NSMutableParagraphStyle()
    private let fallbackHistory = UndoManager()
    var history: UndoManager { project?.history(for: fileID) ?? fallbackHistory }
    private var announcedEdit: (NSRange, String)?
    private var cachedSize: Double = 0
    private var numbered = true
    private var wrapping = true
    private(set) var starts = [0]
    private var relativeNumbers = false
    private var tabWidth = 4
    private(set) lazy var vim = VimSession(self)
    private var decorationTimer: DispatchWorkItem?
    var remoteSelections: [(Peer, NSRange)] = [] { didSet { needsDisplay = true } }
    // Never return this private history as NSTextView.undoManager. AppKit's
    // shouldChangeText can register a second, absolute range-based undo.
    override var isOpaque: Bool { true }
    override var acceptsFirstResponder: Bool { true }

    private struct Syntax {
        let regex: NSRegularExpression
        let color: NSColor
        init(_ pattern: String, _ day: Int, _ night: Int) {
            regex = try! NSRegularExpression(pattern: pattern)
            color = .pair(day, night)
        }
    }
    private static let rules = [
        Syntax(#"[{}\[\]]"#, 0x738095, 0x919fb2),
        Syntax(#"\\(?:[a-zA-Z@]+\*?|.)"#, 0x7143aa, 0xc89af4),
        Syntax(#"(?<=\\begin\{)[^}\n]+|(?<=\\end\{)[^}\n]+|(?<=\\documentclass\{)[^}\n]+"#, 0x14648b, 0x8bc4ef),
        Syntax(#"(?<=\\(?:ref|eqref|label|cite|input|bibliography)\{)[^}\n]+"#, 0x087873, 0x66cbbe),
        Syntax(#"(?<!\\)\${1,2}[^$\n]+?\${1,2}|\\\([^\n]+?\\\)"#, 0xa04d1a, 0xf5ae74),
        Syntax(#"(?m)(?<!\\)%[^\n]*"#, 0x54825e, 0x84b98a),
    ]
    static func make(_ project: Project) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.scrollerStyle = .overlay
        scroll.automaticallyAdjustsContentInsets = false
        scroll.contentInsets = NSEdgeInsets()
        scroll.autohidesScrollers = true
        scroll.drawsBackground = true
        scroll.backgroundColor = .editorPaper
        scroll.borderType = .noBorder
        let storage = NSTextStorage()
        let layout = NSLayoutManager()
        layout.allowsNonContiguousLayout = false
        let container = NSTextContainer(size: NSSize(width: 600, height: CGFloat.greatestFiniteMagnitude))
        container.widthTracksTextView = true
        container.heightTracksTextView = false
        container.lineFragmentPadding = 0
        storage.addLayoutManager(layout)
        layout.addTextContainer(container)
        let v = SourceView(frame: NSRect(x: 0, y: 0, width: 600, height: 600), textContainer: container)
        v.project = project
        NotificationCenter.default.addObserver(
            v, selector: #selector(vimSettingsChanged), name: VimSettings.changed, object: nil)
        v.minSize = NSSize(width: 0, height: 0)
        v.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        v.isVerticallyResizable = true
        v.isHorizontallyResizable = false
        v.autoresizingMask = [.width]
        v.backgroundColor = .editorPaper
        v.insertionPointColor = .coset
        v.textColor = .sourceInk
        v.isRichText = false
        v.importsGraphics = false
        v.isAutomaticTextReplacementEnabled = false
        v.isAutomaticDashSubstitutionEnabled = false
        v.isAutomaticQuoteSubstitutionEnabled = false
        v.isAutomaticSpellingCorrectionEnabled = false
        v.isAutomaticDataDetectionEnabled = false
        v.isAutomaticLinkDetectionEnabled = false
        v.isAutomaticTextCompletionEnabled = false
        v.isContinuousSpellCheckingEnabled = false
        v.smartInsertDeleteEnabled = false
        v.usesFindBar = true
        v.isIncrementalSearchingEnabled = true
        v.allowsUndo = false
        v.delegate = v
        v.setAccessibilityLabel("LaTeX source")
        v.setAccessibilityIdentifier("coset.source")
        scroll.documentView = v
        project.editor = v
        v.configure()
        v.display(
            id: project.activeID, text: project.activeText, selection: project.savedPosition(project.activeID))
        project.redrawPeers()
        DispatchQueue.main.async { [weak v, weak project] in
            guard let v, let project else { return }
            if let window = v.window, window.firstResponder === window, project.sheet == nil, project.pane == .files
            {
                window.makeFirstResponder(v)
            }
            v.restore(project.scrollPositions[v.fileID] ?? .zero)
        }
        return scroll
    }
    @objc private func vimSettingsChanged() {
        vim.configure()
        configure()
        needsDisplay = true
    }
    func configure() {
        guard let project else { return }
        let options = VimSettings.shared.enabled ? vim.options : VimOptions()
        let lines = options.number ?? project.lineNumbers
        let wrap = options.wrap ?? project.softWrap
        if cachedSize == project.fontSize && numbered == lines && wrapping == wrap
            && relativeNumbers == options.relativeNumber && tabWidth == options.tabStop
        {
            return
        }
        cachedSize = project.fontSize
        numbered = lines
        relativeNumbers = options.relativeNumber
        tabWidth = options.tabStop
        wrapping = wrap
        applying = true
        codeFont = NSFont.monospacedSystemFont(ofSize: cachedSize, weight: .regular)
        let lineHeight = ceil(cachedSize * 1.57)
        paragraph = NSMutableParagraphStyle()
        paragraph.minimumLineHeight = lineHeight
        paragraph.maximumLineHeight = lineHeight
        paragraph.tabStops = []
        paragraph.defaultTabInterval =
            (String(repeating: " ", count: tabWidth) as NSString).size(withAttributes: [.font: codeFont]).width
        paragraph.lineBreakMode = wrapping ? .byWordWrapping : .byClipping
        paragraph.headIndent = ceil(cachedSize * 1.2)
        defaultParagraphStyle = paragraph
        textContainerInset = NSSize(width: numbered || relativeNumbers ? 48 : 20, height: 17)
        if let c = textContainer {
            c.widthTracksTextView = wrapping
            if !wrapping {
                c.containerSize = NSSize(width: 10_000_000, height: CGFloat.greatestFiniteMagnitude)
            } else if let s = enclosingScrollView {
                frame.size.width = s.contentSize.width
                c.containerSize = NSSize(
                    width: max(1, s.contentSize.width - 2 * textContainerInset.width),
                    height: CGFloat.greatestFiniteMagnitude)
            }
        }
        isHorizontallyResizable = !wrapping
        enclosingScrollView?.hasHorizontalScroller = !wrapping
        autoresizingMask = wrapping ? [.width] : []
        font = codeFont
        if let storage = textStorage {
            storage.setAttributes(standard, range: NSRange(location: 0, length: storage.length))
        }
        typingAttributes = standard
        applying = false
        highlight()
    }
    private var standard: [NSAttributedString.Key: Any] {
        [.font: codeFont, .foregroundColor: NSColor.sourceInk, .paragraphStyle: paragraph, .ligature: 0]
    }
    func display(id: String, text: String, selection: NSRange?) {
        let switched = fileID != id
        if !switched && modelText.utf8.elementsEqual(text.utf8) { return }
        if switched && VimSettings.shared.enabled { vim.reset() }
        let origin = enclosingScrollView?.contentView.bounds.origin ?? visibleRect.origin
        applying = true
        fileID = id
        announcedEdit = nil
        let sel = selection ?? NSRange(location: 0, length: 0)
        let ns = text as NSString
        if switched {
            textStorage?.setAttributedString(NSAttributedString(string: text, attributes: standard))
        } else {
            let (r, s) = Self.diff(string as NSString, ns)
            textStorage?.replaceCharacters(in: r, with: NSAttributedString(string: s, attributes: standard))
        }
        modelText = text
        typingAttributes = standard
        isEditable = !id.isEmpty && project?.file(id)?.isSource == true
        let n = min(sel.location, ns.length)
        setSelectedRange(NSRange(location: n, length: min(sel.length, ns.length - n)))
        indexLines()
        highlight()
        layoutManager?.ensureLayout(for: textContainer!)
        let target = switched ? (project?.scrollPositions[id] ?? .zero) : origin
        restore(target)
        applying = false
        if vim.enabled { vim.selectionChanged(remote: !switched) }
        if let project {
            DispatchQueue.main.async { [weak self, weak project] in
                guard let self, project?.activeID == id else { return }
                project?.cursorChanged(self.selectedRange())
            }
        }
    }
    func restore(_ target: CGPoint) {
        guard let scroll = enclosingScrollView else { return }
        let clip = scroll.contentView
        clip.scroll(to: clip.constrainBoundsRect(CGRect(origin: target, size: clip.bounds.size)).origin)
        scroll.reflectScrolledClipView(clip)
    }
    func textView(_ textView: NSTextView, shouldChangeTextIn affectedCharRange: NSRange, replacementString: String?)
        -> Bool
    {
        announcedEdit = nil
        guard let value = replacementString else { return true }
        if value.utf8.contains(0)
            || string.utf8.count + value.utf8.count > 4 * 1024 * 1024
                && string.utf8.count + value.utf8.count
                    - (string as NSString).substring(with: affectedCharRange).utf8.count > 4 * 1024 * 1024
        {
            project?.notify("Source files can contain up to 4 MiB of UTF-8 text without null characters.")
            return false
        }
        announcedEdit = (affectedCharRange, value)
        return true
    }
    func textDidChange(_ notification: Notification) {
        guard !applying, !hasMarkedText(), let project, fileID == project.activeID else { return }
        let old = modelText as NSString
        let text = string
        let new = text as NSString
        let (r, s): (NSRange, String)
        if let (range, replacement) = announcedEdit, NSMaxRange(range) <= old.length,
            old.replacingCharacters(in: range, with: replacement).utf8.elementsEqual(text.utf8)
        {
            (r, s) = (range, replacement)
        } else {
            (r, s) = Self.diff(old, new)
        }
        announcedEdit = nil
        guard r.length != 0 || !s.isEmpty else { return }
        let removed = old.substring(with: r)
        if vim.enabled { vim.didEdit(range: r, replacement: s) }
        modelText = text
        project.typed(range: r, replacement: s, fullText: text)
        rememberUndo(start: r.location, inserted: s, removed: removed)
        typingAttributes = standard
        indexLines()
        if new.length > 80000 {
            decorationTimer?.cancel()
            let t = DispatchWorkItem { [weak self] in self?.highlight() }
            decorationTimer = t
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.12, execute: t)
        } else {
            highlight()
        }
        project.cursorChanged(selectedRange())
        DispatchQueue.main.async { [weak project] in project?.flushDeferred() }
    }
    static func diff(_ old: NSString, _ new: NSString) -> (NSRange, String) {
        let a = old.length
        let b = new.length
        var start = 0
        var end = 0
        while start < min(a, b) && old.character(at: start) == new.character(at: start) { start += 1 }
        if start > 0 && start < a && UTF16.isTrailSurrogate(old.character(at: start)) { start -= 1 }
        while end < min(a, b) - start && old.character(at: a - end - 1) == new.character(at: b - end - 1) {
            end += 1
        }
        if end > 0 && UTF16.isTrailSurrogate(old.character(at: a - end)) { end -= 1 }
        return (
            NSRange(location: start, length: a - start - end),
            new.substring(with: NSRange(location: start, length: b - start - end))
        )
    }
    func textViewDidChangeSelection(_ notification: Notification) {
        guard !applying, let project, project.activeID == fileID else { return }
        if vim.enabled { vim.selectionChanged() }
        project.cursorChanged(selectedRange())
        needsDisplay = true
    }
    private func rememberUndo(start: Int, inserted: String, removed: String) {
        guard let project, let mark = project.replica.anchor(fileID, NSRange(location: start, length: 0)) else {
            return
        }
        let id = fileID
        let history = self.history
        let single = history.groupingLevel == 0 && !history.isUndoing && !history.isRedoing
        if single { history.beginUndoGrouping() }
        defer { if single { history.endUndoGrouping() } }
        history.registerUndo(withTarget: project) { p in
            guard let v = p.editor, id == v.fileID, let pos = p.replica.resolve(id, mark)?.location else { return }
            let current = v.string as NSString
            let range = NSRange(location: pos, length: (inserted as NSString).length)
            guard
                NSMaxRange(range) <= current.length
                    && current.substring(with: range).utf8.elementsEqual(inserted.utf8)
            else {
                p.notify("Undo skipped a range changed by a coauthor")
                return
            }
            v.replace(range, with: removed)
        }
        history.setActionName("Typing")
    }
    func replace(_ range: NSRange, with text: String, select replacement: NSRange? = nil) {
        guard isEditable, NSMaxRange(range) <= (string as NSString).length,
            shouldChangeText(in: range, replacementString: text)
        else { return }
        textStorage?.replaceCharacters(in: range, with: NSAttributedString(string: text, attributes: standard))
        didChangeText()
        let sel = replacement ?? NSRange(location: range.location + (text as NSString).length, length: 0)
        setSelectedRange(sel)
        scrollRangeToVisible(sel)
    }
    func wrap(_ command: String) {
        let sel = selectedRange()
        let selected = (string as NSString).substring(with: sel)
        let (pre, post) = command == "$" ? ("$", "$") : ("\\" + command + "{", "}")
        replace(
            sel, with: pre + selected + post,
            select: NSRange(location: sel.location + (pre as NSString).length, length: sel.length))
    }
    func toggleComment() {
        let text = string as NSString
        var r = text.lineRange(for: selectedRange())
        if r.length > 0 && text.character(at: NSMaxRange(r) - 1) == 10 { r.length -= 1 }
        let lines = text.substring(with: r).components(separatedBy: "\n")
        let strip = lines.allSatisfy { $0.hasPrefix("%") }
        let out = lines.map { s in strip ? String(s.dropFirst(s.hasPrefix("% ") ? 2 : 1)) : "% " + s }
            .joined(separator: "\n")
        replace(r, with: out, select: NSRange(location: r.location, length: (out as NSString).length))
    }
    override func keyDown(with event: NSEvent) {
        if vim.handle(event) { return }
        super.keyDown(with: event)
    }
    override func resignFirstResponder() -> Bool {
        if vim.enabled { vim.leaveFocus() }
        return super.resignFirstResponder()
    }
    private var indentUnit: String { vim.enabled ? vim.options.indent : "  " }
    override func insertNewline(_ sender: Any?) {
        guard isEditable else { return }
        let text = string as NSString
        let sel = selectedRange()
        let start = text.lineRange(for: sel).location
        let prior = text.substring(with: NSRange(location: start, length: sel.location - start))
        var space = String(prior.prefix(while: { $0 == " " || $0 == "\t" }))
        if prior.trimmingCharacters(in: .whitespaces).hasPrefix("\\begin{") && !prior.contains("{document}") {
            space += indentUnit
        }
        if vim.enabled && !vim.options.autoIndent { space = "" }
        let separator = vim.enabled ? VimText(text: text, starts: starts).newline : "\n"
        replace(sel, with: separator + space)
    }
    override func insertTab(_ sender: Any?) { replace(selectedRange(), with: indentUnit) }
    override func completions(
        forPartialWordRange charRange: NSRange, indexOfSelectedItem index: UnsafeMutablePointer<Int>?
    ) -> [String] {
        let partial = (string as NSString).substring(with: charRange)
        let list =
            "documentclass usepackage begin end document title author maketitle date abstract section subsection subsubsection chapter textbf textit texttt emph footnote href label cite ref eqref include input includegraphics figure caption centering linewidth width table tabular item itemize enumerate equation align frac sqrt sin cos sum int prod times infty alpha beta gamma delta epsilon theta lambda omega sigma partial nabla mathbb mathcal mathrm left right quad bibliography bibliographystyle newcommand"
            .split(separator: " ").map(String.init)
        return list.filter { $0.hasPrefix(partial) && $0 != partial }
    }
    override func mouseDown(with event: NSEvent) {
        if vim.enabled { vim.flushMapping() }
        if event.modifierFlags.contains(.command) {
            let hit = characterIndexForInsertion(at: convert(event.locationInWindow, from: nil))
            if hit != NSNotFound {
                setSelectedRange(NSRange(location: hit, length: 0))
                project?.jumpToPDF()
            }
        } else {
            super.mouseDown(with: event)
        }
    }
    func jump(to line: Int) {
        guard !starts.isEmpty else { return }
        let at = starts[max(0, min(starts.count - 1, line - 1))]
        let r = (string as NSString).lineRange(for: NSRange(location: at, length: 0))
        showRange(r, select: true)
    }
    func showRange(_ range: NSRange, select: Bool) {
        guard NSMaxRange(range) <= (string as NSString).length else { return }
        if select {
            setSelectedRange(NSRange(location: range.location, length: 0))
            window?.makeFirstResponder(self)
        }
        scrollRangeToVisible(range)
        if range.length > 0 { showFindIndicator(for: range) }
    }
    var vimVisibleRows: Int { max(1, Int(visibleRect.height / max(1, paragraph.minimumLineHeight))) }
    func vimDisplayLine(from offset: Int, direction: Int, count: Int) -> Int {
        guard let r = position(offset) else { return offset }
        let y = max(textContainerOrigin.y, min(bounds.maxY, r.midY + CGFloat(direction * count) * r.height))
        let target = characterIndexForInsertion(at: NSPoint(x: r.minX, y: y))
        return target == NSNotFound ? offset : target
    }
    func vimScroll(to offset: Int, align: String) {
        guard let r = position(offset) else { return }
        let inset =
            align == "t" ? 0 : (align == "b" ? visibleRect.height - r.height : (visibleRect.height - r.height) / 2)
        restore(CGPoint(x: visibleRect.minX, y: r.minY - inset))
    }
    private func indexLines() {
        starts = [0]
        for (i, c) in modelText.utf16.enumerated() where c == 10 { starts.append(i + 1) }
        needsDisplay = true
    }
    private func highlight() {
        guard let layout = layoutManager else { return }
        let range = NSRange(location: 0, length: (modelText as NSString).length)
        layout.removeTemporaryAttribute(.foregroundColor, forCharacterRange: range)
        if range.length == 0 { return }
        for rule in Self.rules {
            rule.regex.enumerateMatches(in: modelText, range: range) { m, _, _ in
                if let m {
                    layout.addTemporaryAttribute(.foregroundColor, value: rule.color, forCharacterRange: m.range)
                }
            }
        }
        needsDisplay = true
    }
    private func position(_ offset: Int) -> CGRect? {
        guard let lm = layoutManager, let container = textContainer, let storage = textStorage else { return nil }
        let n = storage.length
        let o = textContainerOrigin
        let height = paragraph.minimumLineHeight
        guard offset <= n else { return nil }
        if offset == n && (n == 0 || storage.mutableString.character(at: n - 1) == 10) {
            let r = lm.extraLineFragmentRect
            return CGRect(x: o.x, y: o.y + r.minY, width: 1, height: max(height, r.height))
        }
        let gi = lm.glyphIndexForCharacter(at: min(n - 1, offset))
        guard gi < lm.numberOfGlyphs else { return nil }
        let rect = lm.lineFragmentRect(forGlyphAt: gi, effectiveRange: nil)
        let x =
            offset == n
            ? lm.boundingRect(forGlyphRange: NSRange(location: gi, length: 1), in: container).maxX
            : lm.location(forGlyphAt: gi).x + rect.minX
        return CGRect(x: o.x + x, y: o.y + rect.minY, width: 1, height: rect.height)
    }
    override func drawBackground(in rect: NSRect) {
        super.drawBackground(in: rect)
        guard let lm = layoutManager, let container = textContainer else { return }
        if selectedRange().length == 0, let r = position(selectedRange().location), r.intersects(rect) {
            NSColor.coset.withAlphaComponent(0.048).setFill()
            NSRect(x: 0, y: r.minY, width: bounds.width, height: r.height).fill()
        }
        if vim.enabled, vim.mode == .normal, window?.firstResponder === self,
            selectedRange().length == 0, var caret = position(selectedRange().location)
        {
            caret.size.width = ("M" as NSString).size(withAttributes: [.font: codeFont]).width
            NSColor.coset.withAlphaComponent(0.32).setFill()
            caret.fill()
        }
        for (peer, range) in remoteSelections where range.length > 0 && NSMaxRange(range) <= modelText.utf16.count {
            let rg = lm.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
            peer.nsColor.withAlphaComponent(0.17).setFill()
            lm.enumerateEnclosingRects(
                forGlyphRange: rg, withinSelectedGlyphRange: NSRange(location: NSNotFound, length: 0), in: container
            ) { [weak self] r, _ in
                if let o = self?.textContainerOrigin { r.offsetBy(dx: o.x, dy: o.y).fill() }
            }
        }
        drawMarkers(in: rect)
    }
    private func drawMarkers(in dirtyRect: NSRect) {
        guard let project, let lm = layoutManager, let container = textContainer else { return }
        if numbered || relativeNumbers {
            let issues = project.result?.problems.filter { $0.path == project.active?.path }.map(\.line) ?? []
            let region = visibleRect.offsetBy(dx: -textContainerOrigin.x, dy: -textContainerOrigin.y)
            let glyphs = lm.glyphRange(forBoundingRect: region, in: container)
            let chars = lm.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)
            var lo = 0
            var hi = starts.count
            while lo < hi {
                let mid = (lo + hi) / 2
                if starts[mid] < chars.location { lo = mid + 1 } else { hi = mid }
            }
            let font = NSFont.monospacedDigitSystemFont(ofSize: max(10, cachedSize - 2.6), weight: .regular)
            for i in max(0, lo - 1)..<starts.count {
                if starts[i] > NSMaxRange(chars) + 1 { break }
                guard let r = position(starts[i]), r.maxY > dirtyRect.minY, r.minY < dirtyRect.maxY else {
                    continue
                }
                let ink: NSColor =
                    issues.contains(i + 1) ? .systemRed : (project.line == i + 1 ? .coset : .numberInk)
                let value =
                    relativeNumbers && (!numbered || project.line != i + 1) ? abs(i + 1 - project.line) : i + 1
                let s = String(value) as NSString
                let attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: ink]
                let size = s.size(withAttributes: attrs)
                s.draw(at: NSPoint(x: 34 - size.width, y: r.midY - size.height / 2), withAttributes: attrs)
                if issues.contains(i + 1) {
                    ink.setFill()
                    NSBezierPath(ovalIn: CGRect(x: 6, y: r.midY - 3, width: 6, height: 6)).fill()
                }
            }
        }
        for (peer, range) in remoteSelections {
            guard let r = position(NSMaxRange(range)) else { continue }
            let ink = peer.nsColor
            ink.setFill()
            NSRect(x: r.minX, y: r.minY, width: 2, height: r.height).fill()
            let label = String(peer.name.prefix(22)) as NSString
            let attrs: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: 10, weight: .semibold), .foregroundColor: NSColor.white,
            ]
            let size = label.size(withAttributes: attrs)
            let box = CGRect(
                x: max(0, min(bounds.maxX - size.width - 13, r.minX)),
                y: (r.minY < visibleRect.minY + 15 ? r.minY + 2 : r.minY - 15), width: size.width + 10, height: 16)
            NSBezierPath(roundedRect: box, xRadius: 4, yRadius: 4).fill()
            label.draw(at: CGPoint(x: box.minX + 5, y: box.minY + 1), withAttributes: attrs)
        }
    }
}

struct SourceEditor: NSViewRepresentable {
    @ObservedObject var project: Project
    func makeNSView(context: Context) -> NSScrollView { SourceView.make(project) }
    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let v = scroll.documentView as? SourceView else { return }
        v.configure()
        if v.fileID != project.activeID && project.active?.isSource == true {
            v.display(
                id: project.activeID, text: project.activeText, selection: project.savedPosition(project.activeID))
        }
    }
}
