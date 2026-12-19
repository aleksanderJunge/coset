import AppKit
import PDFKit
import SwiftUI
import UniformTypeIdentifiers

@main
enum Application {
    #if COSET_NIGHTLY
        static let nightlyLabel = "Nightly " + (Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "")
    #endif
    static var testing: Bool {
        #if COSET_QA
            return CommandLine.arguments.contains("--integration")
        #else
            return false
        #endif
    }
    static func main() {
        signal(SIGPIPE, SIG_IGN)
        if CommandLine.arguments.dropFirst().first == "--store-activation-key" {
            do {
                try AccountStore.provision()
                print("Coset activation is ready in the login Keychain.")
                exit(0)
            } catch {
                fputs(error.localizedDescription + "\n", stderr)
                exit(1)
            }
        }
        let app = NSApplication.shared
        app.setActivationPolicy(testing ? .accessory : .regular)
        app.delegate = CosetApp.shared
        app.run()
    }
}

/// SwiftUI's multiline text field can handle Escape as a completion
/// command before onExitCommand sees it. Only intercept an unmodified
/// Escape in the actual comment or reply field. Vim, other inputs, sheets
/// and an active input method keep their own event handling.
private final class EditorWindow: NSWindow {
    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown, event.keyCode == 53,
            event.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty,
            attachedSheet == nil, let project = (windowController as? ProjectWindow)?.project,
            project.suggestionPanel != nil, let area = project.reviewInputArea, area.window === self,
            let field = firstResponder as? NSTextView, !(field is SourceView), field.window === self,
            !field.hasMarkedText(),
            area.convert(area.bounds, to: nil).intersects(field.convert(field.visibleRect, to: nil))
        {
            project.closeReview()
            return
        }
        super.sendEvent(event)
    }
}

final class ProjectWindow: NSWindowController, NSWindowDelegate {
    let project: Project
    init(_ p: Project) {
        project = p
        let size = NSScreen.main?.visibleFrame.size ?? CGSize(width: 1440, height: 900)
        let w = EditorWindow(
            contentRect: NSRect(
                x: 0, y: 0, width: min(1540, max(960, size.width - 78)),
                height: min(1040, max(610, size.height - 64))),
            styleMask: [.titled, .resizable, .closable, .miniaturizable, .fullSizeContentView], backing: .buffered,
            defer: false)
        super.init(window: w)
        #if COSET_NIGHTLY
            w.title = p.name + " — Coset " + Application.nightlyLabel
        #else
            w.title = p.name + " — Coset"
        #endif
        w.titleVisibility = .hidden
        w.titlebarAppearsTransparent = true
        w.isReleasedWhenClosed = false
        w.isMovableByWindowBackground = false
        w.tabbingMode = .disallowed
        w.delegate = self
        w.setFrameAutosaveName("Coset editor")
        p.window = w
        let host = NSHostingView(rootView: Workspace(p: p).frame(minWidth: 930, minHeight: 575))
        host.sizingOptions = [.minSize]
        host.safeAreaRegions = []
        w.contentView = host
        w.center()
        w.contentView?.needsLayout = true
        p.start()
    }
    required init?(coder: NSCoder) { fatalError("No storyboard") }
    func windowDidBecomeKey(_ notification: Notification) { project.git.refresh() }
    func windowWillClose(_ notification: Notification) {
        CosetApp.shared.close(project)
        CosetApp.shared.closed(self)
    }
}

