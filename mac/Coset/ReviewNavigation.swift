import AppKit

enum ReviewScope: String, CaseIterable {
    case open = "Open"
    case unread = "Unread"
    case closed = "Closed"
    case drafts = "Drafts"
}

struct ReviewFilter: Equatable {
    enum Kind: String, CaseIterable {
        case all = "All discussions"
        case edits = "Changes"
        case comments = "Comments"
        case mentions = "Mentions of me"
        case held = "Held changes"
    }
    var scope = ReviewScope.open
    var kind = Kind.all
    var author: String?
    var file: String?
    var filtered: Bool { kind != .all || author != nil || file != nil }
}

struct ReviewQueue {
    let remaining: [String]
    let alternatives: Set<String>
}

struct ReviewLocation {
    let path: String
    let range: NSRange
    let line: Int
    let exact: Bool
}

struct ReviewComparison {
    let original: String
    let options: [(row: Suggestion, text: String)]
}

extension Project {
    var currentSuggestion: Suggestion? {
        guard case .thread(let id) = suggestionPanel else { return nil }
        return suggestions.first { $0.id == id }
    }

    /// Build this index only when someone is reviewing. One line scan per
    /// file keeps a long list independent of the number of earlier lines.
    private func reviewLocations() -> [String: ReviewLocation] {
        if let reviewIndex { return reviewIndex }
        var result = [String: ReviewLocation]()
        let byFile = Dictionary(grouping: suggestions.filter(\.pending), by: \.anchor.file)
        for (fileID, rows) in byFile {
            guard let text = visibleSource(fileID), let path = file(fileID)?.path else { continue }
            let length = text.utf16.count
            let areas =
                rows.compactMap { row -> (id: String, range: NSRange, exact: Bool)? in
                    if let range = displayedRange(row), NSMaxRange(range) <= length {
                        return (row.id, range, true)
                    }
                    // A stale passage is a navigation hint only. Never use an
                    // approximate location to accept, reanchor or replace text.
                    if let at = resolve(fileID, row.anchor.mark)?.location, at <= length {
                        return (row.id, NSRange(location: at, length: 0), false)
                    }
                    return nil
                }
                .sorted { $0.range.location < $1.range.location }
            var line = 1
            var scanned = 0
            var stream = text.utf16.makeIterator()
            for item in areas {
                while scanned < item.range.location, let unit = stream.next() {
                    if unit == 10 { line += 1 }
                    scanned += 1
                }
                result[item.id] = ReviewLocation(path: path, range: item.range, line: line, exact: item.exact)
            }
        }
        reviewIndex = result
        return result
    }

    func reviewLocation(_ row: Suggestion) -> String {
        if row.pending, let position = reviewLocations()[row.id] {
            return position.path + (position.exact ? " · " : " · near ") + "line \(position.line)"
        }
        return file(row.anchor.file)?.path ?? "Source"
    }

    func held(_ row: Suggestion) -> Bool {
        row.pending && !row.isComment
            && reviewTexts[row.anchor.file]?.span(row.id) == nil
    }

    func reviewRows(_ filter: ReviewFilter) -> [Suggestion] {
        guard filter.scope != .drafts else { return [] }
        let focusedUnread = reviewFilter.scope == .unread ? currentSuggestion?.id : nil
        let viewer = sync.str("username")
        let rows = suggestions.filter { row in
            // Keep the focused item in the navigation order until the
            // reader leaves it, even after it has just been marked read.
            if filter.scope == .unread {
                guard
                    unreadReviewIDs.contains(row.id)
                        || focusedUnread == row.id
                else { return false }
            } else if row.pending != (filter.scope == .open) {
                return false
            }
            guard filter.author == nil || filter.author == row.note.username,
                filter.file == nil || filter.file == row.anchor.file
            else { return false }
            switch filter.kind {
            case .all: return true
            case .edits: return !row.isComment
            case .comments: return row.isComment
            case .mentions: return row.note.addresses(viewer) || row.replies.contains { $0.addresses(viewer) }
            case .held: return held(row)
            }
        }
        if filter.scope == .unread || filter.scope == .closed {
            return rows.sorted { ($0.lastActivity, $0.id) > ($1.lastActivity, $1.id) }
        }
        let positions = reviewLocations()
        let files = Dictionary(uniqueKeysWithValues: self.files.enumerated().map { ($1.id, $0) })
        func key(_ row: Suggestion) -> (Int, Int, Int, String) {
            (
                row.anchor.file == masterID ? -1 : files[row.anchor.file] ?? Int.max,
                positions[row.id]?.range.location ?? Int.max, row.note.time, row.id
            )
        }
        return rows.sorted { key($0) < key($1) }
    }

