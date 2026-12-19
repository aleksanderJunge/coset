import AppKit
import CosetTypeset
import SwiftUI

struct Workspace: View {
    @ObservedObject var p: Project
    @State private var sidebarWidth: CGFloat = 217
    @State private var fraction: CGFloat = 0.5
    var body: some View {
        VStack(spacing: 0) {
            Header(p: p, git: p.git)
            UpdateNotice()
            if p.checkoutBlocked {
                HStack(spacing: 10) {
                    Image(systemName: "arrow.triangle.branch").foregroundStyle(Paint.orange)
                    Text(p.status.str("error")).fontWeight(.medium).lineLimit(2)
                    Spacer()
                    Text("Read only").foregroundStyle(Paint.faint)
                    if p.switchPending {
                        Button("Finish Switch") { p.retryBranch() }.buttonStyle(OutlineButton())
                            .disabled(p.switchingBranch)
                    } else {
                        Button("Check Again") { p.service.send(["op": "flush"]) { _ in } }
                            .buttonStyle(OutlineButton())
                    }
                }
                .font(.system(size: 12.5)).padding(.horizontal, 16).padding(.vertical, 7)
                .background(Paint.orange.opacity(0.08))
                Rule()
            } else if let draft = p.reviews.first {
                ReviewNotice(p: p, draft: draft)
            }
            GeometryReader { geo in
                let visible = p.sidebar
                let sw = visible ? min(sidebarWidth, max(170, geo.size.width * 0.28)) : 0
                let available = geo.size.width - (visible ? sw + 1 : 0)
                let half = max(300, min(available - 292, round(available * fraction)))
                HStack(spacing: 0) {
                    if visible {
                        Sidebar(p: p).frame(width: sw)
                        DragRule(start: sw, range: 175...max(175, min(340, geo.size.width * 0.28))) {
                            sidebarWidth = $0
                        }
                    }
                    if p.layout != .paper {
                        SourcePane(p: p).frame(width: p.layout == .split ? half : available)
                    }
                    if p.layout == .split {
                        DragRule(start: half, range: 290...max(290, available - 290)) { fraction = $0 / available }
                    }
                    if p.layout != .source {
                        PreviewPane(p: p).frame(maxWidth: .infinity)
                    }
                }
                .frame(width: geo.size.width, height: geo.size.height)
            }
            Rule()
            BottomBar(p: p, width: p.sidebar ? sidebarWidth : 185)
        }
        .background(Paint.paper)
        .foregroundStyle(Paint.ink)
        .tint(Paint.accent)
        .font(.system(size: 13))
        .ignoresSafeArea()
        .overlay(alignment: .bottom) {
            if p.suggestionPanel == nil || p.layout == .paper {
                WorkspaceNotice(message: p.notice).padding(.bottom, 47)
            }
        }
        .sheet(item: $p.sheet) { sheet in SheetContent(p: p, sheet: sheet) }
        .alert(
            "Coset",
            isPresented: Binding(get: { !p.issue.isEmpty && p.sheet == nil }, set: { if !$0 { p.issue = "" } })
        ) {
            Button("OK") { p.issue = "" }
        } message: {
            Text(p.issue)
        }
    }
}

private struct WorkspaceNotice: View {
    let message: String
    var body: some View {
        if !message.isEmpty {
            Text(verbatim: message).font(.system(size: 12.5, weight: .medium))
                .multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 15).padding(.vertical, 9)
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
                .shadow(color: .black.opacity(0.13), radius: 7, y: 2)
                .padding(.horizontal, 12).allowsHitTesting(false)
        }
    }
}

