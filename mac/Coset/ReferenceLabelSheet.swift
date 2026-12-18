import AppKit
import SwiftUI

/// The sheet is a preview only. Re-resolve both anchors on confirmation
/// against the latest branch and visible edition, not the old row number.
final class ReferenceLabelDraft: ObservableObject {
    let target: ReferenceTarget
    let argument: ReferenceArgument
    let sourcePath: String
    let suggesting: Bool
    private let source: String
    private let branch: String
    private let master: String
    private let view: ReviewView
    private let targetMark: AnchorPair
    private let useMark: AnchorPair
    private let header: String
    private let initial: ReferenceIndex
    @Published var key: String
    @Published var problem = ""

    init?(_ project: Project, target: ReferenceTarget, argument: ReferenceArgument, caret: NSRange) {
        guard let index = project.references.index, let file = project.active,
            let text = project.visibleSource(target.file) as NSString?,
            let targetMark = project.anchor(target.file, target.label.range),
            let useMark = project.anchor(file.id, caret)
        else { return nil }
        self.initial = index
        self.target = target
        self.argument = argument
        self.source = file.id
        self.sourcePath = file.path
        self.master = project.masterID
        self.branch = project.liveID
        self.view = project.reviewView
        self.suggesting = project.suggesting
        self.targetMark = targetMark
        self.useMark = useMark
        self.header = text.substring(with: target.label.range)
        self.key = target.key
    }

    var keyProblem: String? { initial.keyProblem(key) }
    var preview: String { initial.documents[source]?.preview(argument, inserting: key) ?? "" }
    var excerpt: String? {
        guard let site = initial.documents[target.file]?.sites.first(where: { $0.header == target.label.range }),
            !site.title.isEmpty, !site.body.isEmpty
        else { return nil }
        return String(site.body.prefix(200))
    }

    func close(_ p: Project) {
        guard p.labelDraft === self else { return }
        p.sheet = nil
        DispatchQueue.main.async { [weak p] in
            guard let p, p.sheet == nil else { return }
            p.window?.makeFirstResponder(p.editor)
        }
    }

    func confirm(_ p: Project) {
        guard p.sheet == .addLabel, p.labelDraft === self else { return }
        p.flushDeferred()
        guard let index = p.references.index else {
            problem = "The paper is updating. Try again in a moment."
            return
        }
        if let message = index.keyProblem(key) {
            problem = message
            return
        }
        guard let editor = p.editor, source == p.activeID, source == editor.fileID,
            branch == p.liveID, master == p.masterID, view == p.reviewView, p.suggesting == suggesting,
            let selection = p.resolve(source, useMark), selection == editor.selectedRange(),
            let current = index.documents[source], editor.matchesSource(current.text),
            let slot = current.argument(at: selection.location),
            slot.command == argument.command, slot.end == argument.end, slot.key.sameSource(as: argument.key),
            let location = p.resolve(target.file, targetMark),
            let site = index.unlabelled.first(where: { $0.file == target.file && $0.label.range == location }),
            site.label.kind == target.label.kind, site.path == target.path, site.proposed == target.proposed,
            site.label.detail.sameSource(as: target.label.detail),
            let destination = index.documents[site.file],
            p.visibleSource(site.file)?.sameSource(as: destination.text) == true,
            excerpt.map({ quote in
                destination.sites.first { $0.header == location }?.body.hasPrefix(quote) == true
            }) ?? true,
            (destination.text as NSString).substring(with: location).sameSource(as: header)
        else {
            problem = "The result or reference changed. Cancel and choose it again."
            return
        }
        do {
            try editor.addLabel(key, to: site, for: slot, at: selection.location)
            close(p)
        } catch { problem = error.localizedDescription }
    }
}

struct ReferenceLabelSheet: View {
    @ObservedObject var p: Project
    @ObservedObject var draft: ReferenceLabelDraft
    @FocusState private var editing: Bool

    private func preview(_ code: String, path: String, symbol: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: symbol).frame(width: 14).foregroundStyle(Paint.faint)
            Text(verbatim: code).font(.system(size: 12.5, weight: .medium, design: .monospaced))
                .foregroundStyle(Paint.accent).lineLimit(1).truncationMode(.middle)
            Spacer(minLength: 4)
            Text(verbatim: path).font(.system(size: 12)).foregroundStyle(Paint.faint)
                .lineLimit(1).truncationMode(.middle)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            PanelHeading(
                icon: "tag", title: draft.suggesting ? "Suggest a Label" : "Add a Label",
                detail: draft.target.title)
            if let text = draft.excerpt {
                Text(verbatim: text).font(.system(size: 13.5)).foregroundStyle(Paint.ink)
                    .lineLimit(3).fixedSize(horizontal: false, vertical: true)
            }
            VStack(alignment: .leading, spacing: 7) {
                Text("Label key").font(.system(size: 12, weight: .medium)).foregroundStyle(Paint.faint)
                TextField("lem:result", text: $draft.key).textFieldStyle(.plain)
                    .accessibilityLabel("Label key").focused($editing)
                    .onChange(of: draft.key) { _, _ in draft.problem = "" }
                    .onSubmit { draft.confirm(p) }
                    .font(.system(size: 13.5, design: .monospaced))
                    .padding(.horizontal, 12).frame(height: 37)
                    .background(Paint.paper, in: RoundedRectangle(cornerRadius: 7))
                    .overlay(
                        RoundedRectangle(cornerRadius: 7)
                            .stroke(editing ? Paint.accent : Paint.line, lineWidth: 1.25))
            }
            VStack(spacing: 8) {
                preview("\\label{\(draft.key)}", path: draft.target.location, symbol: "tag")
                preview(draft.preview, path: draft.sourcePath, symbol: "arrow.turn.down.right")
            }
            if let message = draft.keyProblem ?? (draft.problem.isEmpty ? nil : draft.problem) {
                Text(message).font(.callout).foregroundStyle(Paint.alert)
                    .fixedSize(horizontal: false, vertical: true)
            } else if draft.suggesting {
                Text("The label and reference will both be suggested.").font(.callout).foregroundStyle(Paint.faint)
            }
            HStack {
                Spacer()
                Button("Cancel") { draft.close(p) }.keyboardShortcut(.cancelAction)
                Button(draft.suggesting ? "Suggest Both" : "Add Label and Reference") { draft.confirm(p) }
                    .buttonStyle(MainButton()).keyboardShortcut(.defaultAction)
                    .disabled(draft.keyProblem != nil)
            }
        }
        .padding(22).frame(width: 465)
        .onAppear { editing = true }
    }
}
