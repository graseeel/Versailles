import Foundation
import VersaillesCore
import VersaillesPlatform

/// What is asked of one element right before or after acting on it, which the reading of the screen does not say.
extension LinuxAccessibilityReader {
    /// Where to ask `approved` more. Nil when it is no longer the element approved.
    private func stillThere(_ approved: ScreenElement) async -> (object: Accessible, state: ShellState)? {
        guard let object = Accessible(approved.id), let state = try? await shell.state(),
              let live = await element(object, id: approved.id, parent: approved.parent, in: state),
              ElementIdentity.mismatch(approved: approved, live: live, approvedValueIsRedacted: true) == nil else { return nil }
        return (object, state)
    }

    // MARK: Text

    private func fieldText(of element: ScreenElement) async -> FieldText? {
        guard !WrittenFieldReading.isSecure(rawRole: element.rawRole, subrole: element.subrole), let object = Accessible(element.id),
              await bus.role(of: object) != AccessibleKind.passwordText, let field = await bus.fieldText(of: object),
              !WrittenFieldReading.isMasked(field.whole) else { return nil }
        return field
    }

    public func place(_ placement: TextPlacement, in element: ScreenElement) async throws -> TextSelection? {
        _ = try await shell.state()
        guard let field = await fieldText(of: element) else { return nil }
        let selected = await bus.selection(in: field)
        let place = placement.selection(in: field.whole, selected: selected)
        // The beginning and the end of what shows are not the ones of the text.
        guard field.isWhole || selected != nil && place.foundText && ![.atTop, .cursor(place.range.lowerBound)].contains(placement) else { return nil }
        switch placement {
        // The cursor is already there.
        case .beside: return selected == nil ? nil : place
        // Nothing is to be typed, so nothing moves.
        case .instead where !place.foundText: return place
        default: break
        }
        let isThere = selected == place.range ? true : await bus.select(place.range, in: field)
        // With nothing to be typed there, the next key of the person must not take the place of something else.
        if !isThere, let selected { _ = await bus.select(selected, in: field) }
        if case .unlessThere = placement, place.foundText { return place }
        return isThere ? place : nil
    }

    public func selectedRange(in element: ScreenElement, holding value: String) async -> Range<Int>? {
        guard let field = await fieldText(of: element), let range = await bus.selection(in: field) else { return nil }
        guard !range.isEmpty else { return range.lowerBound <= value.utf16.count ? range : nil }
        return TextSelection(range: range, before: "", foundText: true).isWhat(Self.words(range, of: field), selectedIn: value) ? range : nil
    }

    private static func words(_ range: Range<Int>, of field: FieldText) -> String {
        String(decoding: Array(field.whole.utf16)[range], as: UTF16.self)
    }

    public func selection(in approved: ScreenElement) async -> ElementSelection? {
        guard let (object, state) = await stillThere(approved) else { return nil }
        switch approved.role {
        case .textField, .textArea, .comboBox:
            guard let field = await fieldText(of: approved), let range = await bus.selection(in: field) else { return nil }
            // Only its beginning is ever shown.
            return .text(String(Self.words(range, of: field).prefix(1_000)))
        case .list:
            guard let (count, first) = await bus.selectedItems(of: object) else { return nil }
            let inside = await first.asyncFlatMap { first in
                await self.bus.tree(from: first, maxElements: ListRowName.maximumDescendants, maxDepth: 12, includeOffscreen: true, isEnlarged: state.isEnlarged)
            }
            let texts = (inside?.nodes ?? []).filter { !$0.isSecret }.compactMap { node in
                [node.text, node.name].compactMap { $0 }.first { !$0.isEmpty }.map { ListRowName.Text(text: $0, frame: node.extents) }
            }
            return .items(count, first: ListRowName.name(from: texts))
        default: return nil
        }
    }

    public func textFields(around approved: ScreenElement) async -> [ScreenElement]? {
        guard let (object, _) = await stillThere(approved) else { return nil }
        let whole: Accessible? = if let page = await bus.page(around: object)?.object { page } else { await bus.root(of: object) }
        guard let whole, let nodes = await bus.textFields(in: whole) else { return nil }
        // Where they are is not asked, only what is in them.
        return nodes.map { $0.element(kind: .of(role: $0.role, states: $0.states), frame: $0.extents, parent: nil, app: approved.app) }
            .filter { [.textField, .textArea, .comboBox].contains($0.role) }
    }

