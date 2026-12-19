import AppKit
import SwiftUI

/// A return point on the open draft. Keep the caret separate from the
/// visible line: the writer may have scrolled far away from the selection.
struct BranchReading {
    let branch: String
    let file: String
    let name: String
    let selection: AnchorPair?
    let origin: CGPoint
    let top: AnchorPair?
    let inset: CGFloat?
    let paper: PaperView.Reading?
    let edition: ReviewView
    let layout: WorkspaceMode

    init(_ p: Project) {
        branch = p.liveID
        file = p.activeID
        name = p.active?.name ?? "Source"
        selection = p.editor.flatMap { p.anchor(p.activeID, $0.selectedRange()) }
        let point = p.editor?.visibleRect.origin ?? .zero
        origin = point
        let offset = p.editor?.characterIndexForInsertion(at: CGPoint(x: point.x + 1, y: point.y + 1))
        let index = offset.flatMap { $0 == NSNotFound ? nil : $0 } ?? 0
        top = p.anchor(p.activeID, NSRange(location: index, length: 0))
        inset = p.editor?.position(index).map { $0.minY - point.y }
        paper = p.preview?.reading
        edition = p.reviewView
        layout = p.layout
    }
}

extension Project {
    func compareBranch(_ branch: LiveBranch) {
        guard sheet == .branches, !switchingBranch, !switchPending, !branch.id.isEmpty,
            branch.parent == liveID, isConnected, !joinInProgress
        else { return }
        guard status.int("diskVersion") >= 9 else {
            issue = "The older folder service is still running. Reopen the folder to compare branches."
            return
        }
        issue = ""
        let review = BranchComparison(self, branch)
        branchComparison = review
        review.refresh()
    }

    func returnToWriting() {
        guard let place = branchReturn, place.branch == liveID, !switchingBranch else { return }
        branchReturn = nil
        guard file(place.file) != nil else {
            notify("The previous file is no longer available")
            return
        }
        closeReview()
        setReviewView(place.edition)
        select(place.file)
        layout = place.layout
        DispatchQueue.main.async { [weak self] in
            guard let self, self.liveID == place.branch, self.activeID == place.file else { return }
            self.window?.contentView?.layoutSubtreeIfNeeded()
            if let editor = self.editor, editor.fileID == place.file {
                if let range = self.resolve(place.file, place.selection),
                    NSMaxRange(range) <= editor.string.utf16.count
                {
                    editor.setSelectedRange(range)
                }
                var origin = place.origin
                if let at = self.resolve(place.file, place.top)?.location, let inset = place.inset,
                    let line = editor.position(at)
                {
                    origin.y = line.minY - inset
                }
                editor.restore(origin)
                self.window?.makeFirstResponder(editor)
            }
            if let paper = place.paper { self.preview?.align(to: paper) }
        }
    }
}

struct BranchPassage: Identifiable {
    let id: String
    let thread: String
    let file: String
    let heading: String
    let line: Int
    let source: String
    let original: String
    let replacement: String
    let base: String
    let conflict: Bool
    let blocked: String
    let range: NSRange
    let prefix: String
    let suffix: String
    let above: String
    let below: String

    var action: String {
        original.isEmpty ? "Insertion" : replacement.isEmpty ? "Deletion" : "Replacement"
    }
    func preview() -> String? {
        SourceEdit.plan([SourceEdit(range, replacement)], in: source as NSString)?.result
    }
}

struct BranchFile: Identifiable {
    let id: String
    let path: String
    let error: String
    let passages: [BranchPassage]

    // Reuse the paper's definition and outline scanners on a worker. The
    // file and all quotations belong to one snapshot, even during sync.
    init(_ value: JSON) throws {
        let file = ProjectFile(value)
        id = file.id
        path = file.path
        error = value.str("error")
        let text = value.str("text")
        let ns = text as NSString
        let headings = Project.headings(in: [file], sources: [file.id: text])
        let labels = file.isTeX ? TeXReferences(text).labels : []
        var line = 1
        var at = 0
        var rows = [BranchPassage]()
        for row in value.array("passages") {
            let start = row.int("start")
            let original = row.str("original")
            let range = NSRange(location: start, length: original.utf16.count)
            let end = NSMaxRange(range)
            guard start >= at, end <= ns.length, ns.substring(with: range).sameSource(as: original) else {
                throw CosetError("The passage could not be placed. Refresh the comparison.")
            }
            line +=
                ns.substring(with: NSRange(location: at, length: start - at)).utf8.lazy.filter { $0 == 10 }.count
            at = start
            let section = headings.last { $0.line <= line }
            let label = labels.last { $0.line <= line && $0.line >= (section?.line ?? 0) }
            let heading: String
            if let label, line - label.line < 45 {
                if label.kind == "Theorem", !label.detail.isEmpty, label.detail.count < 50 {
                    heading = "\(label.detail)’s theorem"
                } else {
                    heading =
                        label.detail.isEmpty || label.detail.count > 50
                        ? label.key : label.kind + " · " + label.detail
                }
            } else {
                heading = section?.title ?? "Line \(line)"
            }
            let left = ns.lineRange(for: NSRange(location: start, length: 0)).location
            let right = NSMaxRange(ns.lineRange(for: NSRange(location: end, length: 0)))
            let before = left == 0 ? 0 : ns.lineRange(for: NSRange(location: left - 1, length: 0)).location
            let after =
                right == ns.length ? right : NSMaxRange(ns.lineRange(for: NSRange(location: right, length: 0)))
            func slice(_ a: Int, _ b: Int) -> String {
                ns.substring(with: NSRange(location: a, length: b - a))
            }
            rows.append(
                BranchPassage(
                    id: row.str("token"), thread: row.str("thread"), file: file.id,
                    heading: heading, line: line, source: text, original: original,
                    replacement: row.str("replacement"), base: row.str("base"),
                    conflict: row.flag("conflict"), blocked: row.str("blocked"), range: range,
                    prefix: String(slice(left, start).suffix(400)), suffix: String(slice(end, right).prefix(400)),
                    above: String(slice(before, left).prefix(240)), below: String(slice(right, after).prefix(240))))
        }
        passages = rows
    }
}

