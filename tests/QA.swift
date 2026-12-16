import AppKit
import PDFKit
import SwiftUI

enum QA {
    static var dir: URL { CosetApp.shared.home.appendingPathComponent("Captures") }
    static func output(_ text: String) {
        print(text)
        fflush(stdout)
    }
    static func capture(_ w: NSWindow, _ name: String) {
        if let view = w.contentView { capture(view, in: view.bounds, name) }
    }
    static func capture(_ view: NSView, in area: NSRect, _ name: String) {
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            guard let bitmap = view.bitmapImageRepForCachingDisplay(in: area) else { return }
            view.cacheDisplay(in: area, to: bitmap)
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
        try await checkPaperStack()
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
        let title = "Cosets and index"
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
        writer.replace((head as NSString).range(of: "a positive integer"), with: "a natural number")
        try await wait("verified preview") {
            alice.result?.previewDuration != nil
                && (alice.preview?.document?.page(at: 0)?.string ?? "").contains("a natural number")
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
        let loc = (writer.string as NSString).range(of: "Cosets of a subgroup")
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
        guestEditor.replace((guestEditor.string as NSString).range(of: "index"), with: "partitions")
        try await wait("PDF with new title") {
            let reader = alice.preview?.document?.page(at: 0)?.string ?? ""
            return reader.contains("Cosets and partitions") && writer.string == guestEditor.string
                && bob.unsent == 0
        }
        output("PASS  Local guest edit to primary PDF in \(Int(Date().timeIntervalSince(began)*1000)) ms")
        logPosition(alice, "After remote edit")
        try require(abs(before.y - writer.visibleRect.minY) < 1.5, "Source scroll jumped after remote change.")
        let paperAfter = alice.preview?.documentView?.enclosingScrollView?.contentView.bounds.origin.y ?? 0
        try require(
            abs(paperOffset - paperAfter) < 1.5,
            "PDF scroll jumped after remote change: \(paperOffset) -> \(paperAfter)")
        try require(
            writer.selectedRange() == (writer.string as NSString).range(of: "Cosets of a subgroup"),
            "Local selection should track edits before it")
        try require(guestEditor.history.canUndo == true, "Undo history empty")
        writer.replace((writer.string as NSString).range(of: "the residue classes"), with: "the congruence classes")
        try await wait("writer's edit") { guestEditor.string.contains("the congruence classes") }
        guestEditor.history.undo()
        try await wait("guest undo") {
            writer.string.contains("Cosets and index") && writer.string.contains("the congruence classes")
        }
        guestEditor.history.redo()
        try await wait("guest redo") {
            writer.string.contains("Cosets and partitions") && writer.string.contains("the congruence classes")
        }
        output("PASS  User-specific undo and redo preserved the other writer’s changes")
        let counting = alice.files.first { $0.path == "sections/counting.tex" }!
        try alice.rename(counting.id, to: "sections/proof.tex")
        try await wait("rename") { bob.file(counting.id)?.path == "sections/proof.tex" }
        try await wait("failed typeset") {
            alice.result?.pdf == nil && alice.result?.problems.isEmpty == false && alice.lastPDF != nil
        }
        try alice.rename(counting.id, to: "sections/counting.tex")
        try await wait("recovered build") { alice.result?.pdf != nil && !alice.building }
        output("PASS  Shared rename, last good PDF during error and live recovery")
        bob.sharing(["op": "pause"])
        try await wait("pause") { bob.paused }
        writer.replace(
            (writer.string as NSString).range(of: "congruence classes"), with: "congruence classes of integers")
        guestEditor.replace((guestEditor.string as NSString).range(of: "same coset"), with: "same left coset")
        try await wait("separate disk writes") {
            alice.unsent == 0 && bob.unsent == 0 && alice.synced && writer.string != guestEditor.string
        }
        try await Task.sleep(nanoseconds: 300_000_000)
        try require(
            !writer.string.contains("same left coset")
                && !guestEditor.string.contains("congruence classes of integers"),
            "Unexpected sync while paused")
        bob.sharing(["op": "resume"])
        try await wait("offline concurrent merge") {
            writer.string.contains("congruence classes of integers") && writer.string.contains("same left coset")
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
        guard let stack = alice.preview?.superview as? PaperStack else {
            throw CosetError("Missing live preview stack")
        }
        try require(stack.readySwaps > 0 && stack.fallbackSwaps == 0, "Live PDF swaps bypassed rendering")
        output("PASS  \(stack.readySwaps) real PDF replacements after visible tiles finished rendering")
        try await checkVim(alice, bob, writer, guestEditor)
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
        try await checkUpgrade(alice, bob, disk)
    }
}

extension QA {
    @MainActor static func checkVim(_ alice: Project, _ bob: Project, _ writer: SourceView, _ guest: SourceView)
        async throws
    {
        let settings = VimSettings.shared
        for file in settings.files { settings.remove(file) }
        settings.activate(false)
        let fixture = CosetApp.shared.home.appendingPathComponent("My writing.vim")
        try """
        set relativenumber number shiftwidth=4 ignorecase smartcase
        let mapleader = " "
        inoremap jk <Esc>
        nnoremap <leader>j 2j
        nnoremap Q :w<CR>
        call SurroundRegister('g', 'xx', "\\\\emph{\\r}")
        call SurroundRegister('g', 'zz', "\\\\begin{\\1Environment \\1}\\r\\\\end{\\1\\1}")
        """
        .write(to: fixture, atomically: true, encoding: .utf8)
        defer {
            settings.activate(false)
            for file in settings.files { settings.remove(file) }
        }
        let menu = NSMenuItem()
        menu.representedObject = "vim"
        func send(_ token: String) {
            let code =
                ["<Esc>": 53, "<CR>": 36, "<BS>": 51, "<Tab>": 48, "<Left>": 123, "<Right>": 124][token] ?? 0
            let flags: NSEvent.ModifierFlags = token.hasPrefix("<C-") ? .control : []
            let ch = flags.contains(.control) ? String(token.dropFirst(3).first!) : token
            let event = NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: flags,
                timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: writer.window?.windowNumber ?? 0, context: nil, characters: ch,
                charactersIgnoringModifiers: ch, isARepeat: false, keyCode: UInt16(code))!
            writer.keyDown(with: event)
        }
        func press(_ input: String) {
            for key in VimConfig.tokens(input, leader: " ")! { send(key) }
        }
        func sel() -> String { (writer.string as NSString).substring(with: writer.selectedRange()) }
        func check(_ actual: String, _ expected: String, _ step: String) throws {
            try require(
                actual == expected,
                "Vim \(step) got \(String(reflecting:actual)) expected \(String(reflecting:expected))")
        }
        func content(_ value: String) {
            writer.replace(
                NSRange(location: 0, length: writer.string.utf16.count), with: value,
                select: NSRange(location: 0, length: 0))
        }
        content("alpha beta gamma\nβγ 🌿\n\\emph{third line}\n")
        try await wait("Vim scratch sync") { guest.string == writer.string && alice.unsent == 0 }
        settings.add([fixture])
        CosetApp.shared.menuAction(menu)
        try require(
            settings.enabled && writer.vim.enabled && guest.vim.enabled, "Vim activation did not reach both windows"
        )
        try require(settings.issues.isEmpty && writer.vim.options.relativeNumber, "Local vimrc not applied")
        try require(
            writer.window?.makeFirstResponder(writer) == true, "The test editor cannot receive keyboard input")
        press("wviw")
        try check(sel(), "beta", "visual inner word")
        try await wait("Vim highlighted word") { guest.remoteSelections.first?.1 == writer.selectedRange() }
        press("<Esc>0wciw")
        try require(writer.vim.mode == .insert, "ciw did not switch mode")
        press("new")
        try require(
            writer.string.hasPrefix("alpha new gamma"),
            "First insertion did not reach TextKit (focus \(writer.window?.firstResponder === writer), key \(writer.window?.isKeyWindow==true), editable \(writer.isEditable), marked \(writer.hasMarkedText()), mode \(writer.vim.mode.rawValue), input \(alice.vimStatus.input), length \(writer.string.utf16.count))"
        )
        try await Task.sleep(nanoseconds: 90_000_000)
        press("erjk")
        try require(writer.vim.mode == .normal, "jk mapping did not finish insertion")
        try check(writer.string, "alpha newer gamma\nβγ 🌿\n\\emph{third line}\n", "ciw")
        try await wait("Vim change") { guest.string == writer.string && alice.unsent == 0 }
        guest.replace(NSRange(location: 0, length: 0), with: "Prefix. ")
        try await wait("Coauthor intervened") { writer.string.hasPrefix("Prefix. ") }
        press("u")
        try check(
            writer.string, "Prefix. alpha beta gamma\nβγ 🌿\n\\emph{third line}\n",
            "grouped undo after coauthor edit")
        press("<C-r>")
        try check(writer.string, "Prefix. alpha newer gamma\nβγ 🌿\n\\emph{third line}\n", "redo")
        press("gg0<Space>j")
        try require(
            writer.selectedRange().location == (writer.string as NSString).range(of: "\\emph").location,
            "Custom config motion")
        press("f{lci{last<Esc>")
        try require(writer.string.contains("\\emph{last}"), "Change inside TeX braces")
        press("gg/NEWER<CR>")
        try require(writer.selectedRange().location == 0, "smartcase search")
        press("gg/newer<CR>")
        try require(
            writer.selectedRange().location == (writer.string as NSString).range(of: "newer").location, "Search")
        press("Q")
        try await wait("Vim :w") { !alice.dirty && guest.string == writer.string }
        output("PASS  Vim selection, ciw, Insert mapping, per-writer grouped undo and redo with a live coauthor")

        content("one two three\nfour\nfive\n")
        press("2wciwX<Esc>0.")
        try check(writer.string, "X two X\nfour\nfive\n", "dot repeat")
        press("gg0yyGp")
        try check(writer.string, "X two X\nfour\nfive\nX two X\n", "linewise paste")
        press("gg2dd")
        try check(writer.string, "five\nX two X\n", "counted delete")
        press("VjgU")
        try check(writer.string, "FIVE\nX TWO X\n", "visual line uppercase")
        press("gg0dw")
        try check(writer.string, "\nX TWO X\n", "delete word at boundary")
        content("alpha beta gamma")
        press("2dW")
        try check(writer.string, "gamma", "multiple WORDs")
        press("Iabc<Esc>A!<Esc>")
        try check(writer.string, "abcgamma!", "I and A")
        press("oNew<Esc>Oold<Esc>")
        try check(writer.string, "abcgamma!\nold\nNew", "open lines")
        press("ggVj>")
        try check(writer.string, "    abcgamma!\n    old\nNew", "visual indentation")
        press("gggcc")
        try require(writer.string.hasPrefix("    % abcgamma!"), "LaTeX comment")
        press("gggcc")
        try require(writer.string.hasPrefix("    abcgamma!"), "LaTeX uncomment")
        content("👨‍👨‍👧‍👧 β e\u{301}nd")
        press("x")
        try check(writer.string, " β e\u{301}nd", "one composed character")
        press("wve")
        try require(!sel().isEmpty && sel().hasPrefix("β"), "Visual Greek word")
        press("<Esc>gg0ij")
        try await Task.sleep(nanoseconds: 830_000_000)
        try require(writer.string.hasPrefix("j "), "Incomplete insert mapping lost first letter")
        press("<Esc>")
        settings.set(settings.files[0], enabled: false)
        try require(
            !writer.vim.options.relativeNumber && writer.vim.options.shiftWidth == 2,
            "File disable did not restore built-in settings")
        press("gg0ijk<Esc>")
        try require(writer.string.hasPrefix("jkj "), "Disabled mapping still intercepted typing")
        settings.set(settings.files[0], enabled: true)
        output(
            "PASS  Vim counts, paste, text objects, search, Unicode, dot repeat, indentation, comments and mapping timeouts"
        )
        if let window = alice.window {
            try await Task.sleep(nanoseconds: 150_000_000)
            capture(window, "VimEditor")
        }
        try await checkVimNavigation(alice, bob, writer, guest, press, content)
        let panel = NSWindow(contentViewController: NSHostingController(rootView: VimConfigurationSheet()))
        panel.alphaValue = 0
        panel.ignoresMouseEvents = true
        panel.orderBack(nil)
        try await Task.sleep(nanoseconds: 200_000_000)
        capture(panel, "VimConfig")
        panel.orderOut(nil)
        let id = writer.fileID
        press("Ai")
        alice.select(alice.masterID)
        try require(writer.vim.mode == .normal, "Vim insert leaked across files")
        alice.select(id)
        press("gg0i")
        CosetApp.shared.menuAction(menu)
        try require(!writer.vim.enabled && !guest.vim.enabled, "Disabled Vim stayed active")
        let before = writer.string
        press("h")
        try check(writer.string, "h" + before, "ordinary typing after disable")
        try await wait("Vim scratch on both Macs") {
            guest.string == writer.string && alice.unsent == 0 && !bob.dirty
        }
        try require(
            !alice.files.contains(where: { $0.path.hasSuffix(".vim") }),
            "Personal configuration entered the project")
        output("PASS  Vim file switches, personal config isolation and non-modal typing when disabled")
    }
}

extension QA {
    @MainActor static func checkPaperStack() async throws {
        var timing = BuildTiming()
        try require(timing.delay(remote: true, now: 0) == 0.62, "Remote build started too quickly")
        try require(timing.delay(remote: true, now: 1.9)! < 0.11, "Remote build starved")
        try require(timing.delay(remote: false, now: 1.92) == 0, "Local edit delayed behind a coauthor")
        try require(timing.delay(remote: true, now: 1.95) == nil, "Incoming edit canceled local timer")
        timing = BuildTiming()
        try require(timing.delay(remote: false, now: 1) == 0.095, "Local preview latency changed")
        var coverage = PaperTiles()
        let id = ObjectIdentifier(NSApp!)
        let region = CGRect(x: 0, y: 0, width: 400, height: 400)
        coverage.add(id, CGRect(x: 0, y: 0, width: 200, height: 400))
        coverage.add(id, CGRect(x: 200, y: 200, width: 200, height: 200))
        try require(!coverage.covers(id, region), "Missing tile went unnoticed")
        coverage.add(id, CGRect(x: 200, y: 0, width: 200, height: 200))
        try require(coverage.covers(id, region), "Complete tiling was rejected")
        func paper(_ step: Int) -> Data {
            var box = CGRect(x: 0, y: 0, width: 560, height: 760)
            let data = NSMutableData()
            let context = CGContext(consumer: CGDataConsumer(data: data)!, mediaBox: &box, nil)!
            for page in 0..<4 {
                context.beginPDFPage(nil)
                for i in 1...31 {
                    context.fill(CGRect(x: 40, y: i * 23, width: 430 + (page + i + step) % 45, height: 7))
                }
                context.endPDFPage()
            }
            context.closePDF()
            return data as Data
        }
        let project = Project(root: CosetApp.shared.home.appendingPathComponent("Preview checks"))
        let view = PaperStack(project: project)
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 540, height: 505), styleMask: [.borderless], backing: .buffered,
            defer: false)
        window.contentView = view
        window.alphaValue = 0
        window.ignoresMouseEvents = true
        window.orderBack(nil)
        defer { window.orderOut(nil) }
        let one = paper(1)
        let two = paper(2)
        let three = paper(3)
        let four = paper(4)
        view.update(one)
        let first = view.front
        try await wait("initial PDF layout") { first.document?.pageCount == 4 && !first.visiblePages.isEmpty }
        first.magnify(1.7)
        first.align(
            to: .init(origin: CGPoint(x: 38, y: 630), size: first.bounds.size, scale: first.scaleFactor, fit: false)
        )
        view.update(two)
        try require(
            view.front === first && view.staging != nil && first.document != nil,
            "PDF cleared while waiting for tiles")
        first.align(
            to: .init(origin: CGPoint(x: 55, y: 765), size: first.bounds.size, scale: first.scaleFactor, fit: false)
        )
        let reading = first.reading
        view.update(three)
        view.update(four)
        try await wait("coalesced PDF replacements", timeout: 7) {
            view.front.displayed == four && view.staging == nil
        }
        let final = view.front.reading
        try require(
            abs(reading.origin.x - final.origin.x) < 1 && abs(reading.origin.y - final.origin.y) < 1
                && abs(reading.scale - final.scale) < 0.001 && !final.fit,
            "Lost scroll or zoom during PDF replacement")
        try require(
            view.readySwaps == 2 && view.fallbackSwaps == 0,
            "Unready PDF swaps, drawn \(view.readySwaps) fallback \(view.fallbackSwaps)")
        view.update(four)
        try require(view.staging == nil, "Same PDF was reloaded")
        view.update(two)
        view.update(nil)
        try require(view.front.document == nil && view.staging == nil, "Master reset retained stale pages")
        output("PASS  PDF tile coverage, double buffering, zoom, mid-build scrolling and burst coalescing")
    }
}

