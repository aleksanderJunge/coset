import AppKit

extension SourceView {
    /// All native text input, paste, replace, commands and Vim operations use
    /// the same decision. Undo records which layer the operation affected.
    func commitSource(_ edits: [SourceEdit], resulting text: String) throws {
        guard let p = project, p.activeID == fileID, p.canEdit, let source = p.sources[fileID] else {
            throw CosetError("Finish the current review or branch switch before editing.")
        }
        if p.suggesting {
            let patches = try (p.activeReview ?? ReviewText(source, [])).track(edits)
            guard !patches.isEmpty else { return }
            let prior = patches.map { patch in p.suggestions.first { $0.id == patch.thread } }
            let commands = try zip(patches, prior)
                .map { patch, previous in
                    try reviewCommand(patch, prior: previous, project: p)
                }
            let threads = try p.writeProposals(
                commands, preview: text,
                deleting: edits.contains { $0.range.length >= 32 && $0.text.isEmpty })
            let after = threads.map { id in p.suggestions.first { $0.id == id } }
            rememberTracked(threads: threads, from: prior, to: after)
            if vim.enabled, let first = edits.first,
                let mark = p.anchor(fileID, NSRange(location: first.range.location, length: 0))
            {
                let last = min(
                    p.activeText.utf16.count,
                    first.range.location + first.text.utf16.count
                        - (first.text.last.map { String($0).utf16.count } ?? 0))
                p.vimMarks.recordChange(
                    file: fileID, start: mark, end: p.anchor(fileID, NSRange(location: last, length: 0)))
            }
        } else {
            let approved = try p.activeReview?.approvedEdits(edits) ?? edits
            let result: String
            if p.activeReview?.spans.isEmpty != false {
                result = text
            } else {
                guard let plan = SourceEdit.plan(approved, in: source as NSString), plan.changes == approved else {
                    throw CosetError("The approved text changed. Check this passage first.")
                }
                result = plan.result
            }
            let removed = approved.map { (source as NSString).substring(with: $0.range) }
            let displaced = approved.map {
                p.undoPositions.displaced(by: $0.range, file: fileID, replica: p.replica)
            }
            try p.writeApproved(approved, text: result, preview: text)
            rememberApproved(
                approved, removed: removed, displaced: displaced, action: edits.count > 1 ? "Surround" : "Typing")
        }
    }

    private func reviewCommand(_ patch: ReviewPatch, prior: Suggestion?, project p: Project) throws -> JSON {
        var item = JSON()
        if let thread = patch.thread {
            item["thread"] = thread
            item["version"] = prior?.version ?? "withdrawn"
        }
        if let edit = patch.replacement {
            guard let source = p.sources[fileID] as NSString?, NSMaxRange(edit.range) <= source.length,
                let mark = p.replica.anchor(fileID, edit.range)
            else { throw CosetError("Check the original passage first.") }
            item["a"] = mark.a
            item["b"] = mark.b
            item["original"] = source.substring(with: edit.range)
            item["replacement"] = edit.text
        } else {
            item["withdraw"] = true
        }
        return item
    }

    private func register(_ name: String, _ inverse: @escaping (Project, SourceView) -> Void) {
        guard let project else { return }
        let history = self.history
        let single = history.groupingLevel == 0 && !history.isUndoing && !history.isRedoing
        if single { history.beginUndoGrouping() }
        defer { if single { history.endUndoGrouping() } }
        let id = fileID
        history.registerUndo(withTarget: project) { p in
            guard let v = p.editor, id == v.fileID, !p.switchingBranch, !p.checkoutBlocked else { return }
            inverse(p, v)
        }
        history.setActionName(name)
    }