struct SourcePane: View {
    @ObservedObject var p: Project
    @State private var hover: String?
    @State private var drawerHeight: CGFloat = 260
    var body: some View {
        GeometryReader { geo in
            VStack(spacing: 0) {
                HStack(spacing: 3) {
                    ScrollViewReader { reader in
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 0) {
                                ForEach(p.openIDs, id: \.self) { id in
                                    if let file = p.file(id) { tab(file).id(id) }
                                }
                            }
                        }
                        .onChange(of: p.activeID) { _, f in reader.scrollTo(f) }
                    }
                    Spacer(minLength: 0)
                    SuggestionTools(p: p)
                    if geo.size.width < 430 {
                        compactTools
                    } else {
                        ToolButton(
                            "person.text.rectangle",
                            p.showLineAuthors ? "Hide line authors  ⌃⌘A" : "Show line authors  ⌃⌘A",
                            selected: p.showLineAuthors, small: true
                        ) { p.showLineAuthors.toggle() }
                        .disabled(p.active?.isSource != true)
                        ToolButton("clock.arrow.circlepath", "Show file history", small: true) {
                            p.showHistory(p.activeID)
                        }
                        .disabled(p.active?.isSource != true || !p.isConnected)
                        ToolButton("magnifyingglass", "Find in file  ⌘F", small: true) {
                            CosetApp.shared.find(p)
                        }
                        .disabled(p.active?.isSource != true)
                        ToolButton("scope", "Jump to PDF  ⌘⇧J", small: true) { p.jumpToPDF() }
                            .disabled(p.result?.pdf == nil).padding(.trailing, 8)
                    }
                }
                .frame(height: 40).background(Paint.bar)
                Rule()
                if p.suggesting || p.openSuggestionsCount > 0 || p.reviewView != .suggestions {
                    ReviewStrip(p: p)
                    Rule()
                }
                ZStack {
                    Paint.paper
                    if !p.ready {
                        if p.syncError.isEmpty {
                            VStack(spacing: 12) {
                                ProgressView().controlSize(.small)
                                Text("Opening the local copy of \(p.name)…")
                                    .font(.system(size: 12)).foregroundStyle(Paint.faint)
                                    .lineLimit(2).multilineTextAlignment(.center)
                            }
                            .padding(20)
                        } else {
                            EmptyViewMessage(
                                symbol: "exclamationmark.triangle", title: "Opening project", detail: p.syncError)
                        }
                    } else if let f = p.active {
                        if f.isSource {
                            SourceEditor(project: p)
                        } else {
                            AssetViewer(url: p.root.appendingPathComponent(f.path), revision: p.assetRevision)
                        }
                    } else if p.joinInProgress || p.shared {
                        EmptyViewMessage(
                            symbol: "arrow.triangle.2.circlepath", title: "Waiting for files",
                            detail: "Coset will open the main document when this project syncs.")
                    } else {
                        VStack {
                            Spacer()
                            EmptyViewMessage(
                                symbol: "doc.badge.plus", title: "A new project",
                                detail: "Add your first source file, or copy existing files into this folder."
                            )
                            .frame(height: 135)
                            HStack {
                                Button("New File…") {
                                    p.targetID = ""
                                    p.sheet = .newFile
                                }
                                .buttonStyle(MainButton())
                                Button("Add Files…") { CosetApp.shared.addFiles(p) }.buttonStyle(OutlineButton())
                            }
                            Spacer()
                        }
                    }
                }
                .overlay(alignment: .bottom) {
                    if p.suggestionPanel != nil { WorkspaceNotice(message: p.notice).padding(.bottom, 16) }
                }
                if let panel = p.suggestionPanel {
                    let minimum: CGFloat =
                        p.currentSuggestion.map { p.isContested($0) } == true
                        ? 320 : (geo.size.width < 400 && p.currentSuggestion != nil ? 300 : 215)
                    let range: ClosedRange<CGFloat> = minimum...max(minimum, geo.size.height - 177)
                    let height = min(range.upperBound, max(range.lowerBound, drawerHeight))
                    ReviewDivider(height: $drawerHeight, visible: height, range: range)
                    SuggestionDrawer(p: p, panel: panel)
                        .frame(height: height)
                        .background(Paint.bar)
                        .onAppear { p.keepReviewVisible() }
                        .onChange(of: geo.size) { _, _ in p.keepReviewVisible() }
                        .onChange(of: height) { _, _ in p.keepReviewVisible() }
                }
            }
            .clipped()
        }
    }
    private var compactTools: some View {
        Menu {
            Button(p.showLineAuthors ? "Hide Line Authors" : "Show Line Authors") { p.showLineAuthors.toggle() }
                .disabled(p.active?.isSource != true)
            Button("File History…") { p.showHistory(p.activeID) }
                .disabled(p.active?.isSource != true || !p.isConnected)
            Divider()
            Button("Find in File…") { CosetApp.shared.find(p) }.disabled(p.active?.isSource != true)
            Button("Jump to PDF") { p.jumpToPDF() }.disabled(p.result?.pdf == nil)
        } label: {
            Image(systemName: "ellipsis.circle").font(.system(size: 15)).foregroundStyle(Paint.body)
                .frame(width: 26, height: 24)
        }
        .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
        .padding(.trailing, 6).help("More source tools").accessibilityLabel("More source tools")
    }

    private func tab(_ f: ProjectFile) -> some View {
        let on = p.activeID == f.id
        return HStack(spacing: 0) {
            HStack(spacing: 6) {
                FileIcon(file: f, selected: on)
                Text(f.name).font(.system(size: 12.4, weight: on ? .medium : .regular))
                    .foregroundStyle(on ? Paint.ink : Paint.faint)
                    .lineLimit(1).truncationMode(.middle).frame(maxWidth: 175)
                    .fixedSize(horizontal: true, vertical: false)
                if p.openIDs.count > 1 {
                    Button {
                        p.closeTab(f.id)
                    } label: {
                        Image(systemName: "xmark").font(.system(size: 9, weight: .medium))
                            .foregroundStyle(Paint.faint).frame(width: 15, height: 18)
                    }
                    .buttonStyle(.plain).opacity(on || hover == f.id ? 1 : 0.1).help("Close tab")
                }
            }
            .padding(.horizontal, 13).frame(height: 40)
            .background(on ? Paint.paper : hover == f.id ? Paint.hover : Color.clear)
            .overlay(alignment: .bottom) { if on { Rectangle().fill(Paint.accent).frame(height: 2) } }
            .onHover { hover = $0 ? f.id : nil }
            .contentShape(Rectangle()).onTapGesture { p.select(f.id) }
            .accessibilityAddTraits(.isButton)
            Rule(vertical: true)
        }
        .help(f.path)
    }
}