    // MARK: Around it

    public func surroundings(of approved: ScreenElement) async -> AccessibilitySnapshot? {
        guard let app = approved.app, let (object, state) = await stillThere(approved), let home = await window(of: object, in: state) else { return nil }
        let scale = state.isEnlarged ? await bus.page(around: object)?.scale ?? 1 : 1
        var walk = NeighborhoodWalk(control: object, bus: bus) { node, parentRole, isRoot in
            node.element(kind: .of(role: node.role, states: node.states, isRoot: isRoot, parentRole: parentRole),
                         frame: node.extents.map { home.layout.onScreen($0.divided(by: scale)) }, parent: nil, app: app)
        }
        return await walk.read(as: approved.id).map { AccessibilitySnapshot(app: app, windowTitle: nil, elements: $0, capturedAt: Date()) }
    }

    public func isAnotherControl(at point: Point, inside element: ScreenElement) async -> Bool {
        guard let holder = Accessible(element.id), let hit = try? await self.element(at: point), var current = Accessible(hit.id) else { return true }
        for _ in 0..<80 {
            if current == holder { return false }
            guard let role = await bus.role(of: current), !AccessibleKind.of(role: role).role.isControl,
                  let parent = await bus.parent(of: current) else { return true }
            current = parent
        }
        return true
    }

    public func address(of approved: ScreenElement) async -> URL? {
        guard let (object, _) = await stillThere(approved) else { return nil }
        return await bus.link(of: object).flatMap(URL.init(string:))
    }

    // MARK: Whether it changed

    public func signs(of elements: [ElementID]) async -> (@Sendable () async -> [ElementSigns?])? {
        let objects = elements.map { Accessible($0) }
        guard objects.contains(where: { $0 != nil }) else { return nil }
        return { [bus] in await bus.together(objects) { object in await object.asyncFlatMap { await bus.signs(of: $0) } } }
    }
}

extension AccessibilityBus {
    /// The address of a link.
    func link(of object: Accessible) async -> String? {
        let text = try? await ask(object, Interface.link, "GetURI", [.int(0)])[0]?.text
        return text?.isEmpty == false ? text : nil
    }

    /// How many are selected in a list, the ones out of sight too, and one of them. Nil when it does not say.
    func selectedItems(of list: Accessible) async -> (count: Int, first: Accessible?)? {
        guard let count = await property(list, Interface.selection, "NSelectedChildren")?.number, count >= 0 else { return nil }
        return (Int(count), count > 0 ? Accessible(try? await ask(list, Interface.selection, "GetSelectedChild", [.int(0)])[0]) : nil)
    }

    /// What an element says of itself, to be compared later. Nil when it does not answer, which says nothing.
    func signs(of object: Accessible) async -> ElementSigns? {
        let states: AccessibleStates
        do {
            states = AccessibleStates(try await ask(object, Interface.accessible, "GetState")[0])
        } catch let VersaillesError.system(_, code) {
            // The bus and the programs have these numbers for what is not there: the program, the object, what it answered to.
            return [2, 3, 19, 41].contains(code) ? ElementSigns(isGone: true) : nil
        } catch { return nil }
        guard !states.contains(.defunct) else { return ElementSigns(isGone: true) }
        guard let role = await role(of: object) else { return nil }
        let kind = AccessibleKind.of(role: role, states: states), isPage = role == AccessibleKind.webDocument
        async let name = name(of: object)
        async let address = isPage ? address(of: object).flatMap(URL.init(string:)) : nil
        // Only of a switch or a bar: a text, which may be what someone typed, is not looked at.
        async let number = AccessibleKind.withRange.contains(role) ? range(of: object)?[0] : nil
        let isToggle = [.checkbox, .radio].contains(kind.role) || role == 62
        let state = isToggle ? (states.contains(.checked) || states.contains(.pressed) ? 1 : 0) : await number
        let words = await name
        return ElementSigns(address: await address.map(PageAddress.fingerprint(of:)), isLoaded: isPage ? !states.contains(.busy) : nil,
                            isSelected: states.contains(.selected), state: state, name: words.isEmpty ? nil : words.hashValue)
    }

