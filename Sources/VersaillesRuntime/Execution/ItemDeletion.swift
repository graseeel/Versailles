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
    private(set) var row: ScreenElement
    /// How the screen calls it; nil when nothing names it.
    let name: String?
    /// Another one, out of sight, may be the one meant.
    let mayBeAnother: Bool
    /// How many messages go with it, when its line stands for a conversation (`ItemLists.messages`).
    private var messages: Int?
    /// How to tell it on another reading.
    private var mark: ItemLists.Mark
    /// How many of the list are called the same, and how many there are.
    private var alike: Int
    private var count: Int
    private var wasCut: Bool
    private var isAlone: Bool
    private var isBesideAText: Bool

    /// Nil when the words ask for anything else, or the screen does not settle which one: the model decides, as before.
    init?(_ request: String?, on screen: AccessibilitySnapshot) {
        guard let thing = AskedDeletion.thing(in: request), let deletion = Self(thing, on: screen) else { return nil }
        self = deletion
    }

    init?(_ thing: AskedDeletion.Thing, on screen: AccessibilitySnapshot) {
        // By what the application itself says: in the notes the chosen line claims the focus too, with the cursor in the text.
        isBesideAText = FieldFinder.withTheFocus(on: screen) != nil
        // "Apaga isso", with the cursor in a text, is about the text, and "esse item" may be a line of it. So may a name be, and "essa mensagem",
        // the one being written.
        if isBesideAText, thing.isUnnamed || thing.kind?.isAMessage == true { return nil }
        guard !screen.elements.contains(where: ItemButtonFinder.isDialog) else { return nil }

        let lists = ItemLists(screen)
        let found: (list: ItemLists.List, row: ScreenElement, mayBeAnother: Bool)
        if thing.name.isEmpty || thing.points {
            // What is chosen on the left holds what is listed on the right.
            guard let list = lists.lastWithAChoice, list.chosen.count == 1 else { return nil }
            // "Essa nota do mercado" is the one they point at, if it is about that: another one may have the very name.
            guard thing.name.isEmpty || lists.calls(list.chosen[0], thing.name, inPart: !thing.isUnnamed) != nil else { return nil }
            found = (list, list.chosen[0], false)
        } else {
            guard let only = lists.only(named: thing.name, inPart: !thing.isUnnamed) else { return nil }
            found = (only.list, only.row, !only.isWhole && (screen.truncated || screen.offscreenLeftOut == true))
        }
        guard lists.maySay(thing, of: found.row) else { return nil }
        if thing.isUnnamed, !lists.hasTheFocus(found.list) { return nil }
        name = lists.name(of: found.row)
        guard !lists.hasAnother(than: found.row, for: thing) else { return nil }
        (self.thing, row, mayBeAnother) = (thing, found.row, found.mayBeAnother)
        app = screen.app
        kind = AskedDeletion.Kind.listed(by: screen.app) ?? thing.kind
        mark = lists.mark(of: found.row, in: found.list)
        messages = kind?.isAMessage == true ? lists.messages(in: found.row) : nil
        (alike, count) = (lists.count(named: name), lists.count(named: nil))
        wasCut = screen.truncated
        isAlone = found.list.chosen.map(\.id) == [found.row.id]
    }

    /// Whether the words may be about the line that holds `element`, by what they call it: "esse PDF" is not the note it is in.
    static func mayBeOf(_ request: String?, theLineWith element: ScreenElement, on screen: AccessibilitySnapshot) -> Bool {
        let lists = ItemLists(screen)
        return AskedDeletion.thing(in: request).map { lists.maySay($0, of: lists.place(of: element)?.line ?? element) } ?? true
    }

    /// The same item on another reading, which numbers its elements anew, wherever it is by then. Nil when it is not there, and when it was the one
    /// chosen and is not any more: what takes the chosen one would take another.
    func again(on screen: AccessibilitySnapshot) -> ItemDeletion? {
        guard screen.app.pid == app.pid, !Self.isAsking(screen) else { return nil }
        let lists = ItemLists(screen)
        guard let (list, line) = lists.find(mark) else { return nil }
        var again = self
        (again.row, again.mark) = (line, lists.mark(of: line, in: list))
        again.messages = kind?.isAMessage == true ? lists.messages(in: line) : nil
        (again.alike, again.count) = (lists.count(named: name), lists.count(named: nil))
        again.wasCut = screen.truncated
        again.isAlone = list?.chosen.map(\.id) == [line.id]
        again.isBesideAText = FieldFinder.withTheFocus(on: screen) != nil
        return isAlone && !again.isAlone ? nil : again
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
    private var menuAction: String { "\(AskedDeletion.menuCommand) \(kind?.english ?? "")\(isBesideAText ? " beside a text" : "")" }

    /// The titles that the command may have; nil when `action` is not that one.
    static func menuTitles(for action: String) -> [String]? {
        guard action.hasPrefix(AskedDeletion.menuCommand) else { return nil }
        let isBesideAText = action.hasSuffix(" beside a text")
        let kind = AskedDeletion.Kind.called(action.dropFirst(AskedDeletion.menuCommand.count).split(separator: " ").first.map(String.init) ?? "")
        return (kind ?? .item).menuTitles(besideAText: isBesideAText)
    }

    /// How the menu calls taking a deletion back. Undoing what was typed before it is not that.
    static let undoTitles = ["desfazer apagar", "desfazer excluir", "desfazer mover", "undo delete", "undo move", "undo trash"]

    /// The list it is in, or was, on another reading.
    func list(on screen: AccessibilitySnapshot) -> ScreenElement? { ItemLists(screen).list(like: mark.list)?.element }

    // MARK: - Whether it went

    /// Whether the item is out of its list. A screen of another application, or one read only halfway, does not say.
    func isGone(from screen: AccessibilitySnapshot) -> Bool {
        guard screen.app.pid == app.pid, !screen.elements.isEmpty, wasCut || !screen.truncated else { return false }
        let lists = ItemLists(screen)
        // An icon that is not chosen any more is no item of its list for anybody, and it may still be there.
        if ![.row, .cell].contains(row.role), let name, lists.shows(name, as: row) { return false }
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
        SpokenMessages.itemDeleted(kind, name: name, messages: messages, place: place, canUndo: canUndo, preferredLanguages: preferredLanguages)
    }

    func failedMessage(preferredLanguages: [String] = Locale.preferredLanguages) -> String {
        SpokenMessages.itemNotDeleted(kind, name: name, preferredLanguages: preferredLanguages)
    }

    func askingMessage(preferredLanguages: [String] = Locale.preferredLanguages) -> String {
        SpokenMessages.itemAskedAboutByItsApplication(app.name, preferredLanguages: preferredLanguages)
    }
}

