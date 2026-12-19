import AppKit
import SwiftUI

struct SuggestionTools: View {
    @ObservedObject var p: Project
    var body: some View {
        HStack(spacing: 2) {
            if let back = p.branchReturn {
                ToolButton("arrow.uturn.backward", "Back to writing in \(back.name)", small: true) {
                    p.returnToWriting()
                }
            }
            Menu {
                Picker("Writing mode", selection: Binding(get: { p.suggesting }, set: p.setSuggesting)) {
                    Label("Editing", systemImage: "pencil").tag(false)
                    Label("Suggesting", systemImage: "pencil.line").tag(true)
                }
                .pickerStyle(.inline)
                Divider()
                Button("Add Comment…") { p.composeComment() }
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: p.suggesting ? "pencil.line" : "pencil")
                    Text(p.suggesting ? "Suggesting" : "Editing")
                    Image(systemName: "chevron.down").font(.system(size: 8, weight: .semibold))
                }
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(p.suggesting ? Paint.accent : Paint.body)
                .padding(.horizontal, 7).frame(height: 24)
                .background(p.suggesting ? Paint.selected : Color.clear, in: RoundedRectangle(cornerRadius: 6))
            }
            .menuStyle(.borderlessButton).menuIndicator(.visible).fixedSize()
            .help("Choose Editing or Suggesting  ⇧⌘K")
            .disabled(p.switchingBranch || p.checkoutBlocked)
            Button {
                if p.suggestionPanel != nil { p.closeReview() } else { p.openSuggestions() }
            } label: {
                HStack(spacing: 3) {
                    Image(systemName: "bubble.left.and.text.bubble.right")
                        .overlay(alignment: .topTrailing) {
                            if !p.unreadReviewIDs.isEmpty {
                                Circle().fill(Paint.blue).frame(width: 7, height: 7)
                                    .overlay(Circle().strokeBorder(Paint.bar, lineWidth: 1)).offset(x: 2, y: -2)
                            }
                        }
                    if p.openSuggestionsCount > 0 {
                        Text("\(p.openSuggestionsCount)").monospacedDigit().fontWeight(.semibold)
                    }
                }
                .font(.system(size: 12))
                .foregroundStyle(p.openSuggestionsCount > 0 ? Paint.accent : Paint.body)
            }
            .buttonStyle(HoverButton(selected: p.suggestionPanel != nil, compact: true))
            .help(
                p.unreadReviewIDs.isEmpty
                    ? "Review suggestions" : "Review discussions · \(p.unreadReviewIDs.count) unread"
            )
            .accessibilityLabel("Discussions, \(p.openSuggestionsCount) open, \(p.unreadReviewIDs.count) unread")
        }
    }
}

struct ReviewSteppers: View {
    @ObservedObject var p: Project
    var index: Int?
    var count: Int?
    var body: some View {
        HStack(spacing: 1) {
            ToolButton("chevron.up", "Previous discussion  ⌃⌘↑", small: true) { p.stepReview(-1) }
            if let index, let count {
                Text("\(index+1) of \(count)").font(.system(size: 11, weight: .medium))
                    .monospacedDigit().foregroundStyle(Paint.faint).fixedSize()
            }
            ToolButton("chevron.down", "Next discussion  ⌃⌘↓", small: true) { p.stepReview(1) }
        }
        .disabled(p.switchingBranch)
    }
}

struct ReviewStrip: View {
    @ObservedObject var p: Project
    var body: some View {
        HStack(spacing: 6) {
            ViewThatFits(in: .horizontal) {
                picker.pickerStyle(.segmented).fixedSize()
                picker.pickerStyle(.menu).frame(width: 108)
            }
            .help("Original shows approved text. Suggestions marks edits. Proposed shows the clean draft.")
            Spacer(minLength: 0)
            if p.excludedSuggestions > 0 {
                Button {
                    p.showReviewList(ReviewFilter(kind: .held))
                } label: {
                    Label("\(p.excludedSuggestions) held", systemImage: "exclamationmark.triangle")
                        .foregroundStyle(Paint.orange).font(.system(size: 11, weight: .medium)).fixedSize()
                }
                .buttonStyle(HoverButton(compact: true))
                .help("Review changes excluded from the proposed text and PDF.")
            } else if p.suggesting && p.reviewView == .original {
                Label("Read only", systemImage: "lock").font(.system(size: 11)).foregroundStyle(Paint.faint)
                    .fixedSize()
                    .help("Switch to Suggestions or Proposed to keep suggesting.")
            }
            if p.openSuggestionsCount > 0 && p.suggestionPanel == nil { ReviewSteppers(p: p) }
            ToolButton("text.bubble", "Add comment  ⌥⌘K", small: true) { p.composeComment() }
                .disabled(p.active?.isSource != true || p.checkoutBlocked)
        }
        .padding(.horizontal, 10).frame(height: 34).background(Paint.bar)
    }
    private var picker: some View {
        Picker("Review display", selection: Binding(get: { p.reviewView }, set: p.setReviewView)) {
            ForEach(ReviewView.allCases, id: \.self) { style in
                Text(style.rawValue).tag(style)
            }
        }
        .labelsHidden().controlSize(.small)
    }
}

