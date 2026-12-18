import AppKit
import LocalAuthentication
import SwiftUI

enum RecoveryMode: String { case create, verify, restore }

/// One sheet owns the recovery code and the unconfirmed account. Neither
/// object is put in preferences, project state, a URL or the shared log.
@MainActor
final class RecoverySession: ObservableObject {
    enum Step { case intro, keep, enter, confirm, finished }
    let mode: RecoveryMode
    let library: ProjectLibrary
    @Published private(set) var step: Step
    @Published private(set) var file: URL?
    @Published private(set) var working = ""
    @Published private(set) var issue = ""
    @Published private(set) var copied = false
    @Published var revealed = false
    @Published var savedCode = false
    @Published private(set) var typed = ""

    private var closed = false
    private var code: RecoveryCode?
    private var createdDigest: String?
    private var candidate: Account?
    private var work: Task<Void, Never>?
    private var context: LAContext?
    private var copyNumber: Int?
    private var expiry: DispatchWorkItem?
    #if COSET_QA
        let board = NSPasteboard.withUniqueName()
        var permitExport = true
        var copyLifetime: TimeInterval = 60
    #else
        private let board = NSPasteboard.general
        private let copyLifetime: TimeInterval = 60
    #endif

    init(_ mode: RecoveryMode, library: ProjectLibrary) {
        self.mode = mode
        self.library = library
        self.step = mode == .create ? .intro : .enter
    }

    var busy: Bool { !working.isEmpty }
    var hasUnverifiedFile: Bool { code != nil }
    var ready: Bool { file != nil && RecoveryCode(typed) != nil && !busy }
    var username: String { candidate?.username ?? library.username }
    var displayed: String {
        if revealed, let code { return code.formatted }
        return Array(repeating: "••••", count: 8).joined(separator: "-")
    }

    /// A native secure field can commit its existing text a second time
    /// on focus loss. Only an edit may clear a failed verification. Never
    /// let a late callback repopulate a closed or confirmed sheet.
    func editCode(_ value: String) {
        guard !closed, step == .enter, !busy, value != typed else { return }
        guard value.utf8.count <= 160 else {
            typed = ""
            issue = "That’s too much text. Enter just the 32-character recovery code."
            return
        }
        typed = value
        issue = ""
    }

    private func run(_ message: String, _ operation: @escaping @MainActor () async throws -> Void) {
        guard !closed, work == nil else { return }
        issue = ""
        working = message
        work = Task {
            defer {
                working = ""
                work = nil
            }
            do {
                try Task.checkCancellation()
                try await operation()
            } catch {
                if !Task.isCancelled {
                    issue = (error as? CosetError)?.message ?? "Couldn’t complete recovery. Try again."
                }
            }
        }
    }

    private func verifyOwner(_ name: String) async throws {
        #if COSET_QA
            guard permitExport else { throw CosetError("Test authentication was cancelled.") }
        #else
            let check = LAContext()
            context = check
            defer { context = nil }
            let granted = try? await check.evaluatePolicy(
                .deviceOwnerAuthentication, localizedReason: "Create a Coset account recovery file for @\(name).")
            guard granted == true else {
                throw CosetError("Confirm your identity on this Mac to create a recovery file. No file was saved.")
            }
        #endif
    }

    func create(at destination: URL) {
        guard mode == .create, step == .intro, let account = library.account, account.activated else { return }
        run("Creating recovery file…") { [self] in
            try await verifyOwner(account.username)
            try Task.checkCancellation()
            guard library.account?.matches(account) == true else {
                throw CosetError("The account on this Mac changed.")
            }
            let exclusions = library.recoveryExclusions()
            let kit = try account.recovery()
            try await Task.detached(priority: .userInitiated) {
                try RecoveryFile.write(kit.file, to: destination, excluding: exclusions)
            }
            .value
            try Task.checkCancellation()
            issue = ""
            code = kit.code
            file = destination
            createdDigest = kit.file.cosetHash
            step = .keep
        }
    }

