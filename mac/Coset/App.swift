import AppKit
import PDFKit
import SwiftUI
import UniformTypeIdentifiers

@main
enum Application {
    static var testing: Bool {
        #if COSET_QA
            return CommandLine.arguments.contains("--integration")
        #else
            return false
        #endif
    }
    static func main() {
        signal(SIGPIPE, SIG_IGN)
        if CommandLine.arguments.dropFirst().first == "--store-relay-key" {
            do {
                try RelayAccess.provision()
                print("Coset relay credential verified in the login Keychain.")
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

final class ProjectWindow: NSWindowController, NSWindowDelegate {
    let project: Project
    init(_ p: Project) {
        project = p
        let size = NSScreen.main?.visibleFrame.size ?? CGSize(width: 1440, height: 900)
        let w = NSWindow(
            contentRect: NSRect(
                x: 0, y: 0, width: min(1540, max(960, size.width - 78)),
                height: min(1040, max(610, size.height - 64))),
            styleMask: [.titled, .resizable, .closable, .miniaturizable, .fullSizeContentView], backing: .buffered,
            defer: false)
        super.init(window: w)
        w.title = p.name + " — Coset"
        w.titleVisibility = .hidden
        w.titlebarAppearsTransparent = true
        w.isReleasedWhenClosed = false
        w.isMovableByWindowBackground = false
        w.minSize = NSSize(width: 930, height: 575)
        w.tabbingMode = .disallowed
        w.delegate = self
        w.setFrameAutosaveName("Coset editor")
        p.window = w
        let host = NSHostingView(rootView: Workspace(p: p))
        host.sizingOptions = []
        host.safeAreaRegions = []
        w.contentView = host
        w.center()
        w.contentView?.needsLayout = true
        p.onOpenLocalCopy = { [weak self] code in
            guard let self else { return }
            CosetApp.shared.localGuest(self.project, code: code)
        }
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
        (NSApp.mainWindow?.windowController as? ProjectWindow)?.project ?? windows.last?.project
    }
    private var prepared = false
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
            if let p = self.windows.map(\.project)
                .first(where: {
                    $0.dirty || $0.exporting || $0.git.busy || $0.editor?.hasMarkedText() == true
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
        } else if let last = recents.first, !CommandLine.arguments.contains("--example") {
            open(URL(fileURLWithPath: last))
        } else {
            example()
        }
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
            if let last = recents.first { open(URL(fileURLWithPath: last)) } else { example() }
        }
        return true
    }
    private let closing = DispatchGroup()
    func close(_ p: Project) {
        closing.enter()
        p.close { self.closing.leave() }
    }
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        for w in windows { close(w.project) }
        closing.notify(queue: .main) { sender.reply(toApplicationShouldTerminate: true) }
        return .terminateLater
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
    func closed(_ window: ProjectWindow) { windows.removeAll { $0 === window } }
    func example() {
        do {
            guard let example = Bundle.main.url(forResource: "Example", withExtension: nil) else {
                throw CosetError("The example is missing from this app bundle.")
            }
            let folder = home.appendingPathComponent("Examples/The Shape of Sound")
            let fm = FileManager.default
            if !fm.fileExists(atPath: folder.path) {
                try fm.createDirectory(at: folder.deletingLastPathComponent(), withIntermediateDirectories: true)
                try fm.copyItem(at: example, to: folder)
            }
            open(folder)
        } catch { report(error) }
    }
    private func handleURL(_ url: URL) {
        if url.scheme == "coset" {
            joinCode(url.absoluteString)
            return
        }
        guard url.isFileURL else { return }
        if (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true {
            open(url)
        } else {
            open(url.deletingLastPathComponent(), file: url.lastPathComponent)
        }
    }
    @discardableResult
    func open(_ folder: URL, file: String? = nil, invite: String? = nil, alias: String? = nil) -> Project? {
        let dir = folder.standardizedFileURL.resolvingSymlinksInPath()
        guard dir.isFileURL, dir.path != "/", dir != FileManager.default.homeDirectoryForCurrentUser else {
            report(CosetError("Choose a project folder."))
            return nil
        }
        if let existing = windows.first(where: { $0.project.root == dir }) {
            existing.showWindow(nil)
            if let file, let match = existing.project.byPath(file) { existing.project.select(match.id) }
            return existing.project
        }
        let p = Project(root: dir, initialFile: file, join: invite, alias: alias)
        let controller = ProjectWindow(p)
        windows.append(controller)
        if alias == nil {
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
        panel.message = "Coset will create a new folder for the project."
        guard panel.runModal() == .OK, let url = panel.url else { return nil }
        guard !FileManager.default.fileExists(atPath: url.path) else {
            throw CosetError("Choose a new folder name. Existing folders are never replaced.")
        }
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
        return url
    }
    @objc func newProject() {
        do {
            guard let folder = try createFolder(title: "New Project", name: "Untitled Paper") else { return }
            let body = #"""
                \documentclass[11pt]{article}
                \usepackage{amsmath,graphicx}

                \title{Untitled Paper}
                \author{}
                \date{}

                \begin{document}
                \maketitle

                \section{Introduction}

                Write your first paragraph here.

                \end{document}

                """#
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
        panel.title = "Open Project"
        panel.message = "Choose a project folder or its main .tex file. Files stay on this Mac until you share."
        panel.prompt = "Open"
        if panel.runModal() == .OK, let url = panel.url { handleURL(url) }
    }
    func addFiles(_ p: Project) {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.prompt = "Add Files"
        guard panel.runModal() == .OK else { return }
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
    @objc func join() {
        let alert = NSAlert()
        alert.messageText = "Join a project"
        alert.informativeText = "Paste a Coset invite. Only join projects from people you trust."
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 390, height: 25))
        field.placeholderString = "coset://…"
        field.lineBreakMode = .byTruncatingMiddle
        alert.accessoryView = field
        alert.window.initialFirstResponder = field
        alert.addButton(withTitle: "Continue")
        alert.addButton(withTitle: "Cancel")
        if alert.runModal() == .alertFirstButtonReturn { joinCode(field.stringValue) }
    }
    func joinCode(_ code: String) {
        do {
            let trimmed = code.trimmingCharacters(in: .whitespacesAndNewlines)
            guard trimmed.hasPrefix("coset://v1/"), let encoded = trimmed.dropFirst(11).split(separator: "#").first
            else { throw CosetError("This is not a Coset invite.") }
            var payload = String(encoded).replacingOccurrences(of: "-", with: "+")
                .replacingOccurrences(of: "_", with: "/")
            while !payload.count.isMultiple(of: 4) { payload += "=" }
            guard let data = Data(base64Encoded: payload), let endpoint = String(data: data, encoding: .utf8),
                endpoint.hasPrefix("ws")
            else { throw CosetError("Check the invite.") }
            let confirm = NSAlert()
            confirm.messageText = "Connect to this project?"
            confirm.informativeText =
                "Server\n\(endpoint)\n\nYou’ll download a local copy. Edits to shared files sync with everyone who has the link."
            confirm.addButton(withTitle: "Choose Destination…")
            confirm.addButton(withTitle: "Cancel")
            guard confirm.runModal() == .alertFirstButtonReturn,
                let folder = try createFolder(title: "Save Shared Project", name: "Shared Paper")
            else { return }
            open(folder, invite: trimmed)
        } catch { report(error) }
    }
    func localGuest(_ p: Project, code: String) {
        do {
            let path = home.appendingPathComponent("Local Guests/\(p.name) · \(UUID().uuidString.prefix(5))")
            try FileManager.default.createDirectory(at: path, withIntermediateDirectories: true)
            let guest = open(path, invite: code, alias: "Local Guest")
            guest?.notify("Separate local replica · \(p.name)")
        } catch { report(error) }
    }
    func find(_ project: Project) {
        guard let editor = project.editor else { return }
        editor.window?.makeFirstResponder(editor)
        let menu = NSMenuItem()
        menu.tag = NSTextFinder.Action.showFindInterface.rawValue
        editor.performTextFinderAction(menu)
    }
    @objc func menuAction(_ item: NSMenuItem) {
        guard let action = item.representedObject as? String else { return }
        switch action {
        case "new": newProject()
        case "open": openProject()
        case "join": join()
        case "guide": showGuide()
        case "updates": Updates.shared.check()
        case "example": example()
        case "recent": if let path = item.toolTip { open(URL(fileURLWithPath: path)) }
        default:
            guard let p = current else { return }
            switch action {
            case "newFile":
                p.targetID = ""
                p.sheet = .newFile
            case "add": addFiles(p)
            case "finder": p.reveal()
            case "save": p.saveNow()
            case "export": p.export()
            case "share": p.sheet = .share
            case "settings": p.sheet = .settings
            case "undo", "redo":
                let responder = (NSApp.keyWindow ?? p.window)?.firstResponder
                let manager = (responder as? SourceView)?.history ?? responder?.undoManager
                if action == "undo" { manager?.undo() } else { manager?.redo() }
            case "find": find(p)
            case "search": p.choosePane(.search)
            case "comment": p.editor?.toggleComment()
            case "emph": p.editor?.wrap("emph")
            case "bold": p.editor?.wrap("textbf")
            case "math": p.editor?.wrap("$")
            case "complete": p.editor?.complete(nil)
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
        add(file, "Open Project…", "open", "o")
        let recent = NSMenuItem(title: "Open Recent", action: nil, keyEquivalent: "")
        let submenu = NSMenu(title: "Open Recent")
        submenu.delegate = self
        recent.submenu = submenu
        file.addItem(recent)
        add(file, "Join Project…", "join", "j", [.command, .option])
        add(file, "Share Project…", "share", "s", [.command, .shift])
        add(file, "Add Files…", "add")
        add(file, "Show in Finder", "finder")
        file.addItem(.separator())
        add(file, "Close Tab", "closeTab", "w")
        system(file, "Close Window", "performClose:", "W")
        add(file, "Save", "save", "s")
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
        add(edit, "Complete", "complete", " ", [.control, .option])
        add(edit, "Comment Selection", "comment", "/")
        add(edit, "Bold", "bold", "b")
        add(edit, "Emphasis", "emph", "i")
        add(edit, "Inline Math", "math", "m", [.option, .command])
        let view = menu("View")
        add(view, "Toggle Sidebar", "sidebar", "s", [.command, .option])
        add(view, "Source Only", "source", "1")
        add(view, "Source and PDF", "split", "2")
        add(view, "PDF Only", "preview", "3")
        add(view, "Source Control", "git", "g", [.control, .command])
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
