import Foundation
import VersaillesCore
import VersaillesPlatform

/// "Apaga essa nota": which item it is, on the tree of the application in front, and how the application itself deletes it. No model takes part.
///
/// The item is the one chosen in its list, which is also the one open beside it, or the one the words name. What deletes it is what the item or
/// the application offers, in this order: an action of the item's own ("lixo", in the notes), the command of the menu, and the Delete key with
/// the focus in the list. Another way is tried only while nothing was sent: after that, the one chosen may already be the next of the list.
struct ItemDeletion {
    static let rationale = "asked to delete one item"
    /// How long the item may take to leave its list.
    static let wait: Duration = .seconds(2)
    static let pollInterval: Duration = .milliseconds(80)
    static let menuTimeout: Duration = .milliseconds(200)

    enum Way: Int, CaseIterable { case own, menu, key }

    let app: AppRef
    private let thing: AskedDeletion.Thing
    /// What the application lists, or what the person called it.
    let kind: AskedDeletion.Kind?
    let row: ScreenElement
    /// How the screen calls it; nil when nothing names it.
    let name: String?
    /// Another one, out of sight, may be the one meant.
    let mayBeAnother: Bool
    /// How many of the list are called the same, and how many there are.
    private let alike: Int
    private let count: Int
    private let wasCut: Bool
    private let isAlone: Bool
    private let isBesideAText: Bool

    /// Nil when the words ask for anything else, or the screen does not settle which one: the model decides, as before.
    init?(_ request: String?, on screen: AccessibilitySnapshot) {
        guard let thing = AskedDeletion.thing(in: request), let deletion = Self(thing, on: screen) else { return nil }
        self = deletion
    }

    init?(_ thing: AskedDeletion.Thing, on screen: AccessibilitySnapshot) {
        let listed = AskedDeletion.Kind.listed(by: screen.app)
        if let said = thing.kind {
            // A picture in a note is not the note. In a chat the line is the whole conversation, never one message.
            guard listed.map({ $0 == said || said.isAny }) ?? !said.isAMessage else { return nil }
        }
        // By what the application itself says: in the notes the chosen line claims the focus too, with the cursor in the text.
        isBesideAText = FieldFinder.withTheFocus(on: screen) != nil
        // "Apaga isso", with the cursor in a text, is about the text. So may a name be, and "essa mensagem", the one being written.
        if isBesideAText, thing.kind?.isAMessage ?? true { return nil }
        guard !screen.elements.contains(where: ItemButtonFinder.isDialog) else { return nil }

        let lists = ItemLists(screen)
        let found: (list: ItemLists.List, row: ScreenElement, mayBeAnother: Bool)
        if thing.name.isEmpty {
            // What is chosen on the left holds what is listed on the right.
            guard let list = lists.lastWithAChoice, list.chosen.count == 1 else { return nil }
            found = (list, list.chosen[0], false)
        } else {
            guard let only = lists.only(named: thing.name, inPart: thing.kind != nil) else { return nil }
            found = (only.list, only.row, !only.isWhole && (screen.truncated || screen.offscreenLeftOut == true))
        }
        name = lists.name(of: found.row)
        guard !lists.hasAnother(than: found.row, for: thing) else { return nil }
        (self.thing, row, mayBeAnother) = (thing, found.row, found.mayBeAnother)
        app = screen.app
        kind = listed ?? thing.kind
        (alike, count) = (lists.count(named: name), lists.count(named: nil))
        wasCut = screen.truncated
        isAlone = found.list.chosen.map(\.id) == [found.row.id]
    }

    // MARK: - How

    /// What deletes it by `way`; nil when that is not offered on `screen`, or would take something else.
    func action(_ way: Way, on screen: AccessibilitySnapshot) -> Action? {
        switch way {
        case .own: return Self.ownAction(of: row, on: screen)
        // The menu takes whatever is chosen.
        case .menu: return isAlone ? .performElementAction(row.id, name: menuAction) : nil
        // The guard of the key says where it would land (`DeletingKeyGuard`).
        case .key:
            guard isAlone, DeletingKeyGuard.landing(for: row, in: screen) != nil, let combo = try? KeyCombo(key: "delete", modifiers: []) else { return nil }
            return .press(combo)
        }
    }

    /// The first way there is after `last`. What only acts on what is chosen starts by choosing it.
    func next(after last: Way? = nil, on screen: AccessibilitySnapshot) -> (way: Way, action: Action)? {
        for way in Way.allCases where way.rawValue > last?.rawValue ?? -1 {
            if let action = action(way, on: screen) { return (way, action) }
        }
        return nil
    }

    /// Chooses it in the list. Nil when it is already.
    var choosing: Action? { row.isSelected ? nil : .click(target: .element(row.id), button: .left, count: 1) }