final class BranchComparison: ObservableObject {
    enum Mode: String, CaseIterable {
        case changes = "Changes"
        case base = "Common original"
        case result = "Result"
    }
    private weak var project: Project?
    private let queue = DispatchQueue(label: "studio.coset.branch-comparison", qos: .userInitiated)
    let origin: BranchReading
    let child: LiveBranch
    let from: String
    let to: String
    @Published private(set) var files = [BranchFile]()
    @Published private(set) var selection: BranchPassage?
    @Published private(set) var mode = Mode.changes
    @Published private(set) var result: String?
    @Published private(set) var loading = false
    @Published private(set) var submitting = false
    @Published private(set) var problem = ""
    @Published private(set) var sequence = 0

    init(_ p: Project, _ child: LiveBranch) {
        self.project = p
        self.child = child
        origin = BranchReading(p)
        func name(_ id: String, _ title: String) -> String {
            let duplicate = p.liveBranches.contains {
                $0.id != id && $0.name.caseInsensitiveCompare(title) == .orderedSame
            }
            return duplicate ? "\(title) · \(id.prefix(6))" : title
        }
        from = name(child.id, child.name)
        to = name(p.liveID, p.liveName)
    }

    private var active: Project? {
        guard let p = project, p.branchComparison === self, p.liveID == origin.branch, p.sheet == .branches
        else { return nil }
        return p
    }
    func cancel() {
        guard let p = active, !submitting else { return }
        p.sheet = nil
    }
    func refresh() {
        guard let p = active, !submitting, !loading else { return }
        loading = true
        problem = ""
        let previous = selection
        p.service.send(["op": "compareBranch", "from": child.id]) { [weak self] response in
            guard let self, self.active != nil else { return }
            self.queue.async {
                let read = Result { () -> ([BranchFile], Int) in
                    let snapshot = try response.get()
                    return (try snapshot.array("files").map(BranchFile.init), snapshot.int("seq"))
                }
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.active != nil else { return }
                    self.loading = false
                    switch read {
                    case .failure(let error): self.problem = error.localizedDescription
                    case .success(let (files, seq)):
                        self.files = files
                        self.sequence = seq
                        let all = files.flatMap(\.passages)
                        self.choose(
                            all.first { $0.thread == previous?.thread }
                                ?? all.first { $0.file == previous?.file }
                                ?? all.first { $0.file == self.origin.file } ?? all.first)
                    }
                }
            }
        }
    }
    func choose(_ passage: BranchPassage?) {
        guard !submitting else { return }
        selection = passage
        display(.changes)
    }
    func display(_ next: Mode) {
        guard !submitting else { return }
        mode = next
        result = nil
        guard next == .result, let selected = selection else { return }
        queue.async {
            let preview = selected.preview()
            DispatchQueue.main.async { [weak self] in
                guard let self, self.active != nil, self.mode == .result, self.selection?.id == selected.id,
                    self.selection?.source.sameSource(as: selected.source) == true
                else { return }
                self.result = preview
                if preview == nil { self.problem = "This result is too large to suggest." }
            }
        }
    }
    func submit() {
        guard let p = active, let selected = selection, !loading, !submitting, problem.isEmpty,
            selected.blocked.isEmpty, !selected.conflict || mode == .result && result != nil,
            !p.checkoutBlocked, !p.switchingBranch, p.unsent == 0, p.isConnected
        else { return }
        submitting = true
        p.service.send([
            "op": "suggestBranch", "from": child.id, "id": selected.file, "token": selected.id,
            "explicit": selected.conflict,
        ]) { [weak self] response in
            guard let self, let p = self.active else { return }
            self.submitting = false
            do {
                let reply = try response.get()
                // The normal change broadcast precedes this reply on the same socket.
                p.flushDeferred()
                guard
                    let row = p.suggestions.first(where: {
                        $0.id == reply.str("thread") && $0.anchor.file == selected.file
                    })
                else { throw CosetError("Check Suggestions for this change before trying again.") }
                p.branchReturn = self.origin
                p.sheet = nil
                p.setReviewView(.suggestions)
                p.showSuggestion(row)
            } catch { self.problem = error.localizedDescription }
        }
    }
}
