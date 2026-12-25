import Foundation
import VersaillesCore
import VersaillesPlatform

/// Talks to the programs through their accessibility bus (AT-SPI), as a screen reader does. Asks for many objects at once:
/// one by one, a web page would take seconds.
final class AccessibilityBus: Sendable {
    enum Interface {
        static let accessible = "org.a11y.atspi.Accessible", component = "org.a11y.atspi.Component", text = "org.a11y.atspi.Text"
        static let editable = "org.a11y.atspi.EditableText", action = "org.a11y.atspi.Action", value = "org.a11y.atspi.Value"
        static let selection = "org.a11y.atspi.Selection", collection = "org.a11y.atspi.Collection"
        static let table = "org.a11y.atspi.Table", registry = "org.a11y.atspi.Registry"
        static let document = "org.a11y.atspi.Document", link = "org.a11y.atspi.Hyperlink"
    }

    /// The coordinates of the object's own window: on Wayland no program knows where its window is on the screen.
    private static let ofWindow = BusArgument.unsigned(1)
    /// So that a long page does not fill the queue of the bus.
    private static let atOnce = 300

    private actor Connection {
        private var opening: Task<SessionBus, Error>?
        /// Windows that had nothing inside even after they were asked for it.
        var empty: Set<Accessible> = []
        func leave(_ window: Accessible) { empty.insert(window) }
        /// The names on the bus whose process is known.
        var processes: [String: Int32] = [:]

        func bus() async throws -> SessionBus {
            if let opening { return try await opening.value }
            let task = Task {
                // Programs only fill their trees once somebody says that they are read.
                _ = try? await SessionBus.session.call("org.a11y.Bus", "/org/a11y/bus", "org.freedesktop.DBus.Properties", "Set",
                    [.text("org.a11y.Status"), .text("IsEnabled"), .boxed(.flag(true))])
                let answer = try await SessionBus.session.call("org.a11y.Bus", "/org/a11y/bus", "org.a11y.Bus", "GetAddress", timeout: .seconds(5))
                let bus = SessionBus(address: answer[0]?.text ?? "")
                guard bus.isOpen else { throw VersaillesError.system(operation: "accessibility.bus", code: 0) }
                return bus
            }
            opening = task
            do { return try await task.value } catch { opening = nil; throw error }
        }

        private var listeners = 0, isListening = false
        private var last: Task<Void, Never>?

        /// Tells the programs that somebody listens, with the first who does, and that nobody does after the last: the
        /// registry forgets a whole program at once, not one of its listeners.
        func listen(_ change: Int, _ tell: @escaping @Sendable (_ isListening: Bool) async -> Void) async {
            listeners += change
            let before = last
            let turn = Task {
                await before?.value
                let wanted = listeners > 0
                guard wanted != isListening else { return }
                isListening = wanted
                await tell(wanted)
            }
            last = turn
            await turn.value
        }

        func process(of name: String, on bus: SessionBus) async -> Int32? {
            if let known = processes[name] { return known }
            guard let pid = try? await bus.process(of: name) else { return nil }
            processes[name] = pid
            return pid
        }
    }

    /// One for the whole program: each has a connection of its own to the bus, and knows which windows are awake.
    static let shared = AccessibilityBus()
    private init() {}

    private let connection = Connection()

    // MARK: One question

    func ask(_ object: Accessible, _ interface: String, _ method: String, _ arguments: [BusArgument] = [],
                     timeout: Duration = .seconds(1)) async throws -> BusValue {
        try await connection.bus().call(object.program, object.path, interface, method, arguments, timeout: timeout)
    }

    func property(_ object: Accessible, _ interface: String, _ name: String) async -> BusValue? {
        try? await ask(object, "org.freedesktop.DBus.Properties", "Get", [.text(interface), .text(name)])[0]
    }

    func role(of object: Accessible) async -> Int? {
        try? await ask(object, Interface.accessible, "GetRole")[0]?.number.map { Int($0) }
    }

    /// Nil when the object is not there any more.
    func states(of object: Accessible) async -> AccessibleStates? {
        guard let answer = try? await ask(object, Interface.accessible, "GetState")[0] else { return nil }
        var states = AccessibleStates(answer)
        // For the person a document of Writer is one field, but there each paragraph has the keyboard by itself.
        if states.contains(.managesDescendants), states.contains(.editable), await role(of: object) == AccessibleKind.document {
            states.set(.focused, await paragraph(of: object) { await self.states(of: $0)?.contains(.focused) == true } != nil)
        }
        return states.contains(.defunct) ? nil : states
    }

