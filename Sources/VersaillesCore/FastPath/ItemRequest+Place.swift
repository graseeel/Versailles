import Foundation

extension ItemRequest {
    /// Where an item is among the few that fit on a screen, as people say it: "o de cima", "o do meio", "the bottom one", "o outro".
    public enum Place: String, Hashable, Sendable, Codable {
        case top, middle, bottom
        /// Not the one just acted on, nor the one in front.
        case other

        /// "De cima", "lá embaixo", "do meio da tela", "que está mais em cima", "at the top", "right below": one direction, and beside it
        /// nothing but the small words that go with one. Two of them say a way and not a place ("de cima pra baixo").
        public init?(_ words: some Collection<String>) {
            guard !words.isEmpty, words.count <= 8 else { return nil }
            var found: Self?, last = ""
            for word in words {
                if let place = Self.directions[word] {
                    // "O outro de baixo": the direction tells which other one.
                    if found == nil || found == .other { found = place } else if place != .other, place != found { return nil }
                    // "Mais pra cima" is a place, and "do meio pra lá" goes on from one.
                } else if !(["pra", "para", "pro"].contains(word) ? last == "mais" : Self.joining.contains(word)) { return nil }
                last = word
            }
            guard let found else { return nil }
            self = found
        }

        /// The place that `words` open with, for what goes on after it ("no post de baixo que lindo"): how many words it takes. Only by
        /// what is nothing but a place: "meio ambiente" and "top dez" go on as something else.
        static func opening(_ words: ArraySlice<String>) -> Int? {
            words.prefix(6).indices.first { index in
                plainest.contains(words[index]) && Self(words[words.startIndex...index]) != nil
            }.map { $0 - words.startIndex + 1 }
        }

        static let directions: [String: Place] = [
            "cima": .top, "encima": .top, "topo": .top, "alto": .top, "acima": .top, "top": .top, "above": .top, "upper": .top, "topmost": .top, "up": .top,
            "meio": .middle, "centro": .middle, "central": .middle, "middle": .middle, "center": .middle, "centre": .middle,
            "baixo": .bottom, "embaixo": .bottom, "debaixo": .bottom, "abaixo": .bottom, "bottom": .bottom, "below": .bottom, "lower": .bottom,
            "down": .bottom, "underneath": .bottom,
            "outro": .other, "outra": .other, "other": .other,
        ]
        private static let plainest: Set<String> = ["cima", "encima", "acima", "baixo", "embaixo", "debaixo", "abaixo", "above", "below", "bottom"]
        private static let joining: Set<String> = [
            "de", "do", "da", "dos", "das", "em", "no", "na", "o", "a", "la", "ali", "aqui", "ai", "bem", "mais", "que", "esta", "ta", "fica", "aparece",
            "parte", "tela", "pagina", "lista", "esse", "essa", "este", "nesse", "nessa", "neste", "desse", "dessa", "aquele", "aquela",
            "naquele", "naquela", "at", "on", "in", "the", "of", "is", "s", "to", "right", "way", "there", "here", "over", "screen", "page", "list", "that", "this", "one", "1",
        ]
    }

    /// The place said before the noun: "o outro post", "the top post", "the middle one".
    static func placeBefore(_ word: String) -> Place? { ["cima", "baixo", "up", "down"].contains(word) ? nil : Place.directions[word] }
}