struct ReviewDivider: View {
    @Binding var height: CGFloat
    let visible: CGFloat
    let range: ClosedRange<CGFloat>
    @State private var anchor: CGFloat?
    @State private var hovering = false
    var body: some View {
        ZStack {
            Paint.line.frame(height: 1)
            Capsule().fill(hovering || anchor != nil ? Paint.accent : Paint.subtle.opacity(0.55))
                .frame(width: 32, height: 3)
        }
        .frame(height: 9).contentShape(Rectangle())
        .onHover { on in
            guard on != hovering else { return }
            hovering = on
            if on { NSCursor.resizeUpDown.push() } else { NSCursor.pop() }
        }
        .onDisappear {
            if hovering {
                NSCursor.pop()
                hovering = false
            }
        }
        .onTapGesture(count: 2) { height = 260 }
        .gesture(
            DragGesture(minimumDistance: 1, coordinateSpace: .global)
                .onChanged { v in
                    if anchor == nil { anchor = visible }
                    height = min(
                        range.upperBound, max(range.lowerBound, (anchor ?? visible) - v.translation.height))
                }
                .onEnded { _ in anchor = nil }
        )
        .frame(height: 1).zIndex(9)
        .help("Drag to resize the discussion. Double-click to reset.")
        .accessibilityLabel("Discussion height")
        .accessibilityAdjustableAction { direction in
            height = min(range.upperBound, max(range.lowerBound, visible + (direction == .increment ? 24 : -24)))
        }
    }
}