    /// The action of the item's own that deletes it: of its line, or of what its line is made of.
    static func ownAction(of row: ScreenElement, on screen: AccessibilitySnapshot) -> Action? {
        let tree = ScreenTree(screen)
        for holder in [row] + tree.inside(row).filter({ $0.role == .cell }) {
            if let name = holder.actions.first(where: AskedDeletion.isCommand) { return .performElementAction(holder.id, name: name) }
        }
        return nil
    }

    /// The same for the line that holds `element`, for a key that a model meant for it.
    static func ownAction(ofTheLineWith element: ScreenElement, on screen: AccessibilitySnapshot) -> Action? {
        guard let live = DeletingKeyGuard.same(element, in: screen) else { return nil }
        let tree = ScreenTree(screen)
        guard tree.page(of: live) == nil, let line = ([live] + tree.holders(of: live)).last(where: { [.row, .cell].contains($0.role) }) else { return nil }
        return ownAction(of: line, on: screen)
    }

    // MARK: - The command of the menu

    /// Stands in a step for the command of the menu that deletes what is chosen, as an action of the item: the gate judges it by what it does to
    /// it, and the executor presses the menu (`menuTitles`).
    private static let menuPrefix = "Menu:Delete"
    private var menuAction: String { "\(Self.menuPrefix) \(kind?.english ?? "")\(isBesideAText ? " beside a text" : "")" }

    /// The titles that the command may have; nil when `action` is not that one.
    static func menuTitles(for action: String) -> [String]? {
        guard action.hasPrefix(menuPrefix) else { return nil }
        let isBesideAText = action.hasSuffix(" beside a text")
        let kind = AskedDeletion.Kind.called(action.dropFirst(menuPrefix.count).split(separator: " ").first.map(String.init) ?? "")
        return (kind ?? .item).menuTitles(besideAText: isBesideAText)
    }

    /// How the menu calls taking a deletion back. Undoing what was typed before it is not that.
    static let undoTitles = ["desfazer apagar", "desfazer excluir", "desfazer mover", "undo delete", "undo move", "undo trash"]

    // MARK: - Whether it went

    /// Whether the item is out of its list. A screen of another application, or one read only halfway, does not say.
    func isGone(from screen: AccessibilitySnapshot) -> Bool {
        guard screen.app.pid == app.pid, !screen.elements.isEmpty, wasCut || !screen.truncated else { return false }
        let lists = ItemLists(screen)
        return name == nil ? lists.count(named: nil) < count : lists.count(named: name) < alike
    }

    /// Whether the application itself asks something before it deletes: the answer is the person's.
    static func isAsking(_ screen: AccessibilitySnapshot) -> Bool { screen.elements.contains(where: ItemButtonFinder.isDialog) }

    /// The same item once it was chosen, on another reading, which numbers its elements anew. Nil while it is not.
    func chosen(on screen: AccessibilitySnapshot) -> ItemDeletion? {
        guard screen.app.pid == app.pid, let again = ItemDeletion(thing, on: screen), again.name == name, again.isAlone else { return nil }
        return again
    }

    // MARK: - What is said

    /// `place`: where it stays now. The window may only show that place once something is in it.
    func doneMessage(place: String?, canUndo: Bool, preferredLanguages: [String] = Locale.preferredLanguages) -> String {
        SpokenMessages.itemDeleted(kind, name: name, place: place, canUndo: canUndo, preferredLanguages: preferredLanguages)
    }

    func failedMessage(preferredLanguages: [String] = Locale.preferredLanguages) -> String {
        SpokenMessages.itemNotDeleted(kind, name: name, preferredLanguages: preferredLanguages)
    }

    func askingMessage(preferredLanguages: [String] = Locale.preferredLanguages) -> String {
        SpokenMessages.itemAskedAboutByItsApplication(app.name, preferredLanguages: preferredLanguages)
    }
}

/// The lists of a window and what is in them, as a person sees them. Not the ones of a web page, whose buttons are another matter, nor the places
/// on the side ("Pastas", "Caixas de correio"), which hold what is listed beside them.
struct ItemLists {
    struct List {
        var element: ScreenElement
        var items: [ScreenElement]
        var chosen: [ScreenElement] { items.filter(\.isSelected) }
    }

    let lists: [List]
    /// The name of the place where deleted things stay, when one of the lists has it.
    let whereDeletedThingsStay: String?
    private let names: [ElementID: String]

