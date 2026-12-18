import AppKit
import SwiftUI

struct SuggestionAnchor: Equatable, Codable {
    let file: String
    let mark: AnchorPair
    let original: String
    var last: String?
    var ambiguous: Bool?

    func range(in p: Project) -> NSRange? {
        guard ambiguous != true, let source = p.sources[file] as NSString?,
            let start = p.replica.resolve(file, mark)?.location
        else { return nil }
        let r = NSRange(location: start, length: original.utf16.count)
        guard NSMaxRange(r) <= source.length,
            source.substring(with: r).sameSource(as: original),
            let edge = p.replica.anchor(file, r), edge.a == mark.a
        else { return nil }
        if let last, let scalar = original.unicodeScalars.last {
            let at = NSMaxRange(r) - scalar.utf16.count
            guard p.replica.anchor(file, NSRange(location: at, length: 0))?.a == last else { return nil }
        } else if edge.b != mark.b {
            return nil
        }
        return r
    }
}

struct ReviewNote: Equatable {
    let id: String
    let username: String
    var author: String { username.isEmpty ? "Local" : "@" + username }
    var ink: NSColor { username.isEmpty ? .coset : Peer.ink(for: username) }
    let time: Int
    let text: String
    let mentions: [ReviewMention]
    init(_ data: JSON) {
        id = data.str("id")
        username = data.str("author")
        time = data.int("time")
        text = data.str("text")
        mentions = ReviewMention.parse(text)
    }
}

struct Suggestion: Identifiable, Equatable {
    let id: String
    let anchor: SuggestionAnchor
    let replacement: String
    let note: ReviewNote
    let replies: [ReviewNote]
    let reviewers: [ReviewNote]
    let state: String
    let version: String
    let round: String
    let tracked: Bool
    let diverged: Bool
    let movedBy: ReviewNote?
    let originalQuote: String?
    var pending: Bool { state == "open" }
    var isComment: Bool { anchor.original.sameSource(as: replacement) }
    var lastActivity: Int {
        max(note.time, movedBy?.time ?? 0, replies.last?.time ?? 0, reviewers.last?.time ?? 0)
    }
    var decision: String? {
        guard !reviewers.isEmpty else { return nil }
        let people = Set(reviewers.map(\.author)).sorted().joined(separator: ", ")
        return (pending ? "Reopened" : title) + " by " + people
    }
    var title: String {
        if state == "accepted" { return "Accepted" }
        if state == "withdrawn" { return "Withdrawn" }
        if state == "closed" { return isComment ? "Resolved" : "Rejected" }
        if diverged { return "Revised offline" }
        if isComment { return "Comment" }
        return anchor.original.isEmpty ? "Insertion" : replacement.isEmpty ? "Deletion" : "Replacement"
    }
    init(_ value: JSON) {
        id = value.str("id")
        let data = value.obj("proposal")
        let placement = value.obj("placement")
        originalQuote = placement["from"] as? String
        movedBy = originalQuote == nil ? nil : ReviewNote(placement)
        anchor = SuggestionAnchor(
            file: value.str("file"), mark: AnchorPair(data), original: data.str("original"),
            last: data["last"] as? String, ambiguous: placement["ambiguous"] as? Bool)
        replacement = data.str("replacement")
        note = ReviewNote(data.obj("note"))
        replies = value.array("replies").map(ReviewNote.init)
        reviewers = value.array("reviewers").map(ReviewNote.init)
        state = value.str("state")
        version = value.str("version")
        round = value.str("round")
        tracked = value.flag("tracked")
        diverged = value.flag("diverged")
    }
}

enum SuggestionPanelMode {
    case comment(CommentDraft)
    case privateDraft(String)
    case list
    case thread(String)
}

extension Project: SourcePositions {
    var openSuggestionsCount: Int { suggestions.filter(\.pending).count }
    var hasReviewEdits: Bool { suggestions.contains { $0.pending && !$0.isComment } }
    var showingProposals: Bool { reviewView != .original && reviewTexts.values.contains { !$0.spans.isEmpty } }
    var activeReview: ReviewText? { projection(activeID) }

