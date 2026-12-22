import Foundation
import VersaillesCore

/// Decides which elements claim the planner's element budget first. The request can only list part of a real
/// window, and the model cannot click what it does not see.
///
/// Tiers, first to last:
/// 0. what has focus, what is selected, and what the request names;
/// 1. what can be used and is on screen: buttons, links, fields, menus, list items, tabs;
/// 2. texts that name or give context to the focused element or a field, and controls that cannot be used now;
/// 3. loose text and containers, and a field that only repeats the name of its row;
/// 4. lines that only repeat what another line says.
///
/// Inside a tier the elements take turns by series: the first of every series, then the second, and so on. A
/// series is a run of look-alike elements (the rows of a list, the buttons repeated on each row), so a long list
/// keeps its beginning and cannot push out a control there is only one of, wherever the window's tree puts it.
///
/// Nothing here depends on an app, a site or a phrase. It reads the already redacted snapshot and only orders.
struct PlannerElementRanking {
    struct Priority: Comparable {
        var tier: Int
        var rank: Int
        /// 0 when the request names the element's kind ("o botão…"), else 1.
        var otherKind: Int
        var index: Int

        static func < (lhs: Priority, rhs: Priority) -> Bool {
            (lhs.tier, lhs.rank, lhs.otherKind, lhs.index) < (rhs.tier, rhs.rank, rhs.otherKind, rhs.index)
        }
    }

    struct Result {
        var priorities: [Priority]
        /// Elements whose line only repeats another one: not worth counting as left out.
        var repeats: [Bool]
    }

    /// At most this many elements jump the queue for each reason, so a word that fits half the window (or a
    /// window with everything selected) does not take the whole list.
    static let maximumCited = 12
    static let maximumSelected = 3
    /// A request word that fits more elements than this does not tell them apart.
    static let rareWordLimit = 6
    /// A longer text is a passage, not a name: two of the request's words in it do not make it what was asked for.
    static let longestNameInWords = 8
    /// How much of a text is read to order it: a document's whole content is not its name.
    private static let readLength = 200
    /// Ancestors looked at when asking whether a line repeats its container.
    private static let ancestorLevels = 3

    /// Folds case and diacritics; the builder's own matching form.
    let normalize: (String) -> String
    /// Fields whose value and placeholder are never read, not even to order them.
    let secureIDs: Set<ElementID>

    private static let usableRoles: Set<ElementRole> = [
        .button, .link, .textField, .textArea, .checkbox, .radio, .menuItem, .menu, .menuBar, .tab,
        .popUpButton, .comboBox, .slider, .row, .cell,
    ]
    private static let usableActions: Set<String> = ["AXPress", "AXPick", "AXConfirm", "AXIncrement", "AXDecrement"]
    private static let wrapperRoles: Set<ElementRole> = [
        .window, .group, .toolbar, .scrollArea, .list, .menu, .menuBar, .row, .cell, .other,
    ]
    private static let fieldRoles: Set<ElementRole> = [.textField, .textArea, .popUpButton, .comboBox]

    private static let kindWords: [ElementRole: Set<String>] = [
        .button: ["button", "botao"],
        .link: ["link", "ligacao"],
        .textField: ["field", "campo", "input", "caixa"],
        .textArea: ["textarea", "texto", "editor", "campo"],
        .checkbox: ["checkbox", "caixa", "marcacao"],
        .radio: ["radio", "opcao"],
        .menuItem: ["menu", "item"],
        .tab: ["tab", "aba"],
        .slider: ["slider", "controle", "deslizante"],
    ]

    /// Words of a request that name nothing on a screen.
    private static let stopwords: Set<String> = [
        "the", "and", "for", "with", "this", "that", "these", "those", "please", "you", "can", "all", "one",
        "open", "click", "press", "show", "type", "what", "from", "into",
        "uma", "com", "para", "por", "que", "dos", "das", "nos", "nas", "pra", "pro", "esse", "essa", "esses",
        "essas", "este", "esta", "isso", "isto", "aqui", "ali", "favor", "clica", "clique", "aperta", "aperte",
        "abre", "abra", "abrir", "mostra", "mostre", "quero", "vai", "faz", "faca", "bota", "coloca", "poe",
        "digite", "digita", "escreve", "manda", "mande", "meu", "minha", "seu", "sua", "todos", "todas", "tudo",
        "como", "mais", "nao", "sim", "ela", "ele",
    ]

