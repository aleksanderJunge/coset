import AppKit
import SwiftUI

struct ActivationView: View {
    @ObservedObject var library: ProjectLibrary
    @State private var key = ""
    @State private var name = ""
    @State private var replaceKey = false
    @State private var error = ""
    @FocusState private var focused: Bool
    private var ready: Bool { library.staged && !replaceKey }
    private var canonical: String { Account.canonical(name) }
    var body: some View {
        VStack {
            Spacer(minLength: 0)
            VStack(alignment: .leading, spacing: 15) {
                HStack(spacing: 12) {
                    Image(systemName: "person.crop.circle.badge.checkmark").font(.system(size: 25))
                        .frame(width: 48, height: 48).foregroundStyle(Paint.accent)
                        .background(Paint.selected, in: RoundedRectangle(cornerRadius: 13))
                    VStack(alignment: .leading, spacing: 5) {
                        Text("Activate Coset").font(.system(size: 22, weight: .semibold, design: .serif))
                        Text("Coauthors will invite you by username.").foregroundStyle(Paint.faint)
                    }
                }
                .padding(.bottom, 5)
                VStack(alignment: .leading, spacing: 7) {
                    Text("Username").fontWeight(.medium)
                    HStack(spacing: 4) {
                        Text("@").foregroundStyle(Paint.faint)
                        TextField("username", text: $name).textFieldStyle(.plain)
                            .autocorrectionDisabled().focused($focused)
                    }
                    .padding(.horizontal, 11).frame(height: 36)
                    .background(Paint.paper, in: RoundedRectangle(cornerRadius: 8))
                    .overlay(
                        RoundedRectangle(cornerRadius: 8)
                            .stroke(focused ? Paint.accent : Paint.line, lineWidth: focused ? 1.5 : 1))
                    Text("3–24 letters, numbers or underscores. Start with a letter.").font(.system(size: 11.5))
                        .foregroundStyle(Paint.faint)
                }
                if ready {
                    HStack(spacing: 7) {
                        Image(systemName: "checkmark.circle.fill")
                        Text("Activation key ready on this Mac")
                        Spacer(minLength: 4)
                        Button("Change") { replaceKey = true }.buttonStyle(.plain).underline()
                    }
                    .foregroundStyle(Paint.accent).font(.system(size: 12.5))
                } else {
                    VStack(alignment: .leading, spacing: 7) {
                        Text("Activation key").fontWeight(.medium)
                        SecureField("Enter your one-time key", text: $key).textFieldStyle(.plain)
                            .padding(.horizontal, 11).frame(height: 36)
                            .background(Paint.panel, in: RoundedRectangle(cornerRadius: 8))
                            .overlay(RoundedRectangle(cornerRadius: 8).stroke(Paint.line))
                        Text("Request a key from your Coset administrator.").font(.system(size: 11.5))
                            .foregroundStyle(Paint.faint)
                    }
                }
                if !error.isEmpty {
                    Text(error).foregroundStyle(Paint.alert).font(.callout)
                        .fixedSize(horizontal: false, vertical: true)
                }
                HStack {
                    if library.canRestore {
                        Button("Restore Account…") { library.sheet = .recovery(.restore) }
                            .buttonStyle(.plain).foregroundStyle(Paint.accent)
                    }
                    Spacer()
                    Button(library.busy ? "Activating…" : "Activate Coset") { activate() }.buttonStyle(MainButton())
                        .keyboardShortcut(.defaultAction)
                        .disabled(
                            library.busy || !Account.valid(canonical)
                                || (!ready && key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty))
                }
                .padding(.top, 3)
            }
            .frame(maxWidth: 385).padding(25)
            .background(Paint.paper, in: RoundedRectangle(cornerRadius: 16))
            .overlay(RoundedRectangle(cornerRadius: 16).stroke(Paint.line))
            .shadow(color: Color.black.opacity(0.035), radius: 12, y: 4)
            Spacer(minLength: 8)
        }
        .padding(.horizontal, 18).padding(.bottom, 35).frame(maxWidth: .infinity, maxHeight: .infinity)
        .onAppear {
            if name.isEmpty { name = library.account?.pendingName ?? "" }
            focused = true
        }
    }
    private func activate() {
        guard !library.busy else { return }
        library.busy = true
        let activation = ready ? (library.account?.pendingKey ?? "") : key
        let user = canonical
        error = ""
        Task { @MainActor in
            do {
                try await library.register(name: user, key: activation)
                key = ""
                library.busy = false
                library.refresh()
            } catch {
                library.busy = false
                replaceKey = true
                key = activation
                self.error = error.localizedDescription
            }
        }
    }
}