extension QA {
    /// Model a 0.2 installation that has stopped between journaling a native
    /// edit and receiving its acknowledgement. The other writer stays online.
    @MainActor static func checkUpgrade(_ closed: Project, _ peer: Project, _ base: String) async throws {
        let id = closed.masterID
        let paper = closed.root.appendingPathComponent("main.tex")
        let peerPaper = peer.root.appendingPathComponent("main.tex")
        guard let state = closed.state, let writer = peer.editor else {
            throw CosetError("Missing upgrade fixture")
        }
        let journal = state.appendingPathComponent("Outbox")
        peer.select(id)
        try await wait("coauthor receives the final edit") { writer.string == base && peer.synced }
        func stopHelper() async throws {
            let proc = Process()
            proc.executableURL = ServiceClient.tool
            proc.arguments = ["stop", closed.root.path]
            proc.standardOutput = FileHandle.nullDevice
            try proc.run()
            try await wait("folder service stopped") { !proc.isRunning }
            try require(proc.terminationStatus == 0, "Could not stop the disposable test service")
            try await Task.sleep(nanoseconds: 200_000_000)
        }
        try await stopHelper()
        let early = "% local change\n"
        let later = "% later proof by second writer\n"
        let outside = base.replacingOccurrences(of: "% saved before quitting", with: "% external save")
        try require(outside != base, "Expected a distinct external save")
        try outside.write(to: paper, atomically: true, encoding: .utf8)
        let insert = (base as NSString).range(of: "\\begin{document}").location
        try require(insert != NSNotFound, "Missing document")
        var saved = [(String, URL)]()
        var at = insert
        for part in ["% local ", "change\n"] {
            let change = try closed.replica.call(["op": "edit", "id": id, "start": at, "delete": 0, "text": part])
            let url = journal.appendingPathComponent(change.str("token") + ".pending")
            saved.append((change.str("data"), url))
            at += part.utf16.count
        }
        for (text, url) in saved.reversed() { try text.write(to: url, atomically: true, encoding: .utf8) }
        writer.replace(NSRange(location: base.utf16.count, length: 0), with: later)
        try await wait("other writer edits a later section") { peer.synced && writer.string == base + later }
        let expected =
            outside.replacingOccurrences(of: "\\begin{document}", with: early + "\\begin{document}") + later
        for pass in 1...2 {
            let reopened = Project(root: closed.root, remote: closed.remote)
            reopened.live = false
            reopened.start()
            try await wait("queued changes and concurrent disk edits after upgrade", timeout: 20) {
                guard reopened.synced, reopened.sources[id] == expected, peer.synced,
                    writer.string == expected,
                    saved.allSatisfy({ !FileManager.default.fileExists(atPath: $0.1.path) })
                else { return false }
                return (try? String(contentsOf: paper, encoding: .utf8)) == expected
                    && (try? String(contentsOf: peerPaper, encoding: .utf8)) == expected
            }
            try require(reopened.issue.isEmpty && reopened.syncError.isEmpty, "Unexpected issue during recovery")
            await withCheckedContinuation { c in reopened.close { c.resume() } }
            if pass == 1 {
                try await stopHelper()
                // If a quit cut off the ACK, resending the journal is idempotent.
                for (text, url) in saved { try text.write(to: url, atomically: true, encoding: .utf8) }
            }
        }
        output(
            "PASS  Upgrade preserves a second writer, an external save and two pending edits across two launches")
    }
}

