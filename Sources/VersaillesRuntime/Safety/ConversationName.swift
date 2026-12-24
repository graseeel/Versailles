import Foundation
import VersaillesCore
import VersaillesPlatform

/// With whom the conversation of a text box is, by what the box, the header over it, the title of the window and the list of conversations say.
///
/// Each of them may be late or be about something else: a section, a message that starts with a name, the conversation the arrows went by. So a
/// name needs the list to agree with the header or with the title, or the box to say it by itself ("Mensagem para Lívia"). When two names are
/// left, nobody is named: a question with the wrong one is worse than a question that says it does not know.
struct ConversationName {
    struct Reading {
        var name: String
        /// What said it on the screen, besides the box and the title: if it changes, so may who receives.
        var source: ScreenElement?
    }

    private let snapshot: AccessibilitySnapshot
    private let tree: ScreenTree
    private let box: ScreenElement?
    /// What opens over a conversation ("Encaminhar para…") sends to whom it says, and the names under it are of somebody else.
    private let dialog: ScreenElement?

    init(of box: ScreenElement?, in snapshot: AccessibilitySnapshot, tree: ScreenTree) {
        (self.box, self.snapshot, self.tree) = (box, snapshot, tree)
        dialog = box.flatMap { tree.holders(of: $0).first(where: ScreenTree.isDialog) }
    }

    private var around: [ScreenElement] { dialog.map(tree.inside) ?? snapshot.elements }

    /// `isAConversation`: what is written there goes to somebody. Otherwise the title and the lists may be of anything, and only the box counts.
    func read(isAConversation: Bool) -> Reading? {
        let own = box.flatMap(Self.addressee)
        guard isAConversation, let around = agreed else { return own.map { Reading(name: $0) } }
        guard let own else { return around }
        // "Mensagem para Lívia", in the conversation of "Lívia Souza".
        guard Self.isBeginning(own, of: around.name) || Self.isBeginning(around.name, of: own) else { return nil }
        return Reading(name: own.count < around.name.count ? around.name : own, source: around.source)
    }

    // MARK: - The box

    /// Whom the name of the box says it writes to: "Mensagem para Lívia", "Message #general", "Conversar com @lia". Only what is written as a
    /// name: in small letters it is the rest of a sentence ("uma mensagem para enviar").
    static func addressee(of box: ScreenElement) -> String? {
        let said = [box.label, box.title, box.placeholder].compactMap { $0.map(clean) }.compactMap(addressee)
        guard let first = said.first, said.allSatisfy({ bare($0) == bare(first) }) else { return nil }
        return first
    }

    private static func addressee(in text: String) -> String? {
        let words = text.trimmingCharacters(in: CharacterSet(charactersIn: "….: ")).split(separator: " ").map(String.init)
        // An answer to somebody may be there for anybody to read.
        guard let start = words.firstIndex(where: { !writing.isDisjoint(with: ItemButtonWords.words($0)) }),
              StepSurroundingsReader.answers.isDisjoint(with: ItemButtonWords.words(text)) else { return nil }
        for index in words.indices where index > start {
            var name = words[index...]
            if !isMarked(words[index]) {
                guard toWhom.contains(words[index].lowercased()) else { continue }
                name = name.dropFirst().drop { articles.contains($0.lowercased()) }
            }
            guard let first = name.first, isAName(first), name.count <= 8, name.dropFirst().allSatisfy({ isAName($0) || particles.contains($0) }),
                  name.count > 1 || !commands.contains(first.lowercased()) else { continue }
            return name.joined(separator: " ")
        }
        return nil
    }

    private static func isMarked(_ word: String) -> Bool { word.count > 1 && ["#", "@"].contains(word.first) }
    /// Not in small letters. Some alphabets have only one kind.
    private static func isAName(_ word: String) -> Bool { word.first?.isLowercase == false && word.contains { $0.isLetter || $0.isNumber || !$0.isASCII } }