    func projection(_ id: String) -> ReviewText? {
        reviewView == .original ? nil : reviewTexts[id]
    }
    func visibleSource(_ id: String) -> String? { projection(id)?.text ?? sources[id] }
    var visibleSources: [String: String] {
        var result = sources
        if reviewView != .original {
            for (file, review) in reviewTexts { result[file] = review.text }
        }
        return result
    }
    var excludedSuggestions: Int {
        let open = suggestions.lazy.filter { $0.pending && !$0.isComment }.count
        let applied = reviewTexts.values.reduce(0) { $0 + $1.spans.count }
        return max(0, open - applied)
    }
    func reviewLabel(_ row: Suggestion) -> String {
        if row.pending && !row.isComment && !row.diverged {
            if isContested(row) { return "Overlapping" }
            if reviewTexts[row.anchor.file]?.span(row.id) == nil {
                return "Source changed"
            }
        }
        return row.decision ?? row.title
    }
    func isContested(_ row: Suggestion) -> Bool {
        reviewTexts[row.anchor.file]?.conflicts.contains(row.id) == true
    }
    func displayedRange(_ row: Suggestion) -> NSRange? {
        let view = projection(row.anchor.file)
        if let span = view?.span(row.id) { return span.shown }
        guard let base = row.anchor.range(in: self) else { return nil }
        return view?.range(base, toOriginal: false) ?? base
    }
    func rebuildReviewText(_ id: String, changed: Set<String>? = nil) {
        guard let source = sources[id] else {
            reviewTexts[id] = nil
            return
        }
        let prior = reviewTexts[id]
        let candidates = suggestions.compactMap { row -> ProposedEdit? in
            guard row.pending, row.anchor.file == id, !row.isComment, !row.diverged else { return nil }
            if let changed, !changed.contains(row.id), let same = prior?.span(row.id) { return same.edit }
            guard let range = row.anchor.range(in: self) else { return nil }
            return ProposedEdit(
                id: row.id, range: range, replacement: row.replacement, author: row.note.author,
                editable: row.tracked && row.note.username == sync.str("username"),
                hasDiscussion: !row.note.text.isEmpty || !row.replies.isEmpty)
        }
        reviewTexts[id] = candidates.isEmpty ? nil : ReviewText(source, candidates)
    }
    /// A local track command can change only the named threads. No live
    /// text or character IDs move, so all other anchors are still valid.
    /// Imports and merges continue to re-check the full set.
    func reloadSuggestions(tracked: [String]? = nil) throws {
        reviewIndex = nil
        let ids = tracked == nil ? files.filter(\.isSource).map(\.id) : [activeID]
        var query: JSON = ["op": "listSuggestions", "files": ids]
        if let tracked { query["threads"] = tracked }
        let updates = try replica.call(query).array("items").map(Suggestion.init)
        var rows = updates
        if let tracked {
            let changed = Set(tracked)
            rows += suggestions.filter { !changed.contains($0.id) }
        }
        rows.sort { ($0.note.time, $0.id) > ($1.note.time, $1.id) }
        if suggestions != rows { suggestions = rows }
        refreshReviewInbox(changed: tracked.map(Set.init))
        if let tracked {
            rebuildReviewText(activeID, changed: Set(tracked))
        } else {
            let affected = Set(rows.filter { $0.pending && !$0.isComment }.map(\.anchor.file))
            reviewTexts = reviewTexts.filter { affected.contains($0.key) }
            for file in affected { rebuildReviewText(file) }
        }
        if case .thread(let id) = suggestionPanel, !rows.contains(where: { $0.id == id }) {
            if reviewNotebook.find(id, liveID) != nil {
                suggestionPanel = .privateDraft(id)
            } else {
                suggestionPanel = .list
            }
        }
        editor?.needsDisplay = true
    }

    /// Keep a normal Automerge mark for old clients plus a relative position
    /// inside a proposal for clients displaying that same proposed text.
    func anchor(_ id: String, _ range: NSRange) -> AnchorPair? {
        guard let view = projection(id) else { return replica.anchor(id, range) }
        guard range.location != NSNotFound, NSMaxRange(range) <= view.text.utf16.count,
            var result = replica.anchor(id, view.range(range, toOriginal: true))
        else { return nil }
        result.first = view.pin(range.location)
        result.last = view.pin(NSMaxRange(range))
        return result
    }
    func resolve(_ id: String, _ mark: AnchorPair?) -> NSRange? {
        guard let mark, let base = replica.resolve(id, mark) else { return nil }
        guard let view = projection(id) else { return base }
        let range = view.range(base, toOriginal: false)
        let a = view.resolve(mark.first, fallback: range.location)
        let b = view.resolve(mark.last, fallback: NSMaxRange(range))
        return NSRange(location: min(a, b), length: abs(b - a))
    }