    private func paragraph(of document: Accessible, where isIt: @escaping @Sendable (Accessible) async -> Bool) async -> Accessible? {
        await together(await children(of: document)) { ($0, await isIt($0)) }.first(where: \.1)?.0
    }

    func parent(of object: Accessible) async -> Accessible? { Accessible(await property(object, Interface.accessible, "Parent")) }

    func children(of object: Accessible) async -> [Accessible] {
        ((try? await ask(object, Interface.accessible, "GetChildren", timeout: .seconds(2)))?[0]?.list ?? []).compactMap(Accessible.init)
    }

    func name(of object: Accessible) async -> String { await property(object, Interface.accessible, "Name")?.text ?? "" }

    func extents(of object: Accessible) async -> Rect? {
        guard let answer = try? await ask(object, Interface.component, "GetExtents", [Self.ofWindow])[0] else { return nil }
        return try? Rect(numbers: answer.list.compactMap(\.number))
    }

    func text(of object: Accessible, limit: Int32 = -1) async -> String? {
        let text = try? await ask(object, Interface.text, "GetText", [.int(0), .int(limit)])[0]?.text
        // Firefox says nothing of a text that ends before the limit.
        guard limit > 0, text?.isEmpty == true else { return text }
        return try? await ask(object, Interface.text, "GetText", [.int(0), .int(-1)])[0]?.text
    }

    func actions(of object: Accessible) async -> [String] {
        guard let count = await property(object, Interface.action, "NActions")?.number, count > 0 else { return [] }
        return await withTaskGroup(of: (Int, String).self) { group in
            for index in 0..<min(Int(count), 24) {
                group.addTask { (index, (try? await self.ask(object, Interface.action, "GetName", [.int(Int32(index))]))?[0]?.text ?? "") }
            }
            return await group.reduce(into: []) { $0.append($1) }.sorted { $0.0 < $1.0 }.map(\.1)
        }
    }

    func range(of object: Accessible) async -> [Double]? {
        async let value = property(object, Interface.value, "CurrentValue")?.number
        async let least = property(object, Interface.value, "MinimumValue")?.number
        async let most = property(object, Interface.value, "MaximumValue")?.number
        guard let value = await value, let least = await least, let most = await most else { return nil }
        return [value, least, most]
    }

    private func placeholder(of object: Accessible) async -> String? {
        guard let answer = try? await ask(object, Interface.accessible, "GetAttributes") else { return nil }
        return answer[0]?["placeholder-text"]?.text ?? answer[0]?["placeholder"]?.text
    }

    /// The address of a page.
    func address(of page: Accessible) async -> String? {
        let answer = try? await ask(page, Interface.document, "GetAttributeValue", [.text("DocURL")])
        if let text = answer?[0]?.text, !text.isEmpty { return text }
        return (try? await ask(page, Interface.document, "GetAttributeValue", [.text("URI")]))?[0]?.text
    }

    // MARK: One object

    /// The first half says whether the object matters; the second, what it says.
    /// - Parameter hiddenToo: no leaves what does not show at its states, for the menus of a large program have hundreds.
    private func outline(_ object: Accessible, parent: Int?, depth: Int, hiddenToo: Bool = true) async -> AccessibleNode? {
        guard let states = await states(of: object) else { return nil }
        guard hiddenToo || states.contains(.showing) else { return AccessibleNode(object: object, role: 0, states: states, parent: parent, depth: depth) }
        async let extents = extents(of: object)
        async let interfaces = try? ask(object, Interface.accessible, "GetInterfaces")[0]
        guard let role = await role(of: object) else { return nil }
        var node = AccessibleNode(object: object, role: role, states: states)
        node.interfaces = Set((await interfaces?.list ?? []).compactMap(\.text))
        node.extents = await extents
        for _ in 0..<10 where Self.isYetToBePlaced(node.extents) && node.offers(Interface.component) && states.contains(.showing) {
            try? await Task.sleep(for: .milliseconds(30))
            node.extents = await self.extents(of: object)
        }
        if let size = node.extents?.size, size.width < 0 || size.height < 0 { node.extents = nil }
        (node.parent, node.depth) = (parent, depth)
        return node
    }

