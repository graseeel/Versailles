import Foundation

/// `open-url SEARCH_PAGE`, `…?q=TERMS`, `…?q={query}`: a word that stands, in the instructions or in the model's own habit, for what was to be
/// written there. It is no address, and a page opened with it searches for nothing the person said.
enum CopiedMarker {
    static func stands(in line: String) -> Bool {
        guard line.lowercased().hasPrefix("open-url") else { return false }
        return line.dropFirst(8).split { " \"/?&=#".contains($0) }.contains(where: isMarker)
    }

    /// Only a whole value of the address: "TERMS OF SERVICE" and "INT_MAX" are looked up like any other words.
    private static func isMarker(_ piece: Substring) -> Bool {
        let value = piece.removingPercentEncoding ?? String(piece)
        let isWrapped = [("<", ">"), ("{", "}"), ("[", "]")].contains { value.hasPrefix($0.0) && value.hasSuffix($0.1) }
        guard isWrapped || value == value.uppercased() else { return false }
        let words = value.uppercased().split { !$0.isLetter && !$0.isNumber }.map(String.init)
        return words.allSatisfy(standIns.contains) && (words.count > 1 || words.first.map(standAlone.contains) == true)
    }

    private static let standAlone: Set<String> = ["TERMS", "TERMOS", "QUERY"]
    private static let standIns: Set<String> = standAlone.union([
        "TERM", "SEARCH", "PAGE", "ABSOLUTE", "URL", "ADDRESS", "WITH", "HYPHENS", "YOUR", "THE", "HERE", "TEXT", "WORDS", "STRING",
    ])
}
