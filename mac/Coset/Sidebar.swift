import AppKit
import SwiftUI

private struct TreeItem: Identifiable {
    let path: String
    let level: Int
    let file: ProjectFile?
    var id: String { file?.id ?? "/" + path }
    var name: String { (path as NSString).lastPathComponent }
}

struct Sidebar: View {
    @ObservedObject var p: Project
    @State private var closed = Set<String>()
    @State private var outlineOpen = true
    @State private var projectOpen = true
    @State private var hover: String?
    @FocusState private var searching: Bool

    private var tree: [TreeItem] {
        var rows = [TreeItem]()
        func add(_ prefix: String, _ depth: Int, _ files: [ProjectFile]) {
            var folders = [String: [ProjectFile]]()
            var leaves = [ProjectFile]()
            for f in files {
                let rest = f.path.dropFirst(prefix.count)
                if let slash = rest.firstIndex(of: "/") {
                    folders[String(rest[..<slash]), default: []].append(f)
                } else {
                    leaves.append(f)
                }
            }
            if depth == 0, let master = leaves.first(where: { $0.id == p.masterID }) {
                rows.append(TreeItem(path: master.path, level: 0, file: master))
                leaves.removeAll { $0.id == master.id }
            }
            for dir in folders.keys.sorted(by: { $0.localizedStandardCompare($1) == .orderedAscending }) {
                let path = prefix + dir
                rows.append(TreeItem(path: path, level: depth, file: nil))
                if !closed.contains(path) { add(path + "/", depth + 1, folders[dir]!) }
            }
            rows.append(contentsOf: leaves.map { TreeItem(path: $0.path, level: depth, file: $0) })
        }
        add("", 0, p.files)
        return rows
    }
    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 4) {
                tab(.files, "folder", "Files")
                tab(.search, "magnifyingglass", "Search")
                tab(.references, "link", "References")
                tab(.git, "arrow.triangle.branch", "Git")
            }
            .padding(.horizontal, 9).frame(height: 40)
            Rule()
            switch p.pane {
            case .files: browser
            case .search: search
            case .references: ReferencePane(p: p, navigation: p.references)
            case .git: GitPane(project: p, git: p.git)
            }
        }
        .background(Paint.panel, ignoresSafeAreaEdges: [])
    }
    func tab(_ pane: NavigationPane, _ icon: String, _ title: String) -> some View {
        let on = p.pane == pane
        return Button {
            p.choosePane(pane)
            if pane == .search { searching = true }
        } label: {
            HStack(spacing: 5) {
                Image(systemName: icon).font(.system(size: 12.5, weight: on ? .medium : .regular))
                if on { Text(title).font(.system(size: 12, weight: .medium)).lineLimit(1).minimumScaleFactor(0.86) }
            }
            .foregroundStyle(on ? Paint.accent : Paint.faint)
            .frame(minWidth: on ? (pane == .references ? 82 : 63) : 20, maxWidth: .infinity, minHeight: 26)
            .background(on ? Paint.paper : Color.clear, in: RoundedRectangle(cornerRadius: 6))
            .overlay(RoundedRectangle(cornerRadius: 6).stroke(on ? Paint.line : Color.clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain).help(title).accessibilityLabel(title)
    }
    var browser: some View {
        GeometryReader { proxy in
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 4) {
                    heading("Project", isOn: $projectOpen)
                    Spacer()
                    ToolButton("clock.arrow.circlepath", "Project history  ⇧⌘H", small: true) {
                        p.showProjectHistory()
                    }
                    .disabled(!p.isConnected)
                    Menu {
                        Button("New File…") {
                            p.targetID = ""
                            p.sheet = .newFile
                        }
                        Button("Add Files…") { CosetApp.shared.addFiles(p) }
                        Button("Show Folder in Finder") { p.reveal() }
                    } label: {
                        Image(systemName: "plus").font(.system(size: 13)).foregroundStyle(Paint.faint)
                            .frame(width: 22, height: 22)
                    }
                    .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().help("Add files")
                }
                .padding(.horizontal, 12).padding(.top, 10).padding(.bottom, 5)
                if projectOpen {
                    ScrollViewReader { reader in
                        ScrollView {
                            LazyVStack(alignment: .leading, spacing: 1) {
                                ForEach(tree) { node in row(node).id(node.id) }
                                if p.files.isEmpty && p.ready {
                                    Button("New File…") {
                                        p.targetID = ""
                                        p.sheet = .newFile
                                    }
                                    .buttonStyle(OutlineButton()).padding(14)
                                }
                            }
                            .padding(.horizontal, 8).padding(.bottom, 12)
                        }
                        .onChange(of: p.activeID) { _, new in
                            if let f = p.file(new) {
                                closed = closed.filter { !f.path.hasPrefix($0 + "/") }
                            }
                            DispatchQueue.main.async { reader.scrollTo(new) }
                        }
                    }
                    .frame(maxHeight: .infinity)
                }
                Rule()
                HStack {
                    heading("Outline", isOn: $outlineOpen)
                    Spacer()
                }
                .padding(.horizontal, 12).padding(.vertical, 11)
                if outlineOpen {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 1) {
                            if p.outline.isEmpty {
                                Text("No sections yet").font(.system(size: 12)).foregroundStyle(Paint.faint)
                                    .padding(10)
                            }
                            ForEach(p.outline) { l in
                                Button {
                                    p.navigate(l.file, line: l.line)
                                } label: {
                                    HStack(spacing: 7) {
                                        Image(systemName: l.level < 0 ? "textformat" : "number")
                                            .font(.system(size: 10.5, weight: .medium)).frame(width: 14)
                                            .foregroundStyle(l.level < 0 ? Paint.accent : Paint.subtle)
                                        Text(l.title)
                                            .font(.system(size: 12.4, weight: l.level < 0 ? .medium : .regular))
                                            .foregroundStyle(Paint.body).lineLimit(1).truncationMode(.tail)
                                        Spacer(minLength: 0)
                                    }
                                    .padding(.leading, CGFloat(max(0, l.level)) * 11 + 3)
                                }
                                .buttonStyle(HoverButton()).help(l.title)
                            }
                        }
                        .padding(.horizontal, 7)
                    }
                    .frame(height: projectOpen ? min(285, max(128, proxy.size.height * 0.32)) : nil)
                }
                if !projectOpen && !outlineOpen { Spacer() }
            }
        }
    }
    func heading(_ title: String, isOn: Binding<Bool>) -> some View {
        Button {
            isOn.wrappedValue.toggle()
        } label: {
            HStack(spacing: 6) {
                Image(systemName: isOn.wrappedValue ? "chevron.down" : "chevron.right")
                    .font(.system(size: 9, weight: .bold)).foregroundStyle(Paint.faint).frame(width: 11)
                Subheading(title)
            }
            .frame(height: 18)
        }
        .buttonStyle(.plain)
    }
    @ViewBuilder private func row(_ node: TreeItem) -> some View {
        let selected = node.id == p.activeID
        Button {
            if let file = node.file {
                p.select(file.id)
            } else if closed.contains(node.path) {
                closed.remove(node.path)
            } else {
                closed.insert(node.path)
            }
        } label: {
            HStack(spacing: 5) {
                if let f = node.file {
                    FileIcon(file: f, selected: selected).padding(.leading, 14)
                } else {
                    Image(systemName: closed.contains(node.path) ? "chevron.right" : "chevron.down")
                        .foregroundStyle(Paint.faint).font(.system(size: 9, weight: .semibold)).frame(width: 9)
                    Image(systemName: "folder.fill").font(.system(size: 14))
                        .foregroundStyle(Paint.subtle.opacity(0.86)).frame(width: 17)
                }
                Text(node.name).font(.system(size: 12.8, weight: selected ? .medium : .regular))
                    .foregroundStyle(selected ? Paint.accent : Paint.body).lineLimit(1).truncationMode(.middle)
                    .padding(.leading, 1)
                Spacer(minLength: 0)
                if let f = node.file {
                    ForEach(p.peers.filter { $0.file == f.id }.prefix(3)) { peer in
                        Circle().fill(Color(nsColor: peer.nsColor)).frame(width: 6, height: 6).help(peer.name)
                    }
                    if f.conflicted {
                        Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Paint.orange)
                            .font(.system(size: 10)).help("Review conflict")
                    } else if f.id == p.masterID {
                        Image(systemName: "star.fill").font(.system(size: 9))
                            .foregroundStyle(Paint.accent.opacity(0.75)).help("Main document")
                    }
                }
            }
            .frame(height: 28).padding(.leading, 6 + CGFloat(node.level) * 13).padding(.trailing, 9)
            .background(
                selected ? Paint.selected : (hover == node.id ? Paint.hover : Color.clear),
                in: RoundedRectangle(cornerRadius: 6)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain).onHover { over in hover = over ? node.id : nil }
        .contextMenu {
            if let file = node.file {
                Button("Open") { p.select(file.id) }
                if file.isSource { Button("Show History…") { p.showHistory(file.id) } }
                if file.isTeX && p.masterID != file.id { Button("Set as Main Document") { p.setMaster(file) } }
                Button("Reveal in Finder") { p.reveal(file) }
                Divider()
                Button("Rename…") {
                    p.targetID = file.id
                    p.sheet = .rename
                }
                Button("Delete…", role: .destructive) {
                    p.targetID = file.id
                    p.sheet = .delete
                }
            } else {
                Button("New File in \(node.name)…") {
                    p.targetID = node.path + "/"
                    p.sheet = .newFile
                }
                Button("Open in Finder") { NSWorkspace.shared.open(p.root.appendingPathComponent(node.path)) }
            }
        }
        .help(node.path)
    }
    var search: some View {
        VStack(alignment: .leading, spacing: 9) {
            TextField("Search project", text: $p.search)
                .textFieldStyle(.roundedBorder).focused($searching).onChange(of: p.search) { _, _ in p.searchAll() }
            if !p.search.isEmpty {
                Text("\(p.matches.count)\(p.matches.count==300 ? "+":"") matching lines")
                    .foregroundStyle(Paint.faint).font(.caption)
            }
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 5) {
                    ForEach(p.matches) { match in
                        Button {
                            p.navigate(match.file, line: match.line)
                        } label: {
                            VStack(alignment: .leading, spacing: 3) {
                                Text("\(p.file(match.file)?.name ?? "") · \(match.line)").font(.caption)
                                    .foregroundStyle(Paint.accent)
                                Text(match.title).font(.system(size: 12)).foregroundStyle(Paint.body).lineLimit(3)
                                    .multilineTextAlignment(.leading)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 4)
                        }
                        .buttonStyle(HoverButton())
                    }
                }
            }
        }
        .padding(11).onAppear { searching = true }
    }
}