    /// Firefox only works out where the things of a page are once somebody asks, and until then says a size of -1. Not any
    /// size below zero: GTK 4 says whatever is in memory for a part of a window it never drew, and waiting for that took
    /// more than half a second of each reading.
    static func isYetToBePlaced(_ extents: Rect?) -> Bool { extents?.size.width == -1 }

    /// - Parameter wholeText: of a field just written into; a long document is otherwise read up to a point.
    private func filled(_ outline: AccessibleNode, wholeText: Bool = false) async -> AccessibleNode {
        let object = outline.object
        let isField = Self.fields.contains(outline.role) || outline.states.contains(.editable)
        async let name = name(of: object)
        async let description = property(object, Interface.accessible, "Description")?.text
        async let actions = outline.offers(Interface.action) ? actions(of: object) : []
        async let range = outline.offers(Interface.value) && AccessibleKind.withRange.contains(outline.role) ? range(of: object) : nil
        // What is in a password field is not asked for, not even to be thrown away.
        async let text = outline.isSecret ? nil : words(of: outline, isField: isField, wholeText: wholeText)
        async let placeholder = isField ? placeholder(of: object) : nil
        var node = outline
        node.name = await name
        node.description = await description ?? ""
        node.actions = await actions
        node.range = await range
        node.text = await text
        node.placeholder = await placeholder
        return node
    }

    private static let fields: Set<Int> = [11, 52, 60, 61, 76, 77, 79, 94, 96]

    private func words(of node: AccessibleNode, isField: Bool, wholeText: Bool) async -> String? {
        let isEditable = node.states.contains(.editable)
        guard node.offers(Interface.text), isField || AccessibleKind.wordsInText.contains(node.role) else {
            return node.role == AccessibleKind.document && isEditable ? await fieldText(of: node.object)?.whole ?? "" : nil
        }
        let text = await text(of: node.object, limit: wholeText ? -1 : 20_000)?.replacingOccurrences(of: String(FieldText.filling), with: "")
        // The editors of Gmail and of WhatsApp keep each paragraph in an object of its own.
        guard isEditable, text?.unicodeScalars.contains(TextNode.mark) == true else { return text }
        return await fieldText(of: node.object)?.whole ?? text
    }

    func node(_ object: Accessible, wholeText: Bool = false) async -> AccessibleNode? {
        guard let outline = await outline(object, parent: nil, depth: 0) else { return nil }
        return await filled(outline, wholeText: wholeText)
    }

    // MARK: Many

    struct Tree: Sendable {
        /// In reading order, each after its parent.
        var nodes: [AccessibleNode] = []
        var truncated = false
        /// Something of a page is there but beyond what its window shows.
        var leftOutOffscreen = false
    }

    /// Reads a window level by level.
    /// - Parameter maxInPage: how many elements of web pages, apart from the limit of the others.
    /// - Parameter isEnlarged: some screen shows everything larger; see `scale(ofPage:in:)`.
    /// - Parameter onlyPlaces: neither what the elements say nor the cells of the long lists and of the sheets.
    func tree(from root: Accessible, maxElements: Int, maxInPage: Int? = nil, maxDepth: Int, includeOffscreen: Bool, isEnlarged: Bool,
              onlyPlaces: Bool = false) async -> Tree {
        guard let first = await outline(root, parent: nil, depth: 0) else { return Tree() }
        var tree = Tree()
        // The scale of the page each is in, nil outside of pages.
        var nodes = [first], pages: [Double?] = [first.role == AccessibleKind.webDocument ? 1 : nil], level = [0]
        var left = maxElements - 1, leftInPage = maxInPage ?? maxElements
        let area = first.extents
        while !level.isEmpty, nodes[level[0]].depth < maxDepth {
            var next: [Int] = []
            let families = await together(level) { [nodes] in ($0, await self.contents(of: nodes[$0], in: area, withCells: !onlyPlaces)) }
            let asked = families.flatMap { parent, children in children.map { (parent, $0) } }
            let depth = nodes[level[0]].depth + 1
            for start in stride(from: 0, to: asked.count, by: Self.atOnce) {
                guard left > 0 || leftInPage > 0, !Task.isCancelled else { tree.truncated = true; break }
                let part = Array(asked[start..<min(asked.count, start + Self.atOnce)])
                let read = await together(part) { await self.outline($0.1, parent: $0.0, depth: depth, hiddenToo: includeOffscreen) }
                for case var node? in read {
                    let scale = pages[node.parent!] ?? (node.role != AccessibleKind.webDocument ? nil
                        : isEnlarged ? Self.scale(ofPage: node.extents, in: nodes[node.parent!].extents) : 1)
                    let page = scale != nil
                    if nodes[node.parent!].role == AccessibleKind.document { node.states.set(.focused, false) }
                    if let scale { node.extents = node.extents?.divided(by: scale) }
                    if !includeOffscreen, isOffscreen(node, in: area) {
                        tree.leftOutOffscreen = tree.leftOutOffscreen || (page && node.states.contains(.visible))
                        continue
                    }
                    guard page ? leftInPage > 0 : left > 0 else { tree.truncated = true; continue }
                    if page { leftInPage -= 1 } else { left -= 1 }
                    next.append(nodes.count)
                    nodes.append(node)
                    pages.append(scale)
                }
            }
            level = next
        }
        let filled = onlyPlaces ? nodes : await together(nodes) { await self.filled($0) }
        return Tree(nodes: Self.inReadingOrder(filled), truncated: tree.truncated, leftOutOffscreen: tree.leftOutOffscreen)
    }

