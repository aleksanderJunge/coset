import AppKit
import SwiftUI

enum Paint {
    static let accent = Color(nsColor: .coset)
    static let button = Color(nsColor: NSColor(hex: 0x14746b))
    static let paper = Color(nsColor: .editorPaper)
    static let ink = Color(nsColor: .pair(0x202c38, 0xe5e8ed))
    static let body = Color(nsColor: .pair(0x384551, 0xd4dae3))
    static let faint = Color(nsColor: .pair(0x697683, 0xa7b0be))
    static let subtle = Color(nsColor: .pair(0x8b96a1, 0x909ca8))
    static let line = Color(nsColor: .pair(0xdcdfe3, 0x393e46))
    static let softLine = Color(nsColor: .pair(0xe8eaed, 0x333942))
    static let panel = Color(nsColor: .pair(0xf4f5f7, 0x23282e))
    static let bar = Color(nsColor: .pair(0xfafbfc, 0x272c32))
    static let header = Color(nsColor: .pair(0xf9fafb, 0x292d34))
    static let selected = Color(nsColor: .pair(0xdcecea, 0x254942))
    static let hover = Color.primary.opacity(0.055)
    static let alert = Color(nsColor: .pair(0xb84630, 0xf2997f))
    static let blue = Color(nsColor: .pair(0x4478bb, 0x95bbed))
    static let purple = Color(nsColor: .pair(0x8656aa, 0xcfa6ef))
    static let orange = Color(nsColor: .pair(0xbd682b, 0xf4b27a))
}

struct Rule: View {
    var vertical = false
    var body: some View {
        Rectangle().fill(Paint.line).frame(width: vertical ? 1 : nil, height: vertical ? nil : 1)
    }
}

struct HoverButton: ButtonStyle {
    var selected = false
    var compact = false
    @Environment(\.isEnabled) private var enabled
    func makeBody(configuration: Configuration) -> some View {
        Skin(label: configuration.label, selected: selected, pressed: configuration.isPressed, compact: compact)
            .opacity(enabled ? 1 : 0.38)
    }
    private struct Skin: View {
        let label: ButtonStyle.Configuration.Label
        let selected: Bool
        let pressed: Bool
        let compact: Bool
        @State var hover = false
        var body: some View {
            label
                .padding(.horizontal, compact ? 4 : 7)
                .frame(minWidth: compact ? 22 : 28, minHeight: compact ? 22 : 28)
                .background(
                    selected
                        ? Paint.selected
                        : (pressed ? Color.primary.opacity(0.12) : (hover ? Paint.hover : Color.clear)),
                    in: RoundedRectangle(cornerRadius: 6)
                )
                .contentShape(Rectangle()).onHover { hover = $0 }
        }
    }
}

struct ToolButton: View {
    let icon: String
    let hint: String
    var selected = false
    var small = false
    var action: () -> Void
    init(_ icon: String, _ hint: String, selected: Bool = false, small: Bool = false, action: @escaping () -> Void)
    {
        self.icon = icon
        self.hint = hint
        self.selected = selected
        self.small = small
        self.action = action
    }
    var body: some View {
        Button(action: action) {
            Image(systemName: icon).font(.system(size: small ? 12 : 14, weight: .medium))
                .foregroundStyle(selected ? Paint.accent : Paint.body)
        }
        .buttonStyle(HoverButton(selected: selected, compact: small)).help(hint).accessibilityLabel(hint)
    }
}

struct MainButton: ButtonStyle {
    @Environment(\.isEnabled) var enabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(.system(size: 13, weight: .semibold)).foregroundStyle(Color.white)
            .padding(.horizontal, 14).frame(height: 31)
            .background(
                Paint.button.opacity(configuration.isPressed ? 0.8 : 1), in: RoundedRectangle(cornerRadius: 8)
            )
            .opacity(enabled ? 1 : 0.43)
    }
}
struct OutlineButton: ButtonStyle {
    @Environment(\.isEnabled) var enabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(.system(size: 12.5, weight: .medium)).foregroundStyle(Paint.ink)
            .padding(.horizontal, 11).frame(height: 30)
            .background(configuration.isPressed ? Paint.hover : Paint.paper, in: RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).stroke(Paint.line))
            .opacity(enabled ? 1 : 0.4)
    }
}

struct Subheading: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View {
        Text(text.uppercased()).font(.system(size: 10.4, weight: .semibold)).tracking(0.85)
            .foregroundStyle(Paint.faint)
    }
}