/// What a step is about to delete, whoever planned it, and how to tell later that it is still that: the yes is for what its question named, and a list
/// goes on changing meanwhile. The application itself may give the element of a line to whatever comes to that place.
struct ItemsToDelete {
    /// What a step has to act on, on another reading.
    enum Place {
        /// Of a key, the line that is chosen: the key itself goes to the focus. Nil when that is out of sight.
        case same(ScreenElement?)
        case gone
    }

    /// For the executor, which looks at them once more right before they go.
    let proof: AskedDeletion.Item
    private let marks: [ItemLists.Mark]
    /// The action of the line's own that deletes it. Nil for what takes whatever is chosen: the menu, and a key.
    private let ownAction: String?
    var isOwn: Bool { ownAction != nil }

    /// `focus`: what takes the key. `told`: what the list itself said is chosen in it. Nil when the step deletes no item of a list.
    init?(_ step: ActionStep, focus: ScreenElement?, told: StepSurroundings.SelectedItems?, on screen: AccessibilitySnapshot?) {
        guard let screen else { return nil }
        switch step.action {
        case let .performElementAction(id, name) where AskedDeletion.deletes(name) || name.hasPrefix(AskedDeletion.menuCommand):
            guard let element = screen.elements.first(where: { $0.id == id }) else { return nil }
            let lists = ItemLists(screen), (list, line) = lists.place(of: element) ?? (nil, element), isOwn = !name.hasPrefix(AskedDeletion.menuCommand)
            let mark = lists.mark(of: line, in: list)
            (marks, ownAction) = ([mark], isOwn ? name : nil)
            proof = AskedDeletion.Item(texts: mark.texts.map(\.holder), list: isOwn ? nil : list?.element)
        case let .press(combo) where DeletingKeyGuard.deletes(combo):
            guard let focus, !FieldFinder.isTextField(focus), case let lists = ItemLists(screen), let list = lists.list(with: focus) else { return nil }
            let chosen = list.chosen
            guard !chosen.isEmpty || told != nil else { return nil }
            (marks, ownAction) = (chosen.map { lists.mark(of: $0, in: list) }, nil)
            proof = AskedDeletion.Item(
                line: chosen.first, texts: marks.first?.texts.map(\.holder) ?? [], list: list.element, count: told?.count ?? chosen.count,
                firstText: chosen.isEmpty ? told?.firstName : nil)
        default: return nil
        }
    }

