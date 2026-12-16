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
        try checkIncrementalColor()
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
        let phrase = (head as NSString).range(of: "a positive integer")
        let native = FileManager.default.isExecutableFile(
            atPath: Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/coset-tex").path)
        if native {
            writer.setSelectedRange(NSRange(location: phrase.location, length: 0))
            alice.cursorChanged(writer.selectedRange())
            try await wait("native page checkpoint") { alice.typesetter.preparedPages?.contains(1) == true }
        }
        try await Task.sleep(nanoseconds: 1_600_000_000)
        let priorPDF = alice.preview?.displayed
        writer.replace(phrase, with: "a natural number")
        if native {
            guard let paper = alice.preview?.superview as? PaperStack else { throw CosetError("Missing surface") }
            try await wait("live page") { paper.surface.presentations > 0 }
            let frame = paper.surface.lastFrame.flatMap { PDFDocument(data: $0.pdf) }
            try require(
                frame?.page(at: 0)?.string?.contains("a natural number") == true
                    && !paper.surface.lastTiles.isEmpty && alice.pageCount == 2
                    && paper.surface.documentAtPresentation == priorPDF,
                "A temporary page was stale or became the full document")
            output("PASS  Live page rendered separately in \(alice.pageMilliseconds ?? -1) ms")
        }
        try await wait("verified preview") {
            alice.result?.previewDuration != nil
                && (alice.preview?.document?.page(at: 0)?.string ?? "").contains("a natural number")
        }
        output("PASS  Fast preview at \(alice.result?.previewDuration ?? -1) ms and regular verification")
        if native, let stack = alice.preview?.superview as? PaperStack {
            try require(stack.surface.version == -1, "An old edit covered the settled PDF")
            stack.front.magnify(1.05)
            try await wait("remove stationary raster after zoom") { stack.subviews.count == 1 }
            stack.front.fit()
        }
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
        let guest =
            (ProcessInfo.processInfo.environment["COSET_QA_GUEST"].map { URL(fileURLWithPath: $0) }
            ?? CosetApp.shared.home)
            .appendingPathComponent("Guest")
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
        try await checkHistory(alice, bob, writer, guestEditor)
        alice.select(scratch)
        bob.select(scratch)
        try await checkVim(alice, bob, writer, guestEditor)
        try alice.remove(scratch)
        try await wait("delete note") { bob.file(scratch) == nil }
        try await checkLiveBranches(alice, bob, writer, guestEditor)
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
        try await checkReplacementPDF(alice, bob, writer, guest, press)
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
    @MainActor static func checkReplacementPDF(
        _ alice: Project, _ bob: Project, _ writer: SourceView, _ guest: SourceView, _ press: (String) -> Void
    ) async throws {
        let previous = alice.activeID
        let previousGuest = bob.activeID
        alice.select(alice.masterID)
        bob.select(bob.masterID)
        let base = writer.string
        let old = "Yellow dots represent the cosets of a subgroup. We count each coset exactly once."
        let new = "Violet dots represent the cosets. Each dot stands for a whole set of group elements."
        let marker = (base as NSString).range(of: "\\chapter{\\topic}")
        try require(marker.location != NSNotFound, "Missing chapter")
        let at = NSMaxRange(marker)
        let original = (base as NSString)
            .replacingCharacters(
                in: NSRange(location: at, length: 0), with: "\n\n" + old + "\n\n")
        writer.replace(NSRange(location: at, length: 0), with: "\n\n" + old + "\n\n")
        func shows(_ p: Project, _ word: String) -> Bool {
            p.preview?.document?.page(at: 0)?.string?.contains(word) == true
        }
        try await wait("two PDFs before a Vim paragraph change", timeout: 15) {
            guest.string == original && shows(alice, "Yellow") && shows(bob, "Yellow")
        }
        var empty = Set<String>()
        func inspect(_ data: Data?, _ writer: String) {
            guard let data, let text = PDFDocument(data: data)?.page(at: 0)?.string else { return }
            if !text.contains("Yellow") && !text.contains("Violet") { empty.insert(writer) }
        }
        let viewA = alice.$lastPDF.sink { inspect($0, "local") }
        let viewB = bob.$lastPDF.sink { inspect($0, "coauthor") }
        writer.setSelectedRange(NSRange(location: at + 2, length: 0))
        let liveEdits = (alice.preview?.superview as? PaperStack)?.surface.presentations
        press("Vc")
        try require(writer.vim.mode == .insert && !writer.string.contains(old), "Vim did not change a line")
        try await wait("coauthor receives the change immediately") { guest.string == writer.string }
        // Wait longer than both preview debounce intervals, then paste and :w.
        try await Task.sleep(nanoseconds: 1_450_000_000)
        try require(
            liveEdits == (alice.preview?.superview as? PaperStack)?.surface.presentations,
            "The live worker exposed a half-finished Vim replacement")
        output(
            "INFO  Vim Vc before paste, visible paragraph on writer \(shows(alice,"Yellow")), peer \(shows(bob,"Yellow"))"
        )
        let paste = NSPasteboard.withUniqueName()
        defer { paste.releaseGlobally() }
        paste.setString(new, forType: .string)
        try require(writer.readSelection(from: paste, type: .string), "Could not paste the replacement")
        press("<Esc>:w<CR>")
        let final = original.replacingOccurrences(of: old, with: new)
        try await wait("two PDFs after replacing a paragraph", timeout: 15) {
            writer.string == final && guest.string == final && shows(alice, "Violet") && shows(bob, "Violet")
        }
        try require(empty.isEmpty, "PDF briefly lost the paragraph on \(empty.sorted().joined(separator:", "))")
        press("u")
        try await wait("Vim replacement undo") {
            writer.string == original && guest.string == original && shows(alice, "Yellow") && shows(bob, "Yellow")
        }
        // A whole-file save from an outside tool should also update in one step.
        let url = alice.root.appendingPathComponent("main.tex")
        try await wait("disk settled before external paragraph save") {
            (try? String(contentsOf: url, encoding: .utf8)) == original && alice.synced
        }
        try final.write(to: url, atomically: true, encoding: .utf8)
        try await wait("outside replacement in both PDFs") {
            writer.string == final && guest.string == final && shows(alice, "Violet") && shows(bob, "Violet")
        }
        viewA.cancel()
        viewB.cancel()
        try require(empty.isEmpty, "Paragraph missing during undo or external save")
        writer.setSelectedRange(NSRange(location: at + 2, length: 0))
        press("Vc<Esc>")
        try await wait("change ending with Escape and no paste") {
            !writer.string.contains(new) && writer.string == guest.string
                && shows(alice, "Cosets") && shows(bob, "Cosets") && !shows(alice, "Violet")
                && !shows(bob, "Violet")
        }
        press("u")
        try await wait("undo intentional deletion") { writer.string == final && guest.string == final }
        writer.replace(NSRange(location: at, length: new.utf16.count + 4), with: "")
        try await wait("restore original test paper") { writer.string == base && guest.string == base }
        alice.select(previous)
        bob.select(previousGuest)
        output("PASS  Vim change, delayed paste, :w, undo, external replacement and actual deletion in both PDFs")
    }

    @MainActor static func checkIncrementalColor() throws {
        let project = Project(root: CosetApp.shared.home.appendingPathComponent("Source timing checks"))
        let a = SourceView.make(project)
        let b = SourceView.make(project)
        let view = a.documentView as! SourceView
        let fresh = b.documentView as! SourceView
        let top = "\\section{Maps}\n% a comment\nBefore $x$.\n"
        let bottom = "\n\\begin{proof}\nBy \\ref{lemma}.\n\\end{proof}\n"
        for (i, middle) in ["Text", "Text $a+b$.", "Text\n$a+b$.", "% Text\n$a+b$.", "α🎼\r\n$z$", "", "\n"]
            .enumerated()
        {
            let source = top + middle + bottom
            view.display(id: "test", text: source, selection: nil)
            fresh.display(id: "test-\(i)", text: source, selection: nil)
            try require(view.starts == fresh.starts, "Line offsets diverged on edit \(i)")
            for n in 0..<source.utf16.count {
                func color(_ v: SourceView) -> NSColor? {
                    v.layoutManager?.temporaryAttribute(.foregroundColor, atCharacterIndex: n, effectiveRange: nil)
                        as? NSColor
                }
                try require(color(view) == color(fresh), "Syntax color diverged on edit \(i) at \(n)")
            }
        }
        output("PASS  Incremental syntax, comments, Unicode and line starts agree with a fresh layout")
    }

    @MainActor static func checkPaperStack() async throws {
        var timing = BuildTiming()
        try require(timing.delay(remote: true, now: 0) == 0.62, "Remote build started too quickly")
        try require(timing.delay(remote: true, now: 1.9)! < 0.11, "Remote build starved")
        try require(timing.delay(remote: false, now: 1.92) == 0, "Local edit delayed behind a coauthor")
        try require(timing.delay(remote: true, now: 1.95) == nil, "Incoming edit canceled local timer")
        timing = BuildTiming()
        try require(timing.delay(remote: false, now: 1) == 0.095, "Local preview latency changed")
        timing = BuildTiming()
        try require(
            timing.delay(remote: false, removingPassage: true, now: 1) == 0.62, "No grace for delete and paste")
        try require(timing.delay(remote: false, now: 1.2) == 0.095, "Paste did not release the deferred deletion")
        timing = BuildTiming()
        try require(timing.delay(remote: false, warm: true, now: 1)! < 0.01, "Warm worker was left idle")
        try require(timing.delay(remote: false, warm: true, busy: true, now: 1.2) == 0, "Busy build starved")
        timing = BuildTiming()
        try require(timing.delay(remote: true, warm: true, now: 1) == 0.62, "Warm cache split a remote edit")
        timing = BuildTiming()
        try require(timing.delay(remote: false, warm: true, page: true, now: 1) == 0.15, "No full build after a pause")
        try require(timing.delay(remote: false, warm: true, page: true, now: 2) == 0, "Full build starved behind pages")
        timing = BuildTiming()
        try require(
            timing.delay(remote: false, warm: true, page: true, resumeNow: true, now: 1) == 0.02,
            "A verified idle checkpoint should start the full document promptly")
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
        // Leave an earlier folder service running so the app has to retire it
        // gracefully before it can replay the Swift outbox. The fixture uses
        // only the loopback relay and its own temporary application support.
        var previousPID: Int?
        if let legacy = ProcessInfo.processInfo.environment["COSET_TEST_OLD_HELPER"] {
            let proc = Process()
            let outputPipe = Pipe()
            proc.executableURL = URL(fileURLWithPath: legacy)
            proc.arguments = ["status", closed.root.path]
            proc.standardOutput = outputPipe
            try proc.run()
            try await wait("0.4 agent is ready") { !proc.isRunning }
            let previous = try parseJSON(outputPipe.fileHandleForReading.readDataToEndOfFile())
            try require(proc.terminationStatus == 0 && previous.int("diskVersion") == 2, "Expected 0.4 service")
            previousPID = previous.int("pid")
        }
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
            try require(reopened.status.int("diskVersion") == 7, "The new agent did not take over")
            if pass == 1, let previousPID {
                try require(reopened.status.int("pid") != previousPID, "Still using the old folder service")
                output("PASS  New Mac editor replaced an active 0.4 agent and replayed its queued edits")
            }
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
        writer.window?.orderFront(nil)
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
            // Hidden windows do not get display callbacks. Exercise the same
            // renderer at a known fraction, then test the real settling timer.
            if writer.window?.occlusionState.contains(.visible) == true {
                for _ in 0..<18 {
                    if writer.visibleRect.minY > 0 || writer.vimScroll.destination == nil { break }
                    try await Task.sleep(nanoseconds: 8_000_000)
                }
            } else {
                writer.vimScroll.sampleOccludedFrame()
                output("INFO  Occluded window. Exercised the Ctrl-D renderer with a deterministic frame.")
            }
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

extension QA {
    @MainActor static func checkHistory(_ alice: Project, _ bob: Project, _ writer: SourceView, _ guest: SourceView)
        async throws
    {
        guard let window = alice.window else { throw CosetError("Expected File History host") }
        let name = "sections/quotients.tex"
        let initial = """
            \\section{Quotient groups}
            Let $G$ be a group and let $H$ be a normal subgroup.

            \\begin{lemma}
            The map $g \\mapsto gH$ is a surjective homomorphism.
            \\end{lemma}

            """ + "\n"
        let proof = """
            \\begin{proof}
            For $a,b\\in G$, the product in $G/H$ satisfies
            $(aH)(bH)=(ab)H$. Thus the map is a homomorphism.
            Every coset has a representative in $G$, so it is onto.
            \\end{proof}
            """ + "\n"
        let outside = initial.replacingOccurrences(of: "a group", with: "a finite group")
        let path = alice.root.appendingPathComponent(name)
        try alice.makeFile(name, text: initial)
        let id = alice.activeID
        try await wait("new file before old-buffer test") {
            bob.sources[id] == initial && (try? String(contentsOf: path, encoding: .utf8)) == initial
        }
        bob.select(id)
        guest.replace(NSRange(location: initial.utf16.count, length: 0), with: proof)
        try await wait("proof projected before outside save") {
            (try? String(contentsOf: path, encoding: .utf8)) == initial + proof && writer.string == initial + proof
        }
        try outside.write(to: path, atomically: true, encoding: .utf8)
        try await wait("held external save") {
            alice.reviews.count == 1 && (try? String(contentsOf: path, encoding: .utf8)) == initial + proof
        }
        try require(!alice.synced && alice.saveLabel == "Review external save", "Missing review status")
        window.makeKeyAndOrderFront(nil)
        try await Task.sleep(nanoseconds: 300_000_000)
        if let view = window.contentView {
            var area = view.bounds
            area.size.height = 140
            if !view.isFlipped { area.origin.y = view.bounds.maxY - area.height }
            capture(view, in: area, "ReviewNotice")
        }
        alice.showHistory(id)
        guard let browser = alice.historyBrowser else { throw CosetError("Missing File History browser") }
        try await wait("review diff") {
            window.attachedSheet != nil && browser.comparison?.diff.changes.count == 2
        }
        let changes = browser.comparison!.diff.changes
        try require(changes[0].edit.text == "finite " && changes[1].inserted.isEmpty, "Unexpected history hunks")
        browser.chosen.insert(changes[0].id)
        try require(browser.canApply, "Unexpected stale comparison")
        try await Task.sleep(nanoseconds: 400_000_000)
        if let sheet = window.attachedSheet { capture(sheet, "ReviewSave") }
        browser.display = .result
        func hasResult(_ view: NSView) -> Bool {
            if let text = view as? NSTextView, !text.isEditable, text.string == outside + proof { return true }
            return view.subviews.contains(where: hasResult)
        }
        try await wait("read-only preview of the selected changes") {
            guard let view = window.attachedSheet?.contentView else { return false }
            return hasResult(view)
        }
        try require(
            writer.string == initial + proof && guest.string == initial + proof,
            "Preview committed a change")
        if let sheet = window.attachedSheet { capture(sheet, "ReviewResult") }
        let later = "% Revision by the second writer.\n"
        guest.replace(NSRange(location: 0, length: 0), with: later)
        try await wait("concurrent edit invalidates review") {
            browser.changed && writer.string == later + initial + proof
        }
        try require(!browser.canApply && browser.proposal == nil, "Stale comparison can still be applied")
        browser.apply()
        try require(!browser.problem.isEmpty && alice.reviews.count == 1, "Review unexpectedly committed")
        browser.compareAgain()
        try await wait("refreshed review") { browser.comparison != nil && !browser.changed }
        try require(browser.chosen.isEmpty, "Selection carried into a different comparison")
        guard let intro = browser.comparison?.diff.changes.first(where: { $0.edit.text == "finite " }) else {
            throw CosetError("The introduction was not independently recoverable")
        }
        browser.chosen.insert(intro.id)
        let expected = later + outside + proof
        try require(browser.proposal?.result == expected, "Result didn't include the latest coauthor edit")
        browser.apply()
        try await wait("selective restore") {
            alice.reviews.isEmpty && writer.string == expected && guest.string == expected && alice.synced
                && window.attachedSheet == nil
        }
        // Simulate a deletion that already reached both Macs. A single
        // earlier revision should recover the proof as a new shared edit.
        let missingProof = later + outside
        writer.replace(NSRange(location: missingProof.utf16.count, length: proof.utf16.count), with: "")
        try await wait("accidental deletion synced") { guest.string == missingProof && alice.synced }
        alice.showHistory(id)
        guard let timeline = alice.historyBrowser else { throw CosetError("Missing history view") }
        try await wait("newest change in context") {
            window.attachedSheet != nil && timeline.comparison?.selected == missingProof
                && timeline.comparison?.baseline == expected && !timeline.changed
        }
        guard let pair = timeline.comparison, let prior = pair.previous else {
            throw CosetError("Expected the preceding revision.")
        }
        try require(
            pair.readOnly && pair.diff.changes.count == 1 && pair.diff.changes[0].removed == proof,
            "The default comparison should isolate the accidental deletion.")
        let seq = alice.status.int("seq")
        timeline.chosen = [0]
        timeline.apply()
        try require(
            !timeline.canApply && timeline.proposal == nil && !timeline.applying,
            "A read-only comparison allowed a restore")
        timeline.select(prior)
        try await wait("neighboring revision in history") {
            timeline.comparison?.selected == expected && timeline.comparison?.readOnly == true && !timeline.loading
        }
        timeline.compare(with: .current)
        try await wait("selected version against current file") {
            timeline.comparison?.selected == expected && timeline.comparison?.baseline == missingProof
                && !timeline.changed && timeline.comparison?.readOnly == false
        }
        timeline.savePrivateCopy()
        try await wait("private export") { timeline.saved != nil }
        guard let copy = timeline.saved, let state = alice.state else { throw CosetError("No private copy") }
        let contents = try String(contentsOf: copy, encoding: .utf8)
        let attrs = try FileManager.default.attributesOfItem(atPath: copy.path)
        try require(
            contents == expected
                && copy.deletingLastPathComponent().path == state.appendingPathComponent("Recovered").path
                && (attrs[.posixPermissions] as? NSNumber)?.intValue == 0o600, "Insecure or incorrect copy")
        try require(
            alice.status.int("seq") == seq && guest.string == missingProof,
            "Saving a private copy changed the project")
        try require(
            timeline.comparison?.diff.changes.count == 1
                && timeline.comparison?.diff.changes.first?.edit.text == proof, "Expected only the missing proof")
        timeline.chosen = [0]
        try await Task.sleep(nanoseconds: 300_000_000)
        if let sheet = window.attachedSheet { capture(sheet, "FileHistory") }
        timeline.apply()
        try await wait("restore from ordinary history") {
            window.attachedSheet == nil && writer.string == expected && guest.string == expected && bob.synced
        }
        // Moving a private copy in Finder must not strand the notice, silently
        // read a replacement file, or change either writer's document.
        try initial.write(to: path, atomically: true, encoding: .utf8)
        try await wait("second held save") {
            alice.reviews.count == 1 && (try? String(contentsOf: path, encoding: .utf8)) == expected
        }
        let recovery = try FileHistory.recoveryFolder(state)
        let draft = recovery.appendingPathComponent("\(Data(initial.utf8).cosetHash.prefix(12))-quotients.tex")
        let moved = recovery.appendingPathComponent("moved.tex")
        try FileManager.default.moveItem(at: draft, to: moved)
        try "Not the real draft.".write(to: draft, atomically: true, encoding: .utf8)
        alice.showHistory(id)
        guard let missing = alice.historyBrowser else { throw CosetError("Missing recovery panel") }
        try await wait("edited private copy rejected") {
            missing.unreadableSave != nil && window.attachedSheet != nil
        }
        try require(!missing.canApply && missing.comparison == nil, "Unverified draft is restorable")
        missing.dismissUnreadableSave()
        try await wait("unreadable draft notice cleared") { alice.reviews.isEmpty && window.attachedSheet == nil }
        let preserved = try String(contentsOf: moved, encoding: .utf8)
        try require(
            writer.string == expected && guest.string == expected && preserved == initial,
            "Dismissing a notice changed a document")

        let isolated = state.appendingPathComponent("private-copy-test")
        let directory = isolated.appendingPathComponent("Recovered")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: directory.path)
        _ = try FileHistory.writeCopy("Personal copy.", path: "paper.tex", home: isolated)
        let permissions = try FileManager.default.attributesOfItem(atPath: directory.path)
        try require((permissions[.posixPermissions] as? NSNumber)?.intValue == 0o700, "Public recovery folder")
        try FileManager.default.moveItem(at: directory, to: isolated.appendingPathComponent("old"))
        try FileManager.default.createSymbolicLink(at: directory, withDestinationURL: alice.root)
        let leaked = try? FileHistory.writeCopy("Private", path: "private.tex", home: isolated)
        try require(leaked == nil, "Followed a recovery symlink into the shared folder")
        try await checkTimeline(alice, bob, writer, guest, path: path, original: expected)
        try await checkFileSteps(alice, bob, writer, guest)
        try alice.remove(id)
        try await wait("end of history test") { bob.file(id) == nil }
        output("PASS  History, held save, live comparison, private copy and selective restore in two Mac windows")
        output("PASS  Changed recovery copy refused, notice dismissed locally and recovery directory checked")
    }
}

extension QA {
    @MainActor static func checkTimeline(
        _ alice: Project, _ bob: Project, _ writer: SourceView, _ guest: SourceView, path: URL, original: String
    ) async throws {
        guard let window = alice.window else { throw CosetError("Expected project history host") }
        let id = alice.activeID
        let chapter = "sections/quotients.tex"
        let name = "Seminar draft"
        // A legitimate outside edit which both writers receive, followed
        // by a new paragraph we must preserve when selectively undoing it.
        let edited = original.replacingOccurrences(of: "a surjective homomorphism", with: "a homomorphism")
        let later = "\nThe kernel of this map is precisely $H$.\n"
        try edited.write(to: path, atomically: true, encoding: .utf8)
        try await wait("new external save") {
            writer.string == edited && guest.string == edited && alice.synced && bob.synced
        }
        guest.replace(NSRange(location: edited.utf16.count, length: 0), with: later)
        try await wait("new paragraph after an outside save") {
            writer.string == edited + later && guest.string == writer.string && alice.synced && bob.synced
        }
        window.makeKeyAndOrderFront(nil)
        alice.showProjectHistory()
        guard let history = alice.timeline else { throw CosetError("Project History missing") }
        try await wait("shared timeline") {
            window.attachedSheet != nil && !history.loading && !history.versions.isEmpty
        }
        guard let external = history.versions.first(where: { $0.kind == "external" && $0.paths.contains(chapter) }),
            let old = external.previous
        else {
            throw CosetError("Missing version immediately before an external save. \(history.problem)")
        }
        history.select(external)
        history.select(old)
        try await wait("view before a save") {
            history.comparison?.version == original && history.comparison?.reference == edited + later
                && !history.loading
        }
        try require(history.canWrite && history.canChoose && history.canRestoreFile, "Restore unavailable")
        history.name(name)
        try await wait("shared name on writer") {
            !history.loading && history.selected?.name == name && history.comparison?.version == original
        }
        guard let saved = history.selected else { throw CosetError("Missing named version") }
        history.compare(with: external)
        try await wait("past draft comparison") {
            history.comparison?.reference == edited && history.comparison?.version == original && !history.loading
        }
        try require(
            !history.canRestoreFile && !history.canChoose && history.comparison?.diff.changes.count == 1,
            "Historical comparison was writable or compared the wrong versions")
        history.export()
        try await wait("saved project outside workspace") { history.saved != nil }
        guard let folder = history.saved else { throw CosetError("No version folder") }
        let copy = try String(contentsOf: folder.appendingPathComponent(chapter), encoding: .utf8)
        try require(
            copy == original
                && FileManager.default.fileExists(atPath: folder.appendingPathComponent("main.tex").path)
                && !folder.path.hasPrefix(alice.root.path + "/") && guest.string == edited + later,
            "Folder copy should contain the exact earlier version in a separate folder")
        guard let figure = history.files.first(where: { $0.file.path == "figures/cosets.pdf" }) else {
            throw CosetError("Historical figure missing")
        }
        history.open(figure)
        try await wait("embedded PDF preview") {
            history.comparison?.image != nil && history.comparison?.referenceImage != nil && !history.loading
        }
        try require((history.comparison?.image?.width ?? 0) <= 1024, "Unbounded PDF preview")
        try await Task.sleep(nanoseconds: 260_000_000)
        if let sheet = window.attachedSheet { capture(sheet, "ProjectFigure") }
        history.compare(with: nil)
        try await wait("restore from a named draft") {
            history.comparison?.diff.changes.count == 2 && !history.loading && !history.changed
        }
        history.chosen.insert(0)
        let final = "It follows that $G/H$ is the image of $G$.\n"
        guest.replace(NSRange(location: guest.string.utf16.count, length: 0), with: final)
        try await wait("coauthor edit during project comparison") {
            history.changed && writer.string == edited + later + final
        }
        try require(!history.canRestoreFile && history.proposal == nil, "Could restore a stale comparison")
        history.restore(whole: true)
        try require(!history.applying, "A stale full-file restore was submitted")
        history.load()
        try await wait("reloaded timeline") {
            !history.loading && history.versions.contains { $0.id == saved.id && $0.name == name }
        }
        history.select(saved)
        try await wait("latest project comparison") {
            history.comparison?.reference == edited + later + final && !history.loading && !history.changed
        }
        guard let chosen = history.comparison?.diff.changes.first(where: { $0.edit.text == "surjective " }) else {
            throw CosetError("Expected recoverable theorem statement")
        }
        try require(history.fileID == id && history.chosen.isEmpty, "Wrong file or stale check mark")
        history.chosen.insert(chosen.id)
        let wanted = original + later + final
        try require(history.proposal?.result == wanted, "Preview lost a later contribution")
        try await Task.sleep(nanoseconds: 350_000_000)
        if let sheet = window.attachedSheet { capture(sheet, "ProjectHistory") }
        history.display = .result
        try await Task.sleep(nanoseconds: 300_000_000)
        if let sheet = window.attachedSheet { capture(sheet, "ProjectResult") }
        history.restore(whole: false)
        try await wait("shared selective restore preserves later contributions") {
            writer.string == wanted && guest.string == wanted && alice.synced && bob.synced
                && window.attachedSheet == nil
        }
        bob.showProjectHistory()
        guard let peer = bob.timeline else { throw CosetError("Peer history missing") }
        peer.filter(named: true)
        try await wait("shared name on other Mac") {
            !peer.loading && peer.selected?.name == name && peer.comparison?.version == original
                && peer.comparison?.reference == wanted && peer.other == nil
        }
        try require(
            peer.selected?.heads == saved.heads && peer.versions.allSatisfy { $0.kind == "named" },
            "Mismatched shared name")
        bob.sheet = nil
        try await wait("close peer project history") { bob.window?.attachedSheet == nil }
        output("PASS  Project timeline, name on both Macs, older comparisons and private folder export")
        output("PASS  Stale restore blocked, selective undo of external edit keeps both later contributions")
        try await checkCheckout(alice, writer, guest, window)
    }

    @MainActor static func checkLiveBranches(
        _ alice: Project, _ bob: Project, _ writer: SourceView, _ guest: SourceView
    ) async throws {
        guard let window = alice.window else { throw CosetError("No branch window") }
        alice.select(alice.masterID)
        bob.select(bob.masterID)
        try await wait("ready to create a branch") {
            alice.synced && bob.synced && writer.string == guest.string && !writer.string.isEmpty
        }
        let git = GitRunner(folder: alice.root)
        func commit(_ message: String) async throws {
            try git.run(["add", "--", "main.tex"])
            try git.run([
                "-c", "core.hooksPath=/dev/null", "-c", "user.name=Test Writer",
                "-c", "user.email=writer@example.invalid", "-c", "commit.gpgSign=false",
                "commit", "-m", message,
            ])
            // A real commit briefly holds index.lock. Wait for the service
            // to process that filesystem event and confirm it's clear.
            var saved = false
            alice.saveNow { saved = true }
            try await wait("checkout clear after commit") {
                saved && !alice.checkoutBlocked && writer.isEditable && alice.synced
            }
        }
        try await commit("Main version")
        let original = writer.string
        let title = "Cosets and partitions"
        let label = "A proof by counting"
        try require(original.contains(title), "Missing example title")
        alice.showLiveBranches()
        try await wait("Mac live branch chooser") { window.attachedSheet != nil && alice.git.state.repository }
        alice.createBranch("proof")
        try await wait("Mac switch to proof") {
            !alice.switchingBranch && alice.liveName == "proof" && writer.isEditable
                && alice.git.state.branch == "proof" && window.attachedSheet == nil
                && bob.liveBranches.contains { $0.id == alice.liveID && $0.author == "noether" }
        }
        let draftID = alice.liveID
        try require(!draftID.isEmpty && bob.liveID.isEmpty && !writer.history.canUndo, "Undo escaped main")
        try require(writer.string == original && guest.string == original, "Missing fork text")
        writer.replace((writer.string as NSString).range(of: title), with: label)
        guest.replace(NSRange(location: 0, length: 0), with: "% on main\n")
        let main = "% on main\n" + original
        let proof = original.replacingOccurrences(of: title, with: label)
        try await wait("two live branches with separate previews", timeout: 18) {
            alice.synced && bob.synced && alice.peers.isEmpty && bob.peers.isEmpty
                && writer.string == proof && guest.string == main
                && alice.preview?.document?.page(at: 0)?.string?.contains(label) == true
                && bob.preview?.document?.page(at: 0)?.string?.contains(title) == true
        }
        capture(window, "BranchEditor")
        try await commit("An alternative proof")
        writer.replace(NSRange(location: 0, length: 0), with: "% ahead of Git\n")
        alice.showLiveBranches()
        try await wait("live branches visible") { window.attachedSheet != nil && alice.synced }
        try await Task.sleep(nanoseconds: 300_000_000)
        if let sheet = window.attachedSheet { capture(sheet, "LiveBranches") }
        alice.switchBranch(to: "")
        try await wait("coauthors together on original Git branch", timeout: 18) {
            alice.synced && alice.liveID.isEmpty && alice.git.state.branch == "main" && !alice.switchingBranch
                && writer.isEditable && writer.string == main && guest.string == main && !alice.peers.isEmpty
                && alice.preview?.document?.page(at: 0)?.string?.contains(title) == true
        }
        try require(!writer.history.canUndo, "An old undo followed the writer to main")
        bob.switchBranch(to: draftID)
        let current = "% ahead of Git\n" + proof
        try await wait("coauthor on a live branch without local Git") {
            bob.liveID == draftID && bob.synced && guest.string == current && guest.isEditable
        }
        guest.replace(NSRange(location: 0, length: 0), with: "% reviewed\n")
        let revised = "% reviewed\n" + current
        try await wait("later proof saved by second writer") {
            alice.synced && bob.synced && guest.string == revised && writer.string == main
        }
        alice.switchBranch(to: draftID)
        try await wait("newer shared version over local proof checkout") {
            alice.liveID == draftID && alice.git.state.branch == "proof" && writer.string == revised
                && writer.isEditable && alice.peers.first?.name == "hilbert"
                && bob.peers.first?.name == "noether"
        }
        let head = try git.run(["show", "HEAD:main.tex"], trim: false)
        let disk = try String(contentsOf: alice.root.appendingPathComponent("main.tex"), encoding: .utf8)
        try require(head == proof && disk == revised, "The Git commit or its live overlay was changed")
        alice.switchBranch(to: "")
        bob.switchBranch(to: "")
        try await wait("Mac writers return to main") {
            alice.synced && bob.synced && alice.liveName == "main" && bob.liveName == "main"
                && writer.string == main && guest.string == main && writer.isEditable && guest.isEditable
        }
        try require(alice.issue.isEmpty && bob.issue.isEmpty, "Branch issue \(alice.issue) \(bob.issue)")
        output("PASS  Mac live branches, Git overlays, separate undo, PDFs and cursors, and a guest without Git")
    }

    @MainActor static func checkCheckout(
        _ p: Project, _ writer: SourceView, _ guest: SourceView, _ window: NSWindow
    ) async throws {
        let git = GitRunner(folder: p.root)
        try git.run(["init", "-b", "main"])
        try git.run([
            "-c", "core.hooksPath=/dev/null", "-c", "user.name=Test Writer",
            "-c", "user.email=writer@example.invalid", "-c", "commit.gpgSign=false",
            "commit", "--allow-empty", "-m", "New draft",
        ])
        var pinned = false
        p.saveNow { pinned = true }
        try await wait("pinned checkout") { pinned && writer.isEditable && p.synced }
        // Simulate an edit that the editor accepts just before the disk scan
        // notices an index lock. The service must publish a retry transition.
        let lock = p.root.appendingPathComponent(".git/index.lock")
        let prior = writer.string
        try Data().write(to: lock, options: .withoutOverwriting)
        writer.replace(NSRange(location: prior.utf16.count, length: 0), with: "% first\n")
        writer.replace(NSRange(location: writer.string.utf16.count, length: 0), with: "% second\n")
        try await wait("outbox paused for Git") { p.unsent == 2 && p.checkoutBlocked && !writer.isEditable }
        try FileManager.default.removeItem(at: lock)
        try await wait("queued changes sent after index unlock") {
            p.synced && p.unsent == 0 && writer.isEditable && p.issue.isEmpty
                && writer.string == prior + "% first\n% second\n" && guest.string == writer.string
        }
        try git.run(["-c", "core.hooksPath=/dev/null", "switch", "-c", "experiment"])
        try await wait("Git switch makes project read only") {
            p.checkoutBlocked && !writer.isEditable && p.syncError.contains("Return to main")
        }
        if let view = window.contentView {
            var area = view.bounds
            area.size.height = 140
            if !view.isFlipped { area.origin.y = view.bounds.maxY - area.height }
            capture(view, in: area, "GitCheckout")
        }
        try git.run(["-c", "core.hooksPath=/dev/null", "switch", "main"])
        try await wait("return to pinned checkout") { !p.checkoutBlocked && writer.isEditable && p.synced }
        output("PASS  Git checkout warning, read-only editor and automatic return to the shared branch")
    }
}

extension QA {
    @MainActor static func checkFileSteps(
        _ alice: Project, _ bob: Project, _ writer: SourceView, _ guest: SourceView
    )
        async throws
    {
        guard let window = alice.window else { throw CosetError("No history window") }
        let start = (1...1248).map { "% Paragraph \($0).\n" }.joined() + "\\section{Group actions}\n\n"
        let lemma = "The orbit of $x$ is in bijection with $G/G_x$.\n"
        let proof = "\\begin{proof}\nThe map $gG_x \\mapsto gx$ is well defined and bijective.\n\\end{proof}\n"
        try alice.makeFile("sections/orbits.tex", text: start)
        let id = alice.activeID
        try await wait("long source ready") { bob.sources[id] == start && alice.synced }
        bob.select(id)
        writer.replace(NSRange(location: start.utf16.count, length: 0), with: lemma)
        try await wait("first orbit revision") { guest.string == start + lemma && alice.synced }
        // Another file changes between these two revisions. A project
        // sequence minus one would pick the wrong baseline.
        try bob.makeFile("notes/revision.txt", text: "Check the orbit notation.")
        let note = bob.activeID
        try await wait("interleaved event") { alice.file(note) != nil && bob.synced }
        bob.select(id)
        let before = start + lemma
        writer.replace(NSRange(location: before.utf16.count, length: 0), with: proof)
        let after = before + proof
        for n in 1...78 {
            writer.replace(NSRange(location: writer.string.utf16.count, length: 0), with: "% \(n)\n")
        }
        // Every older comparison with today's file will start with the
        // same new title. Step-by-step browsing must show only the proof.
        writer.replace((writer.string as NSString).range(of: "Group actions"), with: "Orbits and stabilizers")
        let live = writer.string
        try await wait("82 revisions settled", timeout: 20) { guest.string == live && alice.synced && bob.synced }
        alice.showHistory(id)
        guard let browser = alice.historyBrowser else { throw CosetError("Missing File History browser") }
        try await wait("grouped typing starts at its predecessor") {
            !browser.loading && browser.comparison?.readOnly == true && browser.comparison?.selected == live
        }
        try require(
            browser.comparison?.baseline == start && browser.comparison?.version.count == 81,
            "Grouped comparison missed the beginning of a typing burst")
        guard let burst = browser.revisions.first, let firstStep = burst.members.last else {
            throw CosetError("Missing steps in a grouped revision")
        }
        try require(burst.members.count == 81, "A group was cut at the 80-row page boundary")
        try require(
            burst.author.username == "noether" && burst.members.allSatisfy { $0.author.username == "noether" },
            "The group and its individual edits should show the same writer")
        browser.inspect(burst)
        try await wait("group and final step use distinct baselines") {
            !browser.loading && browser.comparison?.version.id == burst.members.first?.id
                && browser.comparison?.diff.changes.first?.line == 1249
                && browser.comparison?.selected == live && browser.comparison?.baseline != start
        }
        browser.select(firstStep)
        try await wait("first step in group") {
            !browser.loading && browser.comparison?.baseline == start && browser.comparison?.selected == before
        }
        browser.toggleMembers(burst)
        try await wait("collapse returns to net change") {
            !browser.loading && browser.selection == burst.id && browser.openGroups.isEmpty
                && browser.comparison?.baseline == start && browser.comparison?.selected == live
        }
        browser.toggleGrouping()
        try await wait("unfolded first page") {
            !browser.loading && browser.more && browser.revisions.count == 80 && browser.comparison != nil
        }
        let edge = browser.revisions.last!
        browser.select(edge)
        try await wait("predecessor across page boundary") {
            browser.comparison?.version.id == edge.id && browser.comparison?.selected == after
                && browser.comparison?.baseline == before && !browser.loading
        }
        guard let pair = browser.comparison, let prior = pair.previous else {
            throw CosetError("No preceding page")
        }
        try require(
            edge.seq - prior.seq > 1 && pair.diff.changes.count == 1
                && pair.diff.changes[0].inserted == proof && pair.diff.changes[0].line == 1252
                && browser.revisions.count == 80 && browser.more, "Wrong change or pagination jump")
        browser.load(older: true)
        try await wait("older entries") { !browser.loading && browser.revisions.count == 82 && !browser.more }
        browser.select(browser.revisions.last!)
        try await wait("first available version") {
            browser.comparison?.first == true && browser.display == .version
                && browser.comparison?.selected == start
        }
        browser.select(browser.revisions[2])
        browser.select(browser.revisions[1])
        browser.select(edge)
        try await wait("latest click wins") {
            browser.comparison?.version.id == edge.id && browser.comparison?.baseline == before
                && browser.comparison?.selected == after && !browser.loading
        }
        guest.replace(NSRange(location: 0, length: 0), with: "% Coauthor note.\n")
        try await wait("live typing leaves earlier comparison intact") {
            writer.string == "% Coauthor note.\n" + live && !browser.changed
                && browser.comparison?.baseline == before
        }
        browser.compare(with: .current)
        try await wait("compare with current uses latest text") {
            browser.comparison?.selected == after && browser.comparison?.baseline == writer.string
                && browser.comparison?.readOnly == false && !browser.changed
        }
        try require((browser.comparison?.diff.changes.count ?? 0) > 1, "Missing current differences")
        browser.chosen.insert(0)
        browser.compare(with: .previous)
        try await wait("switch clears proposal") {
            browser.comparison?.readOnly == true && browser.chosen.isEmpty && browser.comparison?.selected == after
        }
        // Capture the newest two steps near the top of the list.
        browser.select(browser.revisions.first!)
        try await wait("latest title change") {
            browser.comparison?.selected == live && browser.comparison?.diff.changes.first?.line == 1249
        }
        try await Task.sleep(nanoseconds: 300_000_000)
        if let sheet = window.attachedSheet { capture(sheet, "RevisionChanges") }
        browser.display = .version
        try await Task.sleep(nanoseconds: 300_000_000)
        if let sheet = window.attachedSheet { capture(sheet, "RevisionAfter") }
        alice.sheet = nil
        try await wait("close revision browser") { window.attachedSheet == nil }
        // Recreate a series of delete/paste and undo/redo operations. Every
        // draft must remain readable and recoverable without a live edit.
        let unchanged = writer.string
        let title = "Orbits and stabilizers"
        let alternate = "An orbit of a group action"
        let offset = (unchanged as NSString).range(of: title).location
        let draft = unchanged.replacingOccurrences(of: title, with: alternate)
        let blank = unchanged.replacingOccurrences(of: title, with: "")
        writer.history.beginUndoGrouping()
        writer.replace(NSRange(location: offset, length: title.utf16.count), with: "")
        writer.replace(NSRange(location: offset, length: 0), with: alternate)
        writer.history.endUndoGrouping()
        for i in 0..<4 {
            if i > 0 { writer.history.redo() }
            try require(writer.string == draft, "A grouped edit lost text")
            writer.history.undo()
            try require(writer.string == unchanged, "Undo did not put the entire title back")
        }
        try await wait("cancelled edits synced") {
            alice.unsent == 0 && guest.string == unchanged && alice.synced && bob.synced
        }
        alice.showHistory(id)
        guard let folded = alice.historyBrowser else { throw CosetError("Missing grouped history") }
        try await wait("a cancelled group and its predecessor") {
            window.attachedSheet != nil && !folded.loading && folded.revisions.count > 1
                && folded.comparison?.version.id == folded.revisions[1].id
        }
        let cycle = folded.revisions[0]
        try require(
            cycle.members.count == 16 && cycle.unchangedSince == folded.revisions[1].seq,
            "Lost a draft or folded a change by another writer")
        folded.select(cycle)
        try await wait("read-only net effect of the cycle") {
            !folded.loading && folded.comparison?.baseline == unchanged
                && folded.comparison?.selected == unchanged && folded.comparison?.diff.changes.isEmpty == true
        }
        try await Task.sleep(nanoseconds: 200_000_000)
        if let sheet = window.attachedSheet { capture(sheet, "HistoryGrouped") }
        folded.inspect(cycle)
        try await wait("latest step in the cycle") { !folded.loading && folded.comparison?.baseline == blank }
        folded.select(cycle.members[2])
        try await wait("intermediate draft in a cancelled group") {
            !folded.loading && folded.comparison?.baseline == blank && folded.comparison?.selected == draft
                && folded.comparison?.readOnly == true
        }
        try await Task.sleep(nanoseconds: 200_000_000)
        if let sheet = window.attachedSheet { capture(sheet, "HistorySteps") }
        folded.compare(with: .current)
        try await wait("preview one intermediate version") {
            !folded.loading && folded.comparison?.baseline == unchanged && folded.comparison?.selected == draft
        }
        folded.chosen = [0]
        try require(folded.canApply && folded.proposal?.result == draft, "Could not recover a cancelled draft")
        folded.toggleMembers(cycle)
        try await wait("collapse cancels the proposal") {
            !folded.loading && folded.selection == cycle.id && folded.chosen.isEmpty && !folded.canApply
        }
        try require(guest.string == unchanged && writer.string == unchanged, "Reading a group edited the paper")
        alice.sheet = nil
        try await wait("close grouped history") { window.attachedSheet == nil }
        output("PASS  Net changes, individual edits, cancelled drafts and selective recovery preview")
        try await checkEditOrigin(alice, bob, writer, guest, id: id, other: note)
        try await checkAuthors(alice, bob, writer, guest, id: id, other: note)
        try alice.remove(id)
        try alice.remove(note)
        try await wait("discard isolated revision example") { bob.file(id) == nil && bob.file(note) == nil }
        output(
            "PASS  Individual and grouped revisions, previous page, unrelated files, live edits and guarded restore"
        )
    }

    @MainActor static func checkAuthors(
        _ alice: Project, _ bob: Project, _ writer: SourceView, _ guest: SourceView, id: String, other: String
    ) async throws {
        guard let window = alice.window, let scroll = writer.enclosingScrollView else {
            throw CosetError("No editor for line authors")
        }
        func click(_ row: Int, in ruler: LineAuthorRuler, continuation: Bool = false) throws {
            guard let line = writer.position(writer.starts[row]) else { throw CosetError("Missing source line") }
            let rect = ruler.convert(line, from: writer)
            let point = CGPoint(x: ruler.bounds.midX, y: rect.midY + (continuation ? line.height : 0))
            try require(ruler.bounds.contains(point), "Attribution outside the viewport")
            try require(
                ruler.view(ruler, stringForToolTip: 0, point: point, userData: nil).contains("line \(row + 1)\n"),
                "The author tooltip does not match the visible line")
            guard
                let event = NSEvent.mouseEvent(
                    with: .leftMouseDown, location: ruler.convert(point, to: nil), modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                    context: nil, eventNumber: 1, clickCount: 1, pressure: 1)
            else { throw CosetError("Missing click event") }
            ruler.mouseDown(with: event)
        }
        let initial = writer.string
        let mode = alice.layout
        alice.layout = .source
        writer.restore(.zero)
        alice.showLineAuthors = true
        try await wait("authors for a long paper") {
            writer.authorRuler?.ready == true && scroll.rulersVisible && writer.authorRuler?.window === window
        }
        let paragraph = (initial as NSString).range(of: "% Paragraph 1.")
        try require(paragraph.location != NSNotFound, "Missing first paragraph")
        let earlyLine = writer.row(containing: paragraph.location)
        guard let ruler = writer.authorRuler, let early = ruler.contributions(at: earlyLine).first else {
            throw CosetError("First revision did not get a link.")
        }
        writer.restore(.zero)
        try require(ruler.bounds.width > 80 && ruler.clipsToBounds, "Missing author gutter \(ruler.bounds)")
        try require(
            early.author.username == "noether" && ruler.contributions(at: 1).first?.author.username == "hilbert",
            "The coauthor's inserted note shifted the original attribution")
        try click(earlyLine, in: ruler)
        try await wait("first revision outside the newest 80") {
            window.attachedSheet != nil && alice.historyBrowser?.comparison?.version.seq == early.revision
        }
        try require(
            alice.historyBrowser?.comparison?.first == true && alice.historyBrowser?.listCurrent == false,
            "A link to the first revision should not claim it's the latest")
        alice.sheet = nil
        try await wait("close first linked edit") { window.attachedSheet == nil }
        try require(writer.string == initial && initial == guest.string, "Inspecting a line wrote to the paper")
        let start = #"""
            \section{Cosets and orbits}
            Let $G$ act on a set $X$ and let $x\in X$.
            Write $G_x$ for the stabilizer of $x$.

            \begin{proposition}
            The orbit of $x$ is in bijection with $G/G_x$.
            \end{proposition}

            """# + "\n"
        let proof = #"""
            \begin{proof}
            Send a coset $gG_x$ to the point $gx$.
            Two elements $g,h\in G$ have the same image precisely when $h^{-1}g\in G_x$.
            Hence the map is well defined and injective.
            Every point of the orbit has this form.
            \end{proof}
            """# + "\n"
        writer.replace(NSRange(location: 0, length: initial.utf16.count), with: start)
        try require(ruler.contributions(at: 1).isEmpty, "A pending rewrite reused stale attribution")
        try await wait("short author example") { guest.string == start && alice.synced && ruler.ready }
        guest.replace(NSRange(location: start.utf16.count, length: 0), with: proof)
        try await wait("shared proof attribution") {
            writer.string == start + proof && bob.synced
                && ruler.contributions(at: 9).first?.author.username == "hilbert"
        }
        let addition = "left "
        let pos = (writer.string as NSString).range(of: "coset $gG_x$").location
        writer.replace(NSRange(location: pos, length: 0), with: addition)
        let result = (start + proof).replacingOccurrences(of: "a coset", with: "a left coset")
        try await wait("shared line with two contributors") {
            guest.string == result && alice.synced && bob.synced
                && ruler.contributions(at: 9).map { $0.author.username } == ["noether", "hilbert"]
        }
        try require(ruler.contributions(at: 8).first?.author.username == "hilbert", "Lost the proof author")
        writer.restore(.zero)
        window.makeKeyAndOrderFront(nil)
        window.makeFirstResponder(writer)
        try await Task.sleep(nanoseconds: 260_000_000)
        capture(window, "LineAuthors")
        alice.layout = .split
        try await Task.sleep(nanoseconds: 260_000_000)
        capture(scroll, in: scroll.bounds, "AuthorMargin")
        guard let wrapped = writer.position(writer.starts[10]), let next = writer.position(writer.starts[11]) else {
            throw CosetError("Missing wrapped line in split editor")
        }
        try require(next.minY > wrapped.maxY, "Expected a wrapped line in the split editor")
        let menu = ruler.contributorMenu(row: 9)
        try require(
            menu.items.count == 3 && menu.items[1].title.hasPrefix("@noether")
                && menu.items[2].title.hasPrefix("@hilbert"), "Missing contributor menu")
        menu.performActionForItem(at: 2)
        try await wait("click through to the exact proof addition") {
            guard let pair = alice.historyBrowser?.comparison else { return false }
            return window.attachedSheet != nil && pair.version.author.username == "hilbert"
                && pair.baseline == start && pair.selected == start + proof && pair.readOnly
        }
        try await Task.sleep(nanoseconds: 230_000_000)
        if let sheet = window.attachedSheet { capture(sheet, "AuthorHistory") }
        alice.historyBrowser?.showAll()
        try await wait("return to all versions") {
            alice.historyBrowser?.focusedRevision == nil && alice.historyBrowser?.comparison?.selected == result
                && alice.historyBrowser?.comparison?.version.author.username == "noether"
        }
        alice.sheet = nil
        try await wait("dismiss author history") { window.attachedSheet == nil }
        try click(10, in: ruler, continuation: true)
        try await wait("click on wrapped continuation") {
            window.attachedSheet != nil && alice.historyBrowser?.comparison?.selected == start + proof
        }
        alice.sheet = nil
        try await wait("dismiss wrapped line author") { window.attachedSheet == nil }
        alice.select(other)
        try await wait("switch author tabs") {
            writer.fileID == other && ruler.contributions(at: 0).first?.author.username == "hilbert"
        }
        menu.performActionForItem(at: 1)
        try require(alice.historyBrowser == nil, "An old contributor link crossed tabs")
        alice.select(id)
        try await wait("restore attribution after tab switch") {
            writer.fileID == id && ruler.contributions(at: 9).count == 2
        }
        alice.showLineAuthors = false
        alice.layout = mode
        try await wait("disable line authors") { !scroll.rulersVisible && !ruler.ready }
        try require(writer.string == result && guest.string == result, "The author gutter changed the text")
        output(
            "PASS  Mac line authors, mixed lines, exact edit links across pages, tab isolation and no stale clicks")
    }

    @MainActor static func checkEditOrigin(
        _ alice: Project, _ bob: Project, _ writer: SourceView, _ guest: SourceView, id: String, other: String
    ) async throws {
        func request(_ p: Project, _ body: JSON) async throws -> JSON {
            try await withCheckedThrowingContinuation { continuation in
                p.service.send(body) { continuation.resume(with: $0) }
            }
        }
        func positions(_ p: Project) async throws -> [Int] {
            let result = try await request(p, ["op": "history", "id": id, "expanded": true])
            return result.array("revisions").map { $0.int("seq") }
        }
        let part = String(repeating: "A distinct lemma.\n", count: 59) + "End of lemma"
        let paragraph = String(repeating: "The stabilizer fixes the base point.\n", count: 22) + "QED."
        let footer = "\nSome later text by the coauthor.\n"
        let base = writer.string + part + footer
        writer.replace(NSRange(location: writer.string.utf16.count, length: 0), with: part + footer)
        try await wait("new passage settled") {
            guest.string == base && alice.unsent == 0 && alice.synced && bob.synced
        }
        let oldA = try await positions(alice)
        let oldB = try await positions(bob)
        let note = "% Earlier note.\n"
        guest.setSelectedRange((guest.string as NSString).range(of: part))
        writer.replace(NSRange(location: 0, length: 0), with: note)
        try await wait("shifted remote selection") { guest.string == note + base && alice.synced && bob.synced }
        try require(
            guest.selectedRange() == (guest.string as NSString).range(of: part),
            "Selection moved to a different passage")
        // Use a private pasteboard. Never touch the user's clipboard.
        let paste = NSPasteboard.withUniqueName()
        defer { paste.releaseGlobally() }
        paste.setString(paragraph, forType: .string)
        let accepted = guest.readSelection(from: paste, type: .string)
        let final = note + base.replacingOccurrences(of: part, with: paragraph)
        try require(accepted && guest.string == final, "AppKit replaced a different passage")
        try await wait("selection replacement synced") {
            writer.string == final && guest.string == final && bob.unsent == 0 && alice.synced && bob.synced
        }
        let editsA = try await positions(alice)
        let editsB = try await positions(bob)
        let n = editsA.prefix { $0 > oldA[0] }.count
        let m = editsB.prefix { $0 > oldB[0] }.count
        output("INFO  One coauthor insertion plus one native selection paste produced \(n) and \(m) records")
        try require(n == m && (2...3).contains(n), "Unexpected number of writes from an insertion and paste")

        bob.sharing(["op": "pause"])
        try await wait("pause for echo test") { bob.paused }
        for p in [alice, bob] {
            p.select(other)
            p.select(id)
            _ = try await request(p, ["op": "flush"])
        }
        bob.sharing(["op": "resume"])
        try await wait("resume for echo test") { !bob.paused && bob.synced && alice.synced }
        for _ in 0..<3 {
            for p in [alice, bob] {
                _ = try await request(p, ["op": "flush"])
                _ = try await request(p, ["op": "history", "id": id, "members": true])
            }
        }
        let afterA = try await positions(alice)
        let afterB = try await positions(bob)
        try require(
            editsA == afterA && editsB == afterB && guest.string == final && writer.string == final,
            "Redisplay, projection, history or reconnection created an unrequested edit")
        output(
            "PASS  Remote selection, native paste, tab changes, saves, reconnect and history generated no extra edits"
        )
    }
}
