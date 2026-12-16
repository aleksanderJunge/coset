import AppKit

enum QA {
    static var dir: URL { CosetApp.shared.home.appendingPathComponent("Captures") }
    static func output(_ text: String) {
        print(text)
        fflush(stdout)
    }
    static func capture(_ w: NSWindow, _ name: String) {
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            guard let view = w.contentView, let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds)
            else { return }
            view.cacheDisplay(in: view.bounds, to: bitmap)
            if let data = bitmap.representation(using: .png, properties: [:]) {
                try data.write(to: dir.appendingPathComponent(name + ".png"))
                output("Captured " + name)
            }
        } catch { output(error.localizedDescription) }
    }
    static func start() {
        if CommandLine.arguments.contains("--stay") { return }
        if Application.testing {
            Task { @MainActor in
                do {
                    try await testLibrary()
                    output("PASS  Mac integration suite")
                } catch {
                    output("FAIL  " + error.localizedDescription)
                    await finish(1)
                }
                await finish(0)
            }
            return
        }
        guard let p = CosetApp.shared.current, let window = p.window else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 4) {
            output(
                "Opened \(p.files.map(\.path)), \(p.pageCount) pages, \(p.result?.duration ?? -1) ms. \(p.syncError) \(p.issue)"
            )
            if p.lastPDF == nil { output(String((p.result?.log ?? "").suffix(600))) }
            capture(window, "Workspace")
            NSApp.terminate(nil)
        }
    }
}

