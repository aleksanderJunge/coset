import AppKit
import SwiftUI

struct Guide: View {
    private enum Section: String, CaseIterable {
        case start = "First project"
        case share = "Collaboration"
        case files = "Local files"
        case completion = "Completion"
        case references = "References"
        case latex = "Preview"
        case git = "Branches & Git"
        case vim = "Vim mode"
        case keys = "Shortcuts"
        case about = "About Coset"
        var icon: String {
            switch self {
            case .start: return "doc.text"
            case .share: return "person.2"
            case .files: return "folder"
            case .completion: return "character.cursor.ibeam"
            case .references: return "link"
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
                "Keep access to your account",
                "In Projects, open Account → Create Recovery File. Save the encrypted file outside your papers and keep the code separately, for example in a password manager. Anyone with both can use your account. Verify the file now or use Verify File later. You can verify offline."
            )
            block(
                "Move to another Mac",
                "Check for pending uploads before moving. Back up local files, unsent work, private drafts and Git history separately. On a Mac with no Coset account or activation in progress, choose Restore Account on the activation screen. Enter the file and code, confirm your username online, then open a project in a new empty folder. Other Macs stay signed in."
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
                "Click a coauthor’s initial to find their cursor. Cursor positions and selections are temporary. To keep syncing after quitting, enable background sync in People. The menu bar controls active folders."
            )
            block(
                "Suggest changes",
                "Choose Suggesting above the source or press ⇧⌘K. Edit normally, including with Vim. Your changes appear as you type. In Suggestions, deletions are crossed out and insertions are underlined in the writer’s color. Proposed hides these marks. Both show the proposed PDF. Use Original for the approved source and PDF."
            )
            block(
                "Discuss and review",
                "Click a coauthor’s change or Option-click your own. Reply, accept or reject. Select a passage and press ⌥⌘K to leave a comment. Open View → Suggestions and use ⌃⌘↓ or ⌃⌘↑ to step through discussions. Unread shows new activity from other writers. Escape keeps an unsent comment or reply in Drafts. In a local folder without an account, drafts last until you close the project."
            )
            block(
                "Ask a coauthor",
                "Type @username in a comment or reply, or choose a project member with the @ button. Everyone on the paper can read the message. Use the review filter Mentions of me to find requests addressed to you. Unread also tells you when someone reviews your work. The discussion names the reviewer and Line Authors credits the writer."
            )
            block(
                "When a passage changes",
                "Click the held count to compare overlapping suggestions. Reject one alternative to review the other. If a comment loses its passage, select the new words in the same file, click Reattach and check both quotations. You can reopen resolved comments from Closed."
            )
            block(
                "Choose what to share",
                "Suggestions sync as you type. Acceptance puts them in your local files and Git. Other editors still change the approved source directly. With pending changes, Export PDF lets you choose Original or Proposed. Neither PDF includes comments or review marks."
            )
            block(
                "Offline and removal",
                "Keep writing offline. Pending changes are saved on this Mac and awaiting confirmation from the server. Open People to check upload status. Removing a member stops future sync. Their existing copies remain on their Mac."
            )
        case .files:
            block(
                "Browse a whole project",
                "Choose File → Project History (⇧⌘H). Select a version and a source or figure. Use Compare with to see another version, or Save Folder Copy for a private copy. Shared versions appear in server order. The writing app records the author’s username. If another account uploaded the change, it can appear as via @username."
            )
            block(
                "See who wrote a line",
                "Choose View → Show Line Authors (⌃⌘A). Click a name or colored bar for the exact edit, or press ⌃⌘I at the caret. A +1 means you can choose between two contributors. The margin follows the text still on the line. Look in File History for deletions. Older edits can show an anonymous session. One writer can have several sessions."
            )
            block(
                "Name a draft",
                "Use Name Version for a milestone such as a submission. Choose the selected version or the current project. Shared names appear for all writers after sync. Use Named to find them."
            )
            block(
                "Find an earlier version of one file",
                "Choose File → Show History or click the clock above the editor. Previous revision shows what changed in an edit or group. Use Before and After to read the surrounding text. Expand a group to see each step, even when the file returned to the same text. Turn off Group edits to see every revision. Save Private Copy keeps the selected version in Recovered Files."
            )
            block(
                "Restore a passage",
                "Pick a version containing the passage and compare with Current file. Red lines would be removed and green lines added. Choose Result to preview just the checked changes. Restore Selection creates a new edit that syncs to coauthors. If the file changes while you read, choose Compare Again and review the new differences."
            )
            block(
                "Edit with other tools",
                "Coset normally imports outside edits automatically. If your other editor warns that the file has changed, compare or reload before saving. Coset can’t detect every outdated copy."
            )
            block(
                "Review an external save",
                "When a save appears to undo recent work, Coset keeps it private and puts the current version back on disk. Choose Compare Changes to apply just the edits you want, or Keep Current to leave the shared file alone. Reload in the other editor before continuing."
            )
            block(
                "Choose what to include",
                "Start with a dedicated folder. Put exclusions in .cosetignore before opening it. Dotfiles, .git, standard build folders and common LaTeX outputs stay local. Review the file list before sharing. Excluding a file later cannot erase its history."
            )
            block(
                "Recover a deleted file",
                "In Project History, choose a version with the file and select Restore File. A deleted file can return at its old path if that path is free. For a binary conflict, try Settings → Show Recovered Files. Keep independent backups."
            )
            block(
                "Keep folders independent",
                "Each writer needs a separate folder. Keep the same Git branch checked out. Avoid having another sync tool mirror the same working folder."
            )
        case .completion:
            block(
                "Complete a command",
                "Type a backslash and two letters. Use ↑ and ↓ to choose, then press Return or Tab or click a result. Escape closes the list. Shift–Return starts a plain line. For example, type \\fr and select \\frac. Tab takes you from the numerator to the denominator, then out of the fraction. Shift-Tab goes back inside it."
            )
            block(
                "Insert an environment",
                "On an empty line, type \\beg and press Return. Type pr and select proof in the example paper. Coset inserts both ends and puts the cursor in the body. Typing \\end{ offers the innermost open environment."
            )
            block(
                "Continue a list",
                "Complete \\begin{itemize or \\begin{enumerate on a blank line. Write the first item, then press Return to add another. Press Return on the empty last item to step past the matching end. Shift–Return keeps writing the current item. In a description, type the term in the brackets and press Return or Tab to write the body. Settings → Editor lets you turn list continuation off."
            )
            block(
                "Choose a project file",
                "Try \\input{cou or \\includegraphics[width=.4\\linewidth]{cos in the example paper. Search by folder or file name. Coset keeps any options and offers files that fit the command. The path starts at the project folder."
            )
            block(
                "Rename a pair",
                "Change proof to equation in \\begin{proof}. Coset also updates the matching \\end{proof} in this file. You can type the name, paste it or pick it from the list. This works in Vim Insert and in Suggesting. Editing the closing name by itself leaves the opening alone."
            )
            block(
                "Use commands from packages",
                "Coset reads definitions in the paper, its class and packages installed with MacTeX. For example, with \\usepackage{booktabs}, type \\topr to find \\toprule. The file and line show where Coset found the definition. A successful typeset helps find packages loaded by options. TeX can generate names that the editor cannot see."
            )
            block(
                "Choose when to see suggestions",
                "In Settings, turn off automatic command suggestions or linked names independently. Edit → Complete (⌃⌥Space) opens the list on demand. Reference and citation search still opens as you type."
            )
        case .references:
            block(
                "Find a result as you write",
                "Type \\ref{, \\eqref{ or \\cref{ and search by label, title or words from a statement. Try \\ref{lag to find Lagrange’s theorem in the example paper. You can also type a phrase like \\ref{Given an, even when the words span two lines in a theorem. This works offline with Live typesetting off."
            )
            block(
                "Find a citation",
                "Type \\cite{ and part of an author’s name, title, year or key. In the example paper, try \\cite{Abstract Algebra or \\cite{Judson. Press Tab to insert judson, or ⌃⌘J to inspect the .bib entry and ⌘[ to return. In \\citep[see][p. 7]{first,second}, only the current key changes."
            )
            block(
                "Choose a label",
                "Use ↑ and ↓, then press Return or Tab or click a result. In a list such as \\cref{first,second}, Coset replaces only the current key. Escape closes the list. Edit → Complete (⌃⌥Space) reopens it inside a reference."
            )
            block(
                "Name a new label",
                "After a heading, theorem or figure caption, type \\label{ and press Return to accept a suggested key. Coset checks for existing labels in the approved and proposed text. You can also type your own key."
            )
            block(
                "Check references and find every use",
                "View → Check References lists duplicate and unresolved keys in the linked source and bibliography files. Press ⌃⌘R on a label, reference, citation or BibTeX key to see its definitions and uses. Select a location to visit it, then press ⌘[ to return. The check reads literal keys. Typeset to verify keys generated by macros."
            )
            block(
                "Review related changes",
                "If a reference needs a definition from another suggestion, Coset warns you before accepting it. Choose Show in References to inspect the definition, or accept just the selected edit. Each suggestion stays a separate decision."
            )
            block(
                "Reference something without a label",
                "Choose a result marked + Add label… and press Tab. Check the suggested key or type your own, then press Return. Coset inserts the label and reference together, even across files. Undo from the file where you typed the reference. In Suggesting, both changes go to review."
            )
            block(
                "Check the statement",
                "Place the cursor on a reference and choose Edit → Go to Definition (⌃⌘J). If several definitions share a key, choose the one you want. Edit → Go Back (⌘[) returns you to the sentence. In Vim Normal mode, use Control-] and Control-T."
            )
            block(
                "Review a proposed label",
                "Suggestions and Proposed include visible changes. A label marked Proposed can be inserted while Suggesting. In direct editing, use ⌃⌘J to inspect it. Original shows only approved labels."
            )
            block(
                "Which files are included?",
                "Coset follows literal \\input and \\include paths from the current master. Citation search uses the .bib files linked by \\bibliography or \\addbibresource. It works before the first PDF. A macro that generates a filename or label may only resolve when TeX runs."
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
                "Work on separate drafts",
                "Click the branch beside the project title or choose File → Live Branches. New Branch starts from the current live version, including uncommitted edits. Everyone in the project can open it. Your coauthors stay on their branches until they switch."
            )
            block(
                "Switch in Coset",
                "With Git, Coset checks out the corresponding local branch, creating it from your current commit if needed. Then it loads the latest downloaded live files. Switching back to main restores your original Git branch with its live edits. You can also use live branches without Git."
            )
            block(
                "Keep a milestone",
                "Open View → Source Control. Use your existing repository or initialize one on main. Review the changes, select files, enter a message and commit locally. Make the first commit before switching Git branches."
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
                "Using other tools",
                "Save external edits before switching and reload the files afterward. Switching in Terminal pauses Coset until you return to the original checkout. Pulling, reverting or resetting that same branch can change the shared paper. For private experiments, use a worktree outside the project folder."
            )
            block(
                "Know what travels",
                "Coset syncs live drafts and supported working files. The .git directory, credentials, Git references and commit history stay on your Mac unless you explicitly use Git to share them. Live branches do not merge automatically."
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
                "Record a macro",
                "Type qa in Normal mode to record. Press q in Normal mode to stop. Use @a to play it, @@ to repeat or 3@a to play it three times. Use qA to append. In Suggesting mode the edits appear as suggestions. The keys you recorded stay in this editor."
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
                        "Complete|⌃⌥Space", "Go to definition|⌃⌘J", "Find all references|⌃⌘R", "Go back|⌘[",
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