struct NewProjectSheet: View {
    @ObservedObject var library: ProjectLibrary
    @State private var name = ""
    @State private var issue = ""
    @FocusState private var focused: Bool
    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            PanelHeading(icon: "doc.badge.plus", title: "New Project", detail: "Owned by @" + library.username)
            VStack(alignment: .leading, spacing: 8) {
                Text("Project name").fontWeight(.medium)
                TextField("Untitled Paper", text: $name).textFieldStyle(.roundedBorder).controlSize(.large)
                    .focused($focused)
                Text("Coset creates a project with main.tex. You can choose a local folder next, or open it later.")
                    .foregroundStyle(Paint.faint).font(.callout).lineSpacing(2)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if !issue.isEmpty {
                Text(issue).foregroundStyle(Paint.alert).font(.callout).fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Spacer()
                Button("Cancel") { library.sheet = nil }.keyboardShortcut(.cancelAction).disabled(library.busy)
                Button(library.busy ? "Creating…" : "Create Project") { create() }.buttonStyle(MainButton())
                    .keyboardShortcut(.defaultAction)
                    .disabled(library.busy || name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .frame(width: 392).padding(24).interactiveDismissDisabled(library.busy).onAppear { focused = true }
    }
    private func create() {
        guard !library.busy else { return }
        library.busy = true
        issue = ""
        Task { @MainActor in
            do {
                let p = try await library.create(name: name)
                library.busy = false
                library.sheet = nil
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
                    if CosetApp.shared.libraryWindow?.isVisible == true && library.sheet == nil { library.open(p) }
                }
            } catch {
                library.busy = false
                issue = error.localizedDescription
            }
        }
    }
}

struct AccountSheet: View {
    @ObservedObject var library: ProjectLibrary
    var body: some View {
        VStack(alignment: .leading, spacing: 17) {
            HStack(spacing: 12) {
                if library.active {
                    UserBadge(name: library.username, size: 45)
                    VStack(alignment: .leading, spacing: 4) {
                        Text("@" + library.username).font(.system(size: 18, weight: .semibold))
                        Text("Coset account").foregroundStyle(Paint.faint)
                    }
                } else {
                    PanelHeading(
                        icon: "person.crop.circle", title: "Account",
                        detail: library.loaded ? "Activate Coset to join shared projects." : library.accountStatus)
                }
                Spacer()
            }
            if library.active {
                Text(
                    "Your account is stored in this Mac’s login Keychain. Give a project owner your username to receive an invitation."
                )
                .foregroundStyle(Paint.body).fixedSize(horizontal: false, vertical: true)
                VStack(alignment: .leading, spacing: 9) {
                    HStack {
                        Label("Account recovery", systemImage: "lock.shield").fontWeight(.semibold)
                        Spacer()
                        if let date = library.recoveryChecked {
                            Text("Verified " + date.formatted(date: .abbreviated, time: .omitted))
                                .font(.caption).foregroundStyle(Paint.accent)
                                .help("Last successful verification on this Mac")
                        }
                    }
                    Text("Keep access to your shared projects if you move to another Mac.")
                        .font(.callout).foregroundStyle(Paint.faint).fixedSize(horizontal: false, vertical: true)
                    HStack(spacing: 8) {
                        Button("Create Recovery File…") { library.sheet = .recovery(.create) }
                            .buttonStyle(OutlineButton())
                        Button("Verify File…") { library.sheet = .recovery(.verify) }
                            .buttonStyle(OutlineButton())
                    }
                    .disabled(library.busy)
                }
                .padding(13).background(Paint.panel, in: RoundedRectangle(cornerRadius: 10))
            } else if !library.loaded {
                if library.issue.isEmpty {
                    ProgressView().controlSize(.small)
                } else {
                    Text("Allow Keychain access to check this Mac’s account. You can still open local papers.")
                        .foregroundStyle(Paint.faint).fixedSize(horizontal: false, vertical: true)
                    Button("Try Again") { library.start() }.buttonStyle(OutlineButton())
                }
            } else {
                if library.canRestore {
                    Button("Restore Account…") { library.sheet = .recovery(.restore) }.buttonStyle(OutlineButton())
                }
                Button("Activate Coset…") {
                    library.sheet = nil
                    library.section = .projects
                }
                .buttonStyle(OutlineButton())
            }
            Rule()
            VimControls()
            UpdateOptions()
            HStack {
                Button("Coset Guide") {
                    library.sheet = nil
                    CosetApp.shared.showGuide()
                }
                .buttonStyle(.plain).foregroundStyle(Paint.accent)
                Spacer()
                Button("Done") { library.sheet = nil }.buttonStyle(MainButton()).keyboardShortcut(.cancelAction)
            }
        }
        .frame(width: 400).padding(24)
    }
}