    private func rememberTracked(threads: [String], from: [Suggestion?], to: [Suggestion?]) {
        guard !threads.isEmpty, threads.count == from.count, threads.count == to.count else { return }
        register("Suggest Change") { p, editor in
            let active = threads.map { id in p.suggestions.first { $0.id == id } }
            var commands = [JSON]()
            var cursor: Int?
            do {
                for (i, key) in threads.enumerated() {
                    let actual = active[i]
                    if let expected = to[i] {
                        guard let actual, actual.pending, !actual.diverged,
                            actual.anchor.mark.a == expected.anchor.mark.a,
                            actual.anchor.original.sameSource(as: expected.anchor.original),
                            actual.replacement.sameSource(as: expected.replacement),
                            let at = actual.anchor.range(in: p)?.location
                        else {
                            p.notify("Undo skipped a suggestion that changed or was reviewed")
                            return
                        }
                        cursor = cursor ?? at
                    } else if actual != nil {
                        p.notify("Undo skipped a suggestion that changed")
                        return
                    }
                    var edit: SourceEdit?
                    if let prior = from[i] {
                        guard let r = prior.anchor.range(in: p) else {
                            p.notify("Undo skipped a passage edited by a coauthor")
                            return
                        }
                        cursor = cursor ?? r.location
                        edit = SourceEdit(r, prior.replacement)
                    } else if actual?.replies.isEmpty == false {
                        p.notify("Undo stopped at a suggestion with replies. Review it first.")
                        return
                    }
                    let patch = ReviewPatch(thread: key, replacement: edit)
                    commands.append(try editor.reviewCommand(patch, prior: actual, project: p))
                }
                let keys = try p.writeProposals(commands, preview: nil, deleting: false)
                let updated = keys.map { id in p.suggestions.first { $0.id == id } }
                editor.rememberTracked(threads: keys, from: active, to: updated)
                let at = p.activeReview?.spans.first(where: { $0.id == keys.first }).map { NSMaxRange($0.shown) }
                editor.updateAfterUndo(approved: cursor ?? 0, displayed: at)
            } catch { p.notify(error.localizedDescription) }
        }
    }

    private struct UndoPart {
        let start: UndoPositions.Point
        let displaced: UndoPositions.Point?
        let expected: String
        let original: String
    }
    func rememberApproved(
        _ edits: [SourceEdit], removed: [String], displaced: [UndoPositions.Point?],
        action: String, restoring: [UndoPositions.Point?] = []
    ) {
        guard let p = project else { return }
        let id = fileID
        var parts = [UndoPart]()
        var shift = 0
        for (i, edit) in edits.enumerated() {
            let at = edit.range.location + shift
            guard let mark = p.replica.anchor(id, NSRange(location: at, length: 0)) else { return }
            let point = p.undoPositions.remember(mark, file: id, restoring: restoring.isEmpty ? nil : restoring[i])
            parts.append(UndoPart(start: point, displaced: displaced[i], expected: edit.text, original: removed[i]))
            shift += edit.text.utf16.count - edit.range.length
        }
        if vim.enabled, let mark = parts.first?.start.mark, let first = edits.first {
            let end =
                first.range.location + first.text.utf16.count
                - (first.text.last.map { String($0).utf16.count } ?? 0)
            p.vimMarks.recordChange(
                file: id, start: mark,
                end: parts.count == 1
                    ? p.replica.anchor(id, NSRange(location: end, length: 0)) : parts.last?.start.mark)
        }
        register(action) { [parts] p, editor in
            guard let current = p.sources[id] as NSString? else { return }
            var inverse = [SourceEdit]()
            for part in parts {
                guard let at = p.replica.resolve(id, part.start.mark)?.location else { return }
                let r = NSRange(location: at, length: part.expected.utf16.count)
                guard NSMaxRange(r) <= current.length,
                    current.substring(with: r).sameSource(as: part.expected),
                    part.expected.isEmpty
                        || p.replica.anchor(id, NSRange(location: at, length: 0)) == part.start.mark
                else {
                    p.notify(
                        parts.count > 1
                            ? "Undo skipped delimiters changed by a coauthor"
                            : "Undo skipped a range changed by a coauthor")
                    return
                }
                inverse.append(SourceEdit(r, part.original))
            }
            guard let plan = SourceEdit.plan(inverse, in: current), plan.changes.count == inverse.count,
                let first = inverse.first
            else { return }
            let prior = inverse.map { p.undoPositions.displaced(by: $0.range, file: id, replica: p.replica) }
            do {
                try p.writeApproved(inverse, text: plan.result, preview: nil)
                editor.rememberApproved(
                    inverse, removed: parts.map(\.expected), displaced: prior, action: action,
                    restoring: parts.map(\.displaced))
                editor.updateAfterUndo(
                    approved: first.range.location + (inverse.count == 1 ? first.text.utf16.count : 0))
            } catch { p.error(error) }
        }
    }
    private func updateAfterUndo(approved at: Int, displayed: Int? = nil) {
        guard let p = project else { return }
        let base = NSRange(location: at, length: 0)
        let sel =
            displayed.map { NSRange(location: $0, length: 0) } ?? p.activeReview?.range(base, toOriginal: false)
            ?? base
        display(id: fileID, text: p.activeText, selection: sel, selectEvenIfUnchanged: true)
        updateReviewDecorations()
        scrollRangeToVisible(selectedRange())
        p.cursorChanged(selectedRange())
    }
}