    /// Every element that takes text, whatever its role: a rule on the states, where the second number has the ones from 32 on.
    private static let editables: [BusArgument] = [
        .written(type: "(aiia{ss}iaiiasib)", "([\(1 << AccessibleState.editable.rawValue), 0], 1, {}, 1, [0, 0, 0, 0], 1, [], 1, false)"),
        .unsigned(1), .int(0), .flag(true),
    ]
    /// More than any window has.
    private static let mostFields = 100

    /// Every text field in a page or a window, in sight or not. All or nothing: what did not answer may be the one with a text.
    func textFields(in whole: Accessible) async -> [AccessibleNode]? {
        // As in `secrets(in:)`: only the browsers look for them by themselves.
        if ["Gecko", "Chromium"].contains(await toolkit(of: whole)) {
            guard let answer = try? await ask(whole, Interface.collection, "GetMatches", Self.editables, timeout: .seconds(2)) else { return nil }
            let objects = (answer[0]?.list ?? []).compactMap(Accessible.init)
            // What is inside an editor is editable too: only the outermost is the field.
            let among = Set(objects)
            let outer = await together(objects) { object in await self.parent(of: object).map(among.contains) == true ? nil : object }.compactMap { $0 }
            guard outer.count < Self.mostFields else { return nil }
            let nodes = await together(outer) { await self.node($0) }.compactMap { $0 }
            return nodes.count == outer.count ? nodes : nil
        }
        // LibreOffice has thousands of commands in the menus that are closed: not worth the wait.
        let reading = Task { await tree(from: whole, maxElements: 2_000, maxDepth: 80, includeOffscreen: true, isEnlarged: false) }
        let limit = Task { try await Task.sleep(for: .milliseconds(500)); reading.cancel() }
        defer { limit.cancel() }
        let tree = await reading.value
        return tree.truncated || tree.nodes.isEmpty || reading.isCancelled ? nil : tree.nodes
    }
}

/// Reads what stands around one control, however long the rest of the screen is: its dialog; without one, the smallest group with a
/// field and a button, and what is beside the control in the groups that hold it. The same walk as on the Mac.
///
/// It serves a decision about that control when the reading of the screen was cut, so the answer is whole or it is none.
struct NeighborhoodWalk {
    /// The longest it may take, and the elements it may read: a form or a dialog has far fewer.
    private static let limit = Duration.milliseconds(300), maximumNodes = 600

    private struct Entry {
        var element: ScreenElement
        var role: Int
        var children: [Accessible] = []
    }

    private let control: Accessible, bus: AccessibilityBus
    private let describe: (_ node: AccessibleNode, _ parentRole: Int?, _ isRoot: Bool) -> ScreenElement
    private let deadline = ContinuousClock.now.advanced(by: Self.limit)
    private var entries: [Accessible: Entry] = [:]
    /// The control and what holds it, from the inside out.
    private var chain: [Accessible] = []
    /// What kinds of controls were found beside it.
    private var found: Set<ElementRole> = []

    init(control: Accessible, bus: AccessibilityBus, describe: @escaping (AccessibleNode, Int?, Bool) -> ScreenElement) {
        (self.control, self.bus, self.describe) = (control, bus, describe)
    }

    /// The elements in the order of the tree, the window first; `control` keeps the id it was approved with. Nil when the time or the
    /// nodes ran out, or something did not answer.
    mutating func read(as approved: ElementID) async -> [ScreenElement]? {
        guard await climb(), await readAround() else { return nil }
        return numbered(approved)
    }

    private mutating func climb() async -> Bool {
        var next: Accessible? = control, objects: [Accessible] = []
        while let object = next {
            guard objects.count < 80 else { return false }
            objects.append(object)
            next = await bus.parent(of: object)
        }
        // The last one is the program, not a window.
        chain = objects.dropLast()
        let nodes = await bus.together(chain) { [bus] in await bus.node($0) }.compactMap { $0 }
        guard nodes.count == chain.count, .now < deadline else { return false }
        for (index, node) in nodes.enumerated() {
            let parentRole = index + 1 < nodes.count ? nodes[index + 1].role : nil
            entries[node.object] = Entry(element: describe(node, parentRole, parentRole == nil), role: node.role, children: index > 0 ? [chain[index - 1]] : [])
        }
        return chain.count > 1
    }

