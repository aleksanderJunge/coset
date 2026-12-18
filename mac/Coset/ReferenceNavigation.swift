import AppKit

/// One navigator per open paper. Only immutable source values and the
/// per-file scanner cache cross onto the serial queue.
final class ReferenceNavigation {
    private weak var project: Project?
    private let queue = DispatchQueue(label: "studio.coset.references", qos: .userInitiated)
    private var cache = ReferenceIndex.Cache()
    private var generation = 0
    private var work: DispatchWorkItem?
    private var delayed = false
    private(set) var index: ReferenceIndex?
    private var master = ""
    private var branch = ""

    private struct Jump {
        let file: String
        let mark: AnchorPair
        let inset: CGFloat?
        let origin: CGPoint
    }
    private var jumps: [Jump] = []
    private enum Action { case typing, manual, definition }
    private struct Request: Equatable {
        let file: String
        let action: Action
        let at: Int
        let selection: NSRange
    }
    private var request: Request?
    private var refreshing = false
    private var argument: ReferenceArgument?
    private var commandSlot: CommandSlot?
    private(set) var commandMatches = [CommandChoice]()
    private var rowCount: Int { commandSlot == nil ? matches.count : commandMatches.count }
    private struct Commands {
        var slot: CommandSlot
        let matches: [CommandChoice]
        init?(_ doc: TeXReferences, request: Request, index: ReferenceIndex) {
            guard let slot = CommandSlot.find(doc, at: request.at, automatic: request.action == .typing) else {
                return nil
            }
            self.slot = slot
            matches = slot.choices(index.catalog)
        }
    }
    private var pendingTab = false
    private(set) var matches: [ReferenceTarget] = []
    private(set) var selected: Int?
    private(set) var picker: ReferencePicker?
    var hasBack: Bool { !jumps.isEmpty }

    func reset() {
        dismiss()
        jumps.removeAll()
        generation += 1
        work?.cancel()
        work = nil
        index = nil
        cache = ReferenceIndex.Cache()
    }

    /// Called by the same edit, projection and import paths as the outline.
    /// A remote edit may move a reference, but may never silently replace a
    /// choice that the writer was about to commit.
    func invalidate(_ p: Project, after delay: TimeInterval) {
        project = p
        if master != p.masterID || branch != p.liveID {
            reset()
            master = p.masterID
            branch = p.liveID
        }
        generation += 1
        work?.cancel()
        work = nil
        index = nil
        if let prior = request {
            if prior.file != p.activeID || p.switchingBranch || p.checkoutBlocked {
                dismiss()
            } else if delay == 0, let editor = p.editor {
                // A definition command can be targeting a right click rather
                // than a caret. Never reinterpret that point after an edit.
                if prior.action == .definition || argument == nil {
                    dismiss()
                } else {
                    let range = editor.selectedRange()
                    request = Request(file: p.activeID, action: prior.action, at: range.location, selection: range)
                    refreshing = true
                    pendingTab = false
                }
            }
        }
        start(after: delay)
    }

    /// Refine package dependencies only for the exact document that compiled.
    /// This runs behind any outstanding typing request on the same worker.
    /// Never change the highlighted command under someone's finger.
    func compiled(with names: Set<String>) {
        guard let p = project, !master.isEmpty, !p.switchingBranch, !p.showingProposals,
            index?.catalog.installedPackages != names
        else { return }
        let input = ReferenceIndex.Input(
            master: master, files: p.files, sources: p.sources,
            proposals: p.reviewTexts, originalOnly: p.reviewView == .original, installedPackages: names)
        let revision = generation
        queue.async { [weak self, cache] in
            let verified = cache.build(input)
            DispatchQueue.main.async { [weak self] in
                guard let self, self.generation == revision, let p = self.project,
                    self.branch == p.liveID, self.master == p.masterID
                else { return }
                self.index = verified
                if let slot = self.commandSlot, let selected = self.selected,
                    self.commandMatches.indices.contains(selected),
                    !slot.choices(verified.catalog).contains(self.commandMatches[selected])
                {
                    self.dismiss()
                }
            }
        }
    }

    private func start(after delay: TimeInterval) {
        guard let p = project, !master.isEmpty, !p.switchingBranch else { return }
        let input = ReferenceIndex.Input(
            master: master, files: p.files, sources: p.sources,
            proposals: p.reviewTexts, originalOnly: p.reviewView == .original)
        let revision = generation
        let query = request?.action == .definition ? nil : request
        let task = DispatchWorkItem { [weak self, cache] in
            let snapshot = cache.build(input, focus: query.map { ($0.file, $0.at) })
            // Typing can fan out over thousands of targets. Rank results on
            // the same worker, leaving just the visible rows for AppKit.
            var results: [ReferenceTarget]?
            var code: Commands?
            if let query, let doc = snapshot.documents[query.file] {
                if let slot = doc.argument(at: query.at) {
                    results = snapshot.matches(slot.query(at: query.at), command: slot.command)
                } else {
                    code = Commands(doc, request: query, index: snapshot)
                }
            }
            DispatchQueue.main.async { [weak self] in
                guard let self, self.generation == revision, let p = self.project,
                    self.branch == p.liveID, self.master == p.masterID
                else { return }
                self.work = nil
                self.index = snapshot
                self.respond(
                    prepared: self.request == query ? results : nil, commands: self.request == query ? code : nil)
            }
        }
        delayed = delay != 0
        work = task
        queue.asyncAfter(deadline: .now() + delay, execute: task)
    }