    private func contents(of node: AccessibleNode, in area: Rect?, withCells: Bool) async -> [Accessible] {
        guard node.states.contains(.managesDescendants), node.role == 55 || node.role == 92 else { return await children(of: node.object) }
        return withCells ? await cellsShown(in: node, area: area) : []
    }

    /// The cells that show of a list of GTK 3 or of a sheet. It may say it has millions, so they are not gone through: the
    /// table tells what is at a point, and from that corner the rows and the columns that show are asked for by number.
    private func cellsShown(in table: AccessibleNode, area: Rect?) async -> [Accessible] {
        guard table.offers(Interface.table), let all = table.extents, let shown = area.map({ all.intersection($0) }) ?? all else { return [] }
        var corner: (row: Int32, column: Int32)?
        // The names of the columns may be above the first one.
        for step in 0..<8 where corner == nil {
            let point = Point(x: shown.minX + 5, y: shown.minY + 5 + Double(step) * 8)
            if let found = await object(at: point, in: table.object), await role(of: found) == AccessibleKind.cell { corner = await place(of: found, in: table.object) }
        }
        guard let corner else { return [] }
        func showing(_ atOnce: Int32, _ place: @escaping @Sendable (Int32) -> (Int32, Int32)) async -> [Int32] {
            var found: [Int32] = []
            for start in stride(from: Int32(0), to: 200, by: Int(atOnce)) {
                let places = await together(Array(start..<start + atOnce)) { step -> (Int32, Rect)? in
                    guard let cell = await self.cell(place(step), of: table.object), let extents = await self.extents(of: cell) else { return nil }
                    return (step, extents)
                }
                // What was hidden by a filter has no size.
                let inside = places.compactMap { $0 }.filter { $0.1.size.width > 0 && $0.1.size.height > 0 && $0.1.intersection(shown) != nil }
                found += inside.map(\.0)
                if inside.last?.0 != start + atOnce - 1 { break }
            }
            return found
        }
        async let down = showing(40) { (corner.row + $0, corner.column) }
        async let across = showing(20) { (corner.row, corner.column + $0) }
        let (rows, columns) = await (down, across)
        var cells: [(place: (Int32, Int32), cell: Accessible)] = []
        for start in stride(from: 0, to: columns.count, by: 6) {
            let places = columns[start..<min(columns.count, start + 6)].flatMap { column in rows.map { (corner.row + $0, corner.column + column) } }
            // Most of a sheet is empty, and would leave no room for the rest.
            let full = await together(places) { place -> ((Int32, Int32), Accessible)? in
                guard let cell = await self.cell(place, of: table.object), await self.text(of: cell, limit: 1) != "" else { return nil }
                return (place, cell)
            }.compactMap { $0 }
            if full.isEmpty { break }
            cells += full.map { (place: $0.0, cell: $0.1) }
        }
        cells.sort { $0.place < $1.place }
        // The one in use matters even when it is empty: it is where the keyboard writes.
        let used = Accessible(try? await ask(table.object, Interface.selection, "GetSelectedChild", [.int(0)])[0])
        return cells.map(\.cell) + (used.map { used in cells.contains { $0.cell == used } ? [] : [used] } ?? [])
    }