struct SuggestionDrawer: View {
    @ObservedObject var p: Project
    let panel: SuggestionPanelMode
    var body: some View {
        VStack(spacing: 0) {
            switch panel {
            case .comment(let draft): CommentComposer(p: p, draft: draft).id(draft.id)
            case .list: SuggestionList(p: p, book: p.reviewNotebook)
            case .thread(let id):
                if let row = p.suggestions.first(where: { $0.id == id }) {
                    SuggestionDetail(p: p, row: row, book: p.reviewNotebook, branch: p.liveID).id(row.id)
                }
            case .privateDraft(let id):
                if let draft = p.reviewNotebook.find(id, p.liveID) { DetachedReviewDraft(p: p, draft: draft) }
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 10)
        .font(.system(size: 12.5))
    }
}

struct ReviewWhen: View {
    let time: Int
    var body: some View {
        if time > 0 {
            let date = Date(timeIntervalSince1970: Double(time) / 1000)
            Text(
                date.formatted(
                    date: Calendar.current.isDateInToday(date) ? .omitted : .abbreviated, time: .shortened)
            )
            .font(.caption).foregroundStyle(Paint.faint).lineLimit(1)
            .help(date.formatted(date: .long, time: .standard))
        }
    }
}

private struct SuggestionList: View {
    @ObservedObject var p: Project
    @ObservedObject var book: ReviewNotebook
    var body: some View {
        let filter = p.reviewFilter
        let drafts = book.items(p.liveID)
        let rows = p.reviewRows(filter)
        let isDrafts = filter.scope == .drafts
        VStack(spacing: 7) {
            HStack(spacing: 4) {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 8) {
                        Text("Review").font(.headline)
                        scopePicker(drafts.count).pickerStyle(.segmented).fixedSize()
                    }
                    scopePicker(drafts.count).pickerStyle(.segmented).fixedSize()
                    scopePicker(drafts.count).pickerStyle(.menu).frame(width: 110)
                }
                Spacer(minLength: 0)
                if !isDrafts { filters }
                ToolButton("text.bubble", "Add comment  ⌥⌘K", small: true) { p.composeComment() }
                    .disabled(p.active?.isSource != true || p.checkoutBlocked)
                ToolButton("xmark", "Close review", small: true) { p.closeReview() }
            }
            if filter.filtered && !isDrafts {
                HStack(spacing: 5) {
                    Text(filterLabel).font(.caption).lineLimit(1).foregroundStyle(Paint.accent)
                    Spacer(minLength: 4)
                    Button("Clear filters") { p.reviewFilter = ReviewFilter(scope: filter.scope) }
                        .buttonStyle(.plain).foregroundStyle(Paint.accent).font(.caption)
                }
            }
            Rule()
            if isDrafts && !drafts.isEmpty {
                ScrollView {
                    LazyVStack(spacing: 2) {
                        ForEach(drafts) { draft in
                            Button {
                                p.openDraft(draft)
                            } label: {
                                VStack(alignment: .leading, spacing: 4) {
                                    HStack {
                                        Image(systemName: "lock.fill").foregroundStyle(Paint.faint)
                                        Text(draft.thread == nil ? "Unsent comment" : "Unsent reply")
                                            .fontWeight(.semibold)
                                        Spacer()
                                        Text(p.file(draft.anchor.file)?.path ?? draft.path).lineLimit(1)
                                            .foregroundStyle(Paint.faint).font(.caption)
                                    }
                                    Text(verbatim: draft.text).lineLimit(2).foregroundStyle(Paint.body)
                                }
                                .padding(.vertical, 4).frame(maxWidth: .infinity, alignment: .leading)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(HoverButton())
                            Rule()
                        }
                    }
                }
                Text(
                    book.persistent
                        ? "Private drafts saved on this Mac" : "Private drafts kept until you close this project"
                )
                .font(.caption).foregroundStyle(Paint.faint)
            } else if rows.isEmpty {
                Spacer()
                Image(systemName: filter.filtered ? "line.3.horizontal.decrease.circle" : "checkmark.circle")
                    .font(.system(size: 20)).foregroundStyle(Paint.accent)
                Text(
                    filter.filtered
                        ? "No matches"
                        : isDrafts
                            ? "No unsent drafts"
                            : filter.scope == .unread
                                ? "You’re all caught up"
                                : filter.scope == .closed ? "No closed discussions" : "No open discussions"
                )
                .fontWeight(.semibold)
                if filter.scope == .open && !filter.filtered {
                    Text(
                        p.suggesting
                            ? "Type in the source to suggest a change."
                            : "Choose Suggesting to propose edits, or select a passage and add a comment."
                    )
                    .foregroundStyle(Paint.faint).multilineTextAlignment(.center)
                    if !p.suggesting {
                        Button("Start Suggesting") {
                            p.closeReview()
                            p.setSuggesting(true)
                        }
                        .buttonStyle(OutlineButton())
                    }
                }
                Spacer()
            } else {
                ScrollView {
                    LazyVStack(spacing: 1) {
                        ForEach(rows) { row in
                            Button {
                                p.showSuggestion(row)
                            } label: {
                                listItem(row)
                            }
                            .buttonStyle(HoverButton())
                            Rule()
                        }
                    }
                }
                .id(filter.scope)
            }
        }
    }