    private mutating func readAround() async -> Bool {
        let holders = chain.dropFirst().compactMap { entries[$0]?.element }
        let dialog = holders.firstIndex { $0.subrole.map(["AXDialog", "AXApplicationDialog"].contains) == true }
        let page = holders.firstIndex { $0.rawRole == "AXWebArea" || [.window, .scrollArea].contains($0.role) } ?? holders.count - 1
        let window = holders.last?.frame?.size.height ?? .infinity
        let other: Set<ElementRole> = entries[control].map { Self.writing.contains($0.element.role) } == true ? [.button] : Self.writing
        var hasForm = false
        for level in 0 ... (dialog ?? page) {
            let holder = chain[level + 1], branch = chain[level]
            let children = await bus.children(of: holder)
            guard !children.isEmpty else { return false }
            entries[holder]?.children = children.contains(branch) ? children : children + [branch]
            // One taller than the window is the page by another name: only what is beside the control is of its form.
            let isShort = level < page && holders[level].frame.map { $0.size.height <= window } ?? true
            guard await read(children.filter { $0 != branch }, in: holder, whole: dialog != nil || !hasForm && isShort) else { return false }
            hasForm = hasForm || !found.isDisjoint(with: other)
            if dialog == nil, hasForm, level + 1 >= ComposerNeighborhood.groupLevels { break }
        }
        return true
    }

    /// Reads `objects` and what is inside them: everything when `whole`, else only inside what is beside the control.
    private mutating func read(_ objects: [Accessible], in holder: Accessible, whole: Bool) async -> Bool {
        var level = objects.map { (object: $0, parent: holder, isInAFrame: false) }
        while !level.isEmpty {
            level.removeAll { entries[$0.object] != nil }
            guard entries.count + level.count <= Self.maximumNodes, .now < deadline else { return false }
            let answers = await bus.together(level) { [bus] item in (await bus.node(item.object), await bus.children(of: item.object)) }
            var next: [(object: Accessible, parent: Accessible, isInAFrame: Bool)] = []
            for (item, (node, children)) in zip(level, answers) {
                // What left the screen while it was read is not missing.
                guard let node else {
                    if await bus.signs(of: item.object)?.isGone == true { continue }
                    return false
                }
                let element = describe(node, entries[item.parent]?.role, false)
                found.insert(element.role)
                entries[item.object] = Entry(element: element, role: node.role)
                // A page inside the page is read until the end: with nothing in it, it counts as not read.
                guard enters(element, whole: whole, isInAFrame: item.isInAFrame) else { continue }
                entries[item.object]?.children = children
                next += children.map { ($0, item.object, item.isInAFrame || element.rawRole == "AXWebArea") }
            }
            level = next
        }
        return true
    }

    private func enters(_ element: ScreenElement, whole: Bool, isInAFrame: Bool) -> Bool {
        // What is inside a text box is what the person wrote.
        if [.textField, .textArea].contains(element.role) { return false }
        guard !isInAFrame, let frame = element.frame, let mine = entries[control]?.element.frame,
              ComposerNeighborhood.gap(frame, mine) > ComposerNeighborhood.groupGap else { return true }
        // Far from the control, a row or a cell says nothing of it.
        return whole && ![.row, .cell].contains(element.role)
    }

    private func numbered(_ approved: ElementID) -> [ScreenElement] {
        var result: [ScreenElement] = [], placed: Set<Accessible> = []
        var stack: [(object: Accessible, parent: ElementID?, depth: Int)] = chain.suffix(1).map { ($0, nil, 0) }
        while let (object, parent, depth) = stack.popLast() {
            guard let entry = entries[object], placed.insert(object).inserted else { continue }
            var element = entry.element
            element.id = object == control ? approved : object.id
            (element.parent, element.depth) = (parent, depth)
            // Out of sight it says nothing, as in the reading of the screen; what is inside it may be in sight.
            let isShown = chain.contains(object) || element.frame.map { $0.size.width > 0 && $0.size.height > 0 } == true
            if isShown { result.append(element) }
            for child in entry.children.reversed() { stack.append((child, isShown ? element.id : parent, depth + 1)) }
        }
        return result
    }

    private static let writing: Set<ElementRole> = [.textField, .textArea, .comboBox]
}
