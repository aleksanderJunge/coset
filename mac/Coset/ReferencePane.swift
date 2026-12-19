import SwiftUI

struct ReferencePane: View {
    @ObservedObject var p: Project
    @ObservedObject var navigation: ReferenceNavigation
    @State private var query = ""
    @State private var results = [ReferenceKey]()

    private var edition: String {
        p.showingProposals ? "Includes suggestions" : "Approved text"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 5) {
                Image(systemName: "doc.text")
                Text(p.master?.name ?? "No main document").fontWeight(.medium)
                    .lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 0)
                if navigation.checking { ProgressView().controlSize(.mini) }
            }
            .font(.system(size: 12.5)).foregroundStyle(Paint.body)
            .padding(.horizontal, 12).padding(.top, 11)
            Text(edition).font(.system(size: 11)).foregroundStyle(Paint.faint)
                .padding(.horizontal, 12).padding(.top, 4).padding(.bottom, 10)
            Rule()
            if let report = navigation.report {
                if let key = navigation.focus {
                    detail(key, report)
                } else {
                    overview(report)
                }
            } else if p.master == nil {
                message("doc.text", "Choose a main document to check references.")
            } else {
                message("magnifyingglass", "Checking references…")
            }
        }
        .onAppear { navigation.updateReport() }
        .onDisappear { navigation.hideReport() }
        .onChange(of: navigation.report?.id) { _, _ in search() }
        .onChange(of: query) { _, _ in search() }
    }

    private func search() {
        let term = ReferenceIndex.fold(query.trimmingCharacters(in: .whitespacesAndNewlines))
        guard !term.isEmpty, let report = navigation.report else {
            results = []
            return
        }
        var exact = [ReferenceKey]()
        var prefix = [ReferenceKey]()
        var other = [ReferenceKey]()
        for key in report.keys {
            let name = ReferenceIndex.fold(key.name)
            if name == term {
                exact.append(key)
            } else if name.hasPrefix(term) {
                prefix.append(key)
            } else if name.contains(term) {
                other.append(key)
            }
        }
        results = exact + prefix + other
    }

    private func message(_ symbol: String, _ text: String) -> some View {
        VStack(spacing: 9) {
            Image(systemName: symbol).font(.system(size: 20)).foregroundStyle(Paint.accent)
            Text(text).font(.system(size: 12)).foregroundStyle(Paint.faint)
                .multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
        }
        .padding(14).frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    @ViewBuilder private func overview(_ report: ReferenceReport) -> some View {
        TextField("Find a label or citation", text: $query)
            .textFieldStyle(.roundedBorder).padding(10)
        let filtering = !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        if filtering && results.isEmpty {
            message("magnifyingglass", "No matching keys in this document.")
        } else if !filtering && report.count == 0 {
            message("checkmark.circle", "No missing or duplicate keys found in the linked files.")
        } else {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2) {
                    if filtering {
                        group("Matches", results, report)
                    } else {
                        group("Duplicates", report.duplicates, report)
                        group("Unresolved", report.unresolved, report)
                    }
                }
                .padding(.horizontal, 6).padding(.bottom, 12)
            }
            .id(query)
        }
        Rule()
        Text("Checks literal keys in linked files. Select a key in the source and press ⌃⌘R to see every use.")
            .font(.system(size: 11)).foregroundStyle(Paint.faint)
            .fixedSize(horizontal: false, vertical: true).padding(11)
    }

    @ViewBuilder private func group(_ title: String, _ keys: [ReferenceKey], _ report: ReferenceReport) -> some View
    {
        if !keys.isEmpty {
            heading(title, keys.count)
            ForEach(keys, id: \.self) { key in
                if let entry = report.entries[key] {
                    let count = entry.duplicate ? "\(entry.definitions.count) definitions" : uses(entry.uses.count)
                    Button {
                        navigation.focus = key
                    } label: {
                        HStack(spacing: 7) {
                            Image(systemName: key.citation ? "books.vertical" : "number")
                                .font(.system(size: 11.5, weight: .medium)).frame(width: 14)
                                .foregroundStyle(
                                    entry.duplicate ? Paint.alert : entry.unresolved ? Paint.orange : Paint.accent)
                            VStack(alignment: .leading, spacing: 4) {
                                Text(key.name).font(.system(size: 12, weight: .medium, design: .monospaced))
                                    .foregroundStyle(Paint.ink).lineLimit(1).truncationMode(.middle)
                                Text(key.kind + " · " + count).font(.system(size: 11)).foregroundStyle(Paint.faint)
                                    .lineLimit(1).minimumScaleFactor(0.9)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            Image(systemName: "chevron.right").font(.system(size: 9)).foregroundStyle(Paint.subtle)
                        }
                        .padding(.vertical, 7)
                    }
                    .buttonStyle(HoverButton()).help(key.name)
                }
            }
        }
    }

    private func uses(_ n: Int) -> String { n == 1 ? "1 use" : "\(n) uses" }

    private func heading(_ title: String, _ count: Int) -> some View {
        HStack {
            Subheading(title)
            Spacer()
            Text("\(count)").monospacedDigit().font(.system(size: 11, weight: .medium)).foregroundStyle(Paint.faint)
        }
        .padding(.horizontal, 7).padding(.top, 9).padding(.bottom, 5)
    }

    @ViewBuilder private func detail(_ key: ReferenceKey, _ report: ReferenceReport) -> some View {
        Button {
            navigation.focus = nil
        } label: {
            Label(query.isEmpty ? "All checks" : "Results", systemImage: "chevron.left")
                .font(.system(size: 12, weight: .medium)).foregroundStyle(Paint.accent)
        }
        .buttonStyle(HoverButton()).padding(.top, 5).padding(.leading, 5)
        Text(key.name).font(.system(size: 13, weight: .semibold, design: .monospaced)).foregroundStyle(Paint.ink)
            .textSelection(.enabled).fixedSize(horizontal: false, vertical: true).padding(.horizontal, 12)
            .padding(.top, 5).padding(.bottom, 8)
        if let entry = report.entries[key] {
            if entry.duplicate || entry.unresolved {
                Label(
                    entry.duplicate ? "Duplicate definitions" : "No definition found",
                    systemImage: "exclamationmark.triangle"
                )
                .font(.system(size: 11, weight: .medium)).foregroundStyle(Paint.orange)
                .padding(.horizontal, 12).padding(.bottom, 8)
            }
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2) {
                    if !entry.definitions.isEmpty {
                        heading(
                            entry.definitions.count == 1 ? "Definition" : "Definitions", entry.definitions.count)
                        locations(entry.definitions, report)
                    }
                    heading("Uses", entry.uses.count)
                    if entry.uses.isEmpty {
                        Text("No uses in the linked files.").font(.caption).foregroundStyle(Paint.faint).padding(7)
                    }
                    locations(entry.uses, report)
                }
                .padding(.horizontal, 6).padding(.bottom, 12)
            }
            .id(key)
            .disabled(navigation.checking)
        } else {
            message("link", "This key is no longer in the current draft.")
        }
    }

    private func locations(_ places: [ReferenceReport.Location], _ report: ReferenceReport) -> some View {
        ForEach(places) { place in
            Button {
                navigation.visit(place, in: report.id)
            } label: {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 4) {
                        Text(place.path).lineLimit(1).truncationMode(.middle)
                        Text("· \(place.line)").fixedSize()
                    }
                    .font(.system(size: 11.5, weight: .medium)).foregroundStyle(Paint.accent)
                    if place.proposed {
                        Text("Proposed").font(.system(size: 10, weight: .medium)).foregroundStyle(Paint.orange)
                    }
                    Text(place.detail).font(.system(size: 12)).foregroundStyle(Paint.body)
                        .lineLimit(3).multilineTextAlignment(.leading)
                }
                .padding(.vertical, 6).frame(maxWidth: .infinity, alignment: .leading)
            }
            .buttonStyle(HoverButton()).help("Go to \(place.path), line \(place.line)")
        }
    }
}
