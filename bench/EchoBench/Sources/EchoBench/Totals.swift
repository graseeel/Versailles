import Foundation

/// The sums of one line of the table.
struct Totals {
    private var cases = 0
    private var before: Float = 0, during: Float = 0, falseVoice: Float = 0, foundVoice: Float = 0
    private var learned: [Double] = []
    private var cost = 0.0
    private var said = 0
    private var errors = [0, 0, 0]
    private var exact = [0, 0, 0]

    mutating func add(_ measures: Measures, cost seconds: Double) {
        cases += 1
        before += measures.before
        during += measures.during
        falseVoice += measures.falseVoice
        foundVoice += measures.foundVoice
        cost += seconds
        if let time = measures.learned { learned.append(time) }
    }

    mutating func add(said phrase: String, without: String, with: String, clean: String) {
        said += words(phrase).count
        for (index, heard) in [without, with, clean].enumerated() {
            let wrong = wordErrors(said: phrase, heard: heard)
            errors[index] += wrong
            exact[index] += wrong == 0 ? 1 : 0
        }
    }

    var summary: String {
        let n = Float(max(1, cases))
        let time = learned.isEmpty ? "-" : String(format: "%.2f", learned.reduce(0, +) / Double(learned.count))
        var text = String(format: "%5.1f / %5.1f | %.3f / %.2f | %@ (%d of %d)", before / n, during / n, falseVoice / n,
                          foundVoice / n, time, learned.count, cases)
        if said > 0 {
            text += " | \(exact[0]) / \(exact[1]) / \(exact[2]) of \(cases)"
                + " | \(errors[0]) / \(errors[1]) / \(errors[2]) of \(said)"
        }
        return text + String(format: " | %.0f us, %.2f%% of a core", cost / Double(n) * 1e6, cost / Double(n) / 0.016 * 100)
    }
}

/// `items` through `work`, three at a time, in order.
func inThrees<Item: Sendable, Result: Sendable>(
    _ items: [Item], _ work: @escaping @Sendable (Item) -> Result
) async -> [Result] {
    await withTaskGroup(of: (Int, Result).self) { group in
        var results = [Result?](repeating: nil, count: items.count)
        var next = 0
        while next < min(3, items.count) {
            let index = next
            group.addTask { (index, work(items[index])) }
            next += 1
        }
        while let (index, result) = await group.next() {
            results[index] = result
            guard next < items.count else { continue }
            let following = next
            group.addTask { (following, work(items[following])) }
            next += 1
        }
        return results.compactMap { $0 }
    }
}
