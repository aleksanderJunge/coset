import SwiftUI

/// A two-column sheet keeps the underlying editor, TeX input, and PDF in place.
struct BranchComparisonPanel: View {
    @ObservedObject var p: Project
    @ObservedObject var review: BranchComparison

    private var updated: Bool { review.sequence > 0 && p.status.int("seq") > review.sequence }
    private var waiting: Bool { review.loading || review.submitting }

    var body: some View {
        let size = p.window?.contentView?.bounds.size ?? CGSize(width: 1100, height: 740)
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                PanelHeading(
                    icon: "arrow.triangle.branch", title: "Review changes from \(review.from)",
                    detail: "Only you can see this comparison. Suggestions go to \(review.to)."
                )
                .lineLimit(1).truncationMode(.middle).help(review.from)
                if updated && !waiting {
                    Text("New edits available").font(.system(size: 12)).foregroundStyle(Paint.faint)
                }
                Button {
                    review.refresh()
                } label: {
                    Label("Refresh", systemImage: "arrow.clockwise")
                }
                .buttonStyle(OutlineButton()).disabled(waiting || !p.isConnected)
                .keyboardShortcut("r", modifiers: .command)
            }
            .padding(.horizontal, 20).frame(height: 76)
            Rule()
            if review.loading || review.files.isEmpty {
                Spacer()
                if review.loading {
                    ProgressView("Comparing local drafts…").controlSize(.small)
                } else if review.problem.isEmpty {
                    Label("No different passages in shared text files", systemImage: "checkmark.circle")
                        .foregroundStyle(Paint.faint)
                } else {
                    Label("Comparison unavailable", systemImage: "exclamationmark.triangle")
                }
                Spacer()
            } else {
                HStack(spacing: 0) {
                    sidebar.frame(width: 212)
                    Rule(vertical: true)
                    if let row = review.selection {
                        passage(row).frame(maxWidth: .infinity, maxHeight: .infinity)
                            .background(Paint.paper)
                    } else {
                        Text("No passages can be placed safely.").foregroundStyle(Paint.faint)
                            .frame(maxWidth: .infinity)
                    }
                }
            }
            Rule()
            footer
        }
        .frame(width: min(940, max(760, size.width - 64)), height: min(616, max(438, size.height - 88)))
        .font(.system(size: 13)).foregroundStyle(Paint.ink).background(Paint.bar)
        .interactiveDismissDisabled(review.submitting)
    }

    private var sidebar: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 4) {
                ForEach(review.files) { file in
                    HStack(spacing: 6) {
                        Image(systemName: "doc.text")
                        Text(verbatim: file.path).lineLimit(2).truncationMode(.middle)
                    }
                    .font(.system(size: 12, weight: .medium)).foregroundStyle(Paint.faint)
                    .padding(.horizontal, 8).padding(.top, 12).padding(.bottom, 4).help(file.path)
                    if !file.error.isEmpty {
                        Text(file.error).font(.caption).foregroundStyle(Paint.alert).padding(8)
                    }
                    ForEach(file.passages) { row in
                        let chosen = row.id == review.selection?.id
                        Button {
                            review.choose(row)
                        } label: {
                            VStack(alignment: .leading, spacing: 5) {
                                Text(verbatim: row.heading).fontWeight(.medium).lineLimit(2)
                                    .foregroundStyle(chosen ? Paint.accent : Paint.ink)
                                HStack(spacing: 4) {
                                    if row.conflict || !row.blocked.isEmpty {
                                        Image(systemName: row.blocked.isEmpty ? "exclamationmark.triangle" : "lock")
                                    }
                                    Text(!row.blocked.isEmpty ? "Held" : row.conflict ? "Both changed" : row.action)
                                    Text("·  L\(row.line)").monospacedDigit()
                                }
                                .font(.system(size: 11.5))
                                .foregroundStyle(row.conflict ? Paint.orange : Paint.faint)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 10)
                            .padding(.horizontal, 3).contentShape(Rectangle())
                        }
                        .buttonStyle(HoverButton(selected: chosen)).disabled(review.submitting)
                        .accessibilityAddTraits(chosen ? .isSelected : [])
                    }
                }
            }
            .padding(.horizontal, 9).padding(.bottom, 10)
        }
        .background(Paint.panel)
    }

    private func passage(_ row: BranchPassage) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text(verbatim: row.heading).font(.system(size: 14, weight: .semibold)).lineLimit(1)
                Spacer()
                Picker("Show", selection: Binding(get: { review.mode }, set: review.display)) {
                    ForEach(BranchComparison.Mode.allCases, id: \.self) { mode in
                        Text(mode.rawValue).tag(mode)
                    }
                }
                .labelsHidden().pickerStyle(.segmented).fixedSize().disabled(review.submitting)
            }
            .padding(.horizontal, 18).frame(height: 48)
            Rule()
            if row.conflict {
                Label("Both drafts changed this passage", systemImage: "exclamationmark.triangle")
                    .font(.system(size: 12.5, weight: .medium)).foregroundStyle(Paint.orange)
                    .padding(.horizontal, 18).frame(maxWidth: .infinity, alignment: .leading)
                    .frame(height: 33).background(Paint.orange.opacity(0.08))
            }
            if review.mode == .result {
                if let text = review.result {
                    Text("On \(review.to) with only this \(row.action.lowercased()) · line \(row.line)")
                        .font(.system(size: 12, weight: .medium)).foregroundStyle(Paint.accent)
                        .padding(.horizontal, 18).padding(.top, 12)
                    HistoryText(
                        text: text,
                        highlights: [
                            NSRange(
                                location: row.range.location,
                                length: row.replacement.utf16.count)
                        ]
                    )
                    .id(row.id)
                } else if review.problem.isEmpty {
                    ProgressView().controlSize(.small).frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    Spacer()
                }
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        context(row.above)
                        if review.mode == .base {
                            version(row, "Common original", "At the fork", row.base, Paint.blue, "clock")
                        } else {
                            version(row, review.to, "Current", row.original, Paint.alert, "minus")
                            version(row, review.from, "From branch", row.replacement, Paint.accent, "plus")
                        }
                        context(row.below)
                    }
                    .padding(.horizontal, 18).padding(.vertical, 14)
                }
                .id(row.id + review.mode.rawValue)
            }
        }
    }

    @ViewBuilder private func context(_ text: String) -> some View {
        let line = text.trimmingCharacters(in: .newlines)
        if !line.isEmpty {
            Text(verbatim: line).font(.system(size: 13, design: .monospaced)).foregroundStyle(Paint.faint)
                .padding(.leading, 14).textSelection(.enabled)
        }
    }

    private func version(
        _ row: BranchPassage, _ name: String, _ detail: String,
        _ text: String, _ ink: Color, _ icon: String
    ) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 7) {
                Image(systemName: icon).font(.system(size: 11, weight: .bold))
                Text(verbatim: name).font(.system(size: 12.5, weight: .semibold, design: .monospaced))
                    .lineLimit(1).truncationMode(.middle).help(name)
                Text(detail).font(.system(size: 11.5)).foregroundStyle(Paint.faint)
            }
            .foregroundStyle(ink)
            let passage = row.prefix + text + row.suffix.trimmingCharacters(in: .newlines)
            if text.isEmpty && passage.isEmpty {
                Text(icon == "plus" ? "Passage removed" : "Insertion point")
                    .italic().foregroundStyle(Paint.faint)
            } else {
                styledText(passage, changed: text, offset: row.prefix.utf16.count, color: ink)
                    .font(.system(size: 13.5, design: .monospaced)).lineSpacing(3)
                    .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
            }
        }
        .padding(.horizontal, 14).padding(.vertical, 11)
        .frame(maxWidth: .infinity, alignment: .leading).background(ink.opacity(0.065))
        .overlay(alignment: .leading) { Rectangle().fill(ink.opacity(0.7)).frame(width: 3) }
        .clipShape(RoundedRectangle(cornerRadius: 5))
    }

    private func styledText(_ text: String, changed: String, offset: Int, color: Color) -> Text {
        var value = AttributedString(text)
        let range = NSRange(location: offset, length: changed.utf16.count)
        if text.utf16.count - range.length > 2, !changed.isEmpty, let mark = Range(range, in: value) {
            value[mark].backgroundColor = color.opacity(0.13)
        }
        return Text(value)
    }

    private var footer: some View {
        HStack(spacing: 10) {
            let row = review.selection
            let message = review.problem.isEmpty ? (row?.blocked ?? "") : review.problem
            if !message.isEmpty {
                Label(message, systemImage: "exclamationmark.circle").foregroundStyle(Paint.alert)
                    .font(.system(size: 12)).fixedSize(horizontal: false, vertical: true)
            } else if review.submitting {
                ProgressView().controlSize(.small)
                Text("Creating suggestion…").foregroundStyle(Paint.faint)
            } else {
                Label("Approved text stays unchanged until acceptance.", systemImage: "text.bubble")
                    .font(.system(size: 12)).foregroundStyle(Paint.faint)
            }
            Spacer(minLength: 0)
            Button(row?.conflict == true ? "Keep \(review.to)" : "Cancel") { review.cancel() }
                .buttonStyle(OutlineButton()).keyboardShortcut(.cancelAction).disabled(review.submitting)
            if let row, row.blocked.isEmpty {
                if row.conflict && review.mode != .result {
                    Button("Preview on \(review.to)") { review.display(.result) }
                        .buttonStyle(MainButton()).disabled(waiting || !review.problem.isEmpty)
                } else {
                    Button("Suggest on \(review.to)") { review.submit() }
                        .buttonStyle(MainButton()).keyboardShortcut(.return, modifiers: .command)
                        .disabled(
                            waiting || !review.problem.isEmpty || p.checkoutBlocked || p.unsent != 0
                                || !p.isConnected || (review.mode == .result && review.result == nil))
                }
            }
        }
        .lineLimit(2).truncationMode(.middle)
        .padding(.horizontal, 18).frame(minHeight: 62)
    }
}