extension QA {
    @MainActor static func checkVimNavigation(
        _ alice: Project, _ bob: Project, _ writer: SourceView, _ guest: SourceView,
        _ press: (String) -> Void, _ content: (String) -> Void
    ) async throws {
        let nested =
            "\\begin{proof}\n  Assume $x \\in H$.\n  \\begin{proof}inner\\end{proof}\n  % \\end{proof}\n\\end{proof}"
        content(nested)
        let proof = nested as NSString
        let outer = proof.range(of: "\\end{proof}", options: .backwards).location
        let inner = proof.range(of: "\\begin{proof}", options: .backwards).location
        let close = proof.range(of: "\\end{proof}").location
        VimSettings.shared.activate(false)
        writer.setSelectedRange(NSRange(location: 7, length: 0))
        try require(writer.highlightedPair?.close.location == outer, "Non-Vim matching command highlight")
        if let location = writer.position(inner + 3) {
            writer.scrollRangeToVisible(NSRange(location: inner + 3, length: 1))
            writer.updatePairHover(at: CGPoint(x: location.minX + 2, y: location.midY))
            try require(writer.highlightedPair?.close.location == close, "Pointer should highlight the inner proof")
            try require(writer.selectedRange().location == 7, "Hover moved the insertion point")
            writer.updatePairHover(at: nil)
            try require(writer.highlightedPair?.close.location == outer, "Pointer exit lost the caret match")
        } else {
            throw CosetError("No glyph for hover")
        }
        VimSettings.shared.activate(true)
        press("%")
        try require(writer.selectedRange().location == outer, "Forward environment %")
        press("%")
        try require(writer.selectedRange().location == 0, "Reverse environment %")
        if let w = alice.window { capture(w, "MatchedProof") }
        press("v%")
        try require(
            writer.selectedRange() == NSRange(location: 0, length: proof.length), "v% selected a partial command")
        press("<Esc>gg/inner<CR>vie")
        try require(proof.substring(with: writer.selectedRange()) == "inner", "Inner environment object")
        press("<Esc>ggd%")
        try require(writer.string.isEmpty, "d% left a partial command")
        press("u")
        try require(writer.string == nested, "Undo environment delete")
        output("PASS  Caret and pointer highlights, nested TeX jumps, visual selection and d%")

        let original = "A lemma.\n    Let Ω be a subgroup.\nProof.\n"
        content(original)
        try await wait("marks fixture attached") { writer.string == guest.string && alice.unsent == 0 }
        press("gg/Ω<CR>mamA")
        let scratch = writer.fileID
        let markAt = (original as NSString).range(of: "Ω").location
        try require(alice.vimMarks.get("a", in: alice)?.offset == markAt, "Named mark stored at wrong location")
        let loaded = VimMarks(defaults: alice.defaults, projectKey: alice.projectKey)
        try require(loaded.get("a", in: alice)?.offset == markAt, "Reopening did not restore a mark")
        try require(bob.vimMarks.get("a", in: bob) == nil, "Personal marks leaked to a coauthor")
        guest.replace(NSRange(location: 0, length: 0), with: "Prefix 🧩.\n")
        try await wait("marks move on peer insert") {
            writer.string == guest.string && writer.string.hasPrefix("Prefix")
        }
        let exact = (writer.string as NSString).range(of: "Ω").location
        press("G`a")
        try require(writer.selectedRange().location == exact, "Coauthor insertion broke exact mark")
        press("''")
        try require(
            writer.selectedRange().location == (writer.string as NSString).range(of: "Proof.").location,
            "Return mark")
        press("'a")
        try require(
            writer.selectedRange().location == (writer.string as NSString).range(of: "Let").location,
            "Line mark first nonblank")
        press("mbgg]`")
        try require(
            writer.selectedRange().location == (writer.string as NSString).range(of: "Let").location, "Next mark")
        press("]`")
        try require(writer.selectedRange().location == exact, "Next exact mark on same line")
        alice.select(alice.masterID)
        try require(alice.vimMarks.get("a", in: alice) == nil, "Lowercase mark crossed files")
        press("ggma`A")
        try require(
            writer.fileID == scratch && writer.selectedRange().location == exact,
            "Uppercase mark failed to reopen local file")
        press("``")
        try require(writer.fileID == alice.masterID, "Return mark across files")
        let example = writer.string as NSString
        let opening = example.range(of: #"\begin{proof}"#)
        let closing = example.range(of: #"\end{proof}"#)
        try require(opening.location != NSNotFound && closing.location != NSNotFound, "Missing proof in example")
        writer.setSelectedRange(NSRange(location: opening.location + 3, length: 0))
        press("zzmB")
        try require(writer.highlightedPair?.close == closing, "Matcher on the bundled example")
        if let a = writer.position(opening.location), let z = writer.position(closing.location) {
            let frame = CGRect(
                x: 0, y: a.minY - a.height * 0.8, width: writer.visibleRect.width,
                height: z.maxY - a.minY + a.height * 1.6)
            capture(writer, in: frame.integral.intersection(writer.visibleRect), "ExampleProof")
        }
        press("`A")
        press(":marks<CR>")
        try await wait("marks panel") { alice.window?.attachedSheet != nil }
        if let sheet = alice.window?.attachedSheet { capture(sheet, "VimMarks") }
        alice.sheet = nil
        try await wait("marks panel closes") { alice.window?.attachedSheet == nil }
        press(":delmarks a-b<CR>")
        try require(
            alice.vimMarks.get("a", in: alice) == nil && alice.vimMarks.get("b", in: alice) == nil
                && alice.vimMarks.get("A", in: alice) != nil, "Deleting a range changed other marks")
        press(":delmarks AB<CR>")
        output(
            "PASS  Local and cross-file marks, coauthor insertions, previous jump, persistence, mark list and deletion"
        )

        try await checkVimSurround(alice, bob, writer, guest, press, content)

        let lines = (1...240).map { "Line \($0) — a displayed line." }.joined(separator: "\n")
        content(lines)
        writer.restore(.zero)
        try await Task.sleep(nanoseconds: 150_000_000)
        let half = max(1, writer.vimVisibleRows / 2)
        press("<C-d>")
        try require(writer.selectedRange().location == writer.starts[half], "Ctrl-D should move half a page")
        let goal = writer.vimScroll.destination
        let reduce = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        if !reduce {
            try require(goal != nil && writer.visibleRect.minY < goal!, "Ctrl-D did not start an animation")
            writer.vim.selectionChanged(remote: true)
            try require(writer.vimScroll.destination == goal, "A remote revision interrupted scrolling")
            writer.vimScroll.retarget(to: writer.starts[half + 1])
            try require(
                (writer.vimScroll.destination ?? 0) > goal!, "Scrolling did not track an insertion above it")
            writer.vimScroll.retarget(to: writer.starts[half])
            try await Task.sleep(nanoseconds: 60_000_000)
            try require(
                writer.visibleRect.minY > 0 && writer.visibleRect.minY < goal!,
                "No intermediate display frame during Ctrl-D")
        }
        press("<C-d>")
        press("<C-u>")
        try await wait("Ctrl-D / Ctrl-U smooth settling") { writer.vimScroll.destination == nil }
        try require(
            writer.selectedRange().location == writer.starts[half], "Reversed half-page scroll lost its target")
        try require(abs(writer.visibleRect.minY - (goal ?? writer.visibleRect.minY)) < 1.5, "Overshoot on reversal")
        press("<C-u>")
        try await wait("top of source") { writer.vimScroll.destination == nil }
        try require(
            writer.visibleRect.minY < 1 && writer.selectedRange().location == 0, "Ctrl-U did not return to top")
        press(":set nosmoothscroll<CR>3<C-d>")
        try require(
            writer.vimScroll.destination == nil && writer.selectedRange().location == writer.starts[3],
            "Counted instantaneous scrolling")
        press(":set smoothscroll<CR>G<C-d>gg")
        try require(
            writer.vimScroll.destination == nil && writer.selectedRange().location == 0, "Interrupted scrolling")
        try await wait("navigation fixture sync") { guest.string == lines && alice.unsent == 0 }
        output("PASS  Smooth half pages, direction reversal, count, cancellation and reduced motion preference")
    }
}

extension QA {
    @MainActor static func checkVimSurround(
        _ alice: Project, _ bob: Project, _ writer: SourceView, _ guest: SourceView,
        _ press: (String) -> Void, _ content: (String) -> Void
    ) async throws {
        func check(_ input: String, _ expected: String) throws {
            press(input)
            try require(
                writer.string == expected,
                "Surround \(input) produced \(String(reflecting:writer.string)) instead of \(String(reflecting:expected))"
            )
        }
        content("alpha beta")
        try check("ysiw)", "(alpha) beta")
        try check("u", "alpha beta")
        try check("<C-r>", "(alpha) beta")
        try check("cs)[", "[ alpha ] beta")
        try check("ds[", "alpha beta")
        try check("ysw]", "[alpha] beta")
        try check("/beta<CR>.", "[alpha] [beta]")
        try check("cs]\"", "[alpha] \"beta\"")
        try check("ds\"", "[alpha] beta")
        try check("gglds]", "alpha beta")
        try check("ysiwxx", "\\emph{alpha} beta")
        try check("ldsxx", "alpha beta")
        try check("ysiwzzlemma<CR>", "\\begin{lemma}alpha\\end{lemma} beta")
        try check("dszzlemma<CR>", "alpha beta")
        try check("ysiwcfrac<BS><C-u>textit<CR>", "\\textit{alpha} beta")
        try check("csclproof<CR>", "\\begin{proof}alpha\\end{proof} beta")
        try check("cslllemma<CR>", "\\begin{lemma}alpha\\end{lemma} beta")
        try check("dsl", "alpha beta")
        try check("ysiwlproof<Esc>", "alpha beta")
        try check("ysiwfexp<CR>", "exp(alpha) beta")
        try check("dsf", "alpha beta")
        try check("viws$", "$alpha$ beta")
        try check("ds$", "alpha beta")
        try check("ysiw<lt>em class=\"word\">", "<em class=\"word\">alpha</em> beta")
        try check("csttstrong>", "<strong>alpha</strong> beta")
        try check("dst", "alpha beta")
        try check("cswb", "(alpha) beta")
        try check("cs)lproof<CR>", "\\begin{proof}alpha\\end{proof} beta")
        try check("/beta<CR>.", "\\begin{proof}alpha\\end{proof} beta")
        content("((alpha))")
        try check("llds2)", "(alpha)")
        content("  alpha\n  beta\n")
        try check("yssB", "  {alpha}\n  beta\n")
        let proofBlock = "  \\begin{proof}\n      alpha\n      beta\n  \\end{proof}\n"
        try check("u2ySSlproof<CR>", proofBlock)
        try check("dsl", "  alpha\n  beta\n")
        try check("u", proofBlock)
        try check("u", "  alpha\n  beta\n")
        try check("ggVjs]", "  [\n  alpha\n  beta\n  ]\n")
        try check("ugg^viwS}", "  {\n      alpha\n  }\n  beta\n")
        try check("u", "  alpha\n  beta\n")
        content("")
        try check("i<C-s>)x<Esc>", "(x)")
        try check("u", "")
        try check("i<C-g>s$Ω<Esc>", "$Ω$")
        try check("u", "")
        try check("i<C-g>Slproof<CR>Q<Esc>", "\\begin{proof}\n    Q\n\\end{proof}")
        try check("u", "")
        output("PASS  Surround operators, dot, custom templates, tags, TeX, linewise, Visual and Insert")
        let columns = "aα  X\nb🧩  Y\ncΩ  Z"
        content(columns)
        try await wait("block fixture attached") {
            writer.string == guest.string && alice.unsent == 0 && bob.unsent == 0
        }
        press("l<C-v>2j2l")
        try require(
            writer.vim.mode == .visualBlock && writer.selectedRanges.count == 3, "Native multi-line block selection"
        )
        try check("S]", "a[α]  X\nb[🧩]  Y\nc[Ω]  Z")
        try check("u", columns)
        try await wait("block undo") { writer.string == guest.string && alice.unsent == 0 }
        press("gg0l<C-v>2j2l")
        guest.replace(NSRange(location: 0, length: 0), with: "Prefix.\n")
        try await wait("block moves with remote insertion") {
            writer.string == "Prefix.\n" + columns && bob.unsent == 0
        }
        try check("s)", "Prefix.\na(α  )X\nb(🧩  )Y\nc(Ω  )Z")
        try check("u", "Prefix.\n" + columns)
        output("PASS  Block surround, trailing spaces, Unicode columns, grouped undo and remote line insertion")

        content("alpha beta")
        try await wait("surround fixture attached") {
            writer.string == guest.string && alice.unsent == 0 && bob.unsent == 0
        }
        press("ysiwlproof")
        guest.replace(NSRange(location: 2, length: 0), with: "β")
        try await wait("coauthor edit during prompt") { writer.string == "alβpha beta" && bob.unsent == 0 }
        try check("<CR>", "\\begin{proof}alβpha\\end{proof} beta")
        try await wait("wrapped after remote edit") { writer.string == guest.string && alice.unsent == 0 }
        let at = (guest.string as NSString).range(of: "β").location
        guest.replace(NSRange(location: at, length: 0), with: "Ω")
        try await wait("coauthor edit inside new wrapper") { writer.string.contains("Ωβ") && bob.unsent == 0 }
        try check("u", "alΩβpha beta")
        try await wait("undo keeps collaborator's text") { guest.string == writer.string && alice.unsent == 0 }
        try check("<C-r>", "\\begin{proof}alΩβpha\\end{proof} beta")
        try await wait("redo wrapper") { guest.string == writer.string && alice.unsent == 0 }
        press("ggcslllemma")
        guest.replace(NSRange(location: 7, length: 5), with: "theorem")
        try await wait("coauthor changed delimiter") {
            writer.string == guest.string && writer.string.contains("theorem")
        }
        try check("<CR>", "\\begin{theorem}alΩβpha\\end{proof} beta")
        content("alpha")
        try check("ysiw)cs)]", "[alpha]")
        try await wait("two local wraps") { writer.string == guest.string && alice.unsent == 0 }
        guest.replace(NSRange(location: 3, length: 0), with: "β")
        try await wait("coauthor edit after replacement") { writer.string == "[alβpha]" && bob.unsent == 0 }
        try check("u", "(alβpha)")
        try check("u", "alβpha")
        try check("<C-r><C-r>", "[alβpha]")
        try check("xu", "[alβpha]")
        try check("u", "(alβpha)")
        try check("yss)", "((alβpha))")
        try await wait("identical adjacent delimiters") { writer.string == guest.string && alice.unsent == 0 }
        press("ggcs)lproof")
        guest.replace(NSRange(location: 0, length: 1), with: "")
        try await wait("deleted outer opener") { writer.string == "(alβpha))" && bob.unsent == 0 }
        try check("<CR>", "(alβpha))")
        try check("u", "(alβpha))")
        try require(
            writer.string == guest.string && alice.unsent == 0,
            "Undo mistook a neighboring matching delimiter for a deleted one")

        output("PASS  Undo, redo and surround prompts preserve concurrent edits and detect changed delimiters")
    }
}