    /// Where they are on another reading: the same item, wherever it is by then or, for what takes whatever is chosen, the very same ones chosen.
    func place(on screen: AccessibilitySnapshot) -> Place {
        let lists = ItemLists(screen)
        if let ownAction { return lists.find(marks[0]).flatMap { lists.offers(ownAction, $0.line) }.map { .same($0) } ?? .gone }
        // Chosen out of sight: the list itself is asked right before.
        guard let first = marks.first else { return .same(nil) }
        guard let list = lists.list(like: first.list), list.chosen.count == marks.count,
              zip(marks, list.chosen).allSatisfy({ mark, line in lists.isSame(mark, line, in: list) }) else { return .gone }
        return .same(list.chosen[0])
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

    /// Something written in an item, and the element that says it.
    struct Written {
        var text: String
        var holder: ScreenElement
    }

    /// What tells an item on another reading: all that is written in it, its name first or, with nothing written, its place.
    struct Mark {
        var element: ScreenElement
        var texts: [Written]
        /// Nil for what is in no list.
        var list: ScreenElement?
        /// How many are in the list.
        var count: Int
    }

    /// The texts of an item that tell it: a line with more than this is told by the first ones.
    private static let maximumTexts = 5

    let lists: [List]
    private let all: [List]
    private let tree: ScreenTree
    private let screen: AccessibilitySnapshot
    private let texts: [ElementID: [Written]]

    init(_ screen: AccessibilitySnapshot) {
        let tree = ScreenTree(screen)
        var all: [List] = [], texts: [ElementID: [Written]] = [:]
        for list in screen.elements where list.role == .list && tree.page(of: list) == nil {
            let inside = tree.inside(list), marked = inside.filter { [.row, .cell].contains($0.role) || $0.isSelected && $0.role != .button }
            let known = Set(marked.map(\.id))
            // The cell of a line is part of it, and what is in a list inside this one is of that one.
            func isItem(_ element: ScreenElement) -> Bool {
                tree.holders(of: element).prefix { $0.id != list.id }.allSatisfy { !known.contains($0.id) && $0.role != .list }
            }
            var items = marked.filter(isItem)
            // Icons are neither lines nor cells. What is beside the chosen one is an item as much as it is, whatever it is made of.
            let shelves = Set(items.filter { ![.row, .cell].contains($0.role) }.compactMap { tree.holders(of: $0).first?.id })
            if !shelves.isEmpty {
                items = inside.filter { element in
                    known.contains(element.id) || element.role != .list && tree.holders(of: element).first.map { shelves.contains($0.id) } == true
                }.filter(isItem)
            }
            guard !items.isEmpty else { continue }
            for item in items { texts[item.id] = Self.texts(of: item, tree) }
            all.append(List(element: list, items: items))
        }
        let window = screen.elements.first { $0.rawRole == "AXWindow" }?.frame
        lists = all.filter { list in
            guard let window, let frame = list.element.frame, frame.maxX <= window.center.x else { return true }
            // A narrow list on the left whose lines say a name and, at most, how many there are.
            return !list.items.allSatisfy { texts[$0.id]?.dropFirst().allSatisfy { $0.text.allSatisfy { $0.isNumber || $0.isPunctuation } } != false }
        }
        (self.all, self.tree, self.screen, self.texts) = (all, tree, screen, texts)
    }

    func name(of item: ScreenElement) -> String? { texts[item.id]?.first?.text }

    /// The name of the place where deleted things stay, when another list than the one of `item` has it: an item may be called that too.
    func whereDeletedThingsStay(besides item: ScreenElement? = nil) -> String? {
        let own = item.map { item in Set(([item] + tree.holders(of: item)).map(\.id)) } ?? []
        for list in all where !own.contains(list.element.id) {
            if let place = list.items.lazy.compactMap({ name(of: $0) }).first(where: AskedDeletion.isWhereDeletedThingsStay) { return place }
        }
        return nil
    }

    /// Whether `row` may be what `thing` calls it, by what the application lists and by how `row` is called.
    func maySay(_ thing: AskedDeletion.Thing, of row: ScreenElement) -> Bool {
        AskedDeletion.isListed(thing, by: screen.app, where: names(around: row)) && AskedDeletion.mayBe(thing, name(of: row))
    }

    /// What the place of `row` is called, and what it offers: its window and all that holds it, what is chosen beside it, and its own commands.
    func names(around row: ScreenElement) -> [String] {
        let holders = tree.holders(of: row), own = Set(holders.map(\.id)), line = place(of: row)?.line ?? row
        var names = holders.compactMap { ConfirmationQuestion.name(of: $0) }
        if let title = screen.windowTitle { names.append(title) }
        for list in all where !own.contains(list.element.id) { names += list.chosen.compactMap { name(of: $0) } }
        for element in [line] + tree.inside(line) { names += element.actions.filter(AskedDeletion.isCommand) }
        return names
    }

    /// How many messages the line of an e-mail stands for, when it says that there are several: "3 mensagens", or a number on what opens the
    /// conversation. Zero when it opens and says no number. Nil for one message, and where nothing says it.
    func messages(in line: ScreenElement) -> Int? {
        let inside = tree.inside(line)
        if let said = inside.lazy.flatMap({ [$0.label, $0.title, $0.value, $0.help] }).compactMap({ $0 }).compactMap(AskedDeletion.messages(saidBy:)).first { return said }
        func number(_ element: ScreenElement) -> Int? {
            [element.label, element.title, element.value].compactMap { $0.flatMap { Int($0.trimmingCharacters(in: .whitespaces)) } }.first { $0 > 1 }
        }
        guard inside.contains(where: { $0.rawRole == "AXDisclosureTriangle" }) else { return inside.lazy.filter { $0.role == .button }.compactMap(number).first }
        return inside.lazy.filter { $0.role == .staticText || $0.role == .button || $0.rawRole == "AXDisclosureTriangle" }.compactMap(number).first ?? 0
    }

    /// Whether the focus is on `list`, or on something in it.
    func hasTheFocus(_ list: List) -> Bool {
        guard let focus = screen.elements.first(where: { $0.id == screen.focusedElement }) ?? screen.elements.first(where: \.isFocused) else { return false }
        return ([focus] + tree.holders(of: focus)).contains { $0.id == list.element.id }
    }

    /// The nearest list that is `element`, or holds it.
    func list(with element: ScreenElement) -> List? {
        ([element] + tree.holders(of: element)).lazy.compactMap { holder in all.first { $0.element.id == holder.id } }.first
    }

    /// The line that is `element`, or that holds it, and its list.
    func place(of element: ScreenElement) -> (list: List?, line: ScreenElement)? {
        guard let list = list(with: element) else { return nil }
        let chain = [element] + tree.holders(of: element)
        return list.items.first { item in chain.contains { $0.id == item.id } }.map { (list, $0) }
    }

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
        let called = lists.flatMap { list in list.items.compactMap { item in calls(item, name, inPart: inPart).map { (list, item, $0) } } }
        let whole = called.filter(\.2)
        if whole.count == 1 { return whole[0] }
        return whole.isEmpty && called.count == 1 ? called[0] : nil
    }