    func setSuggesting(_ on: Bool) {
        guard editor?.hasMarkedText() != true, !switchingBranch else { return }
        references.dismiss()
        editor?.vim.leaveFocus()
        flushDeferred()
        suggesting = on
        defaults.set(on, forKey: projectKey + ".suggesting")
        if on && reviewView == .original { setReviewView(.suggestions) }
        editor?.isEditable = canEdit
        if layout == .paper { layout = .split }
        window?.makeFirstResponder(editor)
    }

    func setReviewView(_ next: ReviewView) {
        guard next != reviewView, editor?.hasMarkedText() != true, !switchingBranch else { return }
        references.dismiss()
        editor?.vim.leaveFocus()
        flushDeferred()
        let current = editor?.selectedRange() ?? NSRange(location: 0, length: 0)
        let selection = anchor(activeID, current)
        let wasProposed = showingProposals
        reviewIndex = nil
        reviewView = next
        let range = resolve(activeID, selection) ?? current
        editor?.display(id: activeID, text: activeText, selection: range)
        editor?.isEditable = canEdit
        editor?.updateReviewDecorations()
        if wasProposed != showingProposals { changePreviewSource() }
        redrawPeers()
        announce()
        window?.makeFirstResponder(editor)
    }

    func composeComment() {
        guard let editor, editor.fileID == activeID, !switchingBranch, !checkoutBlocked, !editor.hasMarkedText()
        else {
            notify("Select a passage or place the cursor in a source file")
            return
        }
        editor.vim.flushMapping()
        flushDeferred()
        let selected = editor.selectedRange()
        if let view = activeReview,
            let span = view.spans.first(where: {
                NSIntersectionRange(selected, $0.shown).length > 0
                    || (selected.length == 0 && $0.shown.location <= selected.location
                        && selected.location <= NSMaxRange($0.shown))
            }), let row = suggestions.first(where: { $0.id == span.id })
        {
            showSuggestion(row, focusReply: true)
            return
        }
        let range = activeReview?.range(selected, toOriginal: true) ?? selected
        guard let source = sources[activeID] as NSString?, NSMaxRange(range) <= source.length,
            let mark = replica.anchor(activeID, range)
        else { return }
        let original = source.substring(with: range)
        guard original.utf8.count <= 65536 else {
            notify("Select a shorter passage, up to 64 KiB")
            return
        }
        let anchor = commentAnchor(mark: mark, range: range, original: original)
        let prior = reviewNotebook.items(liveID).first { $0.thread == nil && $0.anchor == anchor }
        suggestionPanel = .comment(CommentDraft(anchor: anchor, project: self, prior: prior))
        if layout == .paper { layout = .split }
        editor.scrollRangeToVisible(selected)
    }
    func openSuggestions() {
        let justUpdates = openSuggestionsCount == 0 && !unreadReviewIDs.isEmpty
        showReviewList(ReviewFilter(scope: justUpdates ? .unread : .open))
    }

    func closeReview() {
        reviewNotebook.flush()
        suggestionPanel = nil
        window?.makeFirstResponder(editor)
    }
    func revealSuggestion(_ row: Suggestion) {
        let file = row.anchor.file
        guard self.file(file)?.isSource == true else { return }
        if layout == .paper { layout = .split }
        if activeID != file { select(file) }
        if let location = displayedRange(row)
            ?? resolve(file, row.anchor.mark)
            .map({
                NSRange(location: $0.location, length: 0)
            })
        {
            revealReviewRange(location, in: file, thread: row.id)
        }
    }
    func showSuggestion(_ row: Suggestion, fromDraft: Bool = false, focusReply: Bool = false) {
        guard !switchingBranch, let current = suggestions.first(where: { $0.id == row.id }) else { return }
        if !fromDraft && !reviewRows(reviewFilter).contains(where: { $0.id == current.id }) {
            reviewFilter = ReviewFilter(scope: current.pending ? .open : .closed)
        }
        suggestionPanel = .thread(current.id)
        if (fromDraft || focusReply) && current.pending { replyFocusID = current.id }
        let unread = reviewInbox.newReplies(current)
        if reviewFilter.kind == .mentions {
            let me = sync.str("username")
            revealReplyID = unread.first { $0.addresses(me) }?.id ?? current.replies.last { $0.addresses(me) }?.id
        } else {
            revealReplyID = unread.first?.id
        }
        // A closed discussion has no Review Latest action. It can be
        // read without discarding a draft tied to the previous wording.
        if !current.pending || !reviewChanged(current) { readReview(current) }
        revealSuggestion(current)
    }