    private func place(of cell: Accessible, in table: Accessible) async -> (row: Int32, column: Int32)? {
        guard let index = try? await ask(cell, Interface.accessible, "GetIndexInParent")[0]?.number, index >= 0 else { return nil }
        async let row = ask(table, Interface.table, "GetRowAtIndex", [.int(Int32(index))])[0]?.number
        async let column = ask(table, Interface.table, "GetColumnAtIndex", [.int(Int32(index))])[0]?.number
        guard let row = try? await row, let column = try? await column, row >= 0, column >= 0 else { return nil }
        return (Int32(row), Int32(column))
    }

    private func cell(_ place: (Int32, Int32), of table: Accessible) async -> Accessible? {
        Accessible(try? await ask(table, Interface.table, "GetAccessibleAt", [.int(place.0), .int(place.1)])[0])
    }

    private func isOffscreen(_ node: AccessibleNode, in area: Rect?) -> Bool {
        guard node.states.contains(.showing) else { return true }
        guard let area, let extents = node.extents, extents.size.width > 0, extents.size.height > 0 else { return false }
        return extents.intersection(area) == nil
    }

    private static func inReadingOrder(_ nodes: [AccessibleNode]) -> [AccessibleNode] {
        var children = [[Int]](repeating: [], count: nodes.count)
        for (index, node) in nodes.enumerated() { if let parent = node.parent { children[parent].append(index) } }
        var ordered: [AccessibleNode] = [], pending = nodes.isEmpty ? [] : [(0, Int?.none)]
        while let (index, parent) = pending.popLast() {
            var node = nodes[index]
            node.parent = parent
            pending += children[index].reversed().map { ($0, ordered.count) }
            ordered.append(node)
        }
        return ordered
    }

    /// Asks about all of them at the same time, and gives the answers in the same order.
    func together<Item: Sendable, Answer: Sendable>(_ items: [Item], _ ask: @escaping @Sendable (Item) async -> Answer) async -> [Answer] {
        var answers: [(Int, Answer)] = []
        for start in stride(from: 0, to: items.count, by: Self.atOnce) {
            await withTaskGroup(of: (Int, Answer).self) { group in
                for index in start..<min(items.count, start + Self.atOnce) { group.addTask { (index, await ask(items[index])) } }
                for await answer in group { answers.append(answer) }
            }
        }
        return answers.sorted { $0.0 < $1.0 }.map(\.1)
    }

    // MARK: Programs and their windows

    struct Window: Sendable {
        var object: Accessible
        var title: String
        var states: AccessibleStates
        var extents: Rect?
    }

    func programs() async -> [Accessible] {
        await children(of: Accessible(program: Interface.registry, path: "/org/a11y/atspi/accessible/root"))
    }

    /// What a program is made with.
    func toolkit(of object: Accessible) async -> String {
        let program = Accessible(program: object.program, path: "/org/a11y/atspi/accessible/root")
        return await property(program, "org.a11y.atspi.Application", "ToolkitName")?.text ?? ""
    }

    func process(of object: Accessible) async -> Int32? {
        guard let bus = try? await connection.bus() else { return nil }
        return await connection.process(of: object.program, on: bus)
    }

    func windows(of program: Accessible) async -> [Window] {
        await together(await children(of: program)) { object in
            async let title = self.name(of: object)
            async let extents = self.extents(of: object)
            return Window(object: object, title: await title, states: await self.states(of: object) ?? AccessibleStates(), extents: await extents)
        }
    }

    /// The object of a window the shell tells of. One of another container (Flatpak) has another process on the bus: it is
    /// then known by its title and size.
    func window(for window: ShellWindow) async -> Window? {
        guard let found = await match(for: window) else { return nil }
        await wake(found.object)
        return found
    }

    /// Chrome, and what is built with it, shows an empty window until a program asks for what screen readers ask for: the
    /// attributes. Everything that looks into a window comes through here, the search for passwords to paint over included.
    private func wake(_ window: Accessible) async {
        async let attributes = ask(window, Interface.accessible, "GetAttributes")
        let children = await children(of: window)
        _ = try? await attributes
        guard children.isEmpty, await !connection.empty.contains(window) else { return }
        for _ in 0..<20 {
            try? await Task.sleep(for: .milliseconds(50))
            if await !self.children(of: window).isEmpty { return }
        }
        await connection.leave(window)
    }

