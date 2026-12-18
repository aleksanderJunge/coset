import AppKit
import CryptoKit

struct ReviewDraft: Codable, Identifiable, Equatable {
    let id: String
    let branch: String
    let thread: String?
    let anchor: SuggestionAnchor
    let path: String
    var version: String
    var text: String
}

/// Replies and unposted comments never enter the collaborative document.
/// Only an already-unlocked account can persist them. Standalone folders
/// and sessions without an account keep them in memory.
final class ReviewNotebook: ObservableObject {
    @Published private(set) var notes = [ReviewDraft]()
    @Published private(set) var persistent = false
    private let prefs: UserDefaults
    private let storage: String
    private let key: SymmetricKey?
    private var saveWork: DispatchWorkItem?
    private var pending = false

    init(account: Account?, scope: String, defaults: UserDefaults = .standard) {
        prefs = defaults
        let namespace = (account?.username ?? "") + "/" + scope
        storage = "review.private.v1." + Data(namespace.utf8).cosetHash
        key = account?.reviewDraftKey(namespace)
        guard let key else { return }
        if let blob = prefs.data(forKey: storage) {
            guard let box = try? ChaChaPoly.SealedBox(combined: blob),
                let data = try? ChaChaPoly.open(box, using: key),
                let saved = try? JSONDecoder().decode([ReviewDraft].self, from: data)
            else { return }  // Never replace a draft we failed to decrypt.
            notes = saved
        }
        persistent = true
    }

    func items(_ branch: String) -> [ReviewDraft] { notes.filter { $0.branch == branch } }

    func find(_ id: String, _ branch: String) -> ReviewDraft? {
        notes.first { $0.id == id && $0.branch == branch }
    }

    func put(_ draft: ReviewDraft) {
        guard !draft.text.isEmpty else {
            forget(draft.id, draft.branch)
            return
        }
        if let i = notes.firstIndex(where: { $0.id == draft.id && $0.branch == draft.branch }) {
            if notes[i] == draft { return }
            notes[i] = draft
        } else {
            notes.insert(draft, at: 0)
        }
        guard persistent else { return }
        pending = true
        saveWork?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.flush() }
        saveWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25, execute: work)
    }

    func forget(_ id: String, _ branch: String) {
        guard let i = notes.firstIndex(where: { $0.id == id && $0.branch == branch }) else { return }
        notes.remove(at: i)
        pending = true
        flush()
    }

    func flush() {
        saveWork?.cancel()
        saveWork = nil
        guard pending, persistent, let key else { return }
        if notes.isEmpty {
            prefs.removeObject(forKey: storage)
        } else if let data = try? JSONEncoder().encode(notes),
            let box = try? ChaChaPoly.seal(data, using: key)
        {
            prefs.set(box.combined, forKey: storage)
        } else {
            persistent = false
            return
        }
        pending = false
    }
}

final class CommentDraft: ObservableObject {
    let anchor: SuggestionAnchor
    let branch: String
    let id: String
    private let path: String
    private let book: ReviewNotebook
    @Published var text: String {
        didSet {
            book.put(
                ReviewDraft(
                    id: id, branch: branch, thread: nil, anchor: anchor, path: path,
                    version: "", text: text))
        }
    }
    init(anchor: SuggestionAnchor, project p: Project, prior: ReviewDraft? = nil) {
        self.anchor = anchor
        branch = p.liveID
        id = prior?.id ?? UUID().uuidString
        path = p.file(anchor.file)?.path ?? prior?.path ?? "Source"
        text = prior?.text ?? ""
        book = p.reviewNotebook
    }
}

extension Project {
    func setReply(_ text: String, for row: Suggestion, branch: String) {
        guard branch == liveID, !switchingBranch else { return }
        let prior = reviewNotebook.find(row.id, branch)
        let draft = ReviewDraft(
            id: row.id, branch: branch, thread: row.id,
            anchor: row.anchor, path: file(row.anchor.file)?.path ?? prior?.path ?? "Source",
            version: prior?.version ?? row.version, text: text)
        reviewNotebook.put(draft)
    }

    func openDraft(_ draft: ReviewDraft) {
        guard liveID == draft.branch, !switchingBranch else { return }
        if let id = draft.thread {
            if let row = suggestions.first(where: { $0.id == id }) {
                showSuggestion(row, fromDraft: true)
            } else {
                suggestionPanel = .privateDraft(draft.id)
            }
        } else {
            if let target = file(draft.anchor.file), target.isSource { select(target.id) }
            suggestionPanel = .comment(CommentDraft(anchor: draft.anchor, project: self, prior: draft))
            if let range = draft.anchor.range(in: self) {
                revealReviewRange(activeReview?.range(range, toOriginal: false) ?? range, in: draft.anchor.file)
            }
        }
    }

    func copyReviewText(_ text: String) {
        let board = NSPasteboard.general
        board.clearContents()
        if board.setString(text, forType: .string) { notify("Copied to the clipboard") }
    }
}