    func enterCode() {
        guard step == .keep, savedCode, !busy else { return }
        revealed = false
        step = .enter
    }
    func select(_ url: URL) {
        guard step == .enter, !busy else { return }
        file = url
        issue = ""
    }
    func check() {
        guard step == .enter, let file, ready else { return }
        let input = typed
        run(mode == .restore ? "Checking account…" : "Verifying file…") { [self] in
            let data = try await Task.detached(priority: .userInitiated) { try RecoveryFile.read(file) }.value
            try Task.checkCancellation()
            if let createdDigest, data.cosetHash != createdDigest {
                throw CosetError("Choose the recovery file you just saved.")
            }
            let recovered = try Account(recovering: data, code: input)
            if mode == .restore {
                guard library.canRestore else {
                    throw CosetError("This Mac already has an account or a pending activation.")
                }
                try await DirectoryClient(recovered).confirmRecovery()
                try Task.checkCancellation()
                guard library.canRestore else { throw CosetError("The account on this Mac changed.") }
                // The user must see the authenticated name and explicitly
                // choose to save it. A correct code alone never imports.
                candidate = recovered
                typed = ""
                step = .confirm
            } else {
                guard library.account?.matches(recovered) == true else {
                    throw CosetError("This recovery file belongs to a different Coset account.")
                }
                library.markRecoveryVerified(recovered)
                finish()
            }
        }
    }
    func install() {
        guard mode == .restore, step == .confirm, let candidate else { return }
        run("Restoring account…") { [self] in
            try await library.restoreAccount(candidate)
            finish()
            library.refresh()
        }
    }

    func back() {
        guard !busy else { return }
        issue = ""
        typed = ""
        candidate = nil
        if step == .confirm {
            step = .enter
        } else if step == .enter && code != nil {
            step = .keep
        }
    }
    private func finish() {
        issue = ""
        clearSecrets()
        step = .finished
    }
    /// A restart or a menu command must not dismiss the only copy of a
    /// code while it is being saved. Cancelling via the sheet is explicit.
    func deferQuit() -> Bool {
        guard hasUnverifiedFile || busy else { return false }
        if hasUnverifiedFile {
            issue = "Before quitting, verify this file or choose Close to leave without verifying."
        } else {
            issue = "Finish account recovery before quitting."
        }
        return true
    }
    func close() {
        closed = true
        if library.recoverySession === self { library.recoverySession = nil }
        work?.cancel()
        context?.invalidate()
        clearSecrets()
    }
    private func clearSecrets() {
        clearCopy()
        revealed = false
        typed = ""
        code = nil
        candidate = nil
        createdDigest = nil
        savedCode = false
    }

    /// Copy only on request. Limit Universal Clipboard and mark this as
    /// sensitive for clipboard managers that honor the concealed type.
    func copyCode() {
        guard step == .keep, let code else { return }
        let item = NSPasteboardItem()
        item.setData(Data(), forType: NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType"))
        item.setData(Data(), forType: NSPasteboard.PasteboardType("org.nspasteboard.TransientType"))
        item.setString(code.formatted, forType: .string)
        clearCopy()
        board.prepareForNewContents(with: .currentHostOnly)
        guard board.writeObjects([item]) else {
            issue = "Couldn’t copy the code. Reveal it to save it by hand."
            return
        }
        issue = ""
        copied = true
        copyNumber = board.changeCount
        let clear = DispatchWorkItem { [weak self] in self?.clearCopy() }
        expiry = clear
        DispatchQueue.main.asyncAfter(deadline: .now() + copyLifetime, execute: clear)
    }
    func clearCopy() {
        expiry?.cancel()
        expiry = nil
        if let n = copyNumber, n == board.changeCount { board.clearContents() }
        copyNumber = nil
        copied = false
    }
}