struct PreviewPane: View {
    @ObservedObject var p: Project
    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                ViewThatFits(in: .horizontal) {
                    readingControl(compact: false).fixedSize()
                    readingControl(compact: true).fixedSize()
                }
                Spacer(minLength: 3)
                pageControl
                Spacer(minLength: 1)
                HStack(spacing: 0) {
                    ToolButton("minus", "Zoom out", small: true) { p.preview?.magnify(1 / 1.125) }
                    Menu {
                        Button("Fit Width") { p.preview?.fit() }
                        Button("Fit Page") { p.preview?.fitPage() }
                        Button("Actual Size") { p.preview?.actual() }
                    } label: {
                        Text("\(p.zoom)%").font(.system(size: 11.5, weight: .medium)).monospacedDigit()
                            .foregroundStyle(Paint.body).frame(minWidth: 42)
                    }
                    .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().help("Preview scale")
                    ToolButton("plus", "Zoom in", small: true) { p.preview?.magnify(1.125) }
                }
                .disabled(p.lastPDF == nil)
                Rule(vertical: true).frame(height: 15).padding(.horizontal, 2)
                ToolButton("square.and.arrow.up", "Export PDF…  ⌘⇧E", small: true) { p.export() }
                    .disabled(p.lastPDF == nil && !(p.hasReviewEdits && p.master != nil))
            }
            .padding(.leading, 15).padding(.trailing, 11).frame(height: 40).background(Paint.bar)
            Rule()
            ZStack(alignment: .top) {
                PaperPreview(project: p)
                if p.ready && p.lastPDF == nil {
                    if p.building {
                        VStack(spacing: 12) {
                            ProgressView().controlSize(.small)
                            Text("Typesetting…").font(.system(size: 12)).foregroundStyle(Paint.faint)
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                    } else if p.result?.problems.isEmpty == false {
                        EmptyViewMessage(
                            symbol: "doc.text.magnifyingglass", title: "Check the source",
                            detail: "Open the build log to see what stopped typesetting.")
                    } else {
                        EmptyViewMessage(
                            symbol: "doc.richtext", title: "PDF preview",
                            detail: p.master == nil
                                ? "Open a LaTeX document to see the typeset result."
                                : "Press ⌘↩ to typeset the main document.")
                    }
                }
                if let result = p.result, let problem = result.problems.first, result.pdf == nil {
                    diagnostic(problem)
                } else if p.isPreviewStale && !p.live {
                    Button("Preview paused  ·  Typeset now") { p.build() }.buttonStyle(OutlineButton()).padding(9)
                }
            }
        }
        .clipped()
    }
    private func readingControl(compact: Bool) -> some View {
        let mode = p.holdingPDF ? "Held" : p.linkScrolling ? "Linked" : "Independent"
        let icon = p.holdingPDF ? "pin.fill" : p.linkScrolling ? "link" : "rectangle.split.2x1"
        let title = p.showingProposals ? "Proposed PDF" : "Original PDF"
        return HStack(spacing: 10) {
            Menu {
                Toggle("Link Scrolling", isOn: Binding(get: { p.linkScrolling }, set: { _ in p.reading.toggleLink() }))
                Button(p.holdingPDF ? "Back to Writing" : "Hold PDF") { p.reading.toggleHold() }
            } label: {
                if compact { Image(systemName: icon) }
                else { Label(mode, systemImage: icon) }
            }
            .font(.system(size: 12, weight: .medium))
            .menuStyle(.borderlessButton).menuIndicator(.visible).fixedSize()
            .accessibilityLabel("PDF scrolling").accessibilityValue(mode)
            .help(p.holdingPDF ? "PDF held. Browse here while you write." :
                p.linkScrolling ? "Source and PDF scroll together" : "Source and PDF scroll independently")
            if p.holdingPDF {
                Button { p.reading.toggleHold() } label: {
                    if compact { Image(systemName: "arrow.uturn.backward") }
                    else { Text("Back to Writing") }
                }
                .buttonStyle(.plain).foregroundStyle(Paint.accent).font(.system(size: 12, weight: .medium))
                .accessibilityLabel("Back to Writing").help("Back to Writing  ⌃⌘H")
            }
            if p.hasReviewEdits {
                Group {
                    if compact { Image(systemName: p.showingProposals ? "doc.badge.plus" : "doc.plaintext") }
                    else { Text(title) }
                }
                .lineLimit(1).font(.system(size: 12.5, weight: .medium)).foregroundStyle(Paint.body)
                .accessibilityLabel(title)
                .help(p.showingProposals
                    ? "The PDF includes proposed edits. Choose Original or Proposed when exporting."
                    : "The PDF shows approved text.")
            }
        }
    }

    var pageControl: some View {
        HStack(spacing: 4) {
            ToolButton("chevron.up", "Previous page", small: true) { p.preview?.stepPage(false) }
                .disabled(p.page <= 1)
            Text("\(p.pageCount==0 ? 0:p.page) / \(p.pageCount)").font(.system(size: 11.5, weight: .medium))
                .monospacedDigit()
                .foregroundStyle(Paint.body).fixedSize()
            ToolButton("chevron.down", "Next page", small: true) { p.preview?.stepPage(true) }
                .disabled(p.page >= p.pageCount)
        }
    }
    func diagnostic(_ problem: Diagnostic) -> some View {
        HStack(alignment: .center, spacing: 9) {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Paint.alert)
            VStack(alignment: .leading, spacing: 3) {
                Text(problem.message).font(.system(size: 12, weight: .medium)).lineLimit(2)
                Button(
                    "\(problem.path) · line \(problem.line)"
                        + (p.lastPDF != nil ? "   ·   Showing last good PDF" : "")
                ) {
                    if let file = p.byPath(problem.path) { p.navigate(file.id, line: problem.line) }
                }
                .buttonStyle(.plain).font(.caption).foregroundStyle(Paint.accent)
            }
            Spacer()
            Button("Log") { p.sheet = .log }.buttonStyle(OutlineButton())
        }
        .padding(11).background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10))
        .shadow(color: .black.opacity(0.12), radius: 5, y: 1).padding(10)
    }
}

