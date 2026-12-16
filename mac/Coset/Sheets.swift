import AppKit
import SwiftUI

struct SheetContent: View {
    @ObservedObject var p: Project
    let sheet: PresentedSheet
    var body: some View {
        VStack(spacing: 0) {
            switch sheet {
            case .share: SharePanel(p: p)
            case .log: BuildLog(p: p)
            case .git: GitReview(p: p, git: p.git)
            case .newFile, .rename, .delete: FileSheet(p: p, action: sheet)
            case .settings: SettingsSheet(p: p)
            }
            if !p.issue.isEmpty {
                HStack {
                    Image(systemName: "exclamationmark.triangle")
                    Text(p.issue).font(.system(size: 12.5)).textSelection(.enabled)
                        .frame(maxWidth: 430, alignment: .leading)
                    Button("Dismiss") { p.issue = "" }
                }
                .padding(.horizontal, 18).padding(.bottom, 15).foregroundStyle(Paint.alert)
            }
        }
        .tint(Paint.accent)
    }
}

struct PanelHeading: View {
    let icon: String
    let title: String
    let detail: String
    var body: some View {
        HStack(spacing: 13) {
            Image(systemName: icon).font(.system(size: 19, weight: .medium))
                .foregroundStyle(Paint.accent).frame(width: 42, height: 42)
                .background(Paint.selected, in: RoundedRectangle(cornerRadius: 12))
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.system(size: 18, weight: .semibold)).foregroundStyle(Paint.ink)
                Text(detail).font(.system(size: 12.5)).foregroundStyle(Paint.faint).lineLimit(2)
                    .truncationMode(.middle)
            }
            Spacer(minLength: 0)
        }
    }
}