    private func ask(_ request: Request) {
        self.request = request
        pendingTab = false
        refreshing = false
        if index != nil {
            respond()
        } else if work == nil || delayed {
            work?.cancel()
            generation += 1
            start(after: 0)
        }
    }

    func dismiss() {
        picker?.removeFromSuperview()
        picker = nil
        selected = nil
        matches = []
        commandMatches = []
        commandSlot = nil
        argument = nil
        request = nil
        refreshing = false
        pendingTab = false
    }

    func moved(to range: NSRange) {
        if let request, range != request.selection { dismiss() }
    }

    func typed(in editor: SourceView, at end: Int) {
        guard let p = project, p.active?.isTeX == true, p.activeID == editor.fileID,
            editor.vim.allowsReferenceCompletion, editor.isEditable, !editor.hasMarkedText(),
            let text = editor.textStorage?.mutableString,
            ReferenceArgument.possible(text, at: end)
                || (p.automaticCommands && CommandSlot.parse(text, at: end, automatic: true) != nil)
        else {
            dismiss()
            return
        }
        // SourceView.replace updates the selection just after didChangeText.
        // The freshly invalidated snapshot arrives on the next main turn.
        ask(Request(file: editor.fileID, action: .typing, at: end, selection: NSRange(location: end, length: 0)))
    }

    func complete(in editor: SourceView) -> Bool {
        let range = editor.selectedRange()
        guard project?.active?.isTeX == true, editor.isEditable, editor.vim.allowsReferenceCompletion,
            !editor.hasMarkedText(), range.length == 0, let text = editor.textStorage?.mutableString,
            ReferenceArgument.possible(text, at: range.location)
                || CommandSlot.parse(text, at: range.location, automatic: false) != nil
                || index?.documents[editor.fileID]?.argument(at: range.location) != nil
        else { return false }
        ask(Request(file: editor.fileID, action: .manual, at: range.location, selection: range))
        return true
    }

    private var editor: SourceView? { project?.active?.isTeX == true ? sourceEditor : nil }

    private var sourceEditor: SourceView? {
        guard let p = project, !p.switchingBranch, !p.checkoutBlocked, p.layout != .paper,
            p.activeID == p.editor?.fileID, p.active?.isSource == true, p.sheet == nil,
            let editor = p.editor, !editor.hasMarkedText()
        else { return nil }
        return editor
    }

    func definition(at offset: Int? = nil) {
        guard let editor else { return }
        let range = editor.selectedRange()
        // Also let the writer inspect a candidate before inserting it.
        if offset == nil, let selected, let picker, picker.superview != nil,
            let argument, index != nil, request?.selection == range,
            request?.action == .definition
                || index?.definitions(argument.key, command: argument.command).isEmpty == true
        {
            jump(to: matches[selected])
            return
        }
        dismiss()
        ask(Request(file: editor.fileID, action: .definition, at: offset ?? range.location, selection: range))
    }