extension QA {
    @MainActor static func finish(_ code: Int32) async {
        for controller in CosetApp.shared.windows {
            if controller.project.sync.flag("background") {
                controller.project.sharing(["op": "background", "enabled": false])
            }
            await withCheckedContinuation { continuation in
                controller.project.close { continuation.resume() }
            }
        }
        exit(code)
    }
    static func require(_ condition: Bool, _ what: String) throws {
        if !condition { throw CosetError(what) }
    }
    @MainActor static func wait(_ message: String, timeout: Double = 10, until: @escaping () -> Bool) async throws {
        let start = Date()
        while !until() {
            if Date().timeIntervalSince(start) > timeout {
                let errors = CosetApp.shared.windows.map { "\($0.project.syncError) \($0.project.issue)" }
                throw CosetError("Timeout waiting for \(message) \(errors)")
            }
            try await Task.sleep(nanoseconds: 50_000_000)
        }
    }
    @MainActor static func logPosition(_ p: Project, _ label: String) {
        if let source = p.editor, let paper = p.preview {
            output(
                "\(label) source \(source.visibleRect) clip \(String(describing:source.enclosingScrollView?.contentView.bounds)) offset \(source.textContainerOrigin) PDF clip \(String(describing:paper.documentView?.enclosingScrollView?.contentView.bounds)) page \(p.page) zoom \(p.zoom)"
            )
        }
    }
    @MainActor static func testLibrary() async throws {
        let app = CosetApp.shared
        let library = ProjectLibrary.shared
        guard let w = app.libraryWindow, let key = readLine(), let keyB = readLine(),
            let example = Bundle.main.url(forResource: "Example", withExtension: nil)
        else {
            throw CosetError("Expected project selector and disposable activation.")
        }
        try await wait("selector startup") { library.loaded }
        try require(app.windows.isEmpty && !library.active, "Startup opened a project without being asked")
        try await Task.sleep(nanoseconds: 450_000_000)
        capture(w, "Activate")
        var staged = Account()
        staged.pendingKey = key
        library.account = staged
        try await Task.sleep(nanoseconds: 300_000_000)
        capture(w, "Ready")
        try await library.register(name: "@Noether", key: key)
        guard let a = library.client, !library.staged else { throw CosetError("Activation failed") }
        library.refresh()
        try await wait("first project list") { library.lastUpdate != nil }
        try await Task.sleep(nanoseconds: 350_000_000)
        capture(w, "Empty")
        var b = Account()
        b.pendingName = "hilbert"
        b.pendingKey = keyB
        let writer = DirectoryClient(try await DirectoryClient(b).register())
        let title = "The Shape of Sound"
        let body = try String(contentsOf: example.appendingPathComponent("main.tex"), encoding: .utf8)
        let paper = try await library.create(name: title, body: body)
        _ = try await library.create(name: "Symmetries of a finite group")
        try require(library.mine.count == 2 && library.locations.isEmpty, "Creation depended on local files")
        _ = try await a.invite("Hilbert", to: paper.id)
        _ = try await writer.respond(paper.id, accept: true)
        let access = try await writer.access(paper.id)
        let (other, _) = try await writer.create("An introduction to invariant theory")
        _ = try await writer.invite("noether", to: other)
        library.refresh()
        try await wait("inbox") { library.pending.count == 1 }
        library.section = .invitations
        try await Task.sleep(nanoseconds: 350_000_000)
        capture(w, "Invitations")
        library.respond(library.pending[0], accept: true)
        try await wait("accepted") { library.mine.count == 3 && library.pending.isEmpty && !library.busy }
        library.info = ""
        let path = app.home.appendingPathComponent(title)
        try FileManager.default.createDirectory(at: path, withIntermediateDirectories: true)
        let alice = try await library.attach(paper, to: path)
        try await wait("remote starter") {
            alice.synced && alice.byPath("main.tex") != nil && library.locations[paper.id]?.url != nil
        }
        try require(alice.displayName == "noether", "First window lost its username")
        let remaining = try FileManager.default.contentsOfDirectory(at: example, includingPropertiesForKeys: nil)
        for file in remaining where file.lastPathComponent != "main.tex" {
            try FileManager.default.copyItem(at: file, to: path.appendingPathComponent(file.lastPathComponent))
        }
        alice.saveNow()
        try await wait("full sample") { alice.files.count == 5 && alice.pageCount == 2 }
        library.refresh()
        try await wait("account refresh") { !library.refreshing }
        try await Task.sleep(nanoseconds: 350_000_000)
        capture(w, "Projects")
        let duplicate = app.open(path, remote: paper)
        try require(duplicate === alice && app.windows.count == 1, "Folder was opened twice")
        let restored = ProjectLibrary()
        restored.start()
        try await wait("restore account") { restored.active && restored.project(paper.id) != nil }
        try require(restored.locations[paper.id]?.url?.path == path.path, "Lost working folder after relaunch")
        output("PASS  Selector, activation, remote creation, invitations, folder choice, saved locations")
        try await runSuite(alice, access: access)
    }
    @MainActor static func runSuite(_ alice: Project, access: FolderAccess) async throws {
        try await wait("initial PDF") { alice.pageCount == 2 && alice.result?.pdf != nil && alice.editor != nil }
        guard let writer = alice.editor, let original = alice.window else { throw CosetError("Missing Mac view") }
        output("Primary PDF ready \(alice.result!.duration) ms")
        logPosition(alice, "First render")
        try require(alice.files.count == 5, "Project should include the graphic and bibliography")
        let head = writer.string
        try await Task.sleep(nanoseconds: 1_600_000_000)
        writer.replace((head as NSString).range(of: "distance between"), with: "gap between")
        try await wait("verified preview") {
            alice.result?.previewDuration != nil
                && (alice.preview?.document?.page(at: 0)?.string ?? "").contains("gap between")
        }
        output("PASS  Fast preview at \(alice.result?.previewDuration ?? -1) ms and regular verification")
        let undo = NSMenuItem()
        undo.representedObject = "undo"
        if alice.window?.firstResponder === writer {
            CosetApp.shared.menuAction(undo)
        } else {
            writer.history.undo()
        }
        try await wait("preview edit undo") { writer.string == head && alice.unsent == 0 }
        let loc = (writer.string as NSString).range(of: "Superposition")
        writer.setSelectedRange(loc)
        alice.cursorChanged(loc)
        alice.announce()
        try await wait("room start") { alice.synced }
        alice.sharing(["op": "background", "enabled": true])
        let check = CosetApp.shared.home.appendingPathComponent("Menu.check")
        try await wait("background menu") {
            guard let text = try? String(contentsOf: check, encoding: .utf8) else { return false }
            return text.contains("Stop Background Sync") && text.contains(alice.name) && text.contains("Pause Sync")
        }
        alice.sharing(["op": "background", "enabled": false])
        try await wait("disable background") { !alice.sync.flag("background") }
        output("PASS  Background menu launched with the correct folder and controls")
        let guest = CosetApp.shared.home.appendingPathComponent("Guest")
        try FileManager.default.createDirectory(at: guest, withIntermediateDirectories: true)
        guard let bob = CosetApp.shared.open(guest, remote: alice.remote, access: access) else {
            throw CosetError("Guest window did not open")
        }
        try await wait("second PDF and presence", timeout: 15) {
            bob.editor != nil && bob.pageCount == 2 && bob.synced && !bob.peers.isEmpty && alice.peers.count == 1
        }
        guard let guestEditor = bob.editor else { throw CosetError("No second editor") }
        try await wait("live selection") { guestEditor.remoteSelections.first?.1 == loc }
        try require(
            bob.peers.first?.name == "noether" && alice.peers.first?.name == "hilbert", "Mismatched cursor accounts"
        )
        output("PASS  Two native windows with registered names and a live selection")
        capture(original, "Original")
        logPosition(alice, "Prior to edit")
        let before = writer.visibleRect.origin
        let paperOffset = alice.preview?.documentView?.enclosingScrollView?.contentView.bounds.origin.y ?? 0
        let began = Date()
        guestEditor.replace((guestEditor.string as NSString).range(of: "Shape"), with: "Physics")
        try await wait("PDF with new title") {
            let reader = alice.preview?.document?.page(at: 0)?.string ?? ""
            return reader.contains("The Physics of Sound") && writer.string == guestEditor.string && bob.unsent == 0
        }
        output("PASS  Local guest edit to primary PDF in \(Int(Date().timeIntervalSince(began)*1000)) ms")
        logPosition(alice, "After remote edit")
        try require(abs(before.y - writer.visibleRect.minY) < 1.5, "Source scroll jumped after remote change.")
        let paperAfter = alice.preview?.documentView?.enclosingScrollView?.contentView.bounds.origin.y ?? 0
        try require(
            abs(paperOffset - paperAfter) < 1.5,
            "PDF scroll jumped after remote change: \(paperOffset) -> \(paperAfter)")
        try require(
            writer.selectedRange().location == loc.location + 2, "Local selection should track edits before it")
        try require(guestEditor.history.canUndo == true, "Undo history empty")
        writer.replace((writer.string as NSString).range(of: "Two pure tones"), with: "Two clear tones")
        try await wait("writer's edit") { guestEditor.string.contains("Two clear tones") }
        guestEditor.history.undo()
        try await wait("guest undo") {
            writer.string.contains("Shape of Sound") && writer.string.contains("Two clear tones")
        }
        guestEditor.history.redo()
        try await wait("guest redo") {
            writer.string.contains("Physics of Sound") && writer.string.contains("Two clear tones")
        }
        output("PASS  User-specific undo and redo preserved the other writer’s changes")
        let baseShape = alice.files.first { $0.path == "sections/analysis.tex" }!
        try alice.rename(baseShape.id, to: "sections/proof.tex")
        try await wait("rename") { bob.file(baseShape.id)?.path == "sections/proof.tex" }
        try await wait("failed typeset") {
            alice.result?.pdf == nil && alice.result?.problems.isEmpty == false && alice.lastPDF != nil
        }
        try alice.rename(baseShape.id, to: "sections/analysis.tex")
        try await wait("recovered build") { alice.result?.pdf != nil && !alice.building }
        output("PASS  Shared rename, last good PDF during error and live recovery")
        bob.sharing(["op": "pause"])
        try await wait("pause") { bob.paused }
        writer.replace((writer.string as NSString).range(of: "clear tones"), with: "high tones")
        guestEditor.replace((guestEditor.string as NSString).range(of: "room falls"), with: "room grows")
        try await wait("separate disk writes") {
            alice.unsent == 0 && bob.unsent == 0 && alice.synced && writer.string != guestEditor.string
        }
        try await Task.sleep(nanoseconds: 300_000_000)
        try require(
            !writer.string.contains("room grows") && !guestEditor.string.contains("high tones"),
            "Unexpected sync while paused")
        bob.sharing(["op": "resume"])
        try await wait("offline concurrent merge") {
            writer.string.contains("high tones") && writer.string.contains("room grows")
                && writer.string == guestEditor.string && bob.synced
        }
        try await wait("disk convergence") {
            let a = try? String(contentsOf: alice.root.appendingPathComponent("main.tex"), encoding: .utf8)
            let b = try? String(contentsOf: bob.root.appendingPathComponent("main.tex"), encoding: .utf8)
            return a == writer.string && b == a
        }
        output("PASS  Independent offline native edits, live reconciliation and file convergence")
        try bob.makeFile("sections/scratch.tex", text: "A new section.")
        try await wait("new file") { alice.byPath("sections/scratch.tex") != nil }
        try bob.remove(bob.activeID)
        try await wait("delete") { alice.byPath("sections/scratch.tex") == nil }
        try await wait("settled PDF") { alice.pageCount == 2 && alice.result?.pdf != nil && !alice.building }
        logPosition(alice, "Final")
        output("PASS  New source, deletion, and project navigation")
        try alice.makeFile("notes/testing.txt", text: "A few words 🌿")
        let scratch = alice.activeID
        try await wait("new note") { bob.file(scratch) != nil }
        writer.replace((writer.string as NSString).range(of: "few"), with: "small")
        try await wait("note edit") { bob.sources[scratch] == "A small words 🌿" }
        writer.setSelectedRange((writer.string as NSString).range(of: "words"))
        alice.select(alice.masterID)
        bob.select(scratch)
        guestEditor.replace(NSRange(location: 0, length: 0), with: "Prefix. ")
        try await wait("hidden note edit") { alice.sources[scratch] == "Prefix. A small words 🌿" }
        alice.select(scratch)
        try require(
            (writer.string as NSString).substring(with: writer.selectedRange()) == "words",
            "Lost an inactive tab selection")
        try require(writer.history.canUndo, "Tab switch cleared the writer's undo history")
        writer.history.undo()
        try await wait("undo across tabs") {
            guestEditor.string == "Prefix. A few words 🌿" && writer.string == guestEditor.string
        }
        output("PASS  Per-tab undo and stable selection through an intervening coauthor edit")
        try alice.remove(scratch)
        try await wait("delete note") { bob.file(scratch) == nil }
        alice.select(alice.masterID)
        writer.replace(NSRange(location: 0, length: 0), with: "% saved before quitting\n")
        await withCheckedContinuation { continuation in
            alice.close { continuation.resume() }
        }
        let disk = try String(contentsOf: alice.root.appendingPathComponent("main.tex"), encoding: .utf8)
        try require(disk == writer.string, "Closing immediately lost the final edit")
        try require(
            !FileManager.default.fileExists(atPath: alice.typesetter.folder.path),
            "Build cache remained after close")
        output("PASS  Closing immediately flushes the last keystroke and removes temporary build files")
    }
}