    private func listItem(_ row: Suggestion) -> some View {
        let location = p.reviewLocation(row)
        let unread = p.unreadReviewIDs.contains(row.id)
        let me = p.sync.str("username")
        let mentions = p.reviewFilter.kind == .mentions
        let replies = unread ? p.reviewInbox.newReplies(row) : []
        let addressed = replies.last { $0.addresses(me) }
        let latest = addressed ?? (mentions ? row.replies.last { $0.addresses(me) } : replies.last)
        let direct = addressed != nil || (unread && row.note.addresses(me))
        let snippet =
            row.isComment ? row.note.text : row.replacement.isEmpty ? row.anchor.original : row.replacement
        return VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 6) {
                if unread {
                    Image(systemName: direct ? "at.circle.fill" : "envelope.badge.fill")
                        .font(.system(size: direct ? 14 : 11)).foregroundStyle(Paint.blue)
                        .accessibilityLabel(direct ? "Unread mention" : "Unread")
                        .help(direct ? "You’re mentioned in this discussion" : "Unread")
                } else {
                    Circle().fill(Color(nsColor: row.note.ink)).frame(width: 7, height: 7)
                }
                Text(row.note.author).fontWeight(.semibold).lineLimit(1)
                    .foregroundStyle(Color(nsColor: row.note.ink))
                Text(p.reviewLabel(row)).font(.caption).lineLimit(1).help(p.reviewLabel(row))
                    .foregroundStyle(p.held(row) ? Paint.orange : Paint.faint)
                if book.find(row.id, p.liveID) != nil {
                    Text("Draft").font(.caption.bold()).foregroundStyle(Paint.orange)
                }
                Spacer(minLength: 1)
                if !row.replies.isEmpty {
                    Label("\(row.replies.count)", systemImage: "bubble.left")
                        .font(.caption).foregroundStyle(Paint.accent)
                }
                ReviewWhen(time: latest?.time ?? row.lastActivity)
            }
            HStack(spacing: 4) {
                if let latest {
                    Text(verbatim: latest.author + " replied “" + String(latest.text.prefix(200)) + "”")
                        .lineLimit(1)
                        .font(.system(size: 12.5, weight: .medium))
                } else {
                    Text(verbatim: String(snippet.prefix(240))).lineLimit(1)
                        .font(row.isComment ? .system(size: 12.5) : .system(size: 12, design: .monospaced))
                        .fontWeight(unread ? .medium : .regular)
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.right").font(.system(size: 10, weight: .medium))
                    .foregroundStyle(Paint.faint)
            }
            Text(verbatim: location).font(.caption).lineLimit(1).truncationMode(.middle)
                .foregroundStyle(Paint.faint)
        }
        .padding(.vertical, 5).frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
    }

    private func scopePicker(_ drafts: Int) -> some View {
        Picker(
            "Review status",
            selection: Binding(
                get: { p.reviewFilter.scope },
                set: { scope in
                    p.reviewFilter = ReviewFilter(scope: scope)
                })
        ) {
            Text("Open \(p.openSuggestionsCount)").tag(ReviewScope.open)
            if !p.unreadReviewIDs.isEmpty || p.reviewFilter.scope == .unread {
                Text("Unread \(p.unreadReviewIDs.count)").tag(ReviewScope.unread)
            }
            Text("Closed").tag(ReviewScope.closed)
            if drafts > 0 || p.reviewFilter.scope == .drafts {
                Text("Drafts \(drafts)").tag(ReviewScope.drafts)
            }
        }
        .labelsHidden().controlSize(.small)
    }

    private var filterLabel: String {
        var labels = [String]()
        let filter = p.reviewFilter
        if filter.kind != .all { labels.append(filter.kind.rawValue) }
        if let writer = filter.author { labels.append(writer.isEmpty ? "Local" : "@" + writer) }
        if let file = filter.file { labels.append(p.file(file)?.path ?? "Unavailable file") }
        return labels.joined(separator: " · ")
    }

    private var filters: some View {
        let people = Set(p.suggestions.map(\.note.username)).sorted()
        let files = Set(p.suggestions.map(\.anchor.file))
        return Menu {
            Picker("Show", selection: $p.reviewFilter.kind) {
                ForEach(ReviewFilter.Kind.allCases, id: \.self) { k in
                    if (k != .held || p.reviewFilter.scope == .open)
                        && (k != .mentions || !p.sync.str("username").isEmpty)
                    {
                        Text(k.rawValue).tag(k)
                    }
                }
            }
            .pickerStyle(.inline)
            Divider()
            Picker("Author", selection: $p.reviewFilter.author) {
                Text("Everyone").tag(nil as String?)
                ForEach(people, id: \.self) { writer in
                    Text(writer.isEmpty ? "Local" : "@" + writer).tag(writer as String?)
                }
            }
            Picker("File", selection: $p.reviewFilter.file) {
                Text("All files").tag(nil as String?)
                ForEach(p.files.filter { files.contains($0.id) }, id: \.id) { f in
                    Text(verbatim: f.path).tag(f.id as String?)
                }
            }
            if !p.unreadReviewIDs.isEmpty {
                Divider()
                Button("Mark All Discussions Read") { p.markDiscussionsRead() }
            }
            if p.reviewFilter.filtered {
                Divider()
                Button("Clear Filters") { p.reviewFilter = ReviewFilter(scope: p.reviewFilter.scope) }
            }
        } label: {
            Image(
                systemName: p.reviewFilter.filtered
                    ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease.circle"
            )
            .font(.system(size: 15)).foregroundStyle(p.reviewFilter.filtered ? Paint.accent : Paint.body)
            .frame(width: 24, height: 24)
        }
        .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
        .accessibilityLabel("Filter discussions").help("Filter by author, file, kind or mentions")
    }
}
