import AppKit
import SwiftUI

struct Guide: View {
    private enum Section: String, CaseIterable {
        case start = "First project"
        case share = "Collaboration"
        case files = "Local files"
        case latex = "Preview"
        case git = "Git"
        case vim = "Vim mode"
        case keys = "Shortcuts"
        case about = "About Coset"
        var icon: String {
            switch self {
            case .start: return "doc.text"
            case .share: return "person.2"
            case .files: return "folder"
            case .latex: return "doc.richtext"
            case .git: return "arrow.triangle.branch"
            case .vim: return "keyboard"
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
                "Activate on this Mac",
                "Enter a one-time activation key and choose a username. Your account is saved to this Mac’s login Keychain. Only the server operator can issue keys. The service deletes each key when registration succeeds."
            )
            block(
                "Create a project",
                "Open Projects (⌘O), click New Project and give your paper a name. The new project includes main.tex. Pick a working folder now or click Open later. Coset remembers your choice."
            )
            block(
                "Use an existing folder",
                "On This Mac shows recent local folders. Opening a local folder keeps it local. To share work, create a Coset project, then add your files to its working folder."
            )
            Button("Show Projects") { CosetApp.shared.showProjects(.projects) }.buttonStyle(MainButton())
            Button("Open Example Paper") { CosetApp.shared.example() }.buttonStyle(OutlineButton())
        case .share:
            block(
                "Invite by username",
                "Open People from a project or from its row in Projects. The owner can invite activated members by username. They see the invitation in Coset and can accept or decline."
            )
            block(
                "Accept an invitation",
                "Open Invitations, click Accept, then open the project from Projects. Each writer chooses a separate folder. Members can edit all supported files and see the shared history."
            )
            block(
                "Follow a coauthor",
                "Click a coauthor’s initial to find their cursor. Names and selections are temporary. To keep syncing after quitting, enable background sync in People. The menu bar controls active folders."
            )
            block(
                "Offline and removal",
                "Keep writing offline. Coset rejoins the same service when your connection returns. Removing a member stops future sync. Files and history already on their Mac remain there."
            )
        case .files:
            block(
                "Edit with other tools",
                "Coset merges outside edits with concurrent changes using the last version it wrote to disk. When another editor warns that a file has changed, compare or reload it before saving. Saving a stale buffer can undo newer edits."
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
        case .vim:
            block(
                "Start writing",
                "Choose Edit → Vim Mode. Press i to type and Escape to return to Normal mode. Use v for a selection or V for whole lines. The status bar shows your mode and pending keys."
            )
            block(
                "Edit a proof",
                "Use ciw to replace a word or ci{ to change the contents of braces. Type / followed by text and Return to search. Press n or N to move through matches. Use u to undo your own edits and Control-R to redo."
            )
            block(
                "Find the other end",
                "Hover over \\begin{proof} or move the caret onto it to highlight both commands. This also works with Vim off. In Normal mode, press % to jump between the two ends. Use vie to select the contents or vae to include the commands."
            )
            block(
                "Surround a passage",
                "Type ysiw) to put parentheses around a word. Use cs)] to change them to brackets and ds] to remove them. Select lines with V, press S then l, type proof and press Return to wrap them in a proof environment. Use dsl to unwrap it."
            )
            block(
                "Return to a line",
                "Press ma to set a mark, 'a to jump to that line and `a to return to the exact character. Use mA for a mark you can visit from another file in the project. Type :marks to see your personal list."
            )
            block(
                "Scroll through a proof",
                "Control-D and Control-U move half a page. Press either key again to continue or reverse the scroll. Coset follows Reduce Motion in macOS. Use :set nosmoothscroll to turn animation off for this editor."
            )
            block(
                "Save and typeset",
                "Coset keeps saving automatically. Type :w to save now, :build to typeset from scratch or :q to close the paper."
            )
            block(
                "Use your own mappings",
                "In Settings → Configure Vim, add a file or create ~/.config/coset/vimrc. Each file has its own switch. Try set relativenumber or inoremap jk <Esc>. Click Reload after editing elsewhere. Coset reads supported settings and key mappings and skips Vimscript and plugins."
            )
        case .keys:
            Grid(alignment: .leading, horizontalSpacing: 35, verticalSpacing: 11) {
                ForEach(
                    [
                        "Open project|⌘O", "New project|⇧⌘N", "New file|⌘N", "Invitations|⌥⌘I", "People|⇧⌘S",
                        "Save now|⌘S",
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