    /// Whether `item` is called `name`: true for the whole of it, false for a part of it when that is enough. Nil when it is not.
    func calls(_ item: ScreenElement, _ name: [String], inPart: Bool) -> Bool? {
        guard let own = self.name(of: item) else { return nil }
        if Self.calls(own).contains(name) { return true }
        // "O lembrete das 3" is told by its time.
        guard inPart, name.contains(where: { $0.contains(where: \.isLetter) }) else { return nil }
        return Set(name).isSubset(of: AskedDeletion.telling(own)) ? false : nil
    }

    /// Whether the words may be about another line as much as about `row` (`AskedDeletion.Thing.mayMean`).
    func hasAnother(than row: ScreenElement, for thing: AskedDeletion.Thing) -> Bool {
        lists.contains { $0.items.contains { item in item.id != row.id && name(of: item).map(thing.mayMean) == true } }
    }

    func count(named name: String?) -> Int {
        lists.reduce(0) { sum, list in sum + list.items.filter { name == nil || self.name(of: $0) == name }.count }
    }

    /// Whether something made as `icon` is, and called `name`, is in a list, chosen or not.
    func shows(_ name: String, as icon: ScreenElement) -> Bool {
        screen.elements.contains { element in
            element.role == icon.role && element.rawRole == icon.rawRole && tree.holders(of: element).contains { $0.role == .list }
                && Self.texts(of: element, tree).first?.text == name
        }
    }