    func menuDefinition(at offset: Int) -> NSMenuItem? {
        guard let editor, let arg = index?.documents[editor.fileID]?.argument(at: offset, forNavigation: true),
            !arg.key.isEmpty
        else { return nil }
        let item = NSMenuItem(title: "Go to Definition", action: #selector(contextJump(_:)), keyEquivalent: "")
        item.target = self
        item.tag = generation
        item.representedObject = offset
        return item
    }
    @objc private func contextJump(_ item: NSMenuItem) {
        guard item.tag == generation, let offset = item.representedObject as? Int else {
            project?.notify("The source changed. Choose the reference again.")
            return
        }
        definition(at: offset)
    }

    private func respond(prepared: [ReferenceTarget]? = nil, commands: Commands? = nil) {
        guard let request, let index else { return }
        let opening = request.action == .definition
        guard let editor, request.file == editor.fileID, request.selection == editor.selectedRange(),
            let p = project
        else {
            dismiss()
            return
        }
        guard let doc = index.documents[request.file] else {
            dismiss()
            if request.action != .typing { p.notify("This file is outside the current master document.") }
            return
        }
        guard let slot = doc.argument(at: request.at, forNavigation: opening) else {
            if !opening, !refreshing, editor.isEditable, editor.vim.allowsReferenceCompletion,
                editor.window?.firstResponder === editor,
                let options = commands ?? Commands(doc, request: request, index: index)
            {
                guard !options.matches.isEmpty else {
                    dismiss()
                    if request.action == .manual { p.notify("No matching commands in this paper.") }
                    return
                }
                argument = nil
                matches = []
                commandSlot = adjusted(options.slot, editor: editor)
                commandMatches = options.matches
                selected = 0
                present()
                if pendingTab {
                    pendingTab = false
                    commit()
                }
                return
            }
            dismiss()
            if opening {
                p.notify("Place the cursor on a reference or citation.")
            } else if request.action == .manual,
                CommandSlot.parse(doc.text as NSString, at: request.at, automatic: false) == nil
            {
                editor.completeCommand()
            }
            return
        }
        if commandSlot != nil { selected = nil }
        commandSlot = nil
        commandMatches = []
        if refreshing, let prior = argument,
            prior.command != slot.command || !prior.key.sameSource(as: slot.key) || prior.end != slot.end
        {
            dismiss()
            return
        }
        let keep = selected.map { matches[$0].id }
        let refreshed = refreshing
        refreshing = false
        argument = slot
        if opening {
            matches = index.definitions(slot.key, command: slot.command)
            if matches.count == 1 {
                jump(to: matches[0])
                return
            }
        } else {
            guard editor.isEditable, editor.vim.allowsReferenceCompletion, editor.window?.firstResponder === editor
            else {
                dismiss()
                return
            }
            matches = prepared ?? index.matches(slot.query(at: request.at), command: slot.command)
        }
        guard !matches.isEmpty else {
            dismiss()
            if TeXReferences.citations.contains(slot.command) {
                if opening {
                    p.notify("No entry for “\(slot.key)” in the linked bibliographies.")
                } else if request.action == .manual {
                    p.notify(
                        index.citations.documents.isEmpty
                            ? "Link a .bib file with \\bibliography or \\addbibresource."
                            : "No matching entries in the linked bibliographies.")
                }
            } else if opening {
                p.notify("No definition for “\(slot.key)” in \(p.master?.name ?? "this document").")
            } else if request.action == .manual {
                p.notify("No matching labels in the current document.")
            }
            return
        }
        selected = refreshed ? matches.firstIndex(where: { $0.id == keep }) : 0
        present()
        if pendingTab {
            pendingTab = false
            commit()
        }
    }

    private func adjusted(_ slot: CommandSlot, editor: SourceView) -> CommandSlot {
        var result = slot
        if slot.kind == .begin {
            if editor.linkedEnvironment(at: slot.token.location) != nil {
                result.buildBlock = false
                result.matched = true
            } else if slot.matched {
                result.matched =
                    project?.linkEnvironments == true && editor.pairs.renameable(at: slot.start) != nil
                    && slot.fragment != "document" && !TeXPairs.literal.contains(slot.fragment)
            }
        }
        return result
    }

    private func present() {
        guard let request, let editor, let p = project else {
            dismiss()
            return
        }
        let panel = picker ?? ReferencePicker()
        picker = panel
        panel.move = { [weak self] delta in self?.move(delta) }
        let revision = generation
        panel.choose = { [weak self, weak panel] i in
            guard let self, self.picker === panel, self.index != nil, self.generation == revision,
                self.request == request, (0..<self.rowCount).contains(i)
            else { return }
            self.selected = i
            self.commit()
        }
        if !panel.show(
            in: editor, at: request.at, anchor: commandSlot?.start ?? argument?.slot.location, targets: matches,
            selection: selected,
            navigating: request.action == .definition, suggesting: p.suggesting, slot: commandSlot,
            commands: commandMatches)
        {
            dismiss()
        }
    }
    private func move(_ step: Int) {
        guard rowCount > 0, index != nil else { return }
        selected = min(rowCount - 1, max(0, (selected ?? (step > 0 ? -1 : rowCount)) + step))
        present()
    }

    @discardableResult func handle(_ event: NSEvent) -> Bool {
        guard picker != nil, let editor, !editor.hasMarkedText(),
            event.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty
        else { return false }
        switch event.keyCode {
        case 53: dismiss()
        case 125: move(1)
        case 126: move(-1)
        case 48:
            if index != nil { commit() } else if !refreshing && request?.action == .typing { pendingTab = true }
        default: return false
        }
        return true
    }

    private func commit() {
        if let commandSlot {
            guard let editor, let p = project, let index, let request,
                editor.window?.firstResponder === editor, editor.isEditable, editor.vim.allowsReferenceCompletion,
                p.canEdit, request.file == editor.fileID, editor.selectedRange() == request.selection,
                let selected, commandMatches.indices.contains(selected),
                let doc = index.documents[request.file], editor.matchesSource(doc.text),
                p.activeText.sameSource(as: doc.text),
                let actual = CommandSlot.find(doc, at: request.at, automatic: request.action == .typing),
                adjusted(actual, editor: editor) == commandSlot
            else {
                dismiss()
                return
            }
            let item = commandMatches[selected]
            guard commandSlot.choices(index.catalog).contains(item) else {
                dismiss()
                return
            }
            guard !item.proposed || p.suggesting else {
                p.notify("Switch to Suggesting to use this proposed definition.")
                return
            }
            dismiss()
            _ = editor.insertCompletion(commandSlot, choice: item)
            return
        }
        guard let editor, let p = project, let index, let request, let argument,
            let selected, matches.indices.contains(selected)
        else { return }
        let item = matches[selected]
        let opening = request.action == .definition
        guard request.file == editor.fileID, editor.selectedRange() == request.selection,
            let doc = index.documents[request.file],
            doc.argument(at: request.at, forNavigation: opening) == argument,
            p.activeText.sameSource(as: doc.text), editor.matchesSource(doc.text),
            valid(item)
        else {
            dismiss()
            return
        }
        if opening {
            jump(to: item)
            return
        }
        guard editor.isEditable && editor.vim.allowsReferenceCompletion && p.canEdit else {
            dismiss()
            return
        }
        guard !item.proposed || p.suggesting else {
            p.notify(
                item.citation == nil
                    ? "Switch to Suggesting to reference this proposed label."
                    : "Switch to Suggesting to cite this proposed entry.")
            return
        }
        if item.needsLabel {
            guard let draft = ReferenceLabelDraft(p, target: item, argument: argument, caret: request.selection)
            else {
                dismiss()
                p.notify("Choose the result again to add a label.")
                return
            }
            dismiss()
            p.labelDraft = draft
            p.sheet = .addLabel
            return
        }
        let (edit, caret) = argument.completion(item.key)
        dismiss()
        guard editor.applyEdits([edit], cursor: caret) else { return }
        // Choosing an already complete key still moves past its brace.
        editor.setSelectedRange(NSRange(location: caret, length: 0))
        editor.scrollRangeToVisible(editor.selectedRange())
        if editor.vim.enabled {
            editor.vim.completedReference(
                argument, at: request.at, key: item.key, proposed: item.proposed, edit: edit)
        }
        p.flushDeferred()
    }

    private func valid(_ item: ReferenceTarget) -> Bool {
        if item.citation != nil {
            guard let p = project, let doc = index?.citations.documents[item.file],
                p.file(item.file)?.path == item.path, p.visibleSource(item.file)?.sameSource(as: doc.text) == true,
                NSMaxRange(item.label.range) <= doc.text.utf16.count
            else { return false }
            return (doc.text as NSString).substring(with: item.label.range).sameSource(as: item.key)
        }
        guard let p = project, let doc = index?.documents[item.file],
            p.visibleSource(item.file)?.sameSource(as: doc.text) == true,
            p.file(item.file)?.path == item.path
        else { return false }
        if item.needsLabel { return doc.sites.contains { $0.header == item.label.range } }
        return (doc.text as NSString).substring(with: item.label.range).sameSource(as: item.key)
    }

    private func jump(to item: ReferenceTarget) {
        guard let p = project, let editor, valid(item) else {
            dismiss()
            return
        }
        let here = editor.selectedRange()
        guard let mark = p.anchor(editor.fileID, here) else {
            dismiss()
            return
        }
        let origin = editor.visibleRect.origin
        let inset = editor.position(here.location).map { $0.minY - origin.y }
        jumps.append(Jump(file: editor.fileID, mark: mark, inset: inset, origin: origin))
        if jumps.count > 40 { jumps.removeFirst() }
        dismiss()
        if editor.vim.enabled { editor.vim.leaveFocus() }
        p.select(item.file)
        editor.showRange(item.label.range, select: true)
    }

    func back() {
        dismiss()
        guard let p = project, let editor = sourceEditor else { return }
        while let spot = jumps.popLast() {
            guard p.file(spot.file)?.isTeX == true,
                let range = p.resolve(spot.file, spot.mark),
                NSMaxRange(range) <= (p.visibleSource(spot.file)?.utf16.count ?? 0)
            else { continue }
            if editor.vim.enabled { editor.vim.leaveFocus() }
            p.select(spot.file)
            editor.window?.makeFirstResponder(editor)
            editor.setSelectedRange(range)
            var origin = spot.origin
            if let inset = spot.inset, let line = editor.position(range.location) { origin.y = line.minY - inset }
            editor.restore(origin)
            if let caret = editor.position(range.location), !editor.visibleRect.intersects(caret) {
                editor.scrollRangeToVisible(range)
            }
            return
        }
        p.notify("No earlier reference location in this document.")
    }
}
