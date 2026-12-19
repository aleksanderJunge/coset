import AppKit
import SwiftUI

/// Locate the live SwiftUI field without assuming a private AppKit
/// hierarchy. The empty background view doesn't receive input.
private struct ReviewInputArea: NSViewRepresentable {
    let project: Project
    func makeNSView(context: Context) -> NSView {
        let area = NSView()
        project.reviewInputArea = area
        return area
    }
    func updateNSView(_ area: NSView, context: Context) { project.reviewInputArea = area }
}

struct CommentComposer: View {
    @ObservedObject var p: Project
    @ObservedObject var draft: CommentDraft
    @State private var warning = ""
    @FocusState private var focus: Bool
    var body: some View {
        let stale = draft.anchor.range(in: p) == nil
        let oversize = draft.text.utf8.count > 8192
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 6) {
                Image(systemName: "text.bubble").foregroundStyle(Paint.accent)
                Text("Add comment").fontWeight(.semibold)
                Text(verbatim: p.file(draft.anchor.file)?.path ?? "Source").foregroundStyle(Paint.faint)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 0)
                ToolButton("xmark", "Close and keep draft", small: true) { p.closeReview() }
            }
            if !draft.anchor.original.isEmpty {
                Text(verbatim: String(draft.anchor.original.prefix(400)))
                    .font(.system(size: 11.5, design: .monospaced))
                    .foregroundStyle(Paint.faint).lineLimit(1).truncationMode(.tail)
            }
            TextField("Comment on this passage…", text: $draft.text, axis: .vertical)
                .lineLimit(2...4).textFieldStyle(.roundedBorder).focused($focus)
                .background(ReviewInputArea(project: p).allowsHitTesting(false))
            if stale || oversize || !warning.isEmpty {
                Text(
                    !warning.isEmpty
                        ? warning
                        : stale
                            ? "Select the new passage to reattach this draft."
                            : "Shorten this comment to 8 KiB."
                )
                .font(.caption).foregroundStyle(Paint.alert).lineLimit(2)
            }
            Spacer(minLength: 0)
            HStack(spacing: 7) {
                Button(draft.text.isEmpty ? "Cancel" : "Discard") {
                    p.reviewNotebook.forget(draft.id, draft.branch)
                    p.closeReview()
                }
                .buttonStyle(OutlineButton())
                MentionButton(p: p) { name in
                    draft.text = ReviewMention.address(name, in: draft.text)
                    focus = true
                }
                if !draft.text.isEmpty {
                    ToolButton("doc.on.doc", "Copy draft", small: true) { p.copyReviewText(draft.text) }
                }
                Spacer(minLength: 1)
                if stale {
                    Button("Reattach") {
                        do {
                            try p.moveDraft(draft)
                            warning = ""
                        } catch { warning = error.localizedDescription }
                    }
                    .buttonStyle(OutlineButton())
                } else {
                    Button("Comment") {
                        do { try p.submitComment(draft) } catch { warning = error.localizedDescription }
                    }
                    .buttonStyle(MainButton())
                    .disabled(oversize || draft.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }
        .onAppear { focus = true }
    }
}

struct DetachedReviewDraft: View {
    @ObservedObject var p: Project
    let draft: ReviewDraft
    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack {
                ToolButton("chevron.left", "All drafts", small: true) {
                    p.showReviewList(ReviewFilter(scope: .drafts))
                }
                Text("Unsent reply").bold()
                Spacer()
                ToolButton("xmark", "Close and keep draft", small: true) { p.closeReview() }
            }
            Text("The original discussion is unavailable. Your reply is still private.")
                .foregroundStyle(Paint.faint)
            ScrollView {
                Text(verbatim: draft.text).frame(maxWidth: .infinity, alignment: .leading).textSelection(.enabled)
            }
            HStack {
                Button("Discard") {
                    p.reviewNotebook.forget(draft.id, draft.branch)
                    p.showReviewList()
                }
                .buttonStyle(OutlineButton())
                Spacer()
                Button("Copy Reply") { p.copyReviewText(draft.text) }.buttonStyle(MainButton())
            }
        }
    }
}