struct FileIcon: View {
    let file: ProjectFile
    var selected = false
    var color: Color {
        if selected { return Paint.accent }
        switch file.ext {
        case "bib", "bst": return Paint.orange
        case "tex", "ltx": return Paint.blue
        case "pdf": return Paint.alert
        default: return file.isSource ? Paint.faint : Paint.purple
        }
    }
    var body: some View {
        Image(systemName: file.icon).font(.system(size: 13, weight: .regular)).foregroundStyle(color)
            .frame(width: 17)
    }
}

struct DragRule: View {
    var inverse = false
    let start: CGFloat
    let range: ClosedRange<CGFloat>
    let onChange: (CGFloat) -> Void
    @State private var anchor: CGFloat?
    @State private var over = false
    var body: some View {
        Rectangle().fill(over || anchor != nil ? Paint.accent.opacity(0.65) : Paint.line)
            .frame(width: over || anchor != nil ? 2 : 1)
            .frame(width: 7).contentShape(Rectangle())
            .onHover { v in
                guard over != v else { return }
                over = v
                if v { NSCursor.resizeLeftRight.push() } else { NSCursor.pop() }
            }
            .gesture(
                DragGesture(minimumDistance: 1, coordinateSpace: .global)
                    .onChanged { v in
                        if anchor == nil { anchor = start }
                        let w = (anchor ?? start) + (inverse ? -v.translation.width : v.translation.width)
                        onChange(max(range.lowerBound, min(range.upperBound, w)))
                    }
                    .onEnded { _ in anchor = nil }
            )
            .frame(width: 1)
            .zIndex(9)
    }
}

