import AppKit
import SwiftUI

struct Guide: View {
    private enum Section: String, CaseIterable {
        case start = "First project"
        case share = "Collaboration"
        case files = "Local files"
        case latex = "Preview"
        case git = "Git"
        case keys = "Shortcuts"
        case about = "About Coset"
        var icon: String {
            switch self {
            case .start: return "doc.text"
            case .share: return "person.2"
            case .files: return "folder"
            case .latex: return "doc.richtext"
            case .git: return "arrow.triangle.branch"
            case .keys: return "command"
            case .about: return "info.circle"
            }
        }
    }
    @State private var section: Section = .start
    var body: some View {
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 7) {
                    Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 44, height: 44)
                    Text("Coset").font(.system(size: 23, weight: .semibold, design: .serif))
                }
                .padding(.bottom, 19)
                ForEach(Section.allCases, id: \.self) { s in
                    Button {
                        section = s
                    } label: {
                        HStack(spacing: 8) {
                            Image(systemName: s.icon).frame(width: 19)
                            Text(s.rawValue)
                            Spacer()
                        }
                        .frame(height: 28).foregroundStyle(section == s ? Paint.accent : Paint.ink)
                    }
                    .buttonStyle(HoverButton(selected: section == s))
                }
                Spacer()
            }
            .padding(16).frame(width: 194).background(Paint.panel)
            Rule(vertical: true)
            ScrollView {
                VStack(alignment: .leading, spacing: 21) {
                    Text(section.rawValue).font(.system(size: 24, weight: .semibold))
                    content
                }
                .frame(maxWidth: .infinity, alignment: .leading).padding(28)
            }
            .id(section)
        }
        .background(Paint.paper)
        .foregroundStyle(Paint.ink)
        .tint(Paint.accent)
        .font(.system(size: 13))
        .frame(minWidth: 660, minHeight: 455)
    }

    private func block(_ title: String, _ text: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.system(size: 14, weight: .semibold))
            Text(text).font(.system(size: 13.5)).foregroundStyle(Paint.faint).lineSpacing(3.2)
                .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
        }
    }
    @ViewBuilder private var content: some View {
        switch section {
        case .start:
            block(
                "Write in a folder",
                "Open a paper’s folder or its main .tex file. Your changes are saved automatically. Use the arrow beside Typeset to choose the main document when a project has several."
            )
            block(
                "Try two writers on one Mac",
                "Open the example paper. Choose Share, This Mac, then Create Invite. Click Open a Second Local Copy. Edit the abstract in one window and watch the other window’s text and PDF change."
            )
            block(
                "Try going offline",
                "Open Share in the second window and click Pause. Make a change in each window, then click Resume. The service merges the edits and updates both folders."
            )
            Button("Open Example Paper") { CosetApp.shared.example() }.buttonStyle(MainButton())
        case .share:
            block(
                "Choose where to connect",
                "This Mac makes a private local test. Nearby hosts a session on your network while your Mac is awake. Server connects to a persistent relay. The default host requires an owner key to create a project. You can also supply your own WebSocket address. Enable nearby connections with a server to use both routes."
            )
            block(
                "Invite a coauthor",
                "Share the invite privately. Your coauthor can paste it into File → Join Project and choose a new folder. The link grants editing access to supported files, future additions and recorded history. Share only with people you trust."
            )
            block(
                "Follow an edit",
                "Click a coauthor’s initials to find their cursor. Names and selections are temporary. To keep syncing after quitting, enable background sync in Share. The aH menu in the menu bar controls active folders."
            )
            block(
                "Leave a session",
                "Disconnect keeps your local files. Other copies and server history remain. To limit future access, start a new session with a fresh invite."
            )
        case .files:
            block(
                "Edit with other tools",
                "Coset watches supported sources and figures. It applies outside edits to the version last written to disk, then merges concurrent changes. Wait for the save indicator before switching tools."
            )
            block(
                "Choose what to include",
                "Start with a dedicated folder. Put exclusions in .cosetignore before opening it. Dotfiles, .git, standard build folders and common LaTeX outputs stay local. Review the file list before sharing. Excluding a file later cannot erase its history."
            )
            block(
                "Recover a version",
                "When a shared deletion removes a file or binary edits collide, Coset keeps recoverable copies locally. Use Settings → Show Recovered Files. Make a separate backup of important work."
            )
            block(
                "Keep folders independent",
                "Each writer needs a separate folder. Keep the same Git branch checked out. Avoid having another sync tool mirror the same working folder."
            )
        case .latex:
            block(
                "Typeset on this Mac",
                "Install MacTeX for pdfLaTeX, BibTeX and SyncTeX. Coset builds a temporary copy. Your .tex and .bib files stay editable when the compiler is unavailable."
            )
            block(
                "Read while you write",
                "Live preview reuses temporary build files. On compatible papers a precompiled preamble speeds up body edits. Coset checks it against a regular build. Export PDF runs a clean build for the selected version."
            )
            block(
                "Jump both ways",
                "Command-click a source line or a spot in the PDF. If a build fails, the last successful page stays visible. Click the error to go to its source, or open the build log to see compiler output."
            )
            block(
                "Compiler limits",
                "This version supports pdfLaTeX and classic BibTeX. Shell escape, project scripts and access to arbitrary outside files are disabled. Keep packages and assets inside the project or the MacTeX installation."
            )
        case .git:
            block(
                "Keep a milestone",
                "Open the branch icon in the sidebar. Use your existing repository or choose Initialize Repository. Review the changes, select files, enter a message and commit locally."
            )
            block(
                "Respect the staging area",
                "If another tool staged changes, the review shows the staged versions. Newer working changes remain for later. Coset won’t commit, push or pull automatically."
            )
            block(
                "Work with a remote",
                "Configure a Git remote and credentials with your usual tool. Push sends local commits to that remote. Pull requires a clean working tree and fast-forwards only. The resulting edits enter the shared draft."
            )
            block(
                "Know what travels",
                "The live session transfers supported working files. The .git directory, credentials, branches and commit history stay on your Mac unless you explicitly use Git to share them."
            )
        case .keys:
            Grid(alignment: .leading, horizontalSpacing: 35, verticalSpacing: 11) {
                ForEach(
                    [
                        "Open project|⌘O", "New project|⇧⌘N", "New file|⌘N", "Join|⌥⌘J", "Share|⇧⌘S", "Save now|⌘S",
                        "Find in project|⇧⌘F", "Toggle comment|⌘/", "Typeset from scratch|⌘↩", "Jump to PDF|⇧⌘J",
                        "Build log|⇧⌘L", "Export PDF|⇧⌘E", "Source, split, PDF|⌘1, ⌘2, ⌘3",
                    ], id: \.self
                ) { entry in
                    let pair = entry.components(separatedBy: "|")
                    GridRow {
                        Text(pair[0])
                        Text(pair[1]).font(.system(size: 13, weight: .medium, design: .monospaced))
                            .foregroundStyle(Paint.accent)
                    }
                }
            }
        case .about:
            Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 100, height: 100)
            block(
                "A shared stroke",
                "In group theory, aH is the left coset obtained by multiplying each element of H by a on the left. The curve of the italic a continues into the crossbar of H."
            )
            block(
                "Built for a shared draft",
                "The native editor and the independent background service each have a local Automerge replica. They exchange edits even when your Mac has no connection to a server."
            )
            Button("Open Third-Party Notices") {
                if let path = Bundle.main.url(forResource: "ThirdParty", withExtension: "txt") {
                    NSWorkspace.shared.open(path)
                }
            }
            .buttonStyle(OutlineButton())
        }
    }
}