struct SharePanel: View {
    @ObservedObject var p: Project
    @State private var mode = "device"
    @State private var displayName = ""
    @State private var endpoint = UserDefaults.standard.string(forKey: "relayURL") ?? RelayAccess.endpoint
    @State private var credential = ""
    @State private var allowLAN = false
    @State private var background = false
    @State private var invite = ""
    @State private var copied = false
    @State private var waiting = false
    @State private var leaving = false
    @State private var showList = false
    private var explanation: String {
        switch mode {
        case "device": return "Try collaboration with a second local copy. This invite works only on this Mac."
        case "nearby":
            return "Host on this Mac for coauthors on your local network. Your Mac needs to be awake and reachable."
        default:
            return endpoint == RelayAccess.endpoint
                ? "Sync even when coauthors are offline. Creating projects on this server requires an owner key. Guests only need an invite."
                : "Connect to your own persistent Coset relay. Coauthors can sync at different times."
        }
    }
    private var sessionLabel: String {
        switch p.sync.str("mode") {
        case "device": return "This Mac"
        case "nearby": return "Nearby"
        case "hybrid": return "Server + nearby"
        default: return "Shared project"
        }
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 17) {
            PanelHeading(
                icon: p.shared ? "person.2" : "person.badge.plus",
                title: p.shared ? "Collaboration" : "Share Project", detail: p.name)
            Rule()
            if !p.syncError.isEmpty {
                Text(p.syncError).foregroundStyle(Paint.alert).font(.callout).textSelection(.enabled)
            }
            if !p.warnings.isEmpty {
                ForEach(p.warnings.prefix(3), id: \.self) { warning in
                    Text(warning).font(.callout).foregroundStyle(Paint.orange)
                }
                Button("Show Recovered Files") { p.showRecovery() }
            }
            HStack(spacing: 12) {
                Text("Display name").fontWeight(.medium)
                TextField("Your name", text: $displayName).textFieldStyle(.roundedBorder)
                    .onChange(of: displayName) { _, name in
                        if !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                            p.displayName = String(name.prefix(50))
                            p.announce()
                            if name != "Local Guest" { p.defaults.set(p.displayName, forKey: "displayName") }
                        }
                    }
            }
            if p.shared { connected } else { setup }
            Rule()
            HStack {
                if p.shared {
                    Button("Disconnect…", role: .destructive) { leaving = true }
                        .confirmationDialog(
                            "Disconnect this copy?", isPresented: $leaving, titleVisibility: .visible
                        ) {
                            Button("Disconnect", role: .destructive) {
                                p.sharing(["op": "disconnect"]) { _ in
                                    invite = ""
                                    p.peers = []
                                    p.redrawPeers()
                                }
                            }
                            Button("Cancel", role: .cancel) {}
                        } message: {
                            Text(
                                "Local files stay here. Hosting on this Mac stops. Copies and history on other Macs or servers remain available to their holders."
                            )
                        }
                } else {
                    Button("Join Instead…") {
                        p.sheet = nil
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { CosetApp.shared.join() }
                    }
                    .buttonStyle(.plain).foregroundStyle(Paint.accent)
                }
                Spacer()
                Button(p.shared ? "Done" : "Cancel") { p.sheet = nil }.keyboardShortcut(.cancelAction)
                if !p.shared {
                    Button(waiting ? "Creating…" : "Create Invite") { share() }
                        .buttonStyle(MainButton()).keyboardShortcut(.defaultAction)
                        .disabled(
                            !p.isConnected || waiting || displayName.isEmpty || !p.syncError.isEmpty
                                || (mode == "relay" && endpoint.isEmpty))
                }
            }
        }
        .padding(23).frame(width: 480)
        .onAppear {
            displayName = p.displayName
            fetchInvite()
        }
        .onChange(of: p.shared) { _, _ in fetchInvite() }
        .interactiveDismissDisabled(waiting)
    }
    var setup: some View {
        VStack(alignment: .leading, spacing: 12) {
            Picker("Connection", selection: $mode) {
                Text("This Mac").tag("device")
                Text("Nearby").tag("nearby")
                Text("Server").tag("relay")
            }
            .pickerStyle(.segmented).labelsHidden()
            Text(explanation).font(.system(size: 12.5)).lineSpacing(2.5).foregroundStyle(Paint.faint)
                .fixedSize(horizontal: false, vertical: true)
            if mode == "relay" {
                TextField("wss://sync.example.org", text: $endpoint).textFieldStyle(.roundedBorder)
                SecureField(
                    endpoint == RelayAccess.endpoint
                        ? "Owner key · uses Keychain if empty" : "Server creation key, if required",
                    text: $credential
                )
                .textFieldStyle(.roundedBorder)
                Toggle("Also accept nearby connections", isOn: $allowLAN)
            }
            Toggle("Keep syncing after Coset quits", isOn: $background)
                .help("The project service can keep running until stopped or you log out.")
            VStack(alignment: .leading, spacing: 6) {
                DisclosureGroup(isExpanded: $showList) {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 4) {
                            ForEach(p.files) { f in
                                Text(f.path).font(.system(size: 11, design: .monospaced))
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                        }
                        .padding(.top, 5)
                    }
                    .frame(maxHeight: 95)
                } label: {
                    Label("\(p.files.count) current files", systemImage: "folder").fontWeight(.medium)
                }
                Text(
                    "Anyone with the invite can read and edit the project, including its saved sync history. New supported files are shared automatically. Git metadata stays local."
                )
                .font(.system(size: 12)).foregroundStyle(Paint.faint).lineSpacing(2.5)
                .fixedSize(horizontal: false, vertical: true)
            }
            .padding(12).background(Paint.panel, in: RoundedRectangle(cornerRadius: 9))
        }
    }
    var connected: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Circle().fill(p.online ? Paint.accent : Paint.orange).frame(width: 8, height: 8)
                Text(sessionLabel).fontWeight(.medium)
                Spacer()
                Text(p.saveLabel).font(.callout).foregroundStyle(Paint.faint)
                Button(p.paused ? "Resume" : "Pause") { p.sharing(["op": p.paused ? "resume" : "pause"]) }
            }
            if !p.paused {
                ForEach(Array(p.sync.array("links").enumerated()), id: \.offset) { i, link in
                    if !link.flag("online") {
                        Text((i == 0 ? "" : "Nearby · ") + link.str("note")).font(.caption)
                            .foregroundStyle(Paint.orange).textSelection(.enabled)
                    }
                }
            }
            HStack {
                HStack {
                    Image(systemName: "lock.fill").foregroundStyle(Paint.accent)
                    Text(p.sync.str("server")).lineLimit(1).truncationMode(.middle)
                }
                .font(.system(size: 12, design: .monospaced)).padding(.horizontal, 10)
                .frame(maxWidth: .infinity, minHeight: 31, alignment: .leading)
                .background(Paint.panel, in: RoundedRectangle(cornerRadius: 7))
                Button {
                    let board = NSPasteboard.general
                    board.clearContents()
                    board.setString(invite, forType: .string)
                    copied = true
                    DispatchQueue.main.asyncAfter(deadline: .now() + 2) { copied = false }
                } label: {
                    Label(copied ? "Copied" : "Copy Invite", systemImage: copied ? "checkmark" : "link")
                }
                .buttonStyle(MainButton()).disabled(invite.isEmpty || (!p.online && !p.paused))
            }
            Text("The invite contains a private editing key. Only share it with trusted coauthors.").font(.callout)
                .foregroundStyle(Paint.faint).fixedSize(horizontal: false, vertical: true)
            if p.sync.str("mode") == "device" {
                Button {
                    let code = invite
                    p.sheet = nil
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { p.onOpenLocalCopy?(code) }
                } label: {
                    Label("Open a Second Local Copy", systemImage: "macwindow.on.rectangle")
                }
                .buttonStyle(OutlineButton()).disabled(invite.isEmpty || p.paused)
            }
            Toggle(
                "Keep syncing after Coset quits",
                isOn: Binding(
                    get: { p.sync.flag("background") }, set: { v in p.sharing(["op": "background", "enabled": v]) })
            )
            if !p.peers.isEmpty {
                Subheading("Writing now")
                ForEach(p.peers.prefix(5)) { person in
                    HStack {
                        Circle().fill(Color(nsColor: person.nsColor)).frame(width: 8, height: 8)
                        Text(person.name)
                        Spacer()
                        Button(p.file(person.file)?.name ?? "Locate") {
                            p.sheet = nil
                            p.locate(person)
                        }
                    }
                }
            }
        }
    }
    func share() {
        waiting = true
        var command: JSON = [
            "op": "share", "mode": mode == "relay" && allowLAN ? "hybrid" : mode, "background": background,
        ]
        if mode == "relay" {
            let url = endpoint.trimmingCharacters(in: .whitespacesAndNewlines)
            command["url"] = url
            var owner = credential.trimmingCharacters(in: .whitespacesAndNewlines)
            if owner.isEmpty && url == RelayAccess.endpoint {
                do {
                    guard let key = try RelayAccess.read() else {
                        throw CosetError(
                            "This Mac has no owner key for coset.petitnau.com. Use Join Instead with a coauthor’s invite, choose Nearby, or enter your own server address."
                        )
                    }
                    owner = key
                } catch {
                    waiting = false
                    p.error(error)
                    return
                }
            }
            command["createToken"] = owner
        }
        p.service.send(command) { response in
            waiting = false
            switch response {
            case .success(let result):
                invite = result.str("code")
                if mode == "relay" { p.defaults.set(endpoint, forKey: "relayURL") }
                credential = ""
            case .failure(let e): p.error(e)
            }
        }
    }
    func fetchInvite() {
        if p.shared && invite.isEmpty { p.sharing(["op": "invite"]) { invite = $0.str("code") } }
    }
}

