import Foundation

@main
struct HistorySmoke {
    struct Sample: RandomNumberGenerator {
        var seed: UInt64 = 17
        mutating func next() -> UInt64 {
            seed = seed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return seed
        }
    }

    static func main() throws {
        func roundTrip(_ current: String, _ selected: String) throws -> HistoryDiff {
            let comparison = HistoryDiff(current: current, selected: selected)
            guard !comparison.tooLarge,
                let plan = SourceEdit.plan(
                    comparison.changes.map(\.edit), in: current as NSString
                ), plan.result.utf8.elementsEqual(selected.utf8)
            else {
                throw CosetError("Invalid history patch for \(current.utf8.count) to \(selected.utf8.count) bytes")
            }
            let before = comparison.beforeHighlights
            let after = comparison.afterHighlights
            for (i, change) in comparison.changes.enumerated() {
                precondition(before[i] == change.edit.range)
                precondition(NSMaxRange(before[i]) <= current.utf16.count)
                precondition(NSMaxRange(after[i]) <= selected.utf16.count)
                let piece = (selected as NSString).substring(with: after[i])
                precondition(piece.utf8.elementsEqual(change.edit.text.utf8))
            }
            return comparison
        }
        let current = "An introduction 🌗.\n\nOur proof.\nAnother writer's observation.\n"
        let earlier = "A revised introduction 🌏.\n\nOur proof.\n"
        let comparison = try roundTrip(current, earlier)
        precondition(comparison.changes.count == 2)
        let first = comparison.changes[0].edit
        let actual = SourceEdit.plan([first], in: current as NSString)?.result
        precondition(actual == earlier + "Another writer's observation.\n")
        let small = try roundTrip("Theory of groups\n", "Theory of finite groups\n")
        precondition(small.changes[0].edit == SourceEdit(at: 10, "finite "))
        precondition(small.changes[0].summary == "7 characters added")
        let one = try roundTrip("A🌗B\n", "AB\n")
        precondition(one.changes[0].summary == "1 character removed")
        let symbol = try roundTrip("aH\n", "aH∩\n")
        precondition(symbol.changes[0].summary == "1 character added")
        let alphabet = ["", "alpha", "continued", "🌿 αβ", "q\u{301}", "é", "e\u{301}", "\\end{proof}"]
        let endings = ["\n", "\r\n", "\r", "\u{2028}", ""]
        var sample = Sample()
        func text() -> String {
            (0..<Int.random(in: 0...45, using: &sample))
                .map { _ in
                    alphabet.randomElement(using: &sample)! + endings.randomElement(using: &sample)!
                }
                .joined()
        }
        for _ in 0..<500 { _ = try roundTrip(text(), text()) }
        let long = (0..<12_000).map { "Proof \($0). λ\n" }.joined()
        let changed = "New.\n" + long.replacingOccurrences(of: "4011.", with: "B.") + "Last.\n"
        let many = try roundTrip(long, changed)
        precondition(many.changes.count == 3)
        _ = try roundTrip("", String(repeating: "∫₂\n", count: 1600))
        _ = try roundTrip("decomposed e\u{301}\r\n", "decomposed é\n")
        precondition(HistoryDiff(current: String(repeating: "\n", count: 60_001), selected: "").tooLarge)
        print("PASS  Selective restore, inline anchors, 500 exact Unicode and newline round trips, 12,000 lines")
    }
}
