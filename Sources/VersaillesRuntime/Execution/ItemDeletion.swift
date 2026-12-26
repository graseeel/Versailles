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
    /// Whose keys and menus it goes by.
    private let system: HostSystem
    private let thing: AskedDeletion.Thing
    /// What the application lists, or what the person called it.
    let kind: AskedDeletion.Kind?
    private(set) var row: ScreenElement
    /// How the screen calls it; nil when nothing names it.
    let name: String?
    /// The reading hides that, as in a list of files: `name` is what the list itself says, nil until somebody asks (`listToAsk`).
    let isNameHidden: Bool
    /// It is where deleted things stay: nothing brings it back from there.
    let isForGood: Bool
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
    /// The menu goes where the focus is: in the list of the item, or in a text of none, beside the one that is open.
    private var isWhereTheMenuActs: Bool

    /// Nil when the words ask for anything else, or the screen does not settle which one: the model decides, as before. `chosenName`: how its list
    /// calls what is chosen in it, for one whose name the reading hides.
    init?(_ request: String?, on screen: AccessibilitySnapshot, calling chosenName: String? = nil, of system: HostSystem = .current) {
        guard let thing = AskedDeletion.thing(in: request), let deletion = Self(thing, on: screen, calling: chosenName, of: system) else { return nil }
        self = deletion
    }

    init?(_ thing: AskedDeletion.Thing, on screen: AccessibilitySnapshot, calling chosenName: String? = nil, of system: HostSystem) {
        self.system = system
        // By what the application itself says: in the notes the chosen line claims the focus too, with the cursor in the text.
        isBesideAText = FieldFinder.withTheFocus(on: screen) != nil
        // "Apaga isso", with the cursor in a text, is about the text, and "esse item" may be a line of it. So may a name be, and "essa mensagem",
        // the one being written.
        if isBesideAText, thing.isUnnamed || thing.kind?.isAMessage == true { return nil }
        guard !screen.elements.contains(where: ItemButtonFinder.isDialog) else { return nil }

        let lists = ItemLists(screen, calling: chosenName)
        let found: (list: ItemLists.List, row: ScreenElement, mayBeAnother: Bool)
        if thing.name.isEmpty || thing.points {
            // What is chosen on the left holds what is listed on the right.
            guard let list = lists.lastWithAChoice, list.chosen.count == 1 else { return nil }
            // "Essa nota do mercado" is the one they point at, if it is about that: another one may have the very name.
            guard thing.name.isEmpty || lists.isUnknown(list.chosen[0]) || lists.calls(list.chosen[0], thing.name, inPart: !thing.isUnnamed) != nil else { return nil }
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
        messages = lists.messages(in: found.row)
        isNameHidden = lists.hidesTheName(of: found.row)
        isForGood = StepSurroundingsReader.isAmongDeletedItems(found.row, in: screen)
        (alike, count) = (lists.count(like: found.row), lists.count(named: nil))
        wasCut = screen.truncated
        isAlone = found.list.chosen.map(\.id) == [found.row.id]
        isWhereTheMenuActs = lists.isWhereTheMenuActs(found.list)
    }

    /// Whether the words may be about the line that holds `element`, by what they call it: "esse PDF" is not the note it is in.
    static func mayBeOf(_ request: String?, theLineWith element: ScreenElement, on screen: AccessibilitySnapshot) -> Bool {
        let lists = ItemLists(screen), line = lists.place(of: element)?.line ?? element
        return AskedDeletion.thing(in: request).map { lists.maySay($0, of: line) && !lists.isUnknown(line) } ?? true
    }

    /// The list that has to say how it calls what is chosen in it before anybody knows whether the words are about that one: the reading hides it.
    static func listToAsk(_ request: String?, on screen: AccessibilitySnapshot) -> ScreenElement? {
        ItemDeletion(request, on: screen).flatMap { $0.needsItsName ? $0.mark.list : nil }
    }

    var needsItsName: Bool { isNameHidden && name == nil }

    /// The same item on another reading, which numbers its elements anew, wherever it is by then. Nil when it is not there, and when it was the one
    /// chosen and is not any more: what takes the chosen one would take another.
    func again(on screen: AccessibilitySnapshot) -> ItemDeletion? {
        guard screen.app.pid == app.pid, !Self.isAsking(screen) else { return nil }
        let lists = ItemLists(screen)
        guard let (list, line) = lists.find(mark) else { return nil }
        var again = self
        (again.row, again.mark) = (line, lists.mark(of: line, in: list))
        again.messages = lists.messages(in: line)
        (again.alike, again.count) = (lists.count(like: line), lists.count(named: nil))
        again.wasCut = screen.truncated
        again.isAlone = list?.chosen.map(\.id) == [line.id]
        again.isBesideAText = FieldFinder.withTheFocus(on: screen) != nil
        again.isWhereTheMenuActs = list.map(lists.isWhereTheMenuActs) == true
        return isAlone && !again.isAlone ? nil : again
    }

    // MARK: - How

    /// What deletes it by `way`; nil when that is not offered on `screen`, or would take something else.
    func action(_ way: Way, on screen: AccessibilitySnapshot) -> Action? {
        switch way {
        case .own: return Self.ownAction(of: row, on: screen)
        // The menu takes whatever is chosen, where the focus is. The Explorer of Windows has none to press.
        case .menu: return !(system == .windows && KnownApplications.isExplorer(app.bundleID)) && isAlone && isWhereTheMenuActs ? .performElementAction(row.id, name: menuAction) : nil
        // The guard of the key says where it would land (`DeletingKeyGuard`). Outside the Mac it is Del: Backspace does nothing in a list, or goes back a folder.
        case .key:
            guard isAlone, DeletingKeyGuard.landing(for: row, in: screen, on: system) != nil else { return nil }
            return .press(KeyCombo(system == .mac ? .delete : .forwardDelete))
        }
    }

    /// The first way there is after `last`. What only acts on what is chosen starts by choosing it.
    func next(after last: Way? = nil, on screen: AccessibilitySnapshot) -> (way: Way, action: Action)? {
        for way in Way.allCases where way.rawValue > last?.rawValue ?? -1 {
            if let action = action(way, on: screen) { return (way, action) }
        }
        return nil
    }

    /// Chooses it in the list, which takes the focus too. Nil when it is already.
    var choosing: Action? { row.isSelected && isWhereTheMenuActs ? nil : .click(target: .element(row.id), button: .left, count: 1) }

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
        if ![.row, .cell].contains(row.role), !isNameHidden, let name, lists.shows(name, as: row) { return false }
        if isNameHidden { return lists.count(writtenAs: mark.written) < alike }
        return name == nil ? lists.count(named: nil) < count : lists.count(named: name) < alike
    }

    /// Whether the application itself asks something before it deletes: the answer is the person's.
    static func isAsking(_ screen: AccessibilitySnapshot) -> Bool { screen.elements.contains(where: ItemButtonFinder.isDialog) }

    /// The same item once it was chosen, on another reading, which numbers its elements anew. Nil while it is not.
    func chosen(on screen: AccessibilitySnapshot) -> ItemDeletion? {
        guard screen.app.pid == app.pid, let again = ItemDeletion(thing, on: screen, calling: isNameHidden ? name : nil, of: system), again.name == name, again.isAlone,
              again.choosing == nil else { return nil }
        return again
    }

    // MARK: - What is said

    /// `place`: where it stays now. The window may only show that place once something is in it.
    func doneMessage(place: String?, canUndo: Bool, isSpoken: Bool = false, preferredLanguages: [String] = Locale.preferredLanguages) -> String {
        SpokenMessages.itemDeleted(kind, name: name, messages: messages, place: place, canUndo: canUndo, isForGood: isForGood, isSpoken: isSpoken, preferredLanguages: preferredLanguages)
    }

    func failedMessage(isSpoken: Bool = false, preferredLanguages: [String] = Locale.preferredLanguages) -> String {
        SpokenMessages.itemNotDeleted(kind, name: isSpoken ? nil : name, preferredLanguages: preferredLanguages)
    }

    func askingMessage(preferredLanguages: [String] = Locale.preferredLanguages) -> String {
        SpokenMessages.itemAskedAboutByItsApplication(app, preferredLanguages: preferredLanguages)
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

    /// `focus`: what takes the key. `told`: what the list itself said is chosen in it. `name`: how it calls the one chosen, when the reading hides that.
    /// Nil when the step deletes no item of a list.
    init?(
        _ step: ActionStep, focus: ScreenElement?, told: StepSurroundings.SelectedItems?, name hiddenName: String? = nil, on screen: AccessibilitySnapshot?,
        of system: HostSystem = .current
    ) {
        guard let screen else { return nil }
        switch step.action {
        case let .performElementAction(id, name) where AskedDeletion.deletes(name) || name.hasPrefix(AskedDeletion.menuCommand):
            guard let element = screen.elements.first(where: { $0.id == id }) else { return nil }
            let lists = ItemLists(screen), (list, line) = lists.place(of: element) ?? (nil, element), isOwn = !name.hasPrefix(AskedDeletion.menuCommand)
            let mark = lists.mark(of: line, in: list), firstText = mark.isNameHidden ? hiddenName : nil
            (marks, ownAction) = ([mark], isOwn ? name : nil)
            proof = AskedDeletion.Item(texts: lists.proof(of: mark), list: isOwn && firstText == nil ? nil : list?.element, firstText: firstText, mayChange: lists.mayChange(mark))
        case let .press(combo) where DeletingKeyGuard.deletes(combo, on: screen, of: system):
            // In a page too: the key takes whatever is chosen there by then.
            guard let focus, !FieldFinder.isTextField(focus), case let lists = ItemLists(screen, inPages: true), let list = lists.list(with: focus) else { return nil }
            let chosen = list.chosen
            guard !chosen.isEmpty || told != nil else { return nil }
            (marks, ownAction) = (chosen.map { lists.mark(of: $0, in: list) }, nil)
            proof = AskedDeletion.Item(
                line: chosen.first, texts: marks.first.map(lists.proof) ?? [], list: list.element, count: told?.count ?? chosen.count,
                firstText: marks.first?.isNameHidden != false ? told?.firstName ?? hiddenName : nil, mayChange: marks.first.map(lists.mayChange) ?? 0)
        default: return nil
        }
    }

    /// Where they are on another reading: the same item, wherever it is by then or, for what takes whatever is chosen, the very same ones chosen.
    func place(on screen: AccessibilitySnapshot) -> Place {
        let lists = ItemLists(screen, inPages: true)
        if let ownAction { return lists.find(marks[0]).flatMap { lists.offers(ownAction, $0.line) }.map { .same($0) } ?? .gone }
        // Chosen out of sight: the list itself is asked right before.
        guard let first = marks.first else { return .same(nil) }
        guard let list = lists.list(like: first.list), lists.areChosen(marks, in: list) else { return .gone }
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
        var isNameHidden: Bool
        var isChosen: Bool
        var messages: Int?
        /// Nil for what is in no list.
        var list: ScreenElement?
        /// How many are in the list.
        var count: Int
        /// What is written in each one of its list that has the same name, in order, and which of them it is.
        var family: [[String]]
        var place: Int
        /// All of it, with the marks of what the reading hides: it tells whether a line left, and never which one this is.
        var written: [String]
    }

    /// The texts of an item that are looked at once more right before it goes: the first ones.
    private static let maximumTexts = 5

    let lists: [List]
    private let all: [List]
    private let tree: ScreenTree
    private let screen: AccessibilitySnapshot
    private let texts: [ElementID: [Written]]
    /// The ones whose name the reading hides, with all that is written in each, and how the list calls the one chosen.
    private let hidden: [ElementID: [String]]
    private var told: [ElementID: String] = [:]

    /// `chosenName`: how the list calls the one chosen in it, when the reading hides that. `inPages`: the lists of a page too, for what is about to be
    /// deleted there.
    init(_ screen: AccessibilitySnapshot, calling chosenName: String? = nil, inPages: Bool = false) {
        let tree = ScreenTree(screen)
        var all: [List] = [], texts: [ElementID: [Written]] = [:], hidden: [ElementID: [String]] = [:]
        // Icons in groups are in a list each. The ones of a group with none chosen are what the chosen one is, whatever that is made of.
        let icons = screen.elements.filter { icon in
            icon.isSelected && ![.row, .cell, .button, .list].contains(icon.role) && tree.holders(of: icon).contains { $0.role == .list }
        }
        for list in screen.elements where list.role == .list && (inPages || tree.page(of: list) == nil) {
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
            } else if items.isEmpty {
                items = inside.filter { element in icons.contains { $0.role == element.role && $0.rawRole == element.rawRole } }.filter(isItem)
            }
            guard !items.isEmpty else { continue }
            for item in items {
                let said = Self.texts(of: item, tree)
                texts[item.id] = said.texts
                if let written = said.hidden { hidden[item.id] = written }
            }
            all.append(List(element: list, items: items))
        }
        let window = screen.elements.first { $0.rawRole == "AXWindow" }?.frame
        lists = all.filter { list in
            guard let window, let frame = list.element.frame, frame.maxX <= window.center.x else { return true }
            // A narrow list on the left whose lines say a name and, at most, how many there are.
            return !list.items.allSatisfy { texts[$0.id]?.dropFirst().allSatisfy { $0.text.allSatisfy { $0.isNumber || $0.isPunctuation } } != false }
        }
        (self.all, self.tree, self.screen, self.texts, self.hidden) = (all, tree, screen, texts, hidden)
        if let chosenName, let chosen = lastWithAChoice?.chosen, chosen.count == 1, hidden[chosen[0].id] != nil { told[chosen[0].id] = chosenName }
    }

    func name(of item: ScreenElement) -> String? { hidden[item.id] == nil ? texts[item.id]?.first?.text : told[item.id] }
    func hidesTheName(of item: ScreenElement) -> Bool { hidden[item.id] != nil }
    /// The reading hides its name, and nobody asked for it.
    func isUnknown(_ item: ScreenElement) -> Bool { hidden[item.id] != nil && told[item.id] == nil }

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
    /// conversation. Zero when it opens and says no number. Nil for one message, where nothing says it, and where no line is a message.
    func messages(in line: ScreenElement) -> Int? {
        guard AskedDeletion.Kind.listed(by: screen.app)?.isAMessage == true else { return nil }
        let inside = tree.inside(line)
        if let said = inside.lazy.flatMap({ [$0.label, $0.title, $0.value, $0.help] }).compactMap({ $0 }).compactMap(AskedDeletion.messages(saidBy:)).first { return said }
        func number(_ element: ScreenElement) -> Int? {
            [element.label, element.title, element.value].compactMap { $0.flatMap { Int($0.trimmingCharacters(in: .whitespaces)) } }.first { $0 > 1 }
        }
        guard inside.contains(where: { $0.rawRole == "AXDisclosureTriangle" }) else { return inside.lazy.filter { $0.role == .button }.compactMap(number).first }
        return inside.lazy.filter { $0.role == .staticText || $0.role == .button || $0.rawRole == "AXDisclosureTriangle" }.compactMap(number).first ?? 0
    }

    private var focus: ScreenElement? { screen.elements.first { $0.id == screen.focusedElement } ?? screen.elements.first(where: \.isFocused) }

    /// Whether the focus is on `list`, or on something in it.
    func hasTheFocus(_ list: List) -> Bool {
        guard let focus else { return false }
        return ([focus] + tree.holders(of: focus)).contains { $0.id == list.element.id }
    }

    /// Whether a command of the menu would be about what is chosen in `list`: the folder in the column before is chosen too, and "Mover para o Lixo"
    /// takes the file, where the focus is. With the cursor in a text of no list, what is chosen is what is open there.
    func isWhereTheMenuActs(_ list: List) -> Bool {
        guard let focus else { return false }
        return hasTheFocus(list) || FieldFinder.isTextField(focus) && !tree.holders(of: focus).contains { $0.role == .list }
    }

    /// What `line` says of where it is, when that is where deleted things stay: the results of a search are of every place. Not its name.
    func saysItIsDeleted(_ line: ScreenElement) -> Bool {
        (texts[line.id] ?? []).dropFirst(hidden[line.id] == nil ? 1 : 0).contains { AskedDeletion.isWhereDeletedThingsStay($0.text) }
    }

    /// The nearest list that is `element`, or holds it.
    func list(with element: ScreenElement) -> List? {
        ([element] + tree.holders(of: element)).lazy.compactMap { holder in all.first { $0.element.id == holder.id } }.first ?? whole(element)
    }

    /// `element` with what is in the lists inside it: icons are in a list for each group, and the one around them all has the focus and says which are
    /// chosen. Nil when it holds none.
    private func whole(_ element: ScreenElement) -> List? {
        guard element.role == .list else { return nil }
        let items = all.filter { list in tree.holders(of: list.element).contains { $0.id == element.id } }.flatMap(\.items)
        return items.isEmpty ? nil : List(element: element, items: items)
    }

    /// The line that a step on `element` is about: the one that holds it or, when it is the list, the one chosen in it.
    func line(for element: ScreenElement) -> ScreenElement? {
        place(of: element)?.line ?? all.first { $0.element.id == element.id }.flatMap { $0.chosen.count == 1 ? $0.chosen[0] : nil }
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
        // The list hides the endings, and the person said the whole name: "teste-apagar-um.txt". Only an ending of a file is one: "relatório final"
        // is not the file called "Relatório".
        if name.count > 1, let last = name.last, Self.fileEndings.contains(last), Self.ending(of: own) == nil,
           Self.calls(own).contains(Array(name.dropLast())) { return true }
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
    /// The same for one whose name is hidden: the ones that are written alike, as long as the name is.
    func count(writtenAs written: [String]) -> Int { lists.reduce(0) { sum, list in sum + list.items.filter { hidden[$0.id] == written }.count } }
    func count(like item: ScreenElement) -> Int { hidden[item.id].map(count(writtenAs:)) ?? count(named: name(of: item)) }

    /// Whether something made as `icon` is, and called `name`, is in a list, chosen or not.
    func shows(_ name: String, as icon: ScreenElement) -> Bool {
        screen.elements.contains { element in
            element.role == icon.role && element.rawRole == icon.rawRole && tree.holders(of: element).contains { $0.role == .list }
                && Self.texts(of: element, tree).texts.first?.text == name
        }
    }

    // MARK: - The same one, on another reading

    func mark(of item: ScreenElement, in list: List?) -> Mark {
        let own = texts[item.id] ?? Self.texts(of: item, tree).texts, mine = own.map(\.text)
        let family = list?.items.filter { $0.id == item.id || hidden[$0.id] == nil && texts[$0.id]?.first?.text == mine.first } ?? [item]
        return Mark(
            element: item, texts: own, isNameHidden: hidesTheName(of: item), isChosen: item.isSelected, messages: messages(in: item), list: list?.element,
            count: list?.items.count ?? 0, family: family.map { $0.id == item.id ? mine : said($0) }, place: family.firstIndex { $0.id == item.id } ?? 0, written: hidden[item.id] ?? mine)
    }

    private func said(_ line: ScreenElement) -> [String] { (texts[line.id] ?? []).map(\.text) }

    /// Where the item of `mark` is now, in its own list when that is still there. The line that still says all that it did is the item, whichever is
    /// chosen by then. With none, it is the one that went on from it, after the others that were beside it are left out. Nil when nobody can tell.
    func find(_ mark: Mark) -> (list: List?, line: ScreenElement)? {
        guard mark.list != nil else {
            guard let live = DeletingKeyGuard.same(mark.element, in: screen), goesOn(mark.texts.map(\.text), Self.texts(of: live, tree).texts.map(\.text)) else { return nil }
            return (nil, live)
        }
        let places = list(like: mark.list).map { [$0] } ?? all
        // Which file it is only its list knows, and it is asked right before (`AskedDeletion.Item.firstText`).
        if mark.isNameHidden {
            guard mark.isChosen, places.count == 1, places[0].chosen.count == 1, hidden[places[0].chosen[0].id] != nil else { return nil }
            return (places[0], places[0].chosen[0])
        }
        let lines = places.flatMap { list in list.items.map { (list: list, line: $0, said: said($0)) } }
        guard let name = mark.texts.first?.text else {
            let same = DeletingKeyGuard.same(mark.element, in: screen)?.id
            return lines.first { $0.line.id == same && $0.said.isEmpty && $0.list.items.count == mark.count }.map { ($0.list, $0.line) }
        }
        let mine = mark.family[mark.place]
        var now = lines.filter { $0.said.first == name && hidden[$0.line.id] == nil }
        /// The one of the same turn among as many as there were. Of more, the one chosen; of fewer, it may be the one that left.
        func one(of found: [(list: List, line: ScreenElement, said: [String])], before: [Int]) -> (list: List?, line: ScreenElement)? {
            let chosen = found.filter(\.line.isSelected)
            let one = found.count == before.count ? before.firstIndex(of: mark.place).map { found[$0] } : found.count > before.count && mark.isChosen && chosen.count == 1 ? chosen[0] : nil
            return one.flatMap { messages(in: $0.line) == mark.messages ? ($0.list, $0.line) : nil }
        }
        let same = now.filter { $0.said == mine }
        guard same.isEmpty else { return one(of: same, before: mark.family.indices.filter { mark.family[$0] == mine }) }
        var before = [mark.place]
        for index in mark.family.indices where index != mark.place {
            if let there = now.firstIndex(where: { $0.said == mark.family[index] }) { now.remove(at: there) } else if goesOn(mine, mark.family[index]) { before.append(index) }
        }
        return one(of: now.filter { goesOn(mine, $0.said) }, before: before.sorted())
    }

    /// Whether the ones chosen in `list` are the very ones of `marks`.
    func areChosen(_ marks: [Mark], in list: List) -> Bool {
        let chosen = list.chosen
        guard chosen.count == marks.count else { return false }
        return zip(marks, chosen).allSatisfy { mark, line in
            // Of several the list names only the first.
            mark.isNameHidden ? hidden[line.id] != nil && (marks.count == 1 || hidden[line.id] == mark.written) : find(mark)?.line.id == line.id
        }
    }

    /// The list that was `list`: the one that looks like it, or that has the focus once the window was moved.
    func list(like list: ScreenElement?) -> List? {
        guard let list else { return nil }
        if let same = DeletingKeyGuard.same(list, in: screen) { return all.first { $0.element.id == same.id } ?? whole(same) }
        return all.first(where: hasTheFocus)
    }

    /// Whether a line that said `before` may say `now` and be the same item. Several e-mails are of one person: only the date of one changes, and a mark
    /// of it ("não lida") comes or goes while its subject and its beginning stay. What else the Mac's own applications list is told by its name, which a
    /// note keeps while its time and its beginning go on changing. Anywhere else half of the rest has to be the same.
    private func goesOn(_ before: [String], _ now: [String]) -> Bool {
        guard before.first == now.first else { return false }
        let old = before.dropFirst(), new = now.dropFirst(), kept = old.filter(new.contains)
        switch AskedDeletion.lineIsTold(in: screen.app) {
        case .byItsName: return true
        case .byMostOfIt: return kept.count * 2 >= old.count
        case .byAllButItsDate:
            let gone = old.filter { !new.contains($0) }, came = new.filter { !old.contains($0) }
            let steady = kept.filter { !AskedDeletion.saysOnlyWhen($0) }.count, others = (gone + came).filter { !AskedDeletion.saysOnlyWhen($0) }.count
            return gone.isEmpty && came.isEmpty || steady > 0 && gone.count < 3 && came.count < 3 && others <= (steady > 1 ? 1 : 0)
        }
    }

    /// The texts that have to be there still right before the item goes. The date of a message is not one, unless nothing else tells it.
    func proof(of mark: Mark) -> [ScreenElement] {
        var texts = mark.texts
        if AskedDeletion.lineIsTold(in: screen.app) == .byAllButItsDate {
            let steady = texts.enumerated().filter { $0.offset == 0 || !AskedDeletion.saysOnlyWhen($0.element.text) }.map(\.element)
            if steady.count > 1 { texts = steady }
        }
        return texts.prefix(Self.maximumTexts).map(\.holder)
    }

    /// How many of them, after the name, may say something else by then: the time of a note goes on changing. None of a message.
    func mayChange(_ mark: Mark) -> Int { AskedDeletion.lineIsTold(in: screen.app) == .byAllButItsDate ? 0 : max(0, min(mark.texts.count, Self.maximumTexts) - 1) / 2 }

    /// The part of `line` that offers the action called `name`.
    func offers(_ name: String, _ line: ScreenElement) -> ScreenElement? { ([line] + tree.inside(line)).first { $0.actions.contains(name) } }

    /// A file is called with or without its ending.
    private static func calls(_ name: String) -> [[String]] {
        [name, ending(of: name).map { String(name[..<$0.lowerBound]) }].compactMap { $0.map(AskedDeletion.telling) }.filter { !$0.isEmpty }
    }

    private static func ending(of name: String) -> Range<String.Index>? {
        name.range(of: #"\.[A-Za-z0-9]{1,5}$"#, options: .regularExpression)
    }

    private static let fileEndings: Set<String> = [
        "txt", "md", "rtf", "pdf", "doc", "docx", "odt", "xls", "xlsx", "csv", "ods", "ppt", "pptx", "odp", "jpg", "jpeg", "png", "gif", "heic", "webp", "svg",
        "mp3", "m4a", "wav", "mp4", "mov", "avi", "mkv", "zip", "rar", "exe", "msi", "html", "json", "xml",
    ]

    /// What is written in `item` in the order it is read, its name first. A field that comes first has the name, whatever the line is called after what is
    /// beside it: the one of a file is there, and its date is no name. `hidden`: all of it, when the reading hides that name.
    private static func texts(of item: ScreenElement, _ tree: ScreenTree) -> (texts: [Written], hidden: [String]?) {
        let inner = tree.inside(item).filter { ($0.role == .staticText || FieldFinder.isTextField($0)) && $0.subrole != "AXSecureTextField" }.compactMap { text in
            (FieldFinder.isTextField(text) ? text.value : ConfirmationQuestion.name(of: text)).map { Written(text: $0, holder: text) }
        }
        let read = ListRowName.ordered(inner.map { .init(text: $0.text, frame: $0.holder.frame) }).compactMap { shown in
            inner.first { $0.text == shown.text && $0.holder.frame == shown.frame }
        }.filter { $0.text.contains { !$0.isWhitespace } && $0.text != "<hidden len=0>" }
        // What is hidden says nothing: another one of that length would say the same.
        let shown = read.filter { StepSurroundingsReader.isReadable($0.text) }
        if let first = read.first, FieldFinder.isTextField(first.holder) { return (shown, StepSurroundingsReader.isReadable(first.text) ? nil : read.map(\.text)) }
        guard let own = ConfirmationQuestion.name(of: item), !own.allSatisfy(\.isWhitespace) else { return (shown, nil) }
        return ([Written(text: own, holder: item)] + shown.filter { $0.text != own }, nil)
    }
}

extension TurnRouterEngine {
    /// The first step of "apaga essa nota" when the screen settles which one; nil when it does not: the model reads it. `chosenName`: how the list calls
    /// the one chosen in it, when the reading hides that; `knowsItsName`: it was asked already, and one that nobody could name is not settled here.
    func itemDeletionStep(
        _ transcript: Transcript, on snapshot: AccessibilitySnapshot?, calling chosenName: String? = nil, knowsItsName: Bool = false, generation: UInt64?
    ) -> ActionStep? {
        guard let snapshot, let deletion = ItemDeletion(
            transcript.text, on: snapshot, calling: chosenName, of: plannerPromptBuilder.configuration.system), !knowsItsName || !deletion.needsItsName,
              let action = deletion.next(on: snapshot)?.action ?? deletion.choosing else { return nil }
        var step = ActionStep(
            id: UUID(), action: action, rationale: ItemDeletion.rationale, origin: .fastPath,
            provenance: Self.provenance(for: action, snapshot: snapshot, snapshotGeneration: generation))
        // Choosing it is no harm: the doubt is about what comes after.
        if case .click = action {} else { step.mayBeAnotherItem = deletion.mayBeAnother }
        return step
    }
}
