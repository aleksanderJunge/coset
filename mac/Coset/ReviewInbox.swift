import Foundation

/// Local read receipts never enter the shared document. The only persisted
/// values are opaque thread, revision, decision and reply IDs. A late reply can
/// arrive in the middle of a conversation after an offline session.
final class ReviewInbox {
    private struct Receipt: Codable {
        let version: String
        var replies: Set<String>
        var decisions: Set<String>?
    }
    private var seen = [String: Receipt]()
    private var unread = Set<String>()
    private var scope = ""
    private var viewer = ""
    private var key = ""
    private let prefs: UserDefaults

    init(defaults: UserDefaults = .standard) { prefs = defaults }

    func newReplies(_ row: Suggestion) -> [ReviewNote] {
        let read = seen[row.id]?.replies ?? []
        return row.replies.filter { $0.username != viewer && !read.contains($0.id) }
    }
    /// Notify the proposer and participants when a decision changes.
    /// A reopened thread comes back to the whole review queue.
    private func hasNewDecision(_ row: Suggestion) -> Bool {
        guard !row.reviewers.isEmpty, !viewer.isEmpty,
            row.pending || row.note.username == viewer || row.replies.contains(where: { $0.username == viewer })
        else { return false }
        let known = seen[row.id]?.decisions ?? []
        return row.reviewers.contains { $0.username != viewer && !known.contains($0.id) }
    }
    func refresh(_ rows: [Suggestion], scope: String, viewer: String, changed: Set<String>? = nil) -> Set<String> {
        let switched = self.scope != scope || self.viewer != viewer || key.isEmpty
        if switched {
            self.scope = scope
            self.viewer = viewer
            key = "review.seen.v1." + Data((viewer + "/" + scope).utf8).cosetHash
            seen =
                prefs.data(forKey: key).flatMap { try? JSONDecoder().decode([String: Receipt].self, from: $0) }
                ?? [:]
        }
        let delta = switched ? nil : changed
        if let delta { unread.subtract(delta) } else { unread.removeAll(keepingCapacity: true) }
        for row in rows where delta?.contains(row.id) != false {
            let other = (row.movedBy?.username ?? row.note.username) != viewer || row.anchor.ambiguous == true
            if (row.pending && other && row.version != seen[row.id]?.version) || !newReplies(row).isEmpty
                || hasNewDecision(row)
            {
                unread.insert(row.id)
            }
        }
        return unread
    }

    func read(_ rows: [Suggestion]) -> Set<String> {
        guard !key.isEmpty else { return [] }
        var changed = false
        for row in rows where unread.remove(row.id) != nil {
            var read = seen[row.id]?.replies ?? []
            read.formUnion(row.replies.lazy.filter { $0.username != self.viewer }.map(\.id))
            seen[row.id] = Receipt(version: row.version, replies: read, decisions: Set(row.reviewers.map(\.id)))
            changed = true
        }
        if changed, let data = try? JSONEncoder().encode(seen) { prefs.set(data, forKey: key) }
        return unread
    }
}

extension Project {
    func refreshReviewInbox(changed: Set<String>? = nil) {
        let room = remote?.id ?? sync.str("room")
        let scope = (room.isEmpty ? key : room) + "/" + liveID
        let unread = reviewInbox.refresh(suggestions, scope: scope, viewer: sync.str("username"), changed: changed)
        if unread != unreadReviewIDs { unreadReviewIDs = unread }
    }
    func readReview(_ row: Suggestion) {
        guard unreadReviewIDs.contains(row.id), suggestions.first(where: { $0.id == row.id }) == row else { return }
        unreadReviewIDs = reviewInbox.read([row])
    }
    func markDiscussionsRead() {
        unreadReviewIDs = reviewInbox.read(suggestions)
    }
}