    private func match(for window: ShellWindow) async -> Window? {
        let all = await together(await programs()) { ($0, await self.process(of: $0)) }
        let own = all.filter { $0.1 == window.pid }.map(\.0)
        for programs in [own, own.isEmpty ? all.map(\.0) : []] where !programs.isEmpty {
            let windows = await together(programs) { await self.windows(of: $0) }.flatMap { $0 }
            let sameSize = { (candidate: Window) in window.place(sized: candidate.extents) != nil }
            let titled = windows.filter { $0.title == window.title && !window.title.isEmpty }
            // Two windows on the same page differ in which one is used.
            let alike = titled.filter(sameSize)
            if let found = alike.first(where: { $0.states.contains(.active) == window.focused }) ?? alike.first ?? titled.first { return found }
            guard !own.isEmpty else { continue }
            if let found = windows.filter({ $0.states.contains(.showing) }).first(where: sameSize)
                ?? windows.first(where: { $0.states.contains(.active) }) ?? windows.first(where: { $0.states.contains(.showing) }) { return found }
        }
        return nil
    }

    /// The window that holds an object, the last before the program itself.
    func root(of object: Accessible) async -> Accessible? {
        var current = object
        for _ in 0..<80 {
            guard let parent = await parent(of: current) else { return nil }
            if await role(of: parent) == AccessibleKind.application { return current }
            current = parent
        }
        return nil
    }

    func isInside(_ object: Accessible, of ancestor: Accessible) async -> Bool {
        var current: Accessible? = object
        for _ in 0..<80 {
            guard let here = current else { return false }
            if here == ancestor { return true }
            if await isSameCell(here, ancestor) { return true }
            current = await parent(of: here)
        }
        return false
    }

    /// LibreOffice makes another object for the same cell every time it is asked about one.
    private func isSameCell(_ one: Accessible, _ other: Accessible) async -> Bool {
        guard one.program == other.program, await role(of: one) == AccessibleKind.cell, await role(of: other) == AccessibleKind.cell,
              let table = await parent(of: one), await parent(of: other) == table,
              let place = await place(of: one, in: table), let otherPlace = await self.place(of: other, in: table) else { return false }
        return place == otherPlace
    }

    /// On a screen that shows everything larger, Chrome counts its page in pixels, and the rest of its window in points, as
    /// the other programs do. The page fills what holds it, so its size beside that one says by how much.
    static func scale(ofPage page: Rect?, in holder: Rect?) -> Double {
        guard let page, let holder, holder.size.width > 0, holder.size.height > 0 else { return 1 }
        let scale = page.size.width / holder.size.width
        // GNOME goes from 100 to 400%.
        return scale > 1.05 && scale < 4.2 && abs(page.size.height / holder.size.height - scale) < 0.05 * scale ? scale : 1
    }

    /// The outermost page an object is in, with its scale.
    func page(around object: Accessible) async -> (object: Accessible, scale: Double)? {
        var page: (Accessible, holder: Accessible)?, current = object
        for _ in 0..<80 {
            let here = current
            async let role = role(of: here)
            guard let parent = await parent(of: here) else { break }
            if await role == AccessibleKind.webDocument { page = (here, parent) }
            current = parent
        }
        guard let page else { return nil }
        async let extents = extents(of: page.0)
        return (page.0, Self.scale(ofPage: await extents, in: await self.extents(of: page.holder)))
    }

    /// What is at a point of a window, the innermost.
    /// - Parameter scale: of the screen the window is on.
    func object(at point: Point, in window: Accessible, scale: Double) async -> Accessible? {
        // Firefox tells every place in points, but takes the one it is asked about in pixels.
        if scale != 1, await toolkit(of: window) == "Gecko" {
            return await object(at: Point(x: point.x * scale, y: point.y * scale), in: window)
        }
        let found = await object(at: point, in: window)
        guard scale != 1, let found, let page = await page(around: found), page.scale != 1 else { return found }
        return await object(at: Point(x: point.x * page.scale, y: point.y * page.scale), in: page.object) ?? page.object
    }

    private func object(at point: Point, in window: Accessible) async -> Accessible? {
        guard point.x.isFinite, point.y.isFinite, abs(point.x) < 1e6, abs(point.y) < 1e6 else { return nil }
        var found: Accessible?, current = window
        for _ in 0..<80 {
            guard let answer = try? await ask(current, Interface.component, "GetAccessibleAtPoint",
                                              [.int(Int32(point.x)), .int(Int32(point.y)), Self.ofWindow]),
                  let inner = Accessible(answer[0]), inner != current else { break }
            (found, current) = (inner, inner)
        }
        return found
    }

