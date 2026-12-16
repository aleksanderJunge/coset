import SwiftUI

struct GitPane: View {
    @ObservedObject var project: Project
    @ObservedObject var git: GitController
    @State private var remoteAction = ""
    private var state: GitState { git.state }
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Subheading("Source control")
                Spacer()
                if git.busy { ProgressView().controlSize(.mini) }
                ToolButton("arrow.clockwise", "Refresh changes", small: true) {
                    git.problem = ""
                    git.refresh()
                }
            }
            if !state.nested {
                Button("Live Branches…") { project.showLiveBranches() }
                    .buttonStyle(OutlineButton()).disabled(git.busy)
            }
            if state.nested {
                Text("Inside a larger repository").fontWeight(.semibold)
                Text("Use Git from the repository root. Coset watches its branch and shares changes only inside this project.")
                    .font(.system(size: 12.5)).foregroundStyle(Paint.faint).lineSpacing(3)
                Spacer()
            } else if !state.repository {
                VStack(alignment: .leading, spacing: 10) {
                    Text("Keep versions with Git").fontWeight(.semibold)
                    Text(
                        "Create a Git repository in this folder. You choose which changes to commit and when to push."
                    )
                    .font(.system(size: 12.5)).foregroundStyle(Paint.faint).lineSpacing(3)
                    Button("Initialize Repository") {
                        git.execute("Repository initialized") { runner in try runner.run(["init", "-b", "main"]) }
                    }
                    .buttonStyle(OutlineButton()).disabled(git.busy || !project.liveID.isEmpty)
                    if !project.liveID.isEmpty {
                        Text("Switch to main to initialize Git.").font(.caption).foregroundStyle(Paint.faint)
                    }
                }
                if !git.problem.isEmpty { Text(git.problem).foregroundStyle(Paint.alert) }
                Spacer()
            } else {
                HStack {
                    Image(systemName: "arrow.triangle.branch").foregroundStyle(Paint.accent)
                    Text(state.branch).fontWeight(.medium).lineLimit(1)
                    Spacer()
                    if !state.tracking.isEmpty {
                        Text("↑\(state.ahead) ↓\(state.behind)").foregroundStyle(Paint.faint)
                            .font(.system(size: 11))
                    }
                }
                if !state.remote.isEmpty {
                    HStack {
                        Button {
                            remoteAction = "pull"
                        } label: {
                            Label("Pull", systemImage: "arrow.down")
                        }
                        .buttonStyle(OutlineButton())
                        .disabled(!state.changes.isEmpty || state.tracking.isEmpty || project.dirty || git.busy)
                        .help("Fast-forward a clean project from its upstream")
                        Button {
                            remoteAction = "push"
                        } label: {
                            Label("Push", systemImage: "arrow.up")
                        }
                        .buttonStyle(OutlineButton())
                        .disabled(state.head.isEmpty || git.busy).help("Push commits to the configured remote")
                    }
                }
                if !git.problem.isEmpty {
                    Text(git.problem).font(.caption).foregroundStyle(Paint.alert).textSelection(.enabled)
                        .lineLimit(6)
                } else if !git.info.isEmpty {
                    Text(git.info).font(.caption).foregroundStyle(Paint.accent)
                }
                Rule()
                HStack {
                    Subheading("Changes")
                    Spacer()
                    Text("\(state.changes.count)").font(.caption).foregroundStyle(Paint.faint)
                }
                Button {
                    if let file = state.changes.first(where: \.staged) ?? state.changes.first {
                        git.view(file: file)
                    }
                    pReview()
                } label: {
                    Text(state.changes.isEmpty ? "No Changes" : "Review & Commit…").frame(maxWidth: .infinity)
                }
                .buttonStyle(MainButton()).disabled(state.changes.isEmpty || git.busy)
                ScrollView {
                    VStack(alignment: .leading, spacing: 2) {
                        ForEach(state.changes) { f in
                            Button {
                                git.view(file: f.staged ? f : (state.changes.first(where: \.staged) ?? f))
                                pReview()
                            } label: {
                                HStack {
                                    Text((f.path as NSString).lastPathComponent).font(.system(size: 12.3))
                                        .lineLimit(1).truncationMode(.middle)
                                    Spacer(minLength: 1)
                                    Text(f.description.prefix(1)).font(.system(size: 10, weight: .bold))
                                        .foregroundStyle(Paint.accent)
                                }
                            }
                            .buttonStyle(HoverButton(compact: true)).help(f.path)
                        }
                        Rule().padding(.vertical, 10)
                        Subheading("History").padding(.bottom, 5)
                        if state.history.isEmpty {
                            Text("No commits yet").font(.caption).foregroundStyle(Paint.faint)
                        }
                        ForEach(state.history) { revision in
                            Button {
                                git.view(revision: revision)
                                project.targetID = revision.id
                                project.sheet = .git
                            } label: {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(revision.title).lineLimit(2).font(.system(size: 12.5, weight: .medium))
                                    Text(revision.author + " · " + revision.when).lineLimit(1)
                                        .font(.system(size: 10.5)).foregroundStyle(Paint.faint)
                                    Text(String(revision.id.prefix(8)))
                                        .font(.system(size: 10.5, design: .monospaced)).foregroundStyle(Paint.faint)
                                }
                                .multilineTextAlignment(.leading).frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.vertical, 5)
                            }
                            .buttonStyle(HoverButton(compact: true))
                        }
                    }
                }
            }
        }
        .disabled(project.checkoutBlocked || project.switchingBranch)
        .padding(13).onAppear { git.refresh() }
        .onChange(of: project.status.int("seq")) { _, _ in
            if project.status.str("disk") == "saved" { git.refresh() }
        }
        .confirmationDialog(
            remoteAction == "push"
                ? "Push \(state.branch) to \(state.tracking.isEmpty ? state.remote:state.tracking)?"
                : "Pull from \(state.tracking)?",
            isPresented: Binding(get: { !remoteAction.isEmpty }, set: { if !$0 { remoteAction = "" } }),
            titleVisibility: .visible
        ) {
            if remoteAction == "push" {
                Button("Push Commits") {
                    let args = state.tracking.isEmpty ? ["push", "--set-upstream", state.remote, "HEAD"] : ["push"]
                    git.execute("Push complete") { runner in try runner.run(args) }
                }
            } else {
                Button("Pull and Sync") {
                    project.saveNow {
                        git.execute(
                            "Pull complete",
                            work: { runner in
                                guard try runner.inspect().changes.isEmpty else {
                                    throw CosetError("Commit or move current changes first.")
                                }
                                try runner.run(["pull", "--ff-only", "--no-rebase"])
                            }, done: { project.saveNow() })
                    }
                }
            }
        } message: {
            Text(
                remoteAction == "push"
                    ? "This sends your local commits to the Git remote."
                    : "Fast-forward changes will be imported into your shared draft.")
        }
    }
    func pReview() {
        project.targetID = ""
        project.sheet = .git
    }
}

