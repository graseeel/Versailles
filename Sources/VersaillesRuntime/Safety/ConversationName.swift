import Foundation
import VersaillesCore
import VersaillesPlatform

/// With whom the conversation of a text box is, by what the box, the header over it, the title of the window and the list of conversations say.
///
/// Each of them may be late or be about something else: a section, a message that starts with a name, the conversation the arrows went by. So a
/// name needs the list to agree with the header or with the title, or the box to say it by itself ("Mensagem para Lívia"). When two names are
/// left, or the header has one the list does not know, nobody is named: a question with the wrong one is worse than one that says it does not know.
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
    private let page: ScreenElement?

    init(of box: ScreenElement?, in snapshot: AccessibilitySnapshot, tree: ScreenTree) {
        (self.box, self.snapshot, self.tree) = (box, snapshot, tree)
        dialog = box.flatMap { tree.holders(of: $0).first(where: ScreenTree.isDialog) }
        page = box.flatMap(tree.page)
    }

    private var around: [ScreenElement] { dialog.map(tree.inside) ?? snapshot.elements }

    /// `isAConversation`: what is written there goes to somebody. Otherwise the title and the lists may be of anything, and only the box counts.
    func read(isAConversation: Bool) -> Reading? {
        let around = isAConversation ? agreed : nil
        guard let own = box.flatMap(Self.addressee) else { return around }
        // Nobody is named in "Write to Ask AI", unless somebody of the list is: then the names are two.
        if !own.isSure, !isSaidAround(own.name) { return listed.contains { $0.isCalled(own.name) } ? nil : around }
        guard let around else { return Reading(name: own.name) }
        // "Mensagem para Lívia", in the conversation of "Lívia Souza".
        guard Self.areAlike(own.name, around.name) else { return nil }
        return Reading(name: own.name.count < around.name.count ? around.name : own.name, source: around.source)
    }

    /// Whether the header or the title says `name` too or, when neither says any, the list.
    private func isSaidAround(_ name: String) -> Bool {
        let said = headers.flatMap(\.names) + titles
        guard isOfSomebody(name) else { return false }
        return said.isEmpty ? listed.contains { $0.isCalled(name) } : said.contains { Self.areAlike($0, name) }
    }

    // MARK: - The box

    /// Whom the name of the box says it writes to: "Mensagem para Lívia", "Message #general", "Conversar com @lia". Only what is written as a
    /// name: in small letters it is the rest of a sentence ("uma mensagem para enviar"). `isSure`: the words before it are of a message to somebody.
    /// After a verb the same place has what the box is for ("Write to Ask AI", "ou @mencione"), and where every word has a capital
    /// ("Digite Para Conversar") one more tells nothing.
    static func addressee(of box: ScreenElement) -> (name: String, isSure: Bool)? {
        let all = [box.label, box.title, box.placeholder].compactMap { $0.map(clean) }.compactMap(addressee), sure = all.filter(\.isSure)
        let said = sure.isEmpty ? all : sure
        guard let first = said.first, said.allSatisfy({ bare($0.name) == bare(first.name) }) else { return nil }
        return first
    }

    private static func addressee(in text: String) -> (name: String, isSure: Bool)? {
        let words = text.trimmingCharacters(in: CharacterSet(charactersIn: "….: ")).split(separator: " ").map(String.init)
        // An answer to somebody may be there for anybody to read.
        guard let start = words.firstIndex(where: { !writing.isDisjoint(with: ItemButtonWords.words($0)) }),
              StepSurroundingsReader.answers.isDisjoint(with: ItemButtonWords.words(text)) else { return nil }
        for index in words.indices where index > start {
            var name = words[index...]
            let link = words[index].lowercased(), before = words[index - 1].lowercased()
            if !isMarked(words[index]) {
                guard toWhom.contains(link) else { continue }
                name = name.dropFirst().drop { articles.contains($0.lowercased()) }
            }
            guard let first = name.first, isAName(first), name.count <= 8, name.dropFirst().allSatisfy({ isAName($0) || particles.contains($0) }),
                  name.count > 1 || !commands.contains(first.lowercased()) else { continue }
            let isToThem = messages.contains(before) && !with.contains(link) || talks.contains(before) && with.contains(link)
            return (name.joined(separator: " "), isToThem && !words[1..<index].contains { $0.first?.isUppercase == true })
        }
        return nil
    }

    private static func isMarked(_ word: String) -> Bool { word.count > 1 && ["#", "@"].contains(word.first) }
    /// Not in small letters. Some alphabets have only one kind.
    private static func isAName(_ word: String) -> Bool { word.first?.isLowercase == false && word.contains { $0.isLetter || $0.isNumber || !$0.isASCII } }

    private static let writing: Set<String> = [
        "mensagem", "message", "imessage", "conversar", "conversa", "escreva", "escrever", "digite", "digitar", "type", "write", "chat", "text",
    ]
    private static let messages: Set<String> = ["mensagem", "message", "imessage"]
    private static let talks: Set<String> = ["conversar", "conversa", "chat"]
    private static let with: Set<String> = ["com", "with"]
    private static let toWhom = with.union(["para", "pra", "to"])
    private static let articles: Set<String> = ["o", "a", "the", "grupo", "group", "canal", "channel"]
    private static let particles: Set<String> = ["de", "da", "do", "das", "dos", "e", "of", "the", "and", "y", "del", "di", "van", "von", "&", "-", "+"]
    /// Some interfaces write every word with a capital: "Type a Message to Send".
    private static let commands: Set<String> = ["enviar", "buscar", "pesquisar", "começar", "send", "search", "start", "begin", "post", "share", "reply", "continue"]

    // MARK: - What is around it

    /// The name the list of conversations gives to the header over the box or to the title of the window. Nil with none, and with two.
    private var agreed: Reading? {
        let listed = listed, open = listed.filter(\.row.isSelected), headers = headers
        guard !listed.isEmpty else { return nil }
        var found: [Reading] = [], doubts: [String] = []
        for name in titles {
            guard let row = open.first(where: { $0.isCalled(name) }) else { continue }
            found.append(Reading(name: name, source: row.row))
            break
        }
        var isTold = !headers.contains { $0.isSure && !$0.isTheTitle && (page == nil || $0.isHeading) }
        for header in headers {
            let name = header.names.first { name in listed.contains { $0.isCalled(name) } }
            guard header.isSure else {
                // A heading under another name is of who wrote a message, or is the header after all.
                if header.isHeading, let name { doubts.append(name) }
                continue
            }
            guard let name else {
                // The conversation is one that the list does not have. A name they do have is of who wrote there, or of a mention that is selected.
                if !header.isTheTitle, header.isHeading || page == nil && header.element.role == .staticText { return nil }
                continue
            }
            let its = listed.filter { $0.isCalled(name) }
            if !its.contains(where: \.row.isSelected) {
                // On a page anything may be at the top.
                guard page == nil || header.isHeading else { continue }
                // The header says one conversation, and the list says that another one is open.
                let lists = Set(its.map(\.list))
                if open.contains(where: { lists.contains($0.list) }) { return nil }
            }
            isTold = true
            found.append(Reading(name: name, source: header.element))
        }
        guard isTold, let last = found.last, (found.map(\.name) + doubts).allSatisfy({ Self.bare($0) == Self.bare(last.name) }) else { return nil }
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

    private struct Header {
        var element: ScreenElement
        var names: [String]
        var isHeading: Bool
        /// Some windows write their title over everything, whatever is open.
        var isTheTitle: Bool
        /// It is where the header is: at the top, with nothing over it. Under anything else, even a picture with no name, it may be who wrote a message.
        var isSure: Bool
    }

    /// The names over the box that are in no list, item or message: one of them may be the header.
    private var headers: [Header] {
        guard let box, let place = box.frame, let top = (dialog ?? page ?? tree.holders(of: box).last { $0.role == .window })?.frame?.minY else { return [] }
        let mine = Set(tree.holders(of: box).map(\.id)), title = snapshot.windowTitle.map(Self.clean)
        var over: [(element: ScreenElement, frame: Rect, names: [String])] = [], known: [Rect] = []
        for one in (dialog ?? page).map(tree.inside) ?? snapshot.elements {
            guard [.staticText, .button, .link, .group, .other, .image].contains(one.role), let frame = one.frame, isOverTheBox(one) else { continue }
            guard let name = ConfirmationQuestion.name(of: one) ?? (one.role == .button ? one.value : nil) else {
                // What only holds others is not over them.
                if ![.group, .other].contains(one.role) { over.append((one, frame, [])) }
                continue
            }
            // "Lívia", and under it when she was last seen.
            let lines = name.split(whereSeparator: \.isNewline).map(String.init)
            let names = ([name] + (lines.count > 1 ? [lines[0]] : [])).map(Self.clean), ofSomebody = names.filter(isOfSomebody)
            // The title of the window, the section and the ways to other pages are over the header, and are not it.
            let isAWay = tree.holders(of: one).contains { ["AXLandmarkNavigation", "AXLandmarkSearch"].contains($0.subrole ?? "") }
            if isAWay || ofSomebody.isEmpty || names[0] == title { known.append(frame) }
            if !isAWay, !ofSomebody.isEmpty { over.append((one, frame, ofSomebody)) }
        }
        let start = known.sorted { $0.minY < $1.minY }.reduce(top) { $1.minY - $0 <= Self.margin ? max($0, $1.maxY) : $0 }
        return over.compactMap { one, frame, names in
            let holders = tree.holders(of: one), apart = holders.filter { !mine.contains($0.id) }
            // The picture of somebody has a name too, and a group has the ones of who is in it.
            guard !names.isEmpty, one.role != .image,
                  !apart.contains(where: { [.list, .row, .cell, .scrollArea].contains($0.role) || $0.subrole == "AXDocumentArticle" }) else { return nil }
            let isHeading = ([one] + holders).contains { $0.rawRole == "AXHeading" }
            // At the right end there are buttons, and in some applications the person's own name.
            let isAtTheTop = frame.minY - start <= Self.margin && frame.minX < place.minX + place.size.width / 2
                && !over.contains { $0.frame.maxY <= frame.minY + 1 && $0.names.first != title }
            return Header(element: one, names: names, isHeading: isHeading, isTheTitle: names[0] == title,
                          isSure: isAtTheTop && (isHeading || place.minY - frame.maxY > Self.quoted))
        }
    }
    /// The most there is over the name in the bar of the header, in points: where that one cannot be read, the messages start under more than this.
    private static let margin = 40.0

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

    /// Whether one of them is the other, or its beginning.
    private static func areAlike(_ one: String, _ other: String) -> Bool {
        let one = ItemButtonWords.words(one), other = ItemButtonWords.words(other)
        return !one.isEmpty && !other.isEmpty && (other.starts(with: one) || one.starts(with: other))
    }
}