    func showReviewList(_ filter: ReviewFilter = ReviewFilter()) {
        guard !switchingBranch else { return }
        reviewFilter = filter
        if layout == .paper { layout = .split }
        suggestionPanel = .list
    }

    func stepReview(_ direction: Int) {
        guard !switchingBranch, editor?.hasMarkedText() != true else { return }
        var filter = reviewFilter
        if suggestionPanel == nil || filter.scope == .drafts { filter = ReviewFilter() }
        let rows = reviewRows(filter)
        guard !rows.isEmpty else {
            showReviewList(filter)
            return
        }
        let index: Int
        if let row = currentSuggestion, let prior = rows.firstIndex(where: { $0.id == row.id }) {
            index = (prior + direction + rows.count) % rows.count
        } else if filter.scope == .open {
            let at = editor?.selectedRange().location ?? 0
            let locations = reviewLocations()
            let here = rows.indices.filter { rows[$0].anchor.file == activeID }
            if direction > 0 {
                let next = here.first { (locations[rows[$0].id]?.range.location ?? 0) >= at }
                index = next ?? here.last.map { ($0 + 1) % rows.count } ?? 0
            } else {
                let prior = here.last { (locations[rows[$0].id]?.range.location ?? 0) <= at }
                index = prior ?? here.first.map { ($0 + rows.count - 1) % rows.count } ?? (rows.count - 1)
            }
        } else {
            index = direction > 0 ? 0 : rows.count - 1
        }
        reviewFilter = filter
        showSuggestion(rows[index])
    }

    /// Capture the order before a decision changes ranges. Only advance
    /// when the reviewer was already looking at this thread in the panel.
    func reviewSuccessors(_ row: Suggestion) -> ReviewQueue? {
        guard currentSuggestion?.id == row.id else { return nil }
        let rows = reviewRows(reviewFilter).map(\.id)
        let alternatives = Set(comparing(row)?.options.map(\.row.id) ?? []).subtracting([row.id])
        let i = rows.firstIndex(of: row.id)
        let next = i.map { Array(rows.dropFirst($0 + 1)) + Array(rows.prefix($0)) } ?? []
        return ReviewQueue(remaining: next, alternatives: alternatives)
    }

    func advanceReview(_ next: ReviewQueue?, message: String) {
        guard let next else {
            notify(message)
            return
        }
        let candidates = reviewRows(reviewFilter)
        // Rejecting one competing version may immediately free the other
        // one. Follow it out of Held so the reviewer can check its result.
        if reviewFilter.kind == .held, !next.alternatives.isEmpty,
            let remaining = suggestions.first(where: { row in
                row.pending && next.alternatives.contains(row.id) && !held(row)
                    && (reviewFilter.author == nil || reviewFilter.author == row.note.username)
            })
        {
            reviewFilter.kind = .edits
            showSuggestion(remaining)
        } else if let row = next.remaining.lazy.compactMap({ key in candidates.first { $0.id == key } }).first {
            showSuggestion(row)
        } else if reviewFilter.filtered || reviewFilter.scope == .drafts || reviewFilter.scope == .unread {
            showReviewList(reviewFilter)
        } else {
            suggestionPanel = nil
        }
        window?.makeFirstResponder(editor)
        notify(message)
    }