struct GitReview: View {
    @ObservedObject var p: Project
    @ObservedObject var git: GitController
    @State private var selected = Set<String>()
    @State private var message = ""
    @State private var author = ""
    @State private var email = ""
    @State private var reviewed: GitState?
    @State private var reviewedSequence = 0
    private var changed: Bool {
        guard let reviewed else { return true }
        return reviewed.head != git.state.head || reviewed.indexIdentity != git.state.indexIdentity
            || (reviewed.indexIdentity.isEmpty && reviewedSequence != p.status.int("seq"))
    }
    private var history: Bool { !p.targetID.isEmpty }
    private var staged: [GitFile] { git.state.changes.filter(\.staged) }
    private var candidates: [GitFile] { staged.isEmpty ? git.state.changes : staged }
    private var needsIdentity: Bool { git.state.identity.isEmpty }
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Image(systemName: "arrow.triangle.branch").foregroundStyle(Paint.accent)
                Text(history ? "Commit \(p.targetID.prefix(8))" : "Review Changes")
                    .font(.system(size: 18, weight: .semibold))
                Spacer()
                Text(git.state.branch).font(.system(size: 12, design: .monospaced)).foregroundStyle(Paint.faint)
            }
            if !staged.isEmpty && !history {
                Text("Git already has staged changes. Only the staged version of each file will be committed.")
                    .font(.callout).foregroundStyle(Paint.faint)
            }
            HStack(spacing: 0) {
                if !history {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 4) {
                            ForEach(candidates) { file in
                                HStack {
                                    Toggle(
                                        "",
                                        isOn: Binding(
                                            get: { selected.contains(file.path) },
                                            set: { value in
                                                if value {
                                                    selected.insert(file.path)
                                                } else {
                                                    selected.remove(file.path)
                                                }
                                            })
                                    )
                                    .labelsHidden().disabled(!staged.isEmpty)
                                    Button {
                                        git.view(file: file)
                                    } label: {
                                        VStack(alignment: .leading, spacing: 3) {
                                            Text(file.path).lineLimit(1).truncationMode(.middle)
                                            Text(file.description).font(.caption).foregroundStyle(Paint.faint)
                                        }
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                    }
                                    .buttonStyle(HoverButton(selected: git.viewing == file.path, compact: true))
                                }
                                .padding(.vertical, 3)
                            }
                        }
                        .padding(10)
                    }
                    .frame(width: 205)
                    Rule(vertical: true)
                }
                VStack(alignment: .leading, spacing: 0) {
                    Text(git.viewing).fontWeight(.semibold).lineLimit(1).padding(10)
                    Rule()
                    ScrollView([.vertical, .horizontal]) {
                        Text(colored(git.diffText)).font(.system(size: 12, design: .monospaced))
                            .textSelection(.enabled).padding(11)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    .background(Paint.paper)
                }
            }
            .frame(height: 330).background(Paint.panel).clipShape(RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).stroke(Paint.line))
            if !history {
                if needsIdentity {
                    HStack {
                        TextField("Author", text: $author)
                        TextField("Email for this commit", text: $email)
                    }
                    .textFieldStyle(.roundedBorder)
                }
                TextField("Commit message", text: $message).textFieldStyle(.roundedBorder)
            }
            if !git.problem.isEmpty {
                Text(git.problem).font(.callout).foregroundStyle(Paint.alert).textSelection(.enabled)
            }
            HStack {
                if !history {
                    if changed {
                        Text("Changes arrived during review.").font(.caption).foregroundStyle(Paint.orange)
                        Button("Review Again") {
                            p.sheet = nil
                            git.refresh()
                        }
                    } else {
                        Text("\(selected.count) selected").font(.caption).foregroundStyle(Paint.faint)
                    }
                }
                Spacer()
                Button(history ? "Done" : "Cancel") { p.sheet = nil }.keyboardShortcut(.cancelAction)
                    .disabled(git.busy)
                if !history {
                    Button(git.busy ? "Committing…" : "Commit") {
                        guard let base = reviewed else { return }
                        let identity: (String, String)? = needsIdentity ? (author, email) : nil
                        let chosen = Array(selected)
                        let title = message
                        p.saveNow {
                            guard !changed else {
                                git.problem = "Changes arrived during review. Reopen this panel to check them."
                                return
                            }
                            git.execute(
                                "Committed locally",
                                work: { runner in
                                    try runner.commit(title, files: chosen, against: base, identity: identity)
                                },
                                done: {
                                    p.sheet = nil
                                    p.notify("Committed locally")
                                })
                        }
                    }
                    .buttonStyle(MainButton()).keyboardShortcut(.defaultAction)
                    .disabled(
                        p.checkoutBlocked || changed || git.busy || message.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                            || selected.isEmpty || git.state.blocksCommit
                            || (needsIdentity && (author.isEmpty || email.isEmpty)))
                }
            }
        }
        .padding(22).frame(width: 790)
        .onAppear {
            reviewed = git.state
            reviewedSequence = p.status.int("seq")
            if !staged.isEmpty {
                selected = Set(staged.map(\.path))
            } else {
                let allowed = Set(p.files.map(\.path))
                selected = Set(
                    candidates.filter { allowed.contains($0.path) || $0.status.contains("D") }.map(\.path))
            }
            author = p.displayName
        }
        .interactiveDismissDisabled(git.busy)
    }
    func colored(_ value: String) -> AttributedString {
        var output = AttributedString()
        for line in value.split(separator: "\n", omittingEmptySubsequences: false) {
            var row = AttributedString(String(line) + "\n")
            if line.hasPrefix("+") {
                row.foregroundColor = Paint.accent
            } else if line.hasPrefix("-") {
                row.foregroundColor = Paint.alert
            } else if line.hasPrefix("@@") {
                row.foregroundColor = Paint.purple
            } else if line.hasPrefix("diff") {
                row.foregroundColor = Paint.faint
            }
            output += row
        }
        return output
    }
}