    /// The object with the keyboard in a window: only what shows is looked into.
    func focused(in window: Accessible) async -> Accessible? {
        var level = [window], found: Accessible?
        for _ in 0..<80 where !level.isEmpty {
            let children = await together(level) { await self.children(of: $0) }.flatMap { $0 }
            let states = await together(children) { ($0, await self.states(of: $0)) }
            // The one inside: a list and its row may both say they have it.
            found = states.first { $0.1?.contains(.focused) == true }?.0 ?? found
            level = states.filter { $0.1?.contains(.showing) == true && $0.1?.contains(.managesDescendants) == false }.map(\.0)
            if let found, level.contains(found) { level = [found] }
        }
        return found
    }

    /// Every object with the role 40 (a password field), whatever its states, attributes and interfaces: the roles are a set
    /// of bits, 32 in each number.
    private static let passwordFields: [BusArgument] = [
        .written(type: "(aiia{ss}iaiiasib)", "([0, 0], 1, {}, 1, [0, \(1 << (AccessibleKind.passwordText - 32)), 0, 0], 2, [], 1, false)"),
        .unsigned(1), .int(0), .flag(true),
    ]

    /// The password fields that show in a window.
    func secrets(in window: Accessible, isEnlarged: Bool) async -> [Rect] {
        // Firefox and Chrome look for them by themselves, all at once, however long the page. The others are not asked to:
        // LibreOffice goes through every cell of a sheet, millions of them, and answers nobody for as long.
        if ["Gecko", "Chromium"].contains(await toolkit(of: window)), let answer = try? await ask(window, Interface.collection, "GetMatches", Self.passwordFields, timeout: .seconds(2)) {
            let objects = (answer[0]?.list ?? []).compactMap(Accessible.init)
            return await together(objects) { object -> Rect? in
                async let extents = self.extents(of: object)
                guard await self.states(of: object)?.contains(.showing) == true else { return nil }
                let scale = isEnlarged ? await self.page(around: object)?.scale ?? 1 : 1
                return await extents?.divided(by: scale)
            }.compactMap { $0 }
        }
        let tree = await tree(from: window, maxElements: 1500, maxDepth: 60, includeOffscreen: false, isEnlarged: isEnlarged, onlyPlaces: true)
        return tree.nodes.indices.filter { tree.nodes[$0].isSecret }.compactMap { Self.cover($0, in: tree.nodes) }
    }

    /// GTK 4 leaves the padding of the boxes around an element out of its sums, and tells it above and to the left of where
    /// it is. The padding is what a box has beyond its children, so the cover goes from the place told to the true one.
    // ponytail: taken as even on both sides, for GTK tells nothing better. A box wider than its children for another reason
    // only makes the cover larger, up to a point.
    static func cover(_ index: Int, in nodes: [AccessibleNode]) -> Rect? {
        guard var cover = nodes[index].extents else { return nil }
        var box = nodes[index].parent
        while let parent = box {
            box = nodes[parent].parent
            let inside = nodes.filter { $0.parent == parent }.compactMap(\.extents).filter { $0.size.width > 0 && $0.size.height > 0 }
            guard let outside = nodes[parent].extents, let left = inside.map(\.minX).min(), let right = inside.map(\.maxX).max(),
                  let top = inside.map(\.minY).min(), let bottom = inside.map(\.maxY).max() else { continue }
            cover.size.width += min(max(0, (outside.maxX - right - (left - outside.minX)) / 2), 48)
            cover.size.height += min(max(0, (outside.maxY - bottom - (top - outside.minY)) / 2), 48)
        }
        return cover
    }

    // MARK: Acting

    enum Outcome: Sendable { case done, notSent, unconfirmed }

    func act(_ object: Accessible, _ interface: String, _ method: String, _ arguments: [BusArgument]) async -> Outcome {
        guard let answer = try? await ask(object, interface, method, arguments, timeout: .seconds(3)) else { return .unconfirmed }
        return answer[0]?.flag == false ? .notSent : .done
    }

    func perform(_ index: Int, on object: Accessible) async -> Outcome { await act(object, Interface.action, "DoAction", [.int(Int32(index))]) }
    func takeKeyboard(_ object: Accessible) async -> Outcome {
        guard await role(of: object) == AccessibleKind.document, await states(of: object)?.contains(.editable) == true else {
            return await act(object, Interface.component, "GrabFocus", [])
        }
        // Back to where the person was writing.
        let used = await paragraph(of: object) { await self.property($0, Interface.text, "CaretOffset")?.number ?? -1 >= 0 }
        guard let used = if let used { used } else { await children(of: object).last } else { return .notSent }
        return await states(of: used)?.contains(.focused) == true ? .done : await act(used, Interface.component, "GrabFocus", [])
    }
    func write(_ text: String, into object: Accessible) async -> Outcome { await act(object, Interface.editable, "SetTextContents", [.text(text)]) }