    func confirmReview(_ row: Suggestion) {
        reviewingVersion = row.version
        readReview(row)
        if var draft = reviewNotebook.find(row.id, liveID), draft.version != row.version {
            draft.version = row.version
            reviewNotebook.put(draft)
        }
        revealSuggestion(row)
    }

    func reviewChanged(_ row: Suggestion) -> Bool {
        if currentSuggestion?.id == row.id, reviewingVersion != nil,
            row.isComment || row.note.username != sync.str("username"), row.version != reviewingVersion
        {
            return true
        }
        return reviewNotebook.find(row.id, liveID).map { $0.version != row.version } ?? false
    }

    func keepReviewVisible() {
        guard let row = currentSuggestion, row.pending, row.anchor.file == activeID,
            let range = displayedRange(row)
        else { return }
        revealReviewRange(range, in: activeID, thread: row.id, indicate: false)
    }

    func revealReviewRange(_ range: NSRange, in file: String, thread: String? = nil, indicate: Bool = true) {
        DispatchQueue.main.async { [weak self] in
            guard let self, self.activeID == file, let editor, editor.fileID == file,
                let storage = editor.textStorage, thread == nil || self.currentSuggestion?.id == thread
            else { return }
            // Re-resolve after layout. Showing a thread never changes the
            // writer's selection or publishes a cursor move.
            let latest = thread == nil ? nil : self.currentSuggestion.flatMap { self.displayedRange($0) }
            let r = latest ?? range
            guard r.location >= 0, NSMaxRange(r) <= storage.length else { return }
            editor.enclosingScrollView?.layoutSubtreeIfNeeded()
            guard let first = editor.position(r.location) else { return }
            var region = first
            if let end = editor.position(NSMaxRange(r)) { region = region.union(end) }
            if let thread, let deletion = editor.reviewDrawing.deletionRect(thread) {
                region = region.union(deletion)
            }
            let height = max(1, editor.visibleRect.height)
            // Include the strikeout above the line and a little context.
            // A long block opens on its beginning, never its last line.
            if region.height > height - 20 {
                region.size.height = min(region.height, max(first.height, height - 20))
            }
            if region.width > editor.visibleRect.width { region.size.width = first.width }
            editor.scrollToVisible(region.insetBy(dx: 0, dy: -8))
            editor.needsDisplay = true
            if indicate && !self.showingMarkup, r.length > 0 { editor.showFindIndicator(for: r) }
        }
    }

    var showingMarkup: Bool { reviewView == .suggestions }

    /// Put competing proposals in the same source context even when one
    /// writer selected a whole sentence and the other selected a word.
    func comparing(_ row: Suggestion) -> ReviewComparison? {
        let file = row.anchor.file
        guard isContested(row), let source = sources[file] as NSString?,
            let initial = row.anchor.range(in: self)
        else { return nil }
        var extent = initial
        var all = [(row: Suggestion, range: NSRange)]()
        for other in suggestions where other.anchor.file == file && isContested(other) {
            guard let r = other.anchor.range(in: self) else { continue }
            let intersects = initial.location < NSMaxRange(r) && r.location < NSMaxRange(initial)
            guard intersects || initial.location == r.location else { continue }
            all.append((other, r))
            extent = NSUnionRange(extent, r)
        }
        guard all.count > 1, NSMaxRange(extent) <= source.length else { return nil }
        let original = source.substring(with: extent)
        let options = all.sorted { ($0.row.note.author, $0.row.id) < ($1.row.note.author, $1.row.id) }
            .map { item in
                let local = NSRange(location: item.range.location - extent.location, length: item.range.length)
                return (item.row, (original as NSString).replacingCharacters(in: local, with: item.row.replacement))
            }
        return ReviewComparison(original: original, options: options)
    }
}