struct BottomBar: View {
    @ObservedObject var p: Project
    var width: CGFloat
    var body: some View {
        HStack(spacing: 11) {
            Button {
                if let draft = p.reviews.first { p.showHistory(draft.fileID) } else { p.sheet = .share }
            } label: {
                HStack(spacing: 6) {
                    Image(
                        systemName: !p.syncError.isEmpty || !p.warnings.isEmpty || !p.reviews.isEmpty
                            ? "exclamationmark.triangle"
                            : (p.shared
                                ? (p.paused
                                    ? "pause.circle"
                                    : p.synced
                                        ? "checkmark.icloud"
                                        : p.online ? "arrow.triangle.2.circlepath" : "icloud.slash")
                                : "checkmark.circle")
                    )
                    .foregroundStyle(
                        p.syncError.isEmpty && p.warnings.isEmpty && p.reviews.isEmpty ? Paint.accent : Paint.orange
                    )
                    .font(.system(size: 12.5))
                    Text(p.saveLabel).lineLimit(1)
                }
            }
            .buttonStyle(.plain).help(p.syncError.isEmpty ? "Sync status and sharing" : p.syncError)
            .frame(width: p.sidebar ? width - 27 : nil, alignment: .leading)
            if p.active?.isSource == true {
                VimBadge(status: p.vimStatus)
                Text("Ln \(p.line), Col \(p.column)").monospacedDigit().lineLimit(1)
                Rule(vertical: true).frame(height: 12)
                Text("\(p.words) words").monospacedDigit().lineLimit(1)
            }
            Spacer()
            if !p.warnings.isEmpty {
                Button("Review conflict") { p.showRecovery() }.buttonStyle(.plain).foregroundStyle(Paint.orange)
            }
            Button {
                p.toggleLive()
            } label: {
                HStack(spacing: 5) {
                    Circle().fill(p.live ? Paint.accent : Paint.subtle).frame(width: 6, height: 6)
                    Text(p.live ? "Live" : "Manual")
                }
            }
            .buttonStyle(.plain).help("Toggle live typesetting")
            Rule(vertical: true).frame(height: 12)
            Button {
                p.sheet = .log
            } label: {
                HStack(spacing: 6) {
                    Text("pdfLaTeX")
                    if let r = p.result {
                        if !r.problems.isEmpty {
                            Image(systemName: r.pdf == nil ? "xmark.circle.fill" : "exclamationmark.triangle")
                                .foregroundStyle(Paint.orange)
                            Text("\(r.problems.count) \(r.pdf==nil ? "errors":"warnings")")
                        } else if let elapsed = p.pageMilliseconds {
                            Text("·  Page \(elapsed) ms").monospacedDigit()
                        } else {
                            Text("·  \(r.elapsed) ms").monospacedDigit()
                        }
                    }
                    if p.building {
                        ProgressView().controlSize(.mini).scaleEffect(0.8).frame(width: 14)
                    } else {
                        Image(systemName: "terminal").font(.system(size: 11))
                    }
                }
            }
            .buttonStyle(.plain).help("Build log and diagnostics")
        }
        .padding(.horizontal, 14).frame(height: 27)
        .font(.system(size: 11.3)).foregroundStyle(Paint.faint).background(Paint.bar)
    }
}