/// The comparison is display-only. Copying a proposal always uses the
/// exact source, including significant LaTeX whitespace.
struct ReviewPassage: View {
    let text: String
    var against = ""
    let sign: String
    let color: Color
    var body: some View {
        HStack(alignment: .top, spacing: 7) {
            Text(sign).bold().foregroundStyle(color)
            highlighted.frame(maxWidth: .infinity, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
        }
        .font(.system(size: 12, design: .monospaced)).padding(6)
        .background(color.opacity(0.08), in: RoundedRectangle(cornerRadius: 5))
    }
    private var highlighted: Text {
        if text.isEmpty {
            return Text(sign == "+" ? "Delete this passage" : "Insertion point").italic()
                .foregroundColor(Paint.faint)
        }
        if let spacing = ReviewDifference.spacing(text) {
            return Text(verbatim: spacing).italic().foregroundColor(color)
        }
        guard !against.isEmpty, text.utf8.count <= 6000, against.utf8.count <= 6000 else {
            return Text(verbatim: text)
        }
        var result = AttributedString()
        for part in ReviewDifference.parts(before: against, after: text) {
            var run = AttributedString(part.text)
            run.foregroundColor = part.changed ? color : Paint.body
            if part.changed {
                run.font = .system(size: 12, weight: .semibold, design: .monospaced)
                if part.text.allSatisfy(\.isWhitespace) { run.backgroundColor = color.opacity(0.16) }
            }
            result += run
        }
        return Text(result)
    }
}

struct ReviewNoteView: View {
    let note: ReviewNote
    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            (Text(verbatim: note.author + "  ").fontWeight(.semibold).foregroundColor(Color(nsColor: note.ink))
                + note.markedText)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 2)
            ReviewWhen(time: note.time)
        }
        .padding(.horizontal, 3)
    }
}