    func prepareSuggestion(_ file: String) throws {
        guard !switchingBranch, !checkoutBlocked, ready, editor?.hasMarkedText() != true else {
            throw CosetError("Finish the current edit or branch switch before reviewing.")
        }
        editor?.vim.leaveFocus()
        flushDeferred()
        guard self.file(file)?.isSource == true else { throw CosetError("The source file is unavailable.") }
    }

    func submitComment(_ draft: CommentDraft) throws {
        let anchor = draft.anchor
        guard draft.branch == liveID else { throw CosetError("Switch back to the original branch.") }
        try prepareSuggestion(anchor.file)
        guard let selection = anchor.range(in: self), let marks = replica.anchor(anchor.file, selection) else {
            throw CosetError("The passage changed. Choose a new selection first.")
        }
        let id = try change([
            "op": "propose", "id": anchor.file, "a": marks.a, "b": marks.b,
            "original": anchor.original, "replacement": anchor.original, "comment": draft.text,
            "time": Int(Date().timeIntervalSince1970 * 1000),
        ])
        reviewNotebook.forget(draft.id, draft.branch)
        try reloadSuggestions()
        if let row = suggestions.first(where: { $0.id == id }) { showSuggestion(row) }
    }

    enum ReviewAction: String {
        case accept = "acceptSuggestion"
        case close = "closeSuggestion"
        case reply = "replySuggestion"
        case reopen = "reopenSuggestion"
    }

    func reviewSuggestion(_ row: Suggestion, _ action: ReviewAction, comment: String = "") throws {
        let target = row.anchor.file
        try prepareSuggestion(target)
        guard let current = suggestions.first(where: { $0.id == row.id }),
            current.state == (action == .reopen ? "closed" : "open"),
            current.version == row.version, current.round == row.round, current.anchor == row.anchor,
            current.replacement.sameSource(as: row.replacement)
        else { throw CosetError("The discussion changed. Review the latest version first.") }
        if action != .reopen, reviewChanged(current) {
            throw CosetError("The suggestion changed. Review the latest wording first.")
        }
        if action == .accept || action == .close {
            guard reviewNotebook.find(row.id, liveID) == nil else {
                throw CosetError("You have an unsent reply here. Send or clear it before reviewing.")
            }
        }
        let next = action == .accept || action == .close ? reviewSuccessors(row) : nil
        var request: JSON = [
            "op": action.rawValue, "id": target, "thread": row.id, "version": row.version, "round": row.round,
            "time": Int(Date().timeIntervalSince1970 * 1000),
        ]
        if action == .reply { request["comment"] = comment }
        if action == .accept {
            guard activeID == target, let editor, editor.fileID == target,
                let range = row.anchor.range(in: self), !row.isComment, !current.diverged, !held(row)
            else { throw CosetError("Check the original passage in the source before accepting.") }
            let displaced = undoPositions.displaced(by: range, file: target, replica: replica)
            try change(request)
            try refresh(selection: NSRange(location: range.location, length: row.replacement.utf16.count))
            editor.rememberApproved(
                [SourceEdit(range, row.replacement)], removed: [row.anchor.original],
                displaced: [displaced], action: "Accept Suggestion")
        } else if action == .reply {
            try change(request)
            reviewNotebook.forget(row.id, liveID)
            try reloadSuggestions()
        } else {
            let mark = editor.flatMap { anchor(activeID, $0.selectedRange()) }
            try change(request)
            try refresh(anchored: mark)
        }
        if let reviewed = suggestions.first(where: { $0.id == row.id }) { readReview(reviewed) }
        switch action {
        case .accept: advanceReview(next, message: "Suggestion accepted")
        case .close: advanceReview(next, message: row.isComment ? "Comment resolved" : "Suggestion rejected")
        case .reopen:
            if let opened = suggestions.first(where: { $0.id == row.id }) {
                showSuggestion(opened)
                notify(row.isComment ? "Comment reopened" : "Suggestion reopened")
            }
        case .reply: break
        }
    }
}
