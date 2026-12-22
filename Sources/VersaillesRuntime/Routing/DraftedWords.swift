import Foundation
import VersaillesCore

/// Whether a final says what a partial said: the same words, accents included. Capitals, spaces and punctuation do not
/// count, because the recognizer only settles them at the end ("rola até o fim" / "Rola. Até o fim."), except where they
/// turn what is asked: a question mark; any mark where the words deny, take back or except something ("não, arquiva" is
/// the opposite of "não arquiva"); a comma that separates names ("ana maria e joão" is not "Ana, Maria e João"). The
/// mark that ends the request, and the one after the words that call the assistant ("Versailles, …"), change nothing.
enum SpokenWords {
    private static let edges = CharacterSet(charactersIn: ".,;:!…\"“”'‘’()")
    private static let marks: Set<Character> = [".", ",", ";", ":", "!", "…"]
    private static let calls = Addressing.turnMarkers.union(FastPathConfig.defaultWakeWordVariants)
    /// Words that deny, take back or except: where a mark falls decides what they reach ("don't" reads as "don t").
    private static let turning: Set<String> = [
        "nao", "nem", "nunca", "jamais", "menos", "exceto", "salvo", "sem", "fica", "deixa", "deixe", "espera", "espere",
        "cancela", "cancele", "esquece", "mentira", "pera", "perai",
        "t", "dont", "not", "never", "except", "but", "without", "keep", "wait", "cancel", "forget", "nope",
    ]
    private static let joining: Set<String> = ["e", "ou", "and", "or"]

    /// One word as it was written, with what is stuck to it, and as it is compared.
    struct Word: Equatable {
        var written: String
        var bare: String
        var marksAfter: String
    }

    static func same(_ lhs: String, _ rhs: String) -> Bool {
        let left = words(lhs), right = words(rhs)
        guard !left.isEmpty, left.map(\.bare) == right.map(\.bare) else { return false }
        let call = left.prefix { calls.contains(TextNormalizer.normalize($0.bare)) }.count
        let moved = left.indices.dropFirst(call).dropLast().filter { left[$0].marksAfter != right[$0].marksAfter }
        guard !moved.isEmpty else { return true }
        return !deniesOrTakesBack(left) && !deniesOrTakesBack(right)
            && !moved.contains { separatesNames(at: $0, left) || separatesNames(at: $0, right) }
    }

    private static func deniesOrTakesBack(_ words: [Word]) -> Bool {
        if words.contains(where: { word in
            TextNormalizer.normalize(word.bare).split(separator: " ").contains { turning.contains(String($0)) }
        }) { return true }
        // A refusal that is one only when it stands alone between marks: "…, para", "no, …".
        return pieces(words).contains(where: RequestRefusal.isRefusal)
    }

    /// The words between one mark and the next.
    private static func pieces(_ words: [Word]) -> [String] {
        var pieces: [String] = [], current: [String] = []
        for word in words {
            current.append(word.bare)
            if !word.marksAfter.isEmpty {
                pieces.append(current.joined(separator: " "))
                current = []
            }
        }
        return current.isEmpty ? pieces : pieces + [current.joined(separator: " ")]
    }

    /// A comma between two items of a list: the request joins things ("e", "ou") or has several commas, and this one
    /// does not merely stand beside the joining word.
    private static func separatesNames(at index: Int, _ words: [Word]) -> Bool {
        let comma = { (word: Word) in word.marksAfter.contains(where: ",;".contains) }
        guard comma(words[index]), index + 1 < words.count else { return false }
        if joining.contains(words[index].bare) || joining.contains(words[index + 1].bare) { return false }
        return words.contains { joining.contains($0.bare) } || words.filter(comma).count > 1
    }

    static func words(_ text: String) -> [Word] {
        var words: [Word] = []
        for piece in text.split(whereSeparator: \.isWhitespace).map(String.init) {
            let bare = piece.lowercased().trimmingCharacters(in: edges)
            let after = String(piece.reversed().prefix { marks.contains($0) || "\"”’)'".contains($0) }
                .filter { marks.contains($0) }.reversed())
            if bare.isEmpty {
                // A mark on its own ("não , arquiva") belongs to the word before it.
                guard var last = words.popLast() else { continue }
                last.written += " " + piece
                last.marksAfter += after
                words.append(last)
            } else {
                words.append(Word(written: piece, bare: bare, marksAfter: after))
            }
        }
        return words
    }
}

/// What a draft writes, when the final wrote the same words another way ("bom dia até amanhã" / "Bom dia! Até
/// amanhã."). The model only saw the partial, so its text is settled against the final before it is written.
enum DictatedText: Equatable {
    /// The words it writes are written alike in both, or are not the person's.
    case asDrafted
    /// The person's own words, copied: as the final has them.
    case asFinal(String)
    /// Cannot be told: the step is not run, and the request is planned again with the final's words.
    case unsettled

    static func settle(_ typed: String, partial: String, final: String) -> DictatedText {
        let heard = SpokenWords.words(partial), said = SpokenWords.words(final)
        let written = SpokenWords.words(typed).map(\.bare)
        guard heard.map(\.bare) == said.map(\.bare) else { return .unsettled }
        guard !written.isEmpty else { return .asDrafted }
        let changed = said.indices.filter { !writtenAlike(heard, said, at: $0) }
        guard !changed.isEmpty else { return .asDrafted }

        let runs = said.indices.filter { said[$0...].prefix(written.count).map(\.bare) == written }
            .map { $0..<($0 + written.count) }
        guard !runs.isEmpty else {
            // Words of the model's own, with some of the person's among them.
            return changed.contains { written.contains(said[$0].bare) } ? .unsettled : .asDrafted
        }
        guard runs.contains(where: { run in changed.contains(where: run.contains) }) else { return .asDrafted }
        guard runs.count == 1, let now = dictation(said[runs[0]]) else { return .unsettled }
        // The capital that opens a text is the model's to give.
        if now.dropFirst() == typed.dropFirst(), now.first?.lowercased() == typed.first?.lowercased() { return .asDrafted }
        return dictation(heard[runs[0]]) == typed ? .asFinal(now) : .unsettled
    }

    /// The capital that opens a request and the point that closes it are the sentence's, not a change.
    private static func writtenAlike(_ heard: [SpokenWords.Word], _ said: [SpokenWords.Word], at index: Int) -> Bool {
        var left = heard[index].written, right = said[index].written
        if index == 0 { left = left.lowercased(); right = right.lowercased() }
        if index == said.count - 1 { left = withoutPoint(left); right = withoutPoint(right) }
        return left == right
    }

    private static func withoutPoint(_ word: String) -> String {
        word.hasSuffix(".") && !word.hasSuffix("..") ? String(word.dropLast()) : word
    }

    /// The words of a stretch of the request, without the mark that ends the clause. Nil when nobody can say where the
    /// text ends and the request goes on: sentences inside it, or quotation marks.
    private static func dictation(_ words: ArraySlice<SpokenWords.Word>) -> String? {
        guard let last = words.last, !words.contains(where: { $0.written.contains(where: "\"“”‘()".contains) }),
              !words.dropLast().contains(where: { $0.marksAfter.contains(where: ".!…".contains) || $0.written.hasSuffix("?") }),
              !last.marksAfter.contains(where: "!…".contains), last.marksAfter.count <= 1, !last.written.hasSuffix("?") else {
            return nil
        }
        return words.dropLast().map { $0.written + " " }.joined() + last.written.dropLast(last.marksAfter.count)
    }
}