    private static let writing: Set<String> = [
        "mensagem", "message", "imessage", "conversar", "conversa", "escreva", "escrever", "digite", "digitar", "type", "write", "chat", "text",
    ]
    private static let toWhom: Set<String> = ["para", "pra", "com", "to", "with"]
    private static let articles: Set<String> = ["o", "a", "the", "grupo", "group", "canal", "channel"]
    private static let particles: Set<String> = ["de", "da", "do", "das", "dos", "e", "of", "the", "and", "y", "del", "di", "van", "von", "&", "-", "+"]
    /// Some interfaces write every word with a capital: "Type a Message to Send".
    private static let commands: Set<String> = ["enviar", "buscar", "pesquisar", "começar", "send", "search", "start", "begin", "post", "share", "reply", "continue"]

    // MARK: - What is around it

    /// The name the list of conversations gives to the header over the box or to the title of the window. Nil with none, and with two.
    private var agreed: Reading? {
        let listed = listed, open = listed.filter(\.row.isSelected)
        guard !listed.isEmpty else { return nil }
        var found: [Reading] = [], doubts: [String] = []
        for name in titles {
            guard let row = open.first(where: { $0.isCalled(name) }) else { continue }
            found.append(Reading(name: name, source: row.row))
            break
        }
        for (element, names, isHeading, isSure) in headers {
            for name in names {
                let its = listed.filter { $0.isCalled(name) }
                guard !its.isEmpty else { continue }
                if !its.contains(where: \.row.isSelected) {
                    // A message may start with a name of the list too. A heading under another is of who wrote one, or is the header after all.
                    guard isSure else {
                        if isHeading { doubts.append(name) }
                        continue
                    }
                    // The header says one conversation, and the list says that another one is open.
                    let lists = Set(its.map(\.list))
                    if open.contains(where: { lists.contains($0.list) }) { return nil }
                }
                found.append(Reading(name: name, source: element))
                break
            }
        }
        guard let last = found.last, (found.map(\.name) + doubts).allSatisfy({ Self.bare($0) == Self.bare(last.name) }) else { return nil }
        return Reading(name: Self.bare(last.name), source: last.source)
    }

    private struct Listed {
        var row: ScreenElement
        var list: ElementID?
        /// Its own name, which may go on with the last message and the hour, and the text a person reads first in it.
        var label: String?
        var first: String?

        /// "Ana, Vou sim, 10:32" is called "Ana". "Ana Paula" is somebody else, and "Ana, Bia e Rui" read alone is a group.
        func isCalled(_ name: String) -> Bool {
            let name = ConversationName.bare(name)
            if first == name { return true }
            func begins(_ text: String?) -> Bool {
                guard let text, text.hasPrefix(name) else { return false }
                return text.dropFirst(name.count).first.map { !$0.isLetter && !$0.isNumber && !$0.isWhitespace } ?? true
            }
            return begins(label) && !begins(first)
        }
    }

    /// The items of the lists on the screen and, where the application tells of no list, what is beside the box with a name and something more: the
    /// last message, the hour. What is over the box and is not selected is a message.
    private var listed: [Listed] {
        around.compactMap { row in
            let holders = tree.holders(of: row), isAnItem = [.row, .cell].contains(row.role) || holders.first?.role == .list
            guard isAnItem ? row.isSelected || !isOverTheBox(row) : saysMoreThanItsName(row) else { return nil }
            let texts = !isAnItem ? [] : ([row] + tree.inside(row)).filter { $0.role == .staticText }.compactMap { text in
                ConfirmationQuestion.name(of: text).map { ListRowName.Text(text: $0, frame: text.frame) }
            }
            let names = [ConfirmationQuestion.name(of: row), ListRowName.name(from: texts)].map { $0.map { Self.bare(Self.clean($0)) } }
            guard names.contains(where: { $0 != nil }) else { return nil }
            return Listed(row: row, list: (holders.first { $0.role == .list } ?? holders.first)?.id, label: names[0], first: names[1])
        }
    }

    private func saysMoreThanItsName(_ element: ScreenElement) -> Bool {
        guard [.button, .link, .group, .other].contains(element.role), let place = box?.frame, let frame = element.frame, frame.maxX <= place.minX + 1,
              let name = element.label ?? element.title else { return false }
        return name.contains { ",\n".contains($0) } || element.value.map { $0 != name && $0.contains(where: \.isLetter) } == true
    }