    private struct SeriesKey: Hashable {
        var role: ElementRole
        var depth: Int
        var height: Int
        var across: Int
        var bySize: Bool
    }

    func callAsFunction(
        _ elements: [ScreenElement], focused: ElementID?, normalizedTranscript: String, asksForUnlabeled: Bool
    ) -> Result {
        let count = elements.count
        var indexByID: [ElementID: Int] = [:]
        indexByID.reserveCapacity(count)
        for (index, element) in elements.enumerated() where indexByID[element.id] == nil {
            indexByID[element.id] = index
        }

        var normalized: [[UInt8]: String] = [:]
        func folded(_ text: String?) -> String {
            guard var text else { return "" }
            if text.utf8.count > Self.readLength { text = String(text.prefix(Self.readLength)) }
            let key = Array(text.utf8)
            if let cached = normalized[key] { return cached }
            let result = normalize(text)
            normalized[key] = result
            return result
        }

        let isSecure = elements.map { secureIDs.contains($0.id) }
        let names: [String] = elements.indices.map { index in
            let element = elements[index]
            let named = folded(Self.firstText(element.label, element.title, isSecure[index] ? nil : element.placeholder))
            if named.isEmpty, element.role == .staticText { return folded(element.value) }
            return named
        }
        let usable = elements.map { element in
            Self.usableRoles.contains(element.role) || element.actions.contains(where: Self.usableActions.contains)
        }

        /// The names a line could be repeating: the containers' when the read says what holds what, else the
        /// one of the closest usable element before it.
        var previousUsableName = ""
        /// Short texts ("3", "ok") only repeat a name they equal: they are inside too many by chance.
        func says(_ name: String, _ text: String) -> Bool {
            name == text || (text.utf8.count >= 4 && name.contains(text))
        }
        func repeatsNearbyName(_ index: Int, _ text: String) -> Bool {
            guard !text.isEmpty else { return false }
            var parent = elements[index].parent
            guard parent != nil else { return says(previousUsableName, text) }
            for _ in 0..<Self.ancestorLevels {
                guard let id = parent, let at = indexByID[id] else { break }
                if says(names[at], text) { return true }
                parent = elements[at].parent
            }
            return false
        }

        func isUnnamedRow(_ index: Int) -> Bool {
            index >= 0 && (elements[index].role == .row || elements[index].role == .cell) && names[index].isEmpty
        }

        /// Rows and cells that hold a line with their own name: they took it from there (`ListRowName`).
        var namedByContent = [Bool](repeating: false, count: count)
        for (index, element) in elements.enumerated() where !names[index].isEmpty {
            var parent = element.parent
            for _ in 0..<Self.ancestorLevels {
                guard let id = parent, let at = indexByID[id] else { break }
                if names[at] == names[index] { namedByContent[at] = true }
                parent = elements[at].parent
            }
        }

        /// A row or a cell that is one column of a larger row.
        func isInsideRow(_ index: Int) -> Bool {
            var parent = elements[index].parent
            for _ in 0..<Self.ancestorLevels {
                guard let id = parent, let at = indexByID[id] else { return false }
                if elements[at].role == .row { return true }
                parent = elements[at].parent
            }
            return false
        }

        var repeats = [Bool](repeating: false, count: count)
        var tiers = [Int](repeating: 3, count: count)
        for index in elements.indices {
            let element = elements[index]
            let isFocused = element.isFocused || element.id == focused
            let name = names[index]
            if usable[index], element.role != .staticText || !repeatsNearbyName(index, name) {
                let value = isSecure[index] ? "" : folded(element.value)
                let isPart = (element.role == .row || element.role == .cell) && value.isEmpty
                    && !isFocused && !element.isSelected && isInsideRow(index)
                if isUnnamedRow(index), value.isEmpty, !isFocused, !element.isSelected {
                    repeats[index] = true
                    tiers[index] = 4
                } else if isPart, repeatsNearbyName(index, name) {
                    // A column that says what its row says: clicking the row is clicking it.
                    repeats[index] = true
                    tiers[index] = 4
                } else if isPart, namedByContent[index] {
                    tiers[index] = 3
                } else if element.role == .textField || element.role == .textArea, !isFocused,
                          repeatsNearbyName(index, value) {
                    tiers[index] = 3
                } else {
                    tiers[index] = element.isEnabled && element.frame != nil ? 1 : 2
                }
                if !name.isEmpty { previousUsableName = name }
                continue
            }
            if element.role == .staticText, !isFocused, repeatsNearbyName(index, name) {
                // Even a pressable one: pressing the line that already has these words does the same.
                repeats[index] = true
                tiers[index] = 4
            } else if !usable[index], element.role == .staticText || element.role == .image {
                if repeatsNearbyName(index, name) {
                    repeats[index] = true
                    tiers[index] = 4
                } else if isUnnamedRow(index - 1) || element.parent.flatMap({ indexByID[$0] }).map(isUnnamedRow) == true {
                    // It is the only name its row has: clicking it is how the row is used.
                    tiers[index] = 1
                } else if element.isSelected || isFocused {
                    tiers[index] = 2
                }
            } else if !usable[index], Self.wrapperRoles.contains(element.role), name.isEmpty, element.value == nil,
                      !isFocused, !element.isSelected {
                repeats[index] = true
                tiers[index] = 4
            } else if element.isSelected {
                tiers[index] = 2
            }
        }

        // Captions: the text just before the focused element, or before a field with no name of its own.
        for index in elements.indices.dropFirst() where !repeats[index - 1] && elements[index - 1].role == .staticText {
            let element = elements[index]
            let isFocused = element.isFocused || element.id == focused
            if isFocused || (Self.fieldRoles.contains(element.role) && names[index].isEmpty) {
                tiers[index - 1] = min(tiers[index - 1], 2)
            }
        }

        // Turns by series. Look-alikes are of one role at one depth, with either the same size or, stacked in a
        // column of text of varying width, the same left edge.
        var seen: [SeriesKey: Int] = [:]
        var ranks = [Int](repeating: 0, count: count)
        for index in elements.indices where !repeats[index] {
            let element = elements[index]
            let height = Self.rounded(element.frame?.size.height)
            var rank = 0
            for key in [
                SeriesKey(role: element.role, depth: element.depth, height: height,
                          across: Self.rounded(element.frame?.size.width), bySize: true),
                SeriesKey(role: element.role, depth: element.depth, height: height,
                          across: Self.rounded(element.frame?.origin.x), bySize: false),
            ] {
                let turn = seen[key, default: 0]
                seen[key] = turn + 1
                rank = max(rank, turn)
            }
            ranks[index] = rank
        }

        // What the request names.
        let requestWords = Self.words(normalizedTranscript)
        let kinds = Set(Self.kindWords.compactMap { role, words in
            words.isDisjoint(with: requestWords) ? nil : role
        })
        let asked = Set(requestWords.filter(Self.canName))
        var askedByStem: [Substring: [String]] = [:]
        for word in asked.sorted() where word.count >= 4 { askedByStem[word.prefix(4), default: []].append(word) }

        var matches: [(index: Int, words: Set<String>, full: Bool, short: Bool)] = []
        var elementsPerWord: [String: Int] = [:]
        if !asked.isEmpty {
            var wordCache: [String: [String]] = [:]
            for index in elements.indices where !repeats[index] {
                let element = elements[index]
                let name = names[index]
                var nameWords: [String]
                if let cached = wordCache[name] {
                    nameWords = cached
                } else {
                    nameWords = Self.words(name).filter(Self.canName)
                    wordCache[name] = nameWords
                }
                var found: Set<String> = []
                var namedWords = 0
                for word in nameWords {
                    let fitting = Self.fitting(word, asked, askedByStem)
                    if fitting.isEmpty { continue }
                    namedWords += 1
                    found.formUnion(fitting)
                }
                // A field's content and a tooltip can be what the person calls the element by.
                if !isSecure[index], element.value != nil || element.help != nil {
                    for extra in [element.value, element.help] {
                        for word in Self.words(folded(extra)) where Self.canName(word) {
                            found.formUnion(Self.fitting(word, asked, askedByStem))
                        }
                    }
                }
                guard !found.isEmpty else { continue }
                for word in found { elementsPerWord[word, default: 0] += 1 }
                let full = namedWords > 0 && namedWords == nameWords.count
                matches.append((index, found, full, nameWords.count <= Self.longestNameInWords))
            }
        }

        let cited = matches
            .filter { $0.short && ($0.full || $0.words.count >= 2) }
            .sorted { lhs, rhs in
                if lhs.words.count != rhs.words.count { return lhs.words.count > rhs.words.count }
                if lhs.full != rhs.full { return lhs.full }
                return lhs.index < rhs.index
            }
            .prefix(Self.maximumCited)
        for match in matches where match.words.contains(where: { elementsPerWord[$0, default: 0] <= Self.rareWordLimit }) {
            ranks[match.index] = -1
        }
        for match in cited { tiers[match.index] = 0 }
        // A word too common to cite anything still brings its matches forward within their own tier.
        for match in matches where ranks[match.index] > 0 { ranks[match.index] /= 2 }

        var selected = 0
        var unlabeled = 0
        for index in elements.indices where !repeats[index] {
            let element = elements[index]
            if element.isFocused || element.id == focused {
                tiers[index] = 0
            } else if element.isSelected, selected < Self.maximumSelected {
                selected += 1
                tiers[index] = 0
            } else if asksForUnlabeled, usable[index], names[index].isEmpty, element.isEnabled,
                      unlabeled < Self.maximumCited {
                unlabeled += 1
                tiers[index] = 0
            }
        }

        let priorities = elements.indices.map { index in
            Priority(
                tier: tiers[index], rank: tiers[index] == 0 ? 0 : ranks[index],
                otherKind: kinds.contains(elements[index].role) ? 0 : 1, index: index)
        }
        return Result(priorities: priorities, repeats: repeats)
    }

