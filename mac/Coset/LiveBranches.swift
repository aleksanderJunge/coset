import SwiftUI

struct LiveBranch: Identifiable, Equatable {
    let id: String
    let name: String
    let parent: String
    let author: String

    init(_ data: JSON) {
        id = data.str("id")
        name = data.str("name")
        parent = data.str("parent")
        author = data.str("author")
    }
}

struct LiveBranchPanel: View {
    @ObservedObject var p: Project
    @ObservedObject var git: GitController
    @State private var selected: String?
    @State private var creating = false
    @State private var input = ""
    @FocusState private var enteringName: Bool

    private var name: String { input.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var choice: LiveBranch? { p.liveBranches.first { $0.id == selected } }
    private var canSwitch: Bool {
        if p.switchingBranch || git.busy || !p.isConnected || p.joinInProgress { return false }
        if p.switchPending { return true }
        if p.checkoutBlocked || !p.reviews.isEmpty || git.state.nested { return false }
        if creating { return !name.isEmpty && !p.files.isEmpty }
        return choice != nil && selected != p.liveID
    }
    private var action: String {
        if p.switchPending { return "Finish Switch" }
        return creating ? "Create & Switch" : "Switch Branch"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                PanelHeading(
                    icon: "arrow.triangle.branch", title: creating ? "New Branch" : "Live Branches",
                    detail: p.name)
                if !creating && !p.switchPending {
                    Button {
                        creating = true
                        enteringName = true
                        p.issue = ""
                    } label: {
                        Label("New Branch", systemImage: "plus")
                    }
                    .buttonStyle(OutlineButton())
                    .disabled(p.switchingBranch || p.checkoutBlocked)
                }
            }
            if creating {
                VStack(alignment: .leading, spacing: 9) {
                    Text("Branch name").fontWeight(.medium)
                    TextField("proof", text: $input).textFieldStyle(.roundedBorder)
                        .focused($enteringName).disabled(p.switchingBranch)
                    Text("Start from the current live version of **\(p.liveName)**, including uncommitted changes.")
                        .fixedSize(horizontal: false, vertical: true).foregroundStyle(Paint.faint)
                }
            } else {
                ScrollViewReader { reader in
                    ScrollView {
                        LazyVStack(spacing: 2) {
                            ForEach(p.liveBranches) { branch in
                                HStack(spacing: 5) {
                                    row(branch)
                                    if !branch.id.isEmpty && branch.parent == p.liveID && !p.switchPending {
                                        Button("Compare…") { p.compareBranch(branch) }
                                            .buttonStyle(OutlineButton())
                                            .disabled(p.switchingBranch || !p.isConnected || p.joinInProgress)
                                            .help("Review changes from \(branch.name) without switching branches")
                                            .accessibilityLabel("Compare \(branch.name) with \(p.liveName)")
                                    }
                                }
                                .padding(.trailing, 4).id(branch.id)
                            }
                        }
                        .padding(5)
                    }
                    .frame(height: min(226, CGFloat(p.liveBranches.count) * 54 + 10))
                    .background(Paint.paper, in: RoundedRectangle(cornerRadius: 10))
                    .overlay(RoundedRectangle(cornerRadius: 10).stroke(Paint.line))
                    .onAppear {
                        if selected == nil { selected = p.liveID }
                        reader.scrollTo(selected ?? p.liveID)
                    }
                }
            }
            VStack(alignment: .leading, spacing: 8) {
                if p.switchPending || p.checkoutBlocked {
                    note("exclamationmark.triangle", p.status.str("error"))
                } else if !p.reviews.isEmpty {
                    note("exclamationmark.triangle", "Review external saves before switching branches.")
                } else if git.state.nested {
                    note(
                        "folder",
                        "Open the project in its own folder outside the parent Git repository to switch branches.")
                } else {
                    if p.shared {
                        note(
                            "person.2",
                            creating
                                ? "Everyone in this project can open the branch. Your coauthors stay on their current branches."
                                : "Only your folder switches. Join a coauthor’s branch to edit together.")
                    } else {
                        note("folder", "These branches are saved on this Mac.")
                    }
                    if git.state.repository {
                        note(
                            "arrow.triangle.branch",
                            "Coset switches local Git first, then loads the live files over that checkout. It won’t commit or push."
                        )
                    }
                }
            }
            Rule()
            HStack(spacing: 9) {
                if p.switchingBranch {
                    ProgressView().controlSize(.small)
                    Text("Switching…").foregroundStyle(Paint.faint)
                } else if git.state.repository {
                    Text("Local Git · \(git.state.branch)").font(.system(size: 12, design: .monospaced))
                        .lineLimit(1).truncationMode(.middle).foregroundStyle(Paint.faint)
                }
                Spacer()
                Button(creating ? "Back" : "Cancel") {
                    p.issue = ""
                    if creating { creating = false } else { p.sheet = nil }
                }
                .buttonStyle(OutlineButton()).keyboardShortcut(.cancelAction).disabled(p.switchingBranch)
                Button(action) {
                    if p.switchPending {
                        p.retryBranch()
                    } else if creating {
                        p.createBranch(name)
                    } else if let selected {
                        p.switchBranch(to: selected)
                    }
                }
                .keyboardShortcut(.defaultAction).buttonStyle(MainButton()).disabled(!canSwitch)
            }
        }
        .padding(22).frame(width: 490).font(.system(size: 13)).foregroundStyle(Paint.ink)
        .background(Paint.bar)
        .interactiveDismissDisabled(p.switchingBranch)
    }

    private func note(_ icon: String, _ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 9) {
            Image(systemName: icon).frame(width: 17)
            Text(text).fixedSize(horizontal: false, vertical: true).lineSpacing(2)
        }
        .font(.system(size: 12.5)).foregroundStyle(Paint.body)
    }

    private func row(_ branch: LiveBranch) -> some View {
        let current = branch.id == p.liveID
        let chosen = branch.id == selected
        let parent = p.liveBranches.first { $0.id == branch.parent }?.name ?? "original draft"
        let by = branch.author.isEmpty ? "" : " · @\(branch.author)"
        let collision = p.liveBranches.contains {
            $0.id != branch.id && $0.name.caseInsensitiveCompare(branch.name) == .orderedSame
        }
        return Button {
            selected = branch.id
            p.issue = ""
        } label: {
            HStack(spacing: 11) {
                Image(systemName: chosen ? "largecircle.fill.circle" : "circle")
                    .font(.system(size: 15)).foregroundStyle(chosen ? Paint.accent : Paint.subtle)
                VStack(alignment: .leading, spacing: 3) {
                    Text(collision ? "\(branch.name) · \(branch.id.prefix(6))" : branch.name)
                        .font(.system(size: 13, weight: .semibold, design: .monospaced))
                    Text(branch.id.isEmpty ? "Original draft" : "From \(parent)\(by)")
                        .font(.system(size: 11.5)).foregroundStyle(Paint.faint)
                }
                .lineLimit(1).truncationMode(.middle)
                Spacer()
                if current {
                    Label("Current", systemImage: "checkmark").font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(Paint.accent)
                }
            }
            .padding(.horizontal, 4).frame(height: 52).contentShape(Rectangle())
        }
        .buttonStyle(HoverButton(selected: chosen))
        .accessibilityAddTraits(chosen ? .isSelected : [])
        .disabled(p.switchingBranch)
        .help(branch.name)
    }
}
