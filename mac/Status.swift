import AppKit
import Darwin

/// A small accessory process. It owns no project data, keys or network sockets.
/// It is started only if a writer explicitly enables background synchronization.
@main
final class CosetStatus: NSObject, NSApplicationDelegate, NSMenuDelegate {
    struct Project: Decodable {
        let pid: Int32
        let root: String
        let online: Bool
        let paused: Bool
        let attention: Bool
        var state: String {
            if attention { return "Needs attention" }
            if paused { return "Paused" }
            return online ? "Connected" : "Offline"
        }
        var folder: URL { URL(fileURLWithPath: root) }
    }
    static let home: URL = {
        if let location = ProcessInfo.processInfo.environment["COSET_HOME"] {
            return URL(fileURLWithPath: location)
        }
        return FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(
            "Library/Application Support/Coset")
    }()
    let helpers = URL(fileURLWithPath: CommandLine.arguments[0]).resolvingSymlinksInPath()
        .deletingLastPathComponent()
    var application: URL { helpers.deletingLastPathComponent().deletingLastPathComponent() }
    private var item: NSStatusItem!
    private var projects: [Project] = []
    private var noProjects = 0
    private var opened = false
    private var polling: Timer?
    private var menu = NSMenu()
    static func main() {
        let path = home.appendingPathComponent("Menu.lock").path
        let fd = Darwin.open(path, O_CREAT | O_RDWR | O_NOFOLLOW, 0o600)
        guard fd >= 0, flock(fd, LOCK_EX | LOCK_NB) == 0 else { return }
        defer { close(fd) }
        _ = fcntl(fd, F_SETFD, FD_CLOEXEC)
        let app = NSApplication.shared
        let owner = CosetStatus()
        app.setActivationPolicy(.accessory)
        app.delegate = owner
        withExtendedLifetime(owner) { app.run() }
    }
    func applicationDidFinishLaunching(_ notification: Notification) {
        item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        #if COSET_QA
            if CommandLine.arguments.contains("--integration") { item.isVisible = false }
        #endif
        if let image = NSImage(
            contentsOf: application.appendingPathComponent("Contents/Resources/MenuTemplate.png"))
        {
            image.size = NSSize(width: 22, height: 18)
            image.isTemplate = true
            item.button?.image = image
        } else {
            item.button?.title = "aH"
        }
        item.button?.setAccessibilityLabel("Coset background sync")
        menu.delegate = self
        item.menu = menu
        poll()
        #if COSET_QA
            if CommandLine.arguments.contains("--integration") {
                menuNeedsUpdate(menu)
                let titles = menu.items.map(\.title).joined(separator: "\n")
                try? titles.write(
                    to: Self.home.appendingPathComponent("Menu.check"), atomically: true, encoding: .utf8)
            }
        #endif
        let timer = Timer.scheduledTimer(withTimeInterval: 2.5, repeats: true) { [weak self] _ in self?.poll() }
        timer.tolerance = 0.5
        polling = timer
    }
    private func poll() {
        let folder = Self.home.appendingPathComponent("Projects")
        let children =
            (try? FileManager.default.contentsOfDirectory(
                at: folder, includingPropertiesForKeys: nil, options: .skipsHiddenFiles)) ?? []
        projects =
            children.compactMap { dir -> Project? in
                guard let data = try? Data(contentsOf: dir.appendingPathComponent("monitor.json")),
                    let p = try? JSONDecoder().decode(Project.self, from: data),
                    p.pid > 1, p.root.hasPrefix("/"), kill(p.pid, 0) == 0
                else { return nil }
                return p
            }
            .sorted { $0.root.localizedStandardCompare($1.root) == .orderedAscending }
        let n = projects.count
        noProjects = n == 0 ? noProjects + 1 : 0
        item.button?.toolTip =
            n == 1
            ? "Coset · \(projects[0].folder.lastPathComponent) · \(projects[0].state)"
            : "Coset · \(n) background projects"
        if noProjects >= 2 && !opened {
            NSStatusBar.system.removeStatusItem(item)
            NSApp.terminate(nil)
        }
    }
    func menuWillOpen(_ menu: NSMenu) { opened = true }
    func menuDidClose(_ menu: NSMenu) { opened = false }
    func menuNeedsUpdate(_ menu: NSMenu) {
        poll()
        menu.removeAllItems()
        func add(_ label: String, _ action: Selector? = nil, _ icon: String? = nil, _ project: Project? = nil) {
            let item = NSMenuItem(title: label, action: action, keyEquivalent: "")
            item.target = self
            if let icon { item.image = NSImage(systemSymbolName: icon, accessibilityDescription: nil) }
            item.representedObject = project
            menu.addItem(item)
        }
        add("Coset  ·  Background Sync")
        if projects.isEmpty { add("No projects running") }
        for p in projects {
            menu.addItem(.separator())
            let name = p.folder.lastPathComponent
            add(name + "  ·  " + p.state, #selector(openProject(_:)), "folder", p)
            menu.items.last?.toolTip = p.root
            add(p.paused ? "Resume Sync" : "Pause Sync", #selector(toggle(_:)), p.paused ? "play" : "pause", p)
            add("Stop Background Sync", #selector(disable(_:)), "stop.circle", p)
        }
        menu.addItem(.separator())
        add("Open Coset", #selector(openProject(_:)), "macwindow")
    }
    private func report(_ message: String) {
        let alert = NSAlert()
        alert.messageText = "Coset Sync"
        alert.informativeText = message
        NSApp.activate(ignoringOtherApps: true)
        alert.runModal()
    }
    @objc func openProject(_ sender: NSMenuItem) {
        let config = NSWorkspace.OpenConfiguration()
        let done: (NSRunningApplication?, Error?) -> Void = { [weak self] _, err in
            if let err { DispatchQueue.main.async { self?.report(err.localizedDescription) } }
        }
        if let p = sender.representedObject as? Project {
            NSWorkspace.shared.open(
                [p.folder], withApplicationAt: application, configuration: config, completionHandler: done)
        } else {
            NSWorkspace.shared.openApplication(at: application, configuration: config, completionHandler: done)
        }
    }
    @objc func toggle(_ sender: NSMenuItem) {
        guard let p = sender.representedObject as? Project else { return }
        send([p.paused ? "resume" : "pause", p.root])
    }
    @objc func disable(_ sender: NSMenuItem) {
        guard let p = sender.representedObject as? Project else { return }
        send(["background", p.root, "off"])
    }
    private func send(_ args: [String]) {
        let cmd = helpers.appendingPathComponent("coset")
        DispatchQueue.global(qos: .userInitiated)
            .async {
                let task = Process()
                let err = Pipe()
                task.executableURL = cmd
                task.arguments = args
                task.standardInput = FileHandle.nullDevice
                task.standardOutput = FileHandle.nullDevice
                task.standardError = err
                do {
                    try task.run()
                    let message = String(decoding: err.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
                    task.waitUntilExit()
                    if task.terminationStatus != 0 { DispatchQueue.main.async { self.report(message) } }
                } catch { DispatchQueue.main.async { self.report(error.localizedDescription) } }
                DispatchQueue.main.async { self.poll() }
            }
    }
}