struct EmptyViewMessage: View {
    let symbol: String, title: String, detail: String
    var body: some View {
        VStack(spacing: 10) {
            Image(systemName: symbol).font(.system(size: 29, weight: .light)).foregroundStyle(Paint.faint)
            Text(title).font(.system(size: 16, weight: .semibold)).foregroundStyle(Paint.ink)
            Text(detail).font(.system(size: 12.5)).foregroundStyle(Paint.faint).multilineTextAlignment(.center)
                .lineSpacing(3).frame(maxWidth: 275)
        }
        .padding(16).frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

struct Header: View {
    @ObservedObject var p: Project
    @ObservedObject var git: GitController
    @State var people = false
    var body: some View {
        HStack(spacing: 9) {
            Color.clear.frame(width: 69, height: 1)
            ToolButton("sidebar.left", "Toggle sidebar  ⌘⌥S") { p.sidebar.toggle() }
            Rule(vertical: true).frame(height: 18)
            Menu {
                Button("Show Projects") { CosetApp.shared.showProjects(.projects) }
                Button("New Project…") { CosetApp.shared.newProject() }
                Button("Open Folder…") { CosetApp.shared.openProject() }
                Button("Invitations") { CosetApp.shared.showProjects(.invitations) }
                Divider()
                Button("Project History…") { p.showProjectHistory() }
                Button("Live Branches…") { p.showLiveBranches() }
                Button("Show in Finder") { p.reveal() }
                Button("Project Settings…") { p.sheet = .settings }
            } label: {
                HStack(spacing: 6) {
                    Text(p.name).font(.system(size: 14, weight: .semibold)).lineLimit(1).truncationMode(.middle)
                    Image(systemName: "chevron.down").font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(Paint.faint)
                }
                .foregroundStyle(Paint.ink).padding(.horizontal, 4)
            }
            .menuStyle(.borderlessButton).menuIndicator(.hidden).tint(Paint.ink)
            .frame(minWidth: 55, maxWidth: 260, alignment: .leading).help(p.root.path)
            if p.shared || git.state.repository || p.liveBranches.count > 1 {
                Button {
                    p.showLiveBranches()
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "arrow.triangle.branch")
                        Text(p.liveName).lineLimit(1).truncationMode(.middle)
                        Image(systemName: "chevron.down").font(.system(size: 8, weight: .semibold))
                    }
                    .font(.system(size: 12, weight: .medium)).foregroundStyle(p.liveID.isEmpty ? Paint.faint : Paint.accent)
                }
                .buttonStyle(HoverButton(selected: !p.liveID.isEmpty)).frame(maxWidth: 150, alignment: .leading)
                .help("Switch live branches · \(p.liveName)").disabled(!p.ready || p.switchingBranch)
            }
            Spacer(minLength: 5)
            if !p.peers.isEmpty {
                Button {
                    people.toggle()
                } label: {
                    HStack(spacing: -6) {
                        ForEach(p.peers.prefix(4)) { peer in
                            Text(peer.initials).font(.system(size: 10, weight: .bold)).foregroundStyle(.white)
                                .frame(width: 26, height: 26).background(Color(nsColor: peer.nsColor), in: Circle())
                                .overlay(Circle().stroke(Paint.header, lineWidth: 2))
                        }
                    }
                }
                .buttonStyle(.plain).help("Show coauthors")
                .popover(isPresented: $people) {
                    VStack(alignment: .leading, spacing: 9) {
                        Subheading("Writing now")
                        ForEach(p.peers) { peer in
                            Button {
                                people = false
                                p.locate(peer)
                            } label: {
                                HStack {
                                    Circle().fill(Color(nsColor: peer.nsColor)).frame(width: 9, height: 9)
                                    Text(peer.name).fontWeight(.medium)
                                    Spacer()
                                    Text(p.file(peer.file)?.name ?? "").foregroundStyle(.secondary)
                                }
                                .frame(width: 225)
                            }
                            .buttonStyle(HoverButton())
                        }
                    }
                    .padding(14)
                }
            }
            InvitationIndicator()
            Button {
                if p.shared { p.sheet = .share } else { CosetApp.shared.showProjects(.projects) }
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: p.shared ? "person.2.fill" : "square.stack")
                    Text(p.shared ? "People" : "Projects")
                }
            }
            .buttonStyle(OutlineButton()).help(p.shared ? "Invite people and manage sync" : "Show Projects")
            Rule(vertical: true).frame(height: 19).padding(.horizontal, 4)
            layoutPicker
            typeset.padding(.leading, 4)
        }
        .padding(.horizontal, 14).frame(height: 54)
        .background(Paint.header)
        .overlay(alignment: .bottom) { Rule() }
    }
    var layoutPicker: some View {
        HStack(spacing: 2) {
            ToolButton(
                "rectangle.leftthird.inset.filled", "Source only", selected: p.layout == .source, small: true
            ) { p.layout = .source }
            ToolButton("rectangle.split.2x1", "Source and PDF", selected: p.layout == .split, small: true) {
                p.layout = .split
            }
            ToolButton("doc.richtext", "PDF only", selected: p.layout == .paper, small: true) { p.layout = .paper }
        }
        .padding(3).background(Paint.line.opacity(0.36), in: RoundedRectangle(cornerRadius: 8))
    }
    var typeset: some View {
        HStack(spacing: 0) {
            Button {
                p.build(full: true)
            } label: {
                HStack(spacing: 7) {
                    Image(systemName: "play.fill").font(.system(size: 10))
                    Text("Typeset").font(.system(size: 12.5, weight: .semibold))
                }
                .foregroundStyle(.white).padding(.leading, 13).padding(.trailing, 10).frame(height: 30)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain).help("Full typeset  ⌘↩").disabled(p.master == nil)
            Rectangle().fill(Color.white.opacity(0.35)).frame(width: 1, height: 15)
            Menu {
                Toggle("Live Typesetting", isOn: Binding(get: { p.live }, set: { _ in p.toggleLive() }))
                Button("Typeset from Scratch") { p.build(full: true) }
                Button("Show Build Log") { p.sheet = .log }
                Divider()
                Menu("Main Document") {
                    ForEach(p.files.filter(\.isTeX)) { file in
                        Button {
                            p.setMaster(file)
                        } label: {
                            if p.masterID == file.id {
                                Label(file.path, systemImage: "checkmark")
                            } else {
                                Text(file.path)
                            }
                        }
                    }
                }
            } label: {
                Text("⌄").font(.system(size: 13, weight: .semibold)).foregroundStyle(.white).offset(y: -3)
                    .frame(width: 19, height: 25)
            }
            .menuStyle(.borderlessButton).menuIndicator(.hidden).tint(.white).fixedSize().padding(.horizontal, 3)
            .help("Typesetting options")
        }
        .frame(height: 30).background(Paint.button, in: RoundedRectangle(cornerRadius: 8))
    }
}

private struct InvitationIndicator: View {
    @ObservedObject private var library = ProjectLibrary.shared
    var body: some View {
        if !library.pending.isEmpty {
            Button {
                CosetApp.shared.showProjects(.invitations)
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "tray.full")
                    Text(String(library.pending.count)).font(.system(size: 11, weight: .semibold))
                }
                .foregroundStyle(Paint.accent)
            }
            .buttonStyle(HoverButton()).help("Show project invitations")
        }
    }
}