struct ReviewOptions: View {
    @ObservedObject var p: Project
    let row: Suggestion
    let comparison: ReviewComparison
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Text("Original").font(.caption.weight(.medium)).frame(width: 82, alignment: .leading)
                    .padding(.leading, 4)
                    .foregroundStyle(Paint.faint)
                ReviewPassage(text: comparison.original, sign: "›", color: Paint.faint)
            }
            ForEach(comparison.options, id: \.row.id) { item in
                let selected = item.row.id == row.id
                let ink = Color(nsColor: item.row.note.ink)
                Button {
                    p.showSuggestion(item.row)
                } label: {
                    HStack(spacing: 6) {
                        HStack(spacing: 4) {
                            Image(systemName: selected ? "largecircle.fill.circle" : "circle")
                            Text(item.row.note.author).font(.system(size: 11, weight: .semibold)).lineLimit(1)
                        }
                        .frame(width: 82, alignment: .leading).padding(.leading, 4).foregroundStyle(ink)
                        ReviewPassage(text: item.text, against: comparison.original, sign: "+", color: ink)
                            .overlay(
                                RoundedRectangle(cornerRadius: 5)
                                    .strokeBorder(selected ? ink.opacity(0.7) : Color.clear))
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Review \(item.row.note.author)’s version")
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
    }
}

struct SuggestionDetail: View {
    @ObservedObject var p: Project
    let row: Suggestion
    @ObservedObject var book: ReviewNotebook
    let branch: String
    @State private var warning = ""
    @FocusState private var composing: Bool
    @State private var destination: SuggestionAnchor?
    @State private var highlightedReply: String?

    private var reply: String { book.find(row.id, branch)?.text ?? "" }
    private var ink: Color { Color(nsColor: row.note.ink) }
    var body: some View {
        let stale = row.anchor.range(in: p) == nil
        let changed = p.reviewChanged(row)
        let comparison = p.comparing(row)
        VStack(spacing: 6) {
            header
            Rule()
            HStack(spacing: 6) {
                Text(row.note.author).fontWeight(.semibold).lineLimit(1).foregroundStyle(ink)
                Text(comparison != nil ? "Alternatives" : row.decision ?? row.title)
                    .foregroundStyle(row.pending ? Paint.faint : Paint.accent).lineLimit(1)
                    .help(row.decision ?? row.title)
                ReviewWhen(time: row.reviewers.last?.time ?? row.note.time)
                Spacer(minLength: 0)
                if !row.isComment && !row.replacement.isEmpty {
                    ToolButton("doc.on.doc", "Copy proposed text", small: true) {
                        p.copyReviewText(row.replacement)
                    }
                }
            }
            if let destination, row.pending, !changed {
                movePreview(destination)
            } else {
                discussion(comparison)
                if let message = status(stale: stale, changed: changed, comparison: comparison) {
                    Text(message).font(.caption).foregroundStyle(warning.isEmpty ? Paint.orange : Paint.alert)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if row.pending {
                    composer(changed: changed)
                    actions(stale: stale, changed: changed, comparison: comparison)
                } else {
                    closed(stale: stale)
                }
            }
        }
        .onChange(of: row.version) { _, _ in
            warning = ""
            destination = nil
        }
        .onChange(of: row.state) { _, _ in
            warning = ""
            destination = nil
        }
        .onChange(of: p.replyFocusID, initial: true) { _, request in
            guard request == row.id, row.pending else { return }
            DispatchQueue.main.async {
                guard p.replyFocusID == row.id, p.currentSuggestion?.pending == true else { return }
                p.replyFocusID = nil
                composing = true
            }
        }
    }

    private func movePreview(_ selection: SuggestionAnchor) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            ScrollView {
                VStack(alignment: .leading, spacing: 5) {
                    Text("Original passage").font(.caption).foregroundStyle(Paint.faint)
                    ReviewPassage(text: row.anchor.original, sign: "›", color: Paint.faint)
                    Text("New passage").font(.caption).foregroundStyle(Paint.faint)
                    ReviewPassage(text: selection.original, sign: "›", color: Paint.accent)
                    Text("The comment and all replies will move together. The source stays unchanged.")
                        .font(.caption).foregroundStyle(Paint.faint).fixedSize(horizontal: false, vertical: true)
                }
            }
            HStack(spacing: 6) {
                Spacer()
                Button("Cancel") { destination = nil }.buttonStyle(OutlineButton())
                Button("Move Comment") {
                    do {
                        try p.reattach(row, to: selection)
                        warning = ""
                    } catch { warning = error.localizedDescription }
                    destination = nil
                }
                .buttonStyle(MainButton())
                .disabled(p.switchingBranch || p.checkoutBlocked)
            }
        }
    }
    private var header: some View {
        let rows = p.reviewRows(p.reviewFilter)
        let position = rows.firstIndex { $0.id == row.id }
        return HStack(spacing: 4) {
            ToolButton("chevron.left", "All discussions", small: true) {
                p.showReviewList(p.reviewFilter)
            }
            if p.branchReturn != nil {
                Button("Back to writing") { p.returnToWriting() }
                    .buttonStyle(.plain).foregroundStyle(Paint.accent).font(.system(size: 12, weight: .medium))
                Rule(vertical: true).frame(height: 13)
            }
            let caption = p.reviewLocation(row)
            Button {
                p.revealSuggestion(row)
            } label: {
                Text(verbatim: caption).font(.system(size: 12, weight: .medium))
                    .lineLimit(1).truncationMode(.middle).foregroundStyle(Paint.accent)
            }
            .buttonStyle(.plain).help("Show \(caption)")
            Spacer(minLength: 1)
            if let position, rows.count > 1 {
                ReviewSteppers(p: p, index: position, count: rows.count)
                Rule(vertical: true).frame(height: 14)
            }
            ToolButton("xmark", "Close and keep drafts", small: true) { p.closeReview() }
        }
    }

    private func discussion(_ comparison: ReviewComparison?) -> some View {
        ScrollViewReader { reader in
            ScrollView {
                VStack(alignment: .leading, spacing: 6) {
                    if let comparison {
                        ReviewOptions(p: p, row: row, comparison: comparison)
                    } else {
                        if !row.anchor.original.isEmpty {
                            ReviewPassage(
                                text: row.anchor.original, against: row.isComment ? "" : row.replacement,
                                sign: row.isComment ? "›" : "−", color: row.isComment ? Paint.blue : Paint.alert)
                        }
                        if !row.isComment && !row.replacement.isEmpty {
                            ReviewPassage(
                                text: row.replacement, against: row.anchor.original, sign: "+", color: Paint.accent)
                        }
                    }
                    if let moved = row.movedBy {
                        HStack(spacing: 5) {
                            Image(systemName: "link")
                            Text(verbatim: "Reattached by " + moved.author).lineLimit(1)
                            ReviewWhen(time: moved.time)
                        }
                        .font(.caption).foregroundStyle(Paint.faint)
                        .help("Original passage “\(row.originalQuote ?? "")”")
                    }
                    if !row.note.text.isEmpty { ReviewNoteView(note: row.note) }
                    ForEach(row.replies, id: \.id) { note in
                        ReviewNoteView(note: note)
                            .background(
                                highlightedReply == note.id ? Paint.blue.opacity(0.08) : Color.clear,
                                in: RoundedRectangle(cornerRadius: 4)
                            )
                            .id(note.id)
                    }
                    Color.clear.frame(height: 1).id("end")
                }
                .frame(maxWidth: .infinity, alignment: .leading).textSelection(.enabled)
            }
            .onAppear {
                if let id = p.revealReplyID, row.replies.contains(where: { $0.id == id }) {
                    p.revealReplyID = nil
                    reveal(id, with: reader)
                }
            }
            .onChange(of: row.replies.count) { _, _ in
                if row.replies.last?.username == p.sync.str("username") && p.reviewInbox.newReplies(row).isEmpty {
                    highlightedReply = nil
                    DispatchQueue.main.async { reader.scrollTo("end", anchor: .bottom) }
                }
            }
            let incoming = p.reviewInbox.newReplies(row)
            if let first = incoming.first, !p.reviewChanged(row) {
                Button {
                    p.readReview(row)
                    reveal(first.id, with: reader)
                } label: {
                    Label(
                        incoming.count == 1 ? "New reply" : "\(incoming.count) new replies",
                        systemImage: "bubble.left.fill"
                    )
                    .font(.caption.weight(.medium)).foregroundStyle(Paint.blue)
                }
                .buttonStyle(.plain)
            }
        }
    }

    private func reveal(_ id: String, with reader: ScrollViewProxy) {
        highlightedReply = id
        DispatchQueue.main.async { reader.scrollTo(id, anchor: .center) }
    }

    private func status(stale: Bool, changed: Bool, comparison: ReviewComparison?) -> String? {
        if !warning.isEmpty { return warning }
        guard row.pending else {
            return reply.isEmpty ? nil : "This discussion closed. Your unsent reply is still private."
        }
        if changed {
            return row.isComment
                ? "This comment moved while you were reviewing." : "The wording changed while you were reviewing."
        }
        if row.anchor.ambiguous == true {
            return "This discussion moved to different passages offline. Select where it belongs."
        }
        if row.diverged { return "A different version was reviewed offline. Compare it with the source." }
        if stale {
            return row.isComment
                ? "The original passage changed. Select a new passage to reattach."
                : "The source changed. This suggestion can’t be applied."
        }
        if comparison != nil { return "Reject an alternative to preview the remaining change." }
        if p.held(row) { return "This change is too large to include in the preview." }
        if reply.utf8.count > 8192 { return "Shorten your reply to 8 KiB." }
        return nil
    }
    private func composer(changed: Bool) -> some View {
        HStack(spacing: 6) {
            TextField(
                "Reply…",
                text: Binding(
                    get: { reply },
                    set: { value in
                        p.setReply(value, for: row, branch: branch)
                        warning = ""
                    }), axis: .vertical
            )
            .lineLimit(1...3).textFieldStyle(.roundedBorder)
            .focused($composing)
            .background(ReviewInputArea(project: p).allowsHitTesting(false))
            MentionButton(p: p) { name in
                p.setReply(ReviewMention.address(name, in: reply), for: row, branch: branch)
                composing = true
            }
            Button("Reply") { perform(.reply) }.buttonStyle(.plain)
                .foregroundStyle(reply.isEmpty || changed ? Paint.faint : Paint.accent)
                .disabled(
                    changed || reply.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                        || reply.utf8.count > 8192)
        }
    }

    @ViewBuilder private func actions(stale: Bool, changed: Bool, comparison: ReviewComparison?) -> some View {
        if changed {
            HStack {
                Spacer()
                Button("Review Latest") { p.confirmReview(row) }.buttonStyle(MainButton())
            }
        } else if !reply.isEmpty {
            HStack(spacing: 6) {
                Label(
                    book.persistent ? "Private draft on this Mac" : "Private draft in this window",
                    systemImage: "lock"
                )
                .font(.caption).foregroundStyle(Paint.faint).lineLimit(1)
                Spacer()
                ToolButton("doc.on.doc", "Copy draft", small: true) { p.copyReviewText(reply) }
                ToolButton("trash", "Discard reply", small: true) { book.forget(row.id, branch) }
            }
            .frame(height: 31)
        } else {
            HStack(spacing: 7) {
                Spacer(minLength: 0)
                if comparison != nil {
                    Button {
                        perform(.close)
                    } label: {
                        Text("Reject \(row.note.author)’s version").lineLimit(1)
                    }
                    .buttonStyle(OutlineButton())
                } else {
                    if row.isComment && stale {
                        Button("Reattach…") {
                            do {
                                destination = try p.selectedCommentTarget(file: row.anchor.file)
                                warning = ""
                            } catch { warning = error.localizedDescription }
                        }
                        .buttonStyle(OutlineButton())
                    }
                    Button(row.isComment ? "Resolve" : "Reject") { perform(.close) }.buttonStyle(OutlineButton())
                    if !row.isComment {
                        if row.anchor.file != p.activeID {
                            Button("Show Source") { p.revealSuggestion(row) }.buttonStyle(MainButton())
                        } else {
                            Button("Accept") { perform(.accept) }.buttonStyle(MainButton())
                                .disabled(stale || row.diverged || p.held(row))
                        }
                    }
                }
            }
            .disabled(p.switchingBranch || p.checkoutBlocked)
        }
    }

    private func closed(stale: Bool) -> some View {
        VStack(spacing: 5) {
            if !reply.isEmpty {
                Text(verbatim: reply).lineLimit(2).frame(maxWidth: .infinity, alignment: .leading)
                    .textSelection(.enabled).padding(5)
                    .background(Paint.paper, in: RoundedRectangle(cornerRadius: 5))
            }
            HStack(spacing: 7) {
                if !reply.isEmpty {
                    ToolButton("doc.on.doc", "Copy unsent reply", small: true) { p.copyReviewText(reply) }
                    ToolButton("trash", "Discard reply", small: true) { book.forget(row.id, branch) }
                }
                Spacer(minLength: 1)
                if row.state == "closed" {
                    if stale && !row.isComment {
                        Text("Original passage changed").font(.caption).foregroundStyle(Paint.faint)
                    } else {
                        Button(row.isComment ? "Reopen Comment" : "Reopen Suggestion") { perform(.reopen) }
                            .buttonStyle(OutlineButton()).disabled(p.checkoutBlocked || p.switchingBranch)
                    }
                }
            }
        }
    }
    private func perform(_ action: Project.ReviewAction) {
        do {
            try p.reviewWithReferences(row, action, comment: action == .reply ? reply : "")
            warning = ""
        } catch { warning = error.localizedDescription }
    }
}