struct FileSheet: View {
    @ObservedObject var p: Project
    let action: PresentedSheet
    @State private var path = ""
    @State private var problem = ""
    @FocusState private var editing: Bool
    private var title: String {
        action == .delete ? "Delete File" : (action == .rename ? "Rename File" : "New File")
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 15) {
            PanelHeading(icon: action == .delete ? "trash" : "doc.badge.plus", title: title, detail: p.name)
            if action == .delete {
                Text("Remove “\(path)” from this project" + (p.shared ? " and its shared copies?" : "?"))
                Text("A copy of the last file on disk will be kept in the local recovery folder.").font(.callout)
                    .foregroundStyle(Paint.faint)
            } else {
                TextField("sections/methods.tex", text: $path).textFieldStyle(.roundedBorder).focused($editing)
                Text("Use / to place a file in a subfolder.").font(.callout).foregroundStyle(Paint.faint)
            }
            if !problem.isEmpty { Text(problem).foregroundStyle(Paint.alert) }
            HStack {
                Spacer()
                Button("Cancel") { p.sheet = nil }.keyboardShortcut(.cancelAction)
                if action == .delete {
                    Button("Delete", role: .destructive) { apply() }
                } else {
                    Button(action == .rename ? "Rename" : "Create") { apply() }.buttonStyle(MainButton())
                        .keyboardShortcut(.defaultAction).disabled(path.isEmpty)
                }
            }
        }
        .padding(22).frame(width: 415)
        .onAppear {
            path = action == .newFile ? p.targetID : (p.file(p.targetID)?.path ?? "")
            editing = true
        }
    }
    func apply() {
        do {
            switch action {
            case .rename: try p.rename(p.targetID, to: path)
            case .delete: try p.remove(p.targetID)
            default: try p.makeFile(path)
            }
            p.sheet = nil
        } catch { problem = error.localizedDescription }
    }
}