    /// The title of the window, and the first of its parts that is of somebody ("Chat | Lívia | Papo"): the ones after it say where that is.
    private var titles: [String] {
        guard dialog == nil, let title = snapshot.windowTitle.map(Self.clean), !title.isEmpty else { return [] }
        let parts = [" | ", " – ", " — ", " • ", " · "].reduce(title) { $0.replacingOccurrences(of: $1, with: " - ") }.components(separatedBy: " - ")
        return ([title].filter(isOfSomebody) + [parts.first(where: isOfSomebody)].compactMap { $0 })
    }

    /// The names over the box that are in no list, item or message: one of them is the header. `isSure`: it can be no message, being the first
    /// heading or, in an application, the first name from the top and away from the box, where the message being answered is quoted.
    private var headers: [(element: ScreenElement, names: [String], isHeading: Bool, isSure: Bool)] {
        guard let box, let place = box.frame else { return [] }
        let mine = Set(tree.holders(of: box).map(\.id)), page = tree.page(of: box)
        let named = (dialog ?? page).map(tree.inside) ?? snapshot.elements
        let over: [(element: ScreenElement, frame: Rect, names: [String], isHeading: Bool)] = named.compactMap { one in
            guard [.staticText, .button, .link, .group, .other, .image].contains(one.role), let frame = one.frame, isOverTheBox(one),
                  let name = ConfirmationQuestion.name(of: one) ?? (one.role == .button ? one.value : nil) else { return nil }
            // "Lívia", and under it when she was last seen.
            let lines = name.split(whereSeparator: \.isNewline).map(String.init)
            let names = ([name] + (lines.count > 1 ? [lines[0]] : [])).map(Self.clean).filter(isOfSomebody)
            return names.isEmpty ? nil : (one, frame, names, ([one] + tree.holders(of: one)).contains { $0.rawRole == "AXHeading" })
        }
        let title = snapshot.windowTitle.map(Self.clean)
        return over.compactMap { one, frame, names, isHeading in
            let apart = tree.holders(of: one).filter { !mine.contains($0.id) }
            guard !apart.contains(where: { [.list, .row, .cell, .scrollArea].contains($0.role) || $0.subrole == "AXDocumentArticle" }) else { return nil }
            // Under another name, it may be who wrote a message. On a page there is always something over the header, and only a heading tells.
            let isFirst = !over.contains { $0.frame.maxY <= frame.minY + 1 && $0.names[0] != title && (page == nil || $0.isHeading) }
            return (one, names, isHeading, isFirst && (isHeading || page == nil && place.minY - frame.maxY > Self.quoted))
        }
    }

    private func isOverTheBox(_ element: ScreenElement) -> Bool {
        guard let place = box?.frame, let frame = element.frame else { return false }
        return frame.maxY <= place.minY + 1 && frame.minX < place.maxX && place.minX < frame.maxX
    }
    /// The most a message quoted over the box takes, in points.
    private static let quoted = 120.0

    // MARK: - Names

    /// Not the application nor the section where the messages are.
    private func isOfSomebody(_ name: String) -> Bool {
        name.contains(where: \.isLetter) && name.caseInsensitiveCompare(Self.clean(snapshot.app.name)) != .orderedSame
            && !ItemButtonWords.words(name).allSatisfy { Self.sections.contains($0) || $0.allSatisfy(\.isNumber) }
    }
    private static let sections: Set<String> = [
        "mensagem", "mensagens", "message", "messages", "conversa", "conversas", "conversation", "conversations", "chat", "chats", "inbox", "direct",
        "nova", "novas", "new", "todas", "all", "as", "caixa", "de", "entrada",
    ]

    /// In one line, without the marks of direction some applications put around a name.
    static func clean(_ text: String) -> String {
        String(String.UnicodeScalarView(text.unicodeScalars.filter { $0.properties.generalCategory != .format || $0.value == 0x200D }))
            .split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    /// Without the mark of a channel.
    private static func bare(_ name: String) -> String {
        let bare = name.drop { ["#", "@", " "].contains($0) }
        return bare.isEmpty ? name : String(bare)
    }

    private static func isBeginning(_ one: String, of other: String) -> Bool {
        let one = ItemButtonWords.words(one), other = ItemButtonWords.words(other)
        return !one.isEmpty && other.starts(with: one)
    }
}