    init(_ screen: AccessibilitySnapshot) {
        let tree = ScreenTree(screen)
        var all: [List] = [], texts: [ElementID: [String]] = [:]
        for list in screen.elements where list.role == .list && tree.page(of: list) == nil {
            let inside = tree.inside(list).filter { [.row, .cell].contains($0.role) || $0.isSelected && $0.role != .button }
            let known = Set(inside.map(\.id))
            // The cell of a line is part of it, and what is in a list inside this one is of that one.
            let items = inside.filter { item in
                tree.holders(of: item).prefix { $0.id != list.id }.allSatisfy { !known.contains($0.id) && $0.role != .list }
            }
            guard !items.isEmpty else { continue }
            for item in items { texts[item.id] = Self.texts(of: item, tree) }
            all.append(List(element: list, items: items))
        }
        let window = screen.elements.first { $0.rawRole == "AXWindow" }?.frame
        whereDeletedThingsStay = all.lazy.flatMap(\.items).compactMap { texts[$0.id]?.first }.first(where: AskedDeletion.isWhereDeletedThingsStay)
        lists = all.filter { list in
            guard let window, let frame = list.element.frame, frame.maxX <= window.center.x else { return true }
            // A narrow list on the left whose lines say a name and, at most, how many there are.
            return !list.items.allSatisfy { texts[$0.id]?.dropFirst().allSatisfy { $0.allSatisfy { $0.isNumber || $0.isPunctuation } } != false }
        }
        names = texts.compactMapValues(\.first)
    }

    func name(of item: ScreenElement) -> String? { names[item.id] }

    /// The list with something chosen in it that is furthest to the right. Nil when nobody can tell which that is.
    var lastWithAChoice: List? {
        let chosen = lists.filter { !$0.chosen.isEmpty }
        guard chosen.count > 1 else { return chosen.first }
        let placed = chosen.compactMap { list in list.element.frame.map { (list, $0.minX) } }
        guard placed.count == chosen.count, let last = placed.max(by: { $0.1 < $1.1 }), placed.filter({ $0.1 == last.1 }).count == 1 else { return nil }
        return last.0
    }

    /// The only item called `name`, whole or, with `inPart`, with all of its words among others ("a nota do mercado", for "Lista do mercado").
    func only(named name: [String], inPart: Bool) -> (list: List, row: ScreenElement, isWhole: Bool)? {
        let all = lists.flatMap { list in list.items.map { (list, $0, names[$0.id] ?? "") } }
        let whole = all.filter { _, _, own in Self.calls(own).contains(name) }
        if whole.count == 1 { return (whole[0].0, whole[0].1, true) }
        // "O lembrete das 3" is told by its time.
        guard whole.isEmpty, inPart, name.contains(where: { $0.contains(where: \.isLetter) }) else { return nil }
        let some = all.filter { _, _, own in Set(name).isSubset(of: AskedDeletion.telling(own)) }
        return some.count == 1 ? (some[0].0, some[0].1, false) : nil
    }

    /// Whether the words may be about another line as much as about `row` (`AskedDeletion.Thing.mayMean`).
    func hasAnother(than row: ScreenElement, for thing: AskedDeletion.Thing) -> Bool {
        lists.contains { $0.items.contains { item in item.id != row.id && names[item.id].map(thing.mayMean) == true } }
    }

    func count(named name: String?) -> Int {
        lists.reduce(0) { sum, list in sum + list.items.filter { name == nil || names[$0.id] == name }.count }
    }

    /// A file is called with or without its ending.
    private static func calls(_ name: String) -> [[String]] {
        let ending = name.range(of: #"\.[A-Za-z0-9]{1,5}$"#, options: .regularExpression)
        return [name, ending.map { String(name[..<$0.lowerBound]) }].compactMap { $0.map(AskedDeletion.telling) }.filter { !$0.isEmpty }
    }

    /// What is written in `item` in the order it is read, its name first: the one of a file is in a field, and its date beside it is no name.
    private static func texts(of item: ScreenElement, _ tree: ScreenTree) -> [String] {
        let inner = tree.inside(item).filter { ($0.role == .staticText || FieldFinder.isTextField($0)) && $0.subrole != "AXSecureTextField" }
        let read = ListRowName.ordered(inner.compactMap { text in
            (FieldFinder.isTextField(text) ? text.value : ConfirmationQuestion.name(of: text)).map { .init(text: $0, frame: text.frame) }
        }).map(\.text).filter { $0.contains { !$0.isWhitespace } }
        guard let own = ConfirmationQuestion.name(of: item), !own.allSatisfy(\.isWhitespace) else { return read }
        return [own] + read.filter { $0 != own }
    }
}

extension TurnRouterEngine {
    /// The first step of "apaga essa nota" when the screen settles which one; nil when it does not: the model reads it.
    func itemDeletionStep(_ transcript: Transcript, on snapshot: AccessibilitySnapshot?, generation: UInt64?) -> ActionStep? {
        guard let snapshot, let deletion = ItemDeletion(transcript.text, on: snapshot),
              let action = deletion.next(on: snapshot)?.action ?? deletion.choosing else { return nil }
        var step = ActionStep(
            id: UUID(), action: action, rationale: ItemDeletion.rationale, origin: .fastPath,
            provenance: Self.provenance(for: action, snapshot: snapshot, snapshotGeneration: generation))
        step.mayBeAnotherItem = deletion.mayBeAnother
        return step
    }
}