    /// Three letters or more and not a filler word; a number of any length, since it tells rows apart.
    private static func canName(_ word: String) -> Bool {
        (word.count >= 3 || word.allSatisfy(\.isNumber)) && !stopwords.contains(word)
    }

    private static func words(_ normalized: String) -> [String] {
        normalized.split { !$0.isLetter && !$0.isNumber }.map(String.init)
    }

    /// The asked words `word` answers to: itself, or one that differs only in the ending (a plural, a verb form).
    private static func fitting(_ word: String, _ asked: Set<String>, _ byStem: [Substring: [String]]) -> [String] {
        var result: [String] = asked.contains(word) ? [word] : []
        guard word.count >= 4, let candidates = byStem[word.prefix(4)] else { return result }
        for candidate in candidates where candidate != word {
            let shorter = min(candidate.count, word.count)
            var common = 0
            for (a, b) in zip(candidate, word) {
                if a != b { break }
                common += 1
            }
            if common >= max(4, shorter - 1), abs(candidate.count - word.count) <= 3 { result.append(candidate) }
        }
        return result
    }

    private static func rounded(_ value: Double?) -> Int {
        guard let value, value.isFinite, abs(value) < 1_000_000 else { return -1 }
        return Int(value.rounded())
    }

    private static func firstText(_ values: String?...) -> String? {
        for value in values {
            guard let value, value.unicodeScalars.contains(where: { !CharacterSet.whitespacesAndNewlines.contains($0) })
            else { continue }
            return value
        }
        return nil
    }
}