final class CosetApp: NSObject, NSApplicationDelegate {
    static let shared = CosetApp()
    private(set) var windows = [ProjectWindow]()
    var current: Project? {
        if let window = NSApp.mainWindow, window == libraryWindow { return nil }
        return (NSApp.mainWindow?.windowController as? ProjectWindow)?.project ?? windows.last?.project
    }
    private var prepared = false
    private weak var vimMenuItem: NSMenuItem?
    @objc private func updateVimItem() { vimMenuItem?.state = VimSettings.shared.enabled ? .on : .off }
    private var quitting = false
    private(set) var libraryWindow: NSWindow?
    @MainActor func showProjects(_ section: LibrarySection? = nil) {
        let library = ProjectLibrary.shared
        if let section { library.section = section }
        library.start()
        if libraryWindow == nil {
            let win = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: 938, height: 604),
                styleMask: [.titled, .resizable, .closable, .miniaturizable, .fullSizeContentView],
                backing: .buffered, defer: false)
            win.title = "Coset — Projects"
            win.minSize = NSSize(width: 792, height: 530)
            win.titleVisibility = .hidden
            win.titlebarAppearsTransparent = true
            win.tabbingMode = .disallowed
            win.isReleasedWhenClosed = false
            win.isMovableByWindowBackground = true
            let host = NSHostingView(rootView: LibraryView(library: library))
            host.sizingOptions = []
            host.safeAreaRegions = []
            win.contentView = host
            win.center()
            win.setFrameAutosaveName("Coset project library")
            libraryWindow = win
        }
        if Application.testing {
            libraryWindow?.alphaValue = 0
            libraryWindow?.ignoresMouseEvents = true
            libraryWindow?.orderBack(nil)
        } else {
            libraryWindow?.makeKeyAndOrderFront(nil)
        }
    }
    func applicationDidBecomeActive(_ notification: Notification) {
        if prepared && !Application.testing {
            ProjectLibrary.shared.refresh()
            VimSettings.shared.reload()
        }
    }

    private var pendingOpen = [URL]()
    private var guideWindow: NSWindow?
    func showGuide() {
        if guideWindow == nil {
            let window = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: 725, height: 530),
                styleMask: [.titled, .resizable, .closable, .miniaturizable], backing: .buffered, defer: false)
            window.title = "Coset Guide"
            window.minSize = NSSize(width: 660, height: 475)
            window.isReleasedWhenClosed = false
            window.contentView = NSHostingView(rootView: Guide())
            window.center()
            guideWindow = window
        }
        guideWindow?.makeKeyAndOrderFront(nil)
    }
    private var backgroundMenu: Process?
    func showBackgroundMenu() {
        guard backgroundMenu?.isRunning != true else { return }
        let menu = Process()
        menu.executableURL = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/CosetStatus")
        if Application.testing { menu.arguments = ["--integration"] }
        menu.standardInput = FileHandle.nullDevice
        menu.standardOutput = FileHandle.nullDevice
        menu.standardError = FileHandle.nullDevice
        do {
            try menu.run()
            backgroundMenu = menu
        } catch { current?.issue = "Could not start the sync menu. " + error.localizedDescription }
    }
    var home: URL {
        if let custom = ProcessInfo.processInfo.environment["COSET_HOME"] { return URL(fileURLWithPath: custom) }
        return FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(
            "Library/Application Support/Coset", isDirectory: true)
    }
    var recents: [String] {
        (UserDefaults.standard.stringArray(forKey: "recent") ?? [])
            .filter { FileManager.default.fileExists(atPath: $0) }
    }
    func applicationDidFinishLaunching(_ notification: Notification) {
        installMenus()
        Updates.shared.canRestart = { [weak self] in
            guard let self else { return false }
            if ProjectLibrary.shared.busy || ProjectLibrary.shared.recovering {
                self.libraryWindow?.makeKeyAndOrderFront(nil)
                return false
            }
            if let p = self.windows.map(\.project)
                .first(where: {
                    $0.dirty || $0.exporting || $0.git.busy || $0.switchingBranch
                        || $0.editor?.hasMarkedText() == true
                        || !$0.syncError.isEmpty
                })
            {
                p.window?.makeKeyAndOrderFront(nil)
                p.notify("Finish saving or exporting before restarting Coset.")
                return false
            }
            return true
        }
        Updates.shared.start()
        NSWindow.allowsAutomaticWindowTabbing = false
        prepared = true
        if !pendingOpen.isEmpty {
            for url in pendingOpen { handleURL(url) }
        } else if let i = CommandLine.arguments.firstIndex(of: "--project"), i + 1 < CommandLine.arguments.count {
            handleURL(URL(fileURLWithPath: CommandLine.arguments[i + 1]))
        } else if CommandLine.arguments.contains("--example") {
            example()
        } else {
            showProjects()
        }
        // The local example can be explored without a Keychain prompt.
        if !windows.isEmpty && !CommandLine.arguments.contains("--example") { ProjectLibrary.shared.start() }
        if !Application.testing { NSApp.activate(ignoringOtherApps: true) }
        #if COSET_QA
            QA.start()
        #endif
    }
    func application(_ application: NSApplication, open urls: [URL]) {
        for url in urls {
            if prepared { handleURL(url) } else { pendingOpen.append(url) }
        }
    }
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag {
            showProjects()
        }
        return true
    }
    private let closing = DispatchGroup()
    func close(_ p: Project) {
        closing.enter()
        p.close { self.closing.leave() }
    }
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if let session = ProjectLibrary.shared.recoverySession, session.deferQuit() {
            if !Application.testing { libraryWindow?.makeKeyAndOrderFront(nil) }
            return .terminateCancel
        }
        quitting = true
        for w in windows { close(w.project) }
        closing.notify(queue: .main) { sender.reply(toApplicationShouldTerminate: true) }
        return .terminateLater
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
    @MainActor func closed(_ window: ProjectWindow) {
        windows.removeAll { $0 === window }
        if windows.isEmpty && !quitting && !Application.testing { showProjects() }
    }
    func example() {
        do {
            guard let example = Bundle.main.url(forResource: "Example", withExtension: nil) else {
                throw CosetError("The example is missing from this app bundle.")
            }
            let folder = home.appendingPathComponent("Examples/Cosets and Index")
            let fm = FileManager.default
            if !fm.fileExists(atPath: folder.path) {
                try fm.createDirectory(at: folder.deletingLastPathComponent(), withIntermediateDirectories: true)
                try fm.copyItem(at: example, to: folder)
            }
            open(folder)
        } catch { report(error) }
    }
    private func handleURL(_ url: URL) {
        guard url.isFileURL else { return }
        if (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true {
            open(url)
        } else {
            open(url.deletingLastPathComponent(), file: url.lastPathComponent)
        }
    }
    @discardableResult
    func open(_ folder: URL, file: String? = nil, remote: WorkspaceProject? = nil, access: FolderAccess? = nil)
        -> Project?
    {
        let dir = folder.standardizedFileURL.resolvingSymlinksInPath()
        guard dir.isFileURL, dir.path != "/",
            dir.path != FileManager.default.homeDirectoryForCurrentUser.standardizedFileURL.path
        else {
            report(CosetError("Choose a project folder."))
            return nil
        }
        if let existing = windows.first(where: { $0.project.root.path == dir.path }) {
            guard access == nil else { return nil }
            if !Application.testing {
                existing.showWindow(nil)
                if !ProjectLibrary.shared.recovering { libraryWindow?.orderOut(nil) }
            }
            if let file, let match = existing.project.byPath(file) { existing.project.select(match.id) }
            return existing.project
        }
        let entry = remote ?? ProjectLibrary.shared.project(at: dir)
        let p = Project(root: dir, initialFile: file, remote: entry, access: access)
        let controller = ProjectWindow(p)
        windows.append(controller)
        if !Application.testing {
            var list = recents.filter { $0 != dir.path }
            list.insert(dir.path, at: 0)
            UserDefaults.standard.set(Array(list.prefix(12)), forKey: "recent")
        }
        if windows.count > 1, let w = controller.window, let prev = windows.dropLast().last?.window {
            w.cascadeTopLeft(from: NSPoint(x: prev.frame.minX + 24, y: prev.frame.maxY - 24))
        }
        if Application.testing {
            controller.window?.alphaValue = 0
            controller.window?.ignoresMouseEvents = true
            controller.window?.orderBack(nil)
        } else {
            controller.showWindow(nil)
            controller.window?.makeKeyAndOrderFront(nil)
            if !ProjectLibrary.shared.recovering { libraryWindow?.orderOut(nil) }
        }
        return p
    }
    func report(_ e: Error) {
        let alert = NSAlert(error: e)
        alert.runModal()
    }
    func createFolder(title: String, name: String) throws -> URL? {
        let panel = NSSavePanel()
        panel.title = title
        panel.nameFieldStringValue = name
        panel.prompt = "Create"
        panel.canCreateDirectories = true
        panel.message = "Choose where to keep your working folder. Coset remembers this location for offline use."
        guard panel.runModal() == .OK, let url = panel.url else { return nil }
        guard !FileManager.default.fileExists(atPath: url.path) else {
            throw CosetError("Choose a new folder name. Existing folders are never replaced.")
        }
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
        return url
    }
    @MainActor @objc func newProject() {
        showProjects(.projects)
        ProjectLibrary.shared.requestNew()
    }
    @objc func newLocalPaper() {
        do {
            guard let folder = try createFolder(title: "New Local Paper", name: "Untitled Paper") else { return }
            let body = DirectoryClient.starter(name: folder.lastPathComponent)
            try body.write(to: folder.appendingPathComponent("main.tex"), atomically: true, encoding: .utf8)
            open(folder)
        } catch { report(error) }
    }
    @objc func openProject() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = true
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [.folder, .plainText, UTType(filenameExtension: "tex") ?? .data]
        panel.title = "Open Local Folder"
        panel.message =
            "Choose an existing project folder or its main .tex file. New local folders stay on this Mac."
        panel.prompt = "Open"
        if panel.runModal() == .OK, let url = panel.url { handleURL(url) }
    }
    func addFiles(_ p: Project) {
        guard !p.checkoutBlocked else {
            p.notify(p.syncError)
            return
        }
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.prompt = "Add Files"
        guard panel.runModal() == .OK, !p.checkoutBlocked else { return }
        do {
            for url in panel.urls {
                let name = url.lastPathComponent
                let asset = "pdf png jpg jpeg eps svg webp gif tif tiff otf ttf".split(separator: " ")
                    .contains(Substring(url.pathExtension.lowercased()))
                try p.validateName(name, source: !asset)
                let meta = try url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey, .isSymbolicLinkKey])
                guard meta.isRegularFile == true, meta.isSymbolicLink != true,
                    (meta.fileSize ?? 0) <= (asset ? 24 : 4) * 1024 * 1024
                else { throw CosetError("Check file type and size for " + name) }
                let dest = p.root.appendingPathComponent(name)
                try FileManager.default.copyItem(at: url, to: dest)
            }
            p.saveNow()
        } catch { report(error) }
    }
    func find(_ project: Project) {
        guard let editor = project.editor else { return }
        editor.window?.makeFirstResponder(editor)
        let menu = NSMenuItem()
        menu.tag = NSTextFinder.Action.showFindInterface.rawValue
        editor.performTextFinderAction(menu)
    }
    @MainActor @objc func menuAction(_ item: NSMenuItem) {
        guard let action = item.representedObject as? String else { return }
        switch action {
        case "new": newProject()
        case "open": openProject()
        case "library": showProjects(.projects)
        case "invitations": showProjects(.invitations)
        case "newLocal": newLocalPaper()
        case "settings" where current == nil:
            showProjects()
            if !ProjectLibrary.shared.recovering { ProjectLibrary.shared.sheet = .account }
        case "undo" where current == nil, "redo" where current == nil:
            if action == "undo" {
                NSApp.keyWindow?.firstResponder?.undoManager?.undo()
            } else {
                NSApp.keyWindow?.firstResponder?.undoManager?.redo()
            }
        case "guide": showGuide()
        case "updates": Updates.shared.check()
        case "vim": VimSettings.shared.activate(!VimSettings.shared.enabled)
        case "example": example()
        case "recent": if let path = item.toolTip { open(URL(fileURLWithPath: path)) }
        default:
            guard let p = current else { return }
            guard !p.switchingBranch else { return }
            if p.suggestionPanel != nil, let input = p.window?.firstResponder as? NSTextView,
                !(input is SourceView),
                ["comment", "bold", "emph", "math", "complete", "definition", "pdfDefinition", "uses", "referenceBack"]
                    .contains(action)
            {
                // Never send a formatting shortcut from a proposed edit to the live paper.
                p.notify("Focus the source to edit the live file")
                return
            }
            switch action {
            case "newFile":
                p.targetID = ""
                p.sheet = .newFile
            case "add": addFiles(p)
            case "finder": p.reveal()
            case "save": p.saveNow()
            case "history": p.showHistory(p.activeID)
            case "lineAuthors":
                p.showLineAuthors.toggle()
                if p.showLineAuthors && p.layout == .paper { p.layout = .split }
            case "inspectLine": p.editor?.authorRuler?.inspectCurrentLine()
            case "timeline": p.showProjectHistory()
            case "branches": p.showLiveBranches()
            case "export": p.export()
            case "share": p.sheet = .share
            case "settings": p.sheet = .settings
            case "undo", "redo":
                let responder = (NSApp.keyWindow ?? p.window)?.firstResponder
                if let source = responder as? SourceView, source.vim.enabled { source.vim.leaveFocus() }
                let manager = (responder as? SourceView)?.history ?? responder?.undoManager
                if action == "undo" { manager?.undo() } else { manager?.redo() }
            case "find": find(p)
            case "search": p.choosePane(.search)
            case "comment": p.editor?.toggleComment()
            case "suggest": p.setSuggesting(!p.suggesting)
            case "reviewComment": p.composeComment()
            case "suggestions": p.openSuggestions()
            case "nextSuggestion": p.stepReview(1)
            case "previousSuggestion": p.stepReview(-1)
            case "emph": p.editor?.wrap("emph")
            case "bold": p.editor?.wrap("textbf")
            case "math": p.editor?.wrap("$")
            case "complete": p.editor?.complete(nil)
            case "definition": p.references.definition()
            case "pdfDefinition": p.references.definitionInPDF()
            case "linkScrolling": p.reading.toggleLink()
            case "holdPDF": p.reading.toggleHold()
            case "uses": p.references.findUses()
            case "references": p.references.showReport()
            case "referenceBack": p.references.back()
            case "build": p.build(full: true)
            case "live": p.toggleLive()
            case "jump": p.jumpToPDF()
            case "log": p.sheet = .log
            case "increase":
                p.fontSize = min(26, p.fontSize + 1)
                p.defaults.set(p.fontSize, forKey: "editor.fontSize")
            case "decrease":
                p.fontSize = max(10, p.fontSize - 1)
                p.defaults.set(p.fontSize, forKey: "editor.fontSize")
            case "sidebar": p.sidebar.toggle()
            case "split": p.layout = .split
            case "source": p.layout = .source
            case "preview": p.layout = .paper
            case "git": p.choosePane(.git)
            case "print":
                if let doc = p.preview?.document {
                    doc.printOperation(for: .shared, scalingMode: .pageScaleToFit, autoRotate: true)?.run()
                }
            case "closeTab": if p.openIDs.count > 1 { p.closeTab(p.activeID) } else { p.window?.performClose(self) }
            default: break
            }
        }
    }
    func installMenus() {
        let bar = NSMenu()
        func menu(_ name: String) -> NSMenu {
            let item = NSMenuItem()
            let m = NSMenu(title: name)
            item.submenu = m
            bar.addItem(item)
            return m
        }
        func add(
            _ menu: NSMenu, _ title: String, _ action: String, _ key: String = "",
            _ mods: NSEvent.ModifierFlags = .command
        ) {
            let item = NSMenuItem(title: title, action: #selector(menuAction(_:)), keyEquivalent: key)
            item.target = self
            item.keyEquivalentModifierMask = mods
            item.representedObject = action
            menu.addItem(item)
        }
        func system(_ menu: NSMenu, _ title: String, _ action: String, _ key: String = "") {
            menu.addItem(withTitle: title, action: NSSelectorFromString(action), keyEquivalent: key)
        }
        let app = menu("Coset")
        system(app, "About Coset", "orderFrontStandardAboutPanel:")
        if Updates.shared.enabled { add(app, "Check for Updates…", "updates") }
        add(app, "Settings…", "settings", ",")
        app.addItem(.separator())
        system(app, "Hide Coset", "hide:", "h")
        system(app, "Show All", "unhideAllApplications:")
        app.addItem(.separator())
        system(app, "Quit Coset", "terminate:", "q")
        let file = menu("File")
        add(file, "New Project…", "new", "n", [.command, .shift])
        add(file, "New File…", "newFile", "n")
        add(file, "Show Projects", "library", "o")
        add(file, "Invitations", "invitations", "i", [.command, .option])
        file.addItem(.separator())
        add(file, "Open Local Folder…", "open", "o", [.command, .option])
        add(file, "New Local Paper…", "newLocal")
        let recent = NSMenuItem(title: "Open Recent", action: nil, keyEquivalent: "")
        let submenu = NSMenu(title: "Open Recent")
        submenu.delegate = self
        recent.submenu = submenu
        file.addItem(recent)
        add(file, "People and Sync…", "share", "s", [.command, .shift])
        add(file, "Add Files…", "add")
        add(file, "Show in Finder", "finder")
        file.addItem(.separator())
        add(file, "Close Tab", "closeTab", "w")
        system(file, "Close Window", "performClose:", "W")
        add(file, "Save", "save", "s")
        add(file, "Show History…", "history")
        add(file, "Project History…", "timeline", "h", [.command, .shift])
        add(file, "Live Branches…", "branches")
        add(file, "Export PDF…", "export", "e", [.command, .shift])
        add(file, "Print…", "print", "p")
        let edit = menu("Edit")
        add(edit, "Undo", "undo", "z")
        add(edit, "Redo", "redo", "z", [.command, .shift])
        edit.addItem(.separator())
        for (title, action, key) in [
            ("Cut", "cut:", "x"), ("Copy", "copy:", "c"), ("Paste", "paste:", "v"),
            ("Select All", "selectAll:", "a"),
        ] {
            system(edit, title, action, key)
        }
        edit.addItem(.separator())
        add(edit, "Find…", "find", "f")
        add(edit, "Find in Project…", "search", "f", [.command, .shift])
        add(edit, "Go to Definition", "definition", "j", [.control, .command])
        add(edit, "Show Definition in PDF", "pdfDefinition", "j", [.control, .option, .command])
        add(edit, "Find All References", "uses", "r", [.control, .command])
        add(edit, "Go Back", "referenceBack", "[")
        add(edit, "Complete", "complete", " ", [.control, .option])
        add(edit, "Comment Selection", "comment", "/")
        add(edit, "Toggle Suggesting", "suggest", "k", [.command, .shift])
        add(edit, "Add Comment…", "reviewComment", "k", [.command, .option])
        add(edit, "Bold", "bold", "b")
        add(edit, "Emphasis", "emph", "i")
        add(edit, "Inline Math", "math", "m", [.option, .command])
        edit.addItem(.separator())
        add(edit, "Vim Mode", "vim")
        vimMenuItem = edit.items.last
        updateVimItem()
        NotificationCenter.default.addObserver(
            self, selector: #selector(updateVimItem), name: VimSettings.changed, object: nil)
        let view = menu("View")
        view.delegate = self
        add(view, "Toggle Sidebar", "sidebar", "s", [.command, .option])
        add(view, "Source Only", "source", "1")
        add(view, "Source and PDF", "split", "2")
        add(view, "PDF Only", "preview", "3")
        add(view, "Link Scrolling", "linkScrolling", "l", [.control, .command])
        add(view, "Hold PDF", "holdPDF", "h", [.control, .command])
        add(view, "Source Control", "git", "g", [.control, .command])
        add(view, "Check References", "references")
        add(view, "Suggestions", "suggestions")
        add(view, "Next Suggestion or Comment", "nextSuggestion", "\u{f701}", [.control, .command])
        add(view, "Previous Suggestion or Comment", "previousSuggestion", "\u{f700}", [.control, .command])
        add(view, "Show Line Authors", "lineAuthors", "a", [.control, .command])
        add(view, "Inspect Line Changes…", "inspectLine", "i", [.control, .command])
        add(view, "Larger Text", "increase", "=")
        add(view, "Smaller Text", "decrease", "-")
        let build = menu("Typeset")
        add(build, "Typeset from Scratch", "build", "\r")
        add(build, "Toggle Live Typesetting", "live", "l", [.command, .option])
        add(build, "Jump to PDF", "jump", "j", [.command, .shift])
        add(build, "Show Build Log", "log", "l", [.command, .shift])
        let window = menu("Window")
        system(window, "Minimize", "performMiniaturize:", "m")
        system(window, "Zoom", "performZoom:")
        NSApp.windowsMenu = window
        let help = menu("Help")
        add(help, "Coset Guide", "guide", "?", [.command])
        add(help, "Open Example Paper", "example")
        NSApp.mainMenu = bar
    }
}
extension CosetApp: NSMenuDelegate {
    func menuNeedsUpdate(_ menu: NSMenu) {
        if let item = menu.items.first(where: { $0.representedObject as? String == "lineAuthors" }) {
            let link = menu.items.first { $0.representedObject as? String == "linkScrolling" }
            link?.state = current?.linkScrolling == true ? .on : .off
            let hold = menu.items.first { $0.representedObject as? String == "holdPDF" }
            hold?.title = current?.holdingPDF == true ? "Back to Writing" : "Hold PDF"
            item.title = current?.showLineAuthors == true ? "Hide Line Authors" : "Show Line Authors"
            let inspect = menu.items.first { $0.representedObject as? String == "inspectLine" }
            inspect?.isHidden = current?.showLineAuthors != true || current?.active?.isSource != true
            return
        }
        menu.removeAllItems()
        for path in recents {
            let item = NSMenuItem(
                title: (path as NSString).lastPathComponent, action: #selector(menuAction(_:)), keyEquivalent: "")
            item.representedObject = "recent"
            item.toolTip = path
            item.target = self
            menu.addItem(item)
        }
    }
}
