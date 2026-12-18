import AppKit
import SwiftUI

struct LibraryView: View {
    @ObservedObject var library: ProjectLibrary
    var body: some View {
        HStack(spacing: 0) {
            sidebar
            Rule(vertical: true)
            VStack(spacing: 0) {
                toolbar
                UpdateNotice()
                if !library.issue.isEmpty {
                    LibraryBanner(text: library.issue, warning: true) {
                        if !library.loaded { library.start() }
                        library.issue = ""
                    }
                }
                if !library.unavailable.isEmpty && library.active && library.section != .local {
                    LibraryBanner(text: library.unavailable, warning: true, action: "Retry") { library.refresh() }
                }
                if !library.info.isEmpty { LibraryBanner(text: library.info) { library.info = "" } }
                content
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity).background(Paint.paper)
        }
        .background(Paint.panel).ignoresSafeArea()
        .foregroundStyle(Paint.ink).font(.system(size: 13)).tint(Paint.accent)
        .sheet(item: $library.sheet) { kind in
            Group {
                switch kind {
                case .new: NewProjectSheet(library: library)
                case .account: AccountSheet(library: library)
                case .recovery(let mode): RecoverySheet(mode: mode, library: library)
                case .people(let project):
                    PeoplePanel(library: library, project: project, editor: nil) { library.sheet = nil }
                }
            }
            .tint(Paint.accent).foregroundStyle(Paint.ink).background(Paint.paper)
        }
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 9) {
                Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 45, height: 45)
                VStack(alignment: .leading, spacing: 1) {
                    Text("Coset").font(.system(size: 26, weight: .semibold, design: .serif)).tracking(-0.7)
                    #if COSET_NIGHTLY
                        Text(Application.nightlyLabel.uppercased()).font(.system(size: 10, weight: .bold))
                            .tracking(1.2)
                            .foregroundStyle(Paint.accent)
                    #endif
                }
            }
            .padding(.leading, 4).padding(.bottom, 24)
            Subheading("Library").padding(.leading, 10).padding(.bottom, 5)
            ForEach(LibrarySection.allCases, id: \.self) { section in
                Button {
                    library.section = section
                    library.issue = ""
                    library.info = ""
                } label: {
                    HStack(spacing: 10) {
                        Image(systemName: section.symbol).frame(width: 18)
                        Text(section.rawValue).fontWeight(library.section == section ? .semibold : .regular)
                        Spacer()
                        if section == .invitations && !library.pending.isEmpty {
                            Text(String(library.pending.count)).font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(.white).padding(.horizontal, 6).frame(minWidth: 18, minHeight: 18)
                                .background(Paint.button, in: Capsule())
                        }
                    }
                    .frame(height: 34).padding(.horizontal, 3)
                    .foregroundStyle(library.section == section ? Paint.accent : Paint.body)
                }
                .buttonStyle(HoverButton(selected: library.section == section))
            }
            Spacer(minLength: 12)
            sidebarAction("Open Local Folder…", "folder") { CosetApp.shared.openProject() }
            sidebarAction("Example Paper", "book") { CosetApp.shared.example() }
            Rule().padding(.vertical, 9)
            Button {
                library.sheet = .account
            } label: {
                HStack(spacing: 10) {
                    if library.active {
                        UserBadge(name: library.username)
                    } else {
                        Image(systemName: "person.crop.circle").font(.system(size: 23)).foregroundStyle(Paint.faint)
                    }
                    VStack(alignment: .leading, spacing: 2) {
                        Text(library.active ? "@" + library.username : "Account").fontWeight(.semibold).lineLimit(1)
                        Text(library.accountStatus)
                            .font(.system(size: 11)).foregroundStyle(Paint.faint)
                    }
                    Spacer(minLength: 0)
                    Image(systemName: "gearshape").foregroundStyle(Paint.faint)
                }
                .frame(height: 42)
            }
            .buttonStyle(HoverButton())
        }
        .padding(.horizontal, 14).padding(.top, 47).padding(.bottom, 14).frame(width: 210).background(Paint.panel)
    }
    private func sidebarAction(_ title: String, _ symbol: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: symbol).frame(width: 18)
                Text(title)
                Spacer(minLength: 0)
            }
            .padding(.leading, 3).frame(height: 29).foregroundStyle(Paint.body)
        }
        .buttonStyle(HoverButton())
    }
    private var toolbar: some View {
        HStack(spacing: 10) {
            Text(library.section.rawValue).font(.system(size: 26, weight: .semibold, design: .serif))
                .tracking(-0.45)
            Spacer()
            if library.busy || library.refreshing { ProgressView().controlSize(.small).scaleEffect(0.82) }
            if library.section == .local {
                Button("New Local Paper…") { CosetApp.shared.newLocalPaper() }.buttonStyle(OutlineButton())
            } else if library.active {
                if library.section == .projects {
                    HStack(spacing: 6) {
                        Image(systemName: "magnifyingglass").foregroundStyle(Paint.faint)
                        TextField("Search", text: $library.search).textFieldStyle(.plain)
                        if !library.search.isEmpty {
                            Button {
                                library.search = ""
                            } label: {
                                Image(systemName: "xmark.circle.fill").foregroundStyle(Paint.faint)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.horizontal, 9).frame(minWidth: 86, maxWidth: 168, minHeight: 30)
                    .background(Paint.panel, in: RoundedRectangle(cornerRadius: 8))
                }
                ToolButton("arrow.clockwise", "Refresh projects  ⌘R") { library.refresh() }
                    .keyboardShortcut("r").disabled(library.refreshing || library.busy)
                if library.section == .projects {
                    Button {
                        library.requestNew()
                    } label: {
                        Label("New Project", systemImage: "plus")
                    }
                    .buttonStyle(MainButton()).disabled(library.busy)
                }
            } else {
                Button {
                    CosetApp.shared.showGuide()
                } label: {
                    Label("Guide", systemImage: "questionmark.circle")
                }
                .buttonStyle(HoverButton()).foregroundStyle(Paint.faint)
            }
        }
        .frame(height: 40).padding(.horizontal, 30).padding(.top, 39).padding(.bottom, 18)
    }

    @ViewBuilder private var content: some View {
        if library.section == .local {
            localList
        } else if !library.loaded {
            if library.issue.isEmpty {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                Button("Try Again") { library.start() }.buttonStyle(OutlineButton())
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        } else if !library.active {
            ActivationView(library: library)
        } else if library.section == .invitations {
            inbox
        } else {
            projectList
        }
    }

    private var filtered: [WorkspaceProject] {
        let term = library.search.trimmingCharacters(in: .whitespacesAndNewlines)
        return library.mine.filter {
            term.isEmpty || $0.name.localizedCaseInsensitiveContains(term)
                || ("@" + $0.owner).localizedCaseInsensitiveContains(term)
        }
    }

    @ViewBuilder private var projectList: some View {
        if library.mine.isEmpty && library.refreshing {
            ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if library.mine.isEmpty {
            if !library.pending.isEmpty {
                invitationBanner
            }
            LibraryEmpty(
                symbol: "doc.badge.plus", title: "Your first project",
                bodyText: "Create a project in Coset, then choose a folder on your Mac to start writing."
            ) {
                Button {
                    library.requestNew()
                } label: {
                    Label("New Project", systemImage: "plus")
                }
                .buttonStyle(MainButton())
            }
        } else {
            ScrollView {
                LazyVStack(spacing: 0) {
                    if !library.pending.isEmpty { invitationBanner.padding(.horizontal, -30).padding(.bottom, 16) }
                    HStack {
                        Subheading("Project")
                        Spacer()
                        Subheading("Last edit").frame(width: 92, alignment: .leading)
                        Color.clear.frame(width: 101, height: 1)
                    }
                    .padding(.horizontal, 5).padding(.bottom, 10)
                    Rule()
                    if filtered.isEmpty { Text("No matching projects").foregroundStyle(Paint.faint).padding(38) }
                    ForEach(filtered) { p in
                        ProjectRow(library: library, project: p)
                        Rule()
                    }
                }
                .padding(.horizontal, 30).padding(.bottom, 24)
            }
        }
    }
    private var invitationBanner: some View {
        Button {
            library.section = .invitations
        } label: {
            HStack(spacing: 9) {
                Image(systemName: "tray.full")
                Text(
                    library.pending.count == 1
                        ? "One project invitation" : "\(library.pending.count) project invitations"
                )
                .fontWeight(.medium)
                Spacer()
                Text("Review").fontWeight(.semibold)
                Image(systemName: "chevron.right").font(.caption)
            }
            .foregroundStyle(Paint.accent).padding(.horizontal, 13).frame(height: 39)
            .background(Paint.selected, in: RoundedRectangle(cornerRadius: 9))
        }
        .buttonStyle(.plain).padding(.horizontal, 30)
    }
    @ViewBuilder private var inbox: some View {
        if library.pending.isEmpty {
            LibraryEmpty(
                symbol: "tray", title: "No invitations",
                bodyText: "Project owners can invite you using @\(library.username). New invitations appear here."
            ) { EmptyView() }
        } else {
            ScrollView {
                VStack(spacing: 0) {
                    Rule()
                    ForEach(library.pending) { p in
                        HStack(spacing: 12) {
                            UserBadge(name: p.owner, size: 38)
                            VStack(alignment: .leading, spacing: 5) {
                                Text(p.name).font(.system(size: 15, weight: .semibold)).lineLimit(1)
                                Text("@\(p.owner) invited you to edit").foregroundStyle(Paint.faint).lineLimit(1)
                            }
                            Spacer(minLength: 8)
                            Button("Decline") { library.respond(p, accept: false) }.buttonStyle(OutlineButton())
                            Button("Accept") { library.respond(p, accept: true) }.buttonStyle(MainButton())
                        }
                        .padding(.vertical, 18).disabled(library.busy)
                        Rule()
                    }
                    Text("Accepting adds the project to your list. You choose a local folder when you open it.")
                        .font(.callout)
                        .foregroundStyle(Paint.faint).frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.top, 20)
                }
                .padding(.horizontal, 30)
            }
        }
    }
    @ViewBuilder private var localList: some View {
        let recent = CosetApp.shared.recents
        if recent.isEmpty {
            LibraryEmpty(
                symbol: "folder", title: "Open a folder",
                bodyText: "Open an existing LaTeX paper or try the example. Local papers stay on this Mac."
            ) {
                Button("Open Local Folder…") { CosetApp.shared.openProject() }.buttonStyle(OutlineButton())
            }
        } else {
            ScrollView {
                LazyVStack(spacing: 0) {
                    Rule()
                    ForEach(recent, id: \.self) { path in
                        let url = URL(fileURLWithPath: path)
                        HStack(spacing: 12) {
                            Image(systemName: "folder").font(.system(size: 20)).foregroundStyle(Paint.accent)
                                .frame(width: 34)
                            VStack(alignment: .leading, spacing: 5) {
                                Text(library.project(at: url)?.name ?? url.lastPathComponent).fontWeight(.semibold)
                                    .lineLimit(1)
                                Text((path as NSString).abbreviatingWithTildeInPath).foregroundStyle(Paint.faint)
                                    .lineLimit(1).truncationMode(.middle)
                            }
                            Spacer()
                            Button("Open") { CosetApp.shared.open(url) }.buttonStyle(OutlineButton())
                        }
                        .padding(.vertical, 15)
                        Rule()
                    }
                }
                .padding(.horizontal, 30)
            }
        }
    }
}

struct ProjectRow: View {
    @ObservedObject var library: ProjectLibrary
    let project: WorkspaceProject
    @State private var hovered = false
    var body: some View {
        let saved = library.locations[project.id]?.url
        let date = Date(timeIntervalSince1970: Double(project.updated))
        let stamp =
            Calendar.current.isDateInToday(date)
            ? date.formatted(date: .omitted, time: .shortened)
            : date.formatted(.dateTime.month(.abbreviated).day().year())
        HStack(spacing: 10) {
            ZStack {
                RoundedRectangle(cornerRadius: 9).fill(saved == nil ? Paint.panel : Paint.selected)
                Image(systemName: saved == nil ? "doc.text" : "folder").font(.system(size: 17))
                    .foregroundStyle(saved == nil ? Paint.body : Paint.accent)
            }
            .frame(width: 38, height: 40)
            VStack(alignment: .leading, spacing: 5) {
                Text(project.name).lineLimit(1).font(.system(size: 14, weight: .semibold)).truncationMode(.middle)
                Text(
                    (project.owner == library.username ? "You" : "@" + project.owner) + "  ·  "
                        + (saved == nil ? "In Coset" : "On this Mac")
                )
                .font(.system(size: 12)).foregroundStyle(Paint.faint).lineLimit(1)
            }
            Spacer(minLength: 0)
            Text(stamp).foregroundStyle(Paint.faint).help(date.formatted())
                .font(.system(size: 12)).frame(width: 92, alignment: .leading).lineLimit(1).minimumScaleFactor(0.9)
            ToolButton("person.2", "People and invitations") { library.sheet = .people(project) }
            Button("Open") { library.open(project) }.buttonStyle(OutlineButton()).disabled(library.busy)
                .help(saved?.path ?? "Choose a working folder on this Mac")
        }
        .padding(.horizontal, 5).frame(height: 74).contentShape(Rectangle())
        .background(hovered ? Paint.hover : Color.clear, in: RoundedRectangle(cornerRadius: 8))
        .onHover { hovered = $0 }
        .onTapGesture(count: 2) { library.open(project) }
        .contextMenu {
            Button("Open") { library.open(project) }
            Button("People…") { library.sheet = .people(project) }
            if let saved {
                Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([saved]) }
            } else {
                Button("Use an Existing Empty Folder…") { library.open(project, chooseExisting: true) }
            }
        }
    }
}
struct LibraryEmpty<Actions: View>: View {
    let symbol: String, title: String, bodyText: String
    @ViewBuilder let actions: () -> Actions
    var body: some View {
        VStack(spacing: 11) {
            Image(systemName: symbol).font(.system(size: 29, weight: .regular)).foregroundStyle(Paint.accent)
                .frame(width: 67, height: 67).background(Paint.selected, in: Circle()).padding(.bottom, 5)
            Text(title).font(.system(size: 21, weight: .semibold, design: .serif))
            Text(bodyText).foregroundStyle(Paint.faint).multilineTextAlignment(.center).lineSpacing(3)
                .frame(maxWidth: 310)
            actions().padding(.top, 8)
        }
        .padding(.bottom, 50).frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
struct LibraryBanner: View {
    let text: String
    var warning = false
    var action = "Dismiss"
    var tap: () -> Void
    var body: some View {
        HStack {
            Image(systemName: warning ? "exclamationmark.triangle" : "checkmark.circle")
            Text(text).font(.callout).fixedSize(horizontal: false, vertical: true)
            Spacer()
            Button(action, action: tap).buttonStyle(.plain).fontWeight(.semibold)
        }
        .foregroundStyle(warning ? Paint.alert : Paint.accent)
        .padding(.horizontal, 13).padding(.vertical, 10)
        .background((warning ? Paint.alert : Paint.accent).opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
        .padding(.horizontal, 30).padding(.bottom, 12)
    }
}
struct UserBadge: View {
    let name: String
    var size: CGFloat = 31
    var body: some View {
        Text(String(name.prefix(1)).uppercased())
            .font(.system(size: size * 0.43, weight: .semibold, design: .serif)).foregroundStyle(Paint.accent)
            .frame(width: size, height: size).background(Paint.selected, in: Circle()).accessibilityHidden(true)
    }
}
