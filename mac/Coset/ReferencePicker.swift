import AppKit

/// An overlay inside the source pane. Never give up the insertion point
/// or take first responder away from TextKit (including Vim Insert).
final class ReferencePicker: NSView {
    private static let background = NSColor.pair(0xffffff, 0x292e34)
    private static let muted = NSColor.pair(0x596878, 0xacb8c5)
    private static let rowHeight: CGFloat = 45
    private static let footer: CGFloat = 28
    private var start = 0
    private var wheel: CGFloat = 0
    var choose: ((Int) -> Void)?
    var move: ((Int) -> Void)?

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { false }

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.shadowOpacity = 0.18
        layer?.shadowRadius = 9
        layer?.shadowOffset = CGSize(width: 0, height: -3)
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel("Reference completions")
    }
    required init?(coder: NSCoder) { fatalError() }

    /// Keep a full row visible even near the last line of the document.
    func show(
        in editor: SourceView, at offset: Int, anchor: Int?, targets: [ReferenceTarget], selection: Int?,
        navigating: Bool, suggesting: Bool, slot: CommandSlot?, commands: [CommandChoice],
        parameters: [ParameterChoice]
    ) -> Bool {
        guard let host = editor.enclosingScrollView, let caret = editor.position(offset) else { return false }
        let visible = editor.visibleRect
        guard visible.intersects(caret.insetBy(dx: -1, dy: 0)) else { return false }
        let safe = visible.insetBy(dx: 7, dy: 7)
        let below = safe.maxY - caret.maxY - 5
        let above = caret.minY - safe.minY - 5
        // Reserve the same side of the line as the search narrows. A
        // small list should not jump across the caret on each keystroke.
        let ideal = 5 * Self.rowHeight + Self.footer + 6
        let up = below < ideal && above > below
        let citing = targets.first?.citation != nil
        let count = slot == nil ? (parameters.isEmpty ? targets.count : parameters.count) : commands.count
        func content(_ i: Int) -> Item {
            if let slot { return Item(commands[i], slot: slot) }
            if !parameters.isEmpty { return Item(parameters[i]) }
            return Item(targets[i])
        }
        let label = slot.map { $0.kind == .command ? "Command completions" : "Environment completions" }
        let argument = parameters.first.map { $0.isLabel ? "New label" : "Project files" }
        setAccessibilityLabel(label ?? argument ?? (citing ? "Citation completions" : "Reference completions"))
        let width = min(citing ? 510 : 436, floor(safe.width))
        let rows = min(5, count, Int(((up ? above : below) - Self.footer - 6) / Self.rowHeight))
        guard rows > 0, width >= 205 else { return false }
        let height = CGFloat(rows) * Self.rowHeight + Self.footer + 6
        let line = anchor.flatMap { editor.position($0) } ?? caret
        let left = line.minY == caret.minY ? line.minX : caret.minX
        let x = min(max(safe.minX, left - 12), safe.maxX - width)
        let y = up ? caret.minY - height - 5 : caret.maxY + 5
        let rect = NSRect(x: floor(x), y: floor(y), width: width, height: height)
        if superview !== host {
            removeFromSuperview()
            host.addSubview(self, positioned: .above, relativeTo: nil)
        }
        frame = editor.convert(rect, to: host)
        start = min(start, count - rows)
        if let selection { start = max(0, min(selection, max(start, selection - rows + 1))) } else { start = 0 }
        // Narrowing a query can leave all five visible rows unchanged.
        // Keep the AppKit views in that case, but refresh their generation-
        // checked actions. Never recycle a button for a different choice.
        let visibleItems = (start..<(start + rows)).map(content)
        let buttons = subviews.compactMap { $0 as? Row }
        let reuse =
            buttons.count == rows
            && buttons.indices.allSatisfy { row in
                let button = buttons[row]
                return button.item.same(as: visibleItems[row]) && button.current == (selection == start + row)
                    && button.frame.width == width - 8
            }
        for view in subviews where !reuse || !(view is Row) { view.removeFromSuperview() }
        for (row, item) in visibleItems.enumerated() {
            let i = start + row
            let click: () -> Void = { [choose] in choose?(i) }
            if reuse {
                buttons[row].onClick = click
            } else {
                let button = Row(target: item, selected: selection == i, onClick: click)
                button.frame = NSRect(
                    x: 4, y: 4 + CGFloat(row) * Self.rowHeight,
                    width: width - 8, height: Self.rowHeight - 1)
                button.configure()
                addSubview(button)
            }
        }
        let hint: String
        let narrow = width < 325
        var countText = selection.map { "\($0 + 1) of \(count)" } ?? ""
        if let selection {
            let item = content(selection)
            if !navigating && item.proposed && !suggesting {
                countText = ""
                if item.command {
                    hint = "Switch to Suggesting to insert"
                } else {
                    hint =
                        narrow
                        ? "Suggesting required  ·  ⌃⌘J Inspect" : "Switch to Suggesting to insert   ·   ⌃⌘J Inspect"
                }
            } else {
                let action = navigating ? "Open" : item.action
                hint = narrow ? "↑↓   ↩  ⇥ \(action)" : "↑↓ Choose     ↩ or ⇥ \(action)     Esc Close"
            }
        } else {
            hint = citing ? "Citation changed   ·   ↑↓ Choose again" : "Label changed   ·   ↑↓ Choose again"
        }
        let font = NSFont.systemFont(ofSize: 11, weight: .medium)
        let foot = height - Self.footer + 6
        let inset: CGFloat = countText.isEmpty ? 0 : 68
        if !countText.isEmpty { Self.caption(countText, font, Self.muted).place(in: self, 14, foot, 70) }
        Self.caption(hint, font, Self.muted, right: true).place(in: self, inset + 10, foot, width - inset - 24)
        setAccessibilityHelp(hint)
        needsDisplay = true
        return true
    }

    override func draw(_ dirtyRect: NSRect) {
        let path = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 10, yRadius: 10)
        Self.background.setFill()
        path.fill()
        NSColor.separatorColor.setStroke()
        path.stroke()
        let foot = bounds.height - Self.footer
        NSColor.separatorColor.withAlphaComponent(0.35).setFill()
        NSRect(x: 1, y: foot, width: bounds.width - 2, height: 0.5).fill()
    }

    override func scrollWheel(with event: NSEvent) {
        guard event.momentumPhase.isEmpty else { return }
        wheel += event.scrollingDeltaY
        let step: CGFloat = event.hasPreciseScrollingDeltas ? 16 : 1
        if abs(wheel) >= step {
            move?(wheel > 0 ? -1 : 1)
            wheel = 0
        }
        if event.phase == .ended { wheel = 0 }
    }

    // Let AppKit lay out the text once outside draw(_:). The row remains
    // the only accessible control and receives the entire mouse hit area.
    private final class Caption: NSTextField {
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        override var acceptsFirstResponder: Bool { false }

        func place(in parent: NSView, _ x: CGFloat, _ y: CGFloat, _ width: CGFloat) {
            guard width > 0 else { return }
            frame = NSRect(x: x - 2, y: y, width: width + 4, height: 17)
            parent.addSubview(self)
        }
    }

    private static func caption(_ text: String, _ font: NSFont, _ color: NSColor, right: Bool = false) -> Caption {
        let field = Caption(labelWithString: text)
        field.font = font
        field.textColor = color
        field.alignment = right ? .right : .left
        field.maximumNumberOfLines = 1
        field.lineBreakMode = right ? .byTruncatingMiddle : .byTruncatingTail
        field.setAccessibilityElement(false)
        return field
    }

    /// Only visible rows need display strings and size measurements.
    private struct Item {
        let title: String
        let key: String
        let location: String
        let proposed: Bool
        var needsLabel = false
        var command = false
        var citation: BibTeX.Credit?
        var kind = ""
        var action = "Insert"
        var targetID: ReferenceTarget.ID?
        var fileID: String?

        func same(as other: Item) -> Bool {
            targetID == other.targetID && fileID == other.fileID && citation === other.citation
                && title.sameSource(as: other.title) && key.sameSource(as: other.key)
                && location.sameSource(as: other.location) && proposed == other.proposed
                && needsLabel == other.needsLabel && command == other.command
                && kind == other.kind && action == other.action
        }

        init(_ value: ParameterChoice) {
            fileID = value.file
            title = value.value
            location = value.detail
            key = value.badge
            proposed = false
            command = true
        }

        init(_ target: ReferenceTarget) {
            targetID = target.id
            title = target.title
            key = target.key
            location = target.location
            proposed = target.proposed
            needsLabel = target.needsLabel
            citation = target.citation
            kind = target.label.kind
            if needsLabel { action = "Add Label…" }
        }
        private static let symbols = [
            "alpha": "α", "beta": "β", "gamma": "γ", "delta": "δ", "epsilon": "ϵ", "varepsilon": "ε",
            "zeta": "ζ", "eta": "η", "theta": "θ", "vartheta": "ϑ", "iota": "ι", "kappa": "κ", "lambda": "λ",
            "mu": "μ", "nu": "ν", "xi": "ξ", "pi": "π", "varpi": "ϖ", "rho": "ρ", "varrho": "ϱ", "sigma": "σ",
            "varsigma": "ς", "tau": "τ", "upsilon": "υ", "phi": "ϕ", "varphi": "φ", "chi": "χ", "psi": "ψ",
            "omega": "ω",
            "Gamma": "Γ", "Delta": "Δ", "Theta": "Θ", "Lambda": "Λ", "Xi": "Ξ", "Pi": "Π", "Sigma": "Σ",
            "Upsilon": "Υ", "Phi": "Φ", "Psi": "Ψ", "Omega": "Ω", "infty": "∞", "partial": "∂", "nabla": "∇",
            "exists": "∃", "forall": "∀", "sum": "∑", "prod": "∏", "int": "∫", "equiv": "≡", "leq": "≤",
            "geq": "≥", "neq": "≠", "in": "∈", "notin": "∉", "subseteq": "⊆", "supseteq": "⊇", "emptyset": "∅",
            "to": "→", "leftarrow": "←", "rightarrow": "→", "mapsto": "↦", "Rightarrow": "⇒", "Leftarrow": "⇐",
            "leftrightarrow": "↔", "Leftrightarrow": "⇔", "approx": "≈", "cap": "∩", "cup": "∪", "times": "×",
        ]

        private static func hint(_ choice: CommandChoice) -> String {
            if choice.origin == "LaTeX", let symbol = symbols[choice.name] { return symbol + "   Math symbol" }
            switch (choice.origin, choice.name) {
            case ("colortbl.sty", "rowcolor"): return "Background color for a table row"
            case ("booktabs.sty", "toprule"): return "Top rule of a table"
            case ("booktabs.sty", "midrule"): return "Rule between table rows"
            case ("booktabs.sty", "bottomrule"): return "Bottom rule of a table"
            case ("stmaryrd.sty", "llbracket"): return "⟦   Left double bracket"
            case ("stmaryrd.sty", "rrbracket"): return "⟧   Right double bracket"
            case ("amsmath.sty", "eqref"): return "Equation reference"
            case ("amsthm.sty", "qedhere"): return "Place the end-of-proof symbol here"
            case ("cleveref.sty", "cref"), ("cleveref.sty", "Cref"): return "Reference with object type"
            case ("hyperref.sty", "href"): return "Link address and text"
            case ("graphics.sty", "includegraphics"), ("graphicx.sty", "includegraphics"): return "Image file"
            case ("LaTeX", "frac"): return "Numerator and denominator"
            case ("LaTeX", "cite"): return "Find a citation"
            case ("LaTeX", "ref"): return "Find a label"
            case ("LaTeX", "begin"): return "Choose an environment"
            case ("LaTeX", "end"): return "Close the current environment"
            case ("tikz.code.tex", _) where TeXDeclarations.pictureCommands.contains(choice.name):
                return "Inside a TikZ picture"
            case ("pgfplots.code.tex", _) where TeXDeclarations.axisCommands.contains(choice.name):
                return "Inside a plot axis"
            default: return choice.title
            }
        }

        init(_ choice: CommandChoice, slot: CommandSlot) {
            title = choice.key
            key = choice.location
            proposed = choice.proposed
            command = true
            let sample = slot.expansion(choice, indent: "")
            if slot.kind == .command {
                let args = slot.hasBrace ? 0 : choice.fieldCount
                let preview = choice.key + String(repeating: "{…}", count: args)
                let hint = Self.hint(choice)
                if !hint.isEmpty {
                    location = args > 0 ? preview + "   ·   " + hint : hint
                } else if sample.handoff {
                    location = preview + (choice.name == "begin" ? "   ·   Environment" : "")
                } else if args > 0 {
                    location = preview
                } else {
                    location = choice.origin == "LaTeX" ? "LaTeX command" : "Command"
                }
                if sample.handoff { action = "Continue" }
            } else if slot.kind == .end {
                location = "\\end{\(choice.name)}"
                action = "Close"
            } else {
                let left = "\\begin{\(choice.name)}"
                let right = "\\end{\(choice.name)}"
                location = slot.buildBlock || slot.matched ? left + "  …  " + right : left
                action = slot.buildBlock ? "Insert block" : slot.matched ? "Rename pair" : "Complete name"
            }
        }
    }

    private final class Row: NSButton {
        let item: Item
        let current: Bool
        var onClick: () -> Void
        private var hovered = false
        override var acceptsFirstResponder: Bool { false }
        override var isFlipped: Bool { true }

        init(target: Item, selected: Bool, onClick: @escaping () -> Void) {
            item = target
            current = selected
            self.onClick = onClick
            super.init(frame: .zero)
            self.target = self
            action = #selector(click)
            isBordered = false
            refusesFirstResponder = true
            let credit =
                target.citation.map { [$0.authors, $0.year].filter { !$0.isEmpty }.joined(separator: " · ") } ?? ""
            let detail =
                (target.proposed ? "Proposed · " : "") + (credit.isEmpty ? "" : credit + "\n") + target.location
            let key = target.needsLabel ? "Add label “\(target.key)”…" : target.key
            toolTip = target.title + "\n" + key + "\n" + detail
            setAccessibilityLabel([target.title, key, detail].joined(separator: ", "))
            setAccessibilitySelected(selected)
            addTrackingArea(
                NSTrackingArea(
                    rect: .zero, options: [.inVisibleRect, .mouseEnteredAndExited, .activeInKeyWindow],
                    owner: self, userInfo: nil))
        }
        required init?(coder: NSCoder) { fatalError() }
        @objc private func click() { onClick() }
        override func resetCursorRects() { addCursorRect(bounds, cursor: .pointingHand) }
        override func mouseEntered(with event: NSEvent) {
            hovered = true
            needsDisplay = true
        }
        override func mouseExited(with event: NSEvent) {
            hovered = false
            needsDisplay = true
        }

        override func draw(_ dirtyRect: NSRect) {
            if current || hovered || isHighlighted {
                NSColor.coset.withAlphaComponent(isHighlighted ? 0.23 : current ? 0.13 : 0.065).setFill()
                NSBezierPath(roundedRect: bounds, xRadius: 6, yRadius: 6).fill()
            }
        }

        func configure() {
            let key = item.needsLabel ? "+ Add label…" : item.key
            let keyFont =
                item.needsLabel
                ? NSFont.systemFont(ofSize: 11.5, weight: .semibold)
                : NSFont.monospacedSystemFont(ofSize: 11.5, weight: .medium)
            let keyField = ReferencePicker.caption(
                key, item.command ? .systemFont(ofSize: 11.5) : keyFont,
                item.command ? ReferencePicker.muted : .coset, right: true)
            let keyWidth = min(
                ceil(keyField.intrinsicContentSize.width), bounds.width * (item.citation == nil ? 0.46 : 0.34))
            let edge = bounds.width - 10
            let ink: NSColor = current ? .coset : .sourceInk
            let nameFont: NSFont =
                item.command
                ? .monospacedSystemFont(ofSize: 12.5, weight: .semibold)
                : .systemFont(ofSize: 12.5, weight: .semibold)
            ReferencePicker.caption(item.title, nameFont, ink)
                .place(in: self, 10, 5, edge - keyWidth - 20)
            keyField.place(in: self, edge - keyWidth, 6, keyWidth)
            let badge: CGFloat = item.proposed ? 61 : 0
            let small = NSFont.systemFont(ofSize: 11.5)
            if let credit = item.citation {
                let byline = [credit.year, credit.authors.isEmpty ? item.kind : credit.authors]
                    .filter { !$0.isEmpty }.joined(separator: " · ")
                let right = edge - badge
                let location = ReferencePicker.caption(item.location, small, ReferencePicker.muted, right: true)
                let locationWidth = right < 302 ? 0 : min(right * 0.40, ceil(location.intrinsicContentSize.width))
                ReferencePicker.caption(byline, small, ReferencePicker.muted)
                    .place(in: self, 10, 24, right - 18 - locationWidth)
                location.place(in: self, right - locationWidth, 24, locationWidth)
            } else {
                ReferencePicker.caption(item.location, small, ReferencePicker.muted)
                    .place(in: self, 10, 24, edge - 10 - badge)
            }
            if item.proposed {
                ReferencePicker.caption(
                    "Proposed", .systemFont(ofSize: 11, weight: .semibold),
                    .pair(0x89500a, 0xffc073), right: true
                )
                .place(in: self, edge - badge, 24, badge)
            }
        }
    }
}