    // MARK: - The same one, on another reading

    func mark(of item: ScreenElement, in list: List?) -> Mark {
        Mark(element: item, texts: Array((texts[item.id] ?? Self.texts(of: item, tree)).prefix(Self.maximumTexts)), list: list?.element, count: list?.items.count ?? 0)
    }

    /// Where the item of `mark` is now. The only one like it, in its own list when that is still there.
    func find(_ mark: Mark) -> (list: List?, line: ScreenElement)? {
        guard mark.list != nil else {
            guard let live = DeletingKeyGuard.same(mark.element, in: screen), Self.isSame(mark, Self.texts(of: live, tree)) else { return nil }
            return (nil, live)
        }
        let places = list(like: mark.list).map { [$0] } ?? all
        let same = places.flatMap { list in list.items.filter { isSame(mark, $0, in: list) }.map { (list, $0) } }
        if same.count > 1 {
            let whole = same.filter { _, line in texts[line.id]?.prefix(Self.maximumTexts).map(\.text) == mark.texts.map(\.text) }
            return whole.count == 1 ? (whole[0].0, whole[0].1) : nil
        }
        return same.first.map { ($0.0, $0.1) }
    }

    /// The list that was `list`: the one that looks like it, or that has the focus once the window was moved.
    func list(like list: ScreenElement?) -> List? {
        guard let list else { return nil }
        if let same = DeletingKeyGuard.same(list, in: screen) { return all.first { $0.element.id == same.id } }
        return all.first(where: hasTheFocus)
    }

    /// Whether `line` is the item of `mark`. What has nothing written in it is told by its place, in a list as long as it was.
    func isSame(_ mark: Mark, _ line: ScreenElement, in list: List) -> Bool {
        guard mark.texts.isEmpty else { return Self.isSame(mark, texts[line.id] ?? []) }
        return texts[line.id]?.isEmpty != false && list.items.count == mark.count && DeletingKeyGuard.same(mark.element, in: screen)?.id == line.id
    }

    /// By its name, and by half of what else is written in it: the time and the beginning of a note go on changing, and several messages are of one person.
    private static func isSame(_ mark: Mark, _ now: [Written]) -> Bool {
        guard mark.texts.first?.text == now.first?.text else { return false }
        let others = mark.texts.dropFirst().map(\.text), left = now.dropFirst().map(\.text)
        return others.filter(left.contains).count * 2 >= others.count
    }

    /// The part of `line` that offers the action called `name`.
    func offers(_ name: String, _ line: ScreenElement) -> ScreenElement? { ([line] + tree.inside(line)).first { $0.actions.contains(name) } }

    /// A file is called with or without its ending.
    private static func calls(_ name: String) -> [[String]] {
        let ending = name.range(of: #"\.[A-Za-z0-9]{1,5}$"#, options: .regularExpression)
        return [name, ending.map { String(name[..<$0.lowerBound]) }].compactMap { $0.map(AskedDeletion.telling) }.filter { !$0.isEmpty }
    }

    /// What is written in `item` in the order it is read, its name first: the one of a file is in a field, and its date beside it is no name.
    private static func texts(of item: ScreenElement, _ tree: ScreenTree) -> [Written] {
        let inner = tree.inside(item).filter { ($0.role == .staticText || FieldFinder.isTextField($0)) && $0.subrole != "AXSecureTextField" }.compactMap { text in
            (FieldFinder.isTextField(text) ? text.value : ConfirmationQuestion.name(of: text)).map { Written(text: $0, holder: text) }
        }
        let read = ListRowName.ordered(inner.map { .init(text: $0.text, frame: $0.holder.frame) }).compactMap { shown in
            inner.first { $0.text == shown.text && $0.holder.frame == shown.frame }
        }.filter { $0.text.contains { !$0.isWhitespace } }
        guard let own = ConfirmationQuestion.name(of: item), !own.allSatisfy(\.isWhitespace) else { return read }
        return [Written(text: own, holder: item)] + read.filter { $0.text != own }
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
        // Choosing it is no harm: the doubt is about what comes after.
        if case .click = action {} else { step.mayBeAnotherItem = deletion.mayBeAnother }
        return step
    }
}