    func set(_ value: Double, on object: Accessible) async -> Outcome {
        do {
            _ = try await ask(object, "org.freedesktop.DBus.Properties", "Set",
                              [.text(Interface.value), .text("CurrentValue"), .boxed(.number(value))], timeout: .seconds(3))
            return .done
        } catch { return .unconfirmed }
    }

    /// Selects a row of a list. Nil when the list lets nobody do it, and for a cell: marked this way it leaves the keyboard in
    /// the cell it was, and what is typed next would be written over that one. The click of the mouse takes it along.
    func select(_ object: Accessible) async -> Outcome? {
        guard await role(of: object) != AccessibleKind.cell, let list = await parent(of: object),
              let place = try? await ask(object, Interface.accessible, "GetIndexInParent")[0]?.number, place >= 0,
              let offered = try? await ask(list, Interface.accessible, "GetInterfaces")[0],
              offered.list.contains(.text(Interface.selection)) else { return nil }
        func choose() async -> Outcome { await act(list, Interface.selection, "SelectChild", [.int(Int32(place))]) }
        var outcome = await choose()
        // GTK 4 adds it to what was selected, and what comes next would be done to all of them. A list that lets only one be
        // selected is not cleared: its window would show nothing for a moment.
        if case .done = outcome, let count = await property(list, Interface.selection, "NSelectedChildren")?.number, count > 1 {
            _ = await act(list, Interface.selection, "ClearSelection", [])
            outcome = await choose()
        }
        // As with a click: the next arrow, or Del, starts from there.
        if case .done = outcome { _ = await takeKeyboard(object) }
        return outcome
    }

    // MARK: What changes

    private static let events = [
        "object:state-changed:focused", "object:state-changed:showing", "object:state-changed:checked", "object:state-changed:selected",
        "object:children-changed", "object:text-changed", "object:property-change:accessible-name",
        "object:property-change:accessible-value", "window",
    ]

    /// Asks the programs to tell what changes in them, while what it returns is held: they only do it, and only cost, while
    /// somebody asks. `isKnown` is whether the one of `process` was found; without it, every program is heard.
    func changes(
        of process: Int32?, _ heard: @escaping @Sendable (AccessibilityChange.Kind, String) -> Void
    ) async -> (held: [SessionBus.Subscription], isKnown: Bool) {
        guard let bus = try? await connection.bus() else { return ([], false) }
        var program: String?
        if let process {
            program = await together(await programs()) { ($0, await self.process(of: $0)) }.first { $0.1 == process }?.0.program
        }
        let subscriptions = ["Object", "Window"].map { group in
            bus.listen(from: program, interface: "org.a11y.atspi.Event.\(group)") { signal in
                switch (signal.member, signal.values[0]?.text) {
                case ("StateChanged", "focused"): if signal.values[1]?.number == 1 { heard(.focusChanged, signal.sender) }
                case ("StateChanged", "checked"), ("StateChanged", "selected"), ("TextChanged", _), ("PropertyChange", "accessible-value"):
                    heard(.valueChanged, signal.sender)
                case ("Create", _): heard(.windowCreated, signal.sender)
                case ("Destroy", _), ("Close", _): heard(.windowClosed, signal.sender)
                case ("Activate", _): heard(.applicationActivated, signal.sender)
                case ("Deactivate", _): heard(.applicationDeactivated, signal.sender)
                default: heard(.treeChanged, signal.sender)
                }
            }
        }
        let tell: @Sendable (Bool) async -> Void = { [self] isListening in
            for event in Self.events { _ = try? await registry(isListening ? "RegisterEvent" : "DeregisterEvent", event, on: bus) }
        }
        await connection.listen(1, tell)
        return (subscriptions + [SessionBus.Subscription { [connection] in Task { await connection.listen(-1, tell) } }], program != nil)
    }

    private func registry(_ method: String, _ event: String, on bus: SessionBus) async throws {
        try await bus.call(Interface.registry, "/org/a11y/atspi/registry", Interface.registry, method, [.text(event)])
    }
}