struct BuildLog: View {
    @ObservedObject var p: Project
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            PanelHeading(
                icon: "terminal", title: "Build Log",
                detail: "pdfLaTeX  ·  " + (p.master?.path ?? "No main document"))
            if let result = p.result {
                Text(
                    (result.accelerated
                        ? "Fast preview  ·  "
                        : (result.previewDuration.map { "Preview in \($0) ms  ·  Verified in " } ?? ""))
                        + "\(result.duration) ms  ·  \(result.passes) \(result.passes==1 ? "pass":"passes")"
                        + (result.bibliography ? "  ·  BibTeX" : "")
                )
                .font(.callout).foregroundStyle(Paint.faint)
                ForEach(result.problems.prefix(3)) { d in
                    Button {
                        p.sheet = nil
                        if let file = p.byPath(d.path) {
                            DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) {
                                p.navigate(file.id, line: d.line)
                            }
                        }
                    } label: {
                        HStack {
                            Image(systemName: "exclamationmark.triangle")
                            Text(d.path + " · \(d.line)").fontWeight(.medium)
                            Text(d.message).lineLimit(2)
                        }
                        .foregroundStyle(result.pdf == nil ? Paint.alert : Paint.orange)
                    }
                    .buttonStyle(.plain)
                }
                ScrollView([.vertical, .horizontal]) {
                    Text(result.log).textSelection(.enabled).font(.system(size: 11.5, design: .monospaced))
                        .padding(12)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .background(Paint.paper, in: RoundedRectangle(cornerRadius: 9))
            } else {
                Spacer()
                Text("Typeset the project to see the compiler output.").foregroundStyle(Paint.faint)
                Spacer()
            }
            HStack {
                Button("Typeset from Scratch") { p.build(full: true) }.disabled(p.building || p.master == nil)
                Spacer()
                Button("Done") { p.sheet = nil }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(24).frame(width: 700, height: 510)
    }
}

struct SettingsSheet: View {
    @ObservedObject var p: Project
    var body: some View {
        VStack(alignment: .leading, spacing: 17) {
            PanelHeading(icon: "gearshape", title: "Settings", detail: p.name)
            Rule()
            Subheading("Editor")
            HStack {
                Text("Text size")
                Spacer()
                Text("\(Int(p.fontSize)) pt").monospacedDigit()
                Stepper("", value: $p.fontSize, in: 10...26, step: 1).labelsHidden()
                    .onChange(of: p.fontSize) { _, n in p.defaults.set(n, forKey: "editor.fontSize") }
            }
            Toggle("Show line numbers", isOn: $p.lineNumbers)
                .onChange(of: p.lineNumbers) { _, v in p.defaults.set(v, forKey: "editor.lines") }
            Toggle("Wrap long lines", isOn: $p.softWrap)
                .onChange(of: p.softWrap) { _, v in p.defaults.set(v, forKey: "editor.wrap") }
            Rule()
            Subheading("Typesetting")
            if p.master != nil {
                Picker(
                    "Main document",
                    selection: Binding(get: { p.masterID }, set: { if let f = p.file($0) { p.setMaster(f) } })
                ) {
                    ForEach(p.files.filter(\.isTeX)) { f in Text(f.path).tag(f.id) }
                }
            }
            Toggle("Live typesetting", isOn: Binding(get: { p.live }, set: { _ in p.toggleLive() }))
            Text(
                "⌘-click the source or PDF to jump between them. ⌘↩ runs a clean build with the MacTeX installation on this Mac."
            )
            .font(.callout).foregroundStyle(Paint.faint).fixedSize(horizontal: false, vertical: true)
            UpdateOptions()
            Rule()
            HStack {
                Button("Show Recovered Files") { p.showRecovery() }
                Spacer()
                Button("Done") { p.sheet = nil }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(24).frame(width: 425)
    }
}
