import AppKit
import CosetTypeset
import SwiftUI

enum PDFEdition: String, CaseIterable {
    case original = "Original"
    case proposed = "Proposed"
}

/// Freeze both inputs before opening the save sheet. A coauthor typing
/// while the sheet is up cannot silently change the version being exported.
struct ReviewExport {
    let original: BuildInput
    let proposed: BuildInput?
    let included: Int
    let held: Int
    let initial: PDFEdition

    init?(_ project: Project) {
        guard let approved = project.buildInput(full: true, edition: .original) else { return nil }
        original = approved
        included = project.reviewTexts.values.reduce(0) { $0 + $1.spans.count }
        held = project.excludedSuggestions
        proposed = included > 0 ? project.buildInput(full: true, edition: .proposed) : nil
        initial = project.showingProposals ? .proposed : .original
    }

    var hasEdits: Bool { included > 0 || held > 0 }

    func input(_ edition: PDFEdition) -> BuildInput {
        edition == .proposed ? proposed ?? original : original
    }

    func description(_ edition: PDFEdition) -> String {
        if edition == .original {
            return "Only approved text. Pending suggestions and comments stay out of the PDF."
        }
        let count = included == 1 ? "1 suggestion" : "\(included) suggestions"
        if held > 0 { return "Includes \(count). Excludes \(held) held for review." }
        return "Includes \(count) as clean text, without comments or review marks."
    }
}

final class PDFExportChoice: ObservableObject {
    @Published var edition: PDFEdition
    let plan: ReviewExport
    init(_ plan: ReviewExport) {
        self.plan = plan
        edition = plan.initial
    }
}

struct PDFExportOptions: View {
    @ObservedObject var choice: PDFExportChoice
    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 12) {
                Text("Export").fontWeight(.medium)
                Picker("PDF version", selection: $choice.edition) {
                    Text("Original").tag(PDFEdition.original)
                    Text("Proposed (\(choice.plan.included))").tag(PDFEdition.proposed)
                }
                .labelsHidden().pickerStyle(.segmented)
            }
            Text(choice.plan.description(choice.edition))
                .font(.system(size: 12)).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, minHeight: 32, alignment: .topLeading)
        }
        .padding(.horizontal, 12).frame(width: 384, height: 94)
    }
}
