import Foundation
import Glibc
import VersaillesCore
import VersaillesPlatform

/// Reads and presses what the programs show, over their accessibility bus, with the places of the windows told by the shell:
/// on Wayland a program knows where things are in its window, but not where the window is.
///
/// The id of an element stands for its program on the bus and its path, the same for as long as it lives. Roles have the names of
/// macOS, as on Windows: the shared code tells pages, tabs, dialogs and secret fields by them.
public final class LinuxAccessibilityReader: AccessibilityReader, @unchecked Sendable {
    let shell: GnomeShell
    let bus = AccessibilityBus.shared
    private let includeConsoleHostsAsOwn: Bool
    private let lock = NSLock()
    /// The last windows read: the object of each and its number in the shell.
    private var homes: [Accessible: UInt64] = [:]
    /// The programs whose changes are being told, and how many listen to each.
    private var listenedTo: [Int32: Int] = [:]
    /// Where the keyboard was in the last reading. Asked first, and searched for only when it is not there any more.
    private var lastFocus: Accessible?

    /// Every process whose windows count as our own: this one and, for a command typed in a terminal, that terminal.
    public let ownProcessIDs: Set<Int32>

    public init(includeConsoleHostsAsOwn: Bool = true) {
        self.shell = GnomeShell()
        // Without a terminal behind it, there is none to protect.
        self.includeConsoleHostsAsOwn = includeConsoleHostsAsOwn && isatty(STDIN_FILENO) != 0
        ownProcessIDs = self.includeConsoleHostsAsOwn ? Self.ancestors(of: getpid()) : [getpid()]
    }

    private static func ancestors(of process: Int32) -> Set<Int32> {
        var found: Set<Int32> = [process], current = process
        while let parent = parentProcess(of: current), parent > 1, !found.contains(parent),
              !["systemd", "gnome-shell", "gnome-session-b", "sshd", "login"].contains(processName(parent) ?? "") {
            found.insert(parent)
            current = parent
        }
        return found
    }

    func isOwn(_ window: ShellWindow) -> Bool {
        ownProcessIDs.contains(window.pid) || (includeConsoleHostsAsOwn && KnownApplications.isTerminal(window.appRef.bundleID))
    }

    // MARK: Who is in front

    public func frontmostApplication() async throws -> AppRef? {
        guard let window = try await shell.state().front, !isOwn(window) else { return nil }
        return window.appRef
    }

    public func frontmostResolution() async throws -> FrontmostResolution {
        guard let window = try await shell.state().front else { return .unknown }
        return isOwn(window) ? .ownProcess(window.appRef) : .external(window.appRef)
    }

    public func isOwnForegroundWindow() async -> Bool { (try? await shell.state().front).flatMap { $0 }.map(isOwn) ?? false }

    public func windowInFront(of app: AppRef, at point: Point?) async -> Rect? {
        guard let state = try? await shell.state(), let window = state.front, window.pid == app.pid else { return nil }
        if let point, state.window(at: point)?.id != window.id { return nil }
        return window.frame
    }

    public func windowCover(over element: ScreenElement) async -> WindowCover? {
        guard let object = Accessible(element.id), let state = try? await shell.state(),
              let home = await window(of: object, in: state)?.window else { return nil }
        return cover(over: home, in: state)
    }

    public func windowCover(overFrontWindowOf app: AppRef) async -> WindowCover? {
        guard let state = try? await shell.state(), let home = state.window(of: app.pid) else { return nil }
        return cover(over: home, in: state)
    }

    private func cover(over home: ShellWindow, in state: ShellState) -> WindowCover {
        WindowCover(home: home.frame, windows: state.windows.prefix { $0.id != home.id }.filter(\.shown).map {
            WindowCover.Window(frame: $0.frame, app: $0.appRef, asksForAnAnswer: [3, 4].contains($0.kind))
        })
    }

    // MARK: Reading

    public func snapshot(_ query: AccessibilityQuery) async throws -> AccessibilitySnapshot {
        let state = try await shell.state()
        let window: ShellWindow
        if let app = query.app {
            guard let found = state.window(of: app.pid) else { throw VersaillesError.invalidInput("no visible window for pid \(app.pid)") }
            window = found
        } else {
            guard let front = state.front else {
                return AccessibilitySnapshot(app: AppRef(bundleID: nil, name: "GNOME", pid: 0), windowTitle: nil, elements: [], capturedAt: Date())
            }
            window = front
        }
        // Never the tree of what is our own: the gate treats it as a surface that is not to be touched.
        guard !isOwn(window) else {
            return AccessibilitySnapshot(app: AppRef(bundleID: nil, name: "versailles-linux", pid: getpid()), windowTitle: window.title,
                                         elements: [], capturedAt: Date())
        }
        let app = query.app ?? window.appRef
        guard let root = await bus.window(for: window) else {
            // A game or a program that shows nothing to assistive technologies: the window is known, and the picture tells the rest.
            var alone = ScreenElement(id: ElementID(rawValue: "window-\(window.id)"), role: .window, rawRole: "AXWindow", frame: window.frame, depth: 0, app: app)
            alone.title = window.title
            return AccessibilitySnapshot(app: app, windowTitle: window.title, elements: [alone], capturedAt: Date())
        }
        lock.withLock { homes[root.object] = window.id }
        let tree = await bus.tree(from: root.object, maxElements: max(1, query.maxElements), maxInPage: query.maxShownInPage,
                                  maxDepth: query.maxDepth, includeOffscreen: query.includeOffscreen, isEnlarged: state.isEnlarged)
        // An answer to say so, not an empty screen, which would look like one to the gate.
        guard !tree.nodes.isEmpty else { throw VersaillesError.system(operation: "accessibility.snapshot", code: 0) }
        let layout = window.layout(root: tree.nodes[0].extents)
        var elements = tree.nodes.map { node in
            node.element(kind: .of(role: node.role, states: node.states, isRoot: node.parent == nil, parentRole: node.parent.map { tree.nodes[$0].role }),
                         frame: node.extents.map(layout.onScreen), parent: node.parent.map { tree.nodes[$0].object.id }, app: app)
        }
        let focus = tree.nodes.last { $0.states.contains(.focused) }?.object
        lock.withLock { lastFocus = focus ?? lastFocus }
        if query.interactiveOnly {
            elements = elements.filter { $0.depth == 0 || $0.role.isControl || !$0.actions.isEmpty || $0.rawRole == "AXWebArea" }
        }
        if let roles = query.roles { elements = elements.filter { roles.contains($0.role) } }
        var snapshot = AccessibilitySnapshot(app: app, windowTitle: window.title, elements: elements, capturedAt: Date(),
                                             truncated: tree.truncated, focusedElement: focus?.id)
        snapshot.offscreenLeftOut = tree.leftOutOffscreen
        return snapshot
    }

    // MARK: One element

    struct Home { var object: Accessible, window: ShellWindow, layout: WindowLayout }

    func window(of object: Accessible, in state: ShellState) async -> Home? {
        guard let root = await bus.root(of: object) else { return nil }
        let extents = await bus.extents(of: root)
        func home(_ window: ShellWindow) -> Home { Home(object: root, window: window, layout: window.layout(root: extents)) }
        if let known = lock.withLock({ homes[root] }), let window = state.windows.first(where: { $0.id == known }) { return home(window) }
        for window in state.windows where window.shown && window.isMain {
            if await bus.window(for: window)?.object == root {
                lock.withLock { homes[root] = window.id }
                return home(window)
            }
        }
        return nil
    }

    func element(_ object: Accessible, id: ElementID? = nil, parent: ElementID? = nil, wholeText: Bool = false,
                         in state: ShellState) async -> ScreenElement? {
        async let node = bus.node(object, wholeText: wholeText)
        async let home = window(of: object, in: state)
        guard let node = await node, let home = await home else { return nil }
        let page = state.isEnlarged ? await bus.page(around: object)?.scale ?? 1 : 1
        let above = await bus.parent(of: object)
        let parentRole = [33, 73, 81, 83].contains(node.role) ? await above.asyncFlatMap { await self.bus.role(of: $0) } : nil
        var element = node.element(
            kind: .of(role: node.role, states: node.states, isRoot: object == home.object, parentRole: parentRole),
            frame: node.extents.map { home.layout.onScreen($0.divided(by: page)) }, parent: parent ?? above?.id, app: home.window.appRef)
        if let id { element.id = id }
        return element
    }

    public func element(at point: Point) async throws -> ScreenElement? {
        let state = try await shell.state()
        guard let window = state.window(at: point), !isOwn(window), let root = await bus.window(for: window) else { return nil }
        let place = window.layout(root: root.extents).inWindow(point), scale = state.scale(of: window)
        if await bus.toolkit(of: root.object) == "Chromium" {
            // Chrome answers with what was there before the page last moved, and only then looks. Asked again, it knows.
            _ = await bus.object(at: place, in: root.object, scale: scale)
            try await Task.sleep(for: .milliseconds(20))
        }
        guard let object = await bus.object(at: place, in: root.object, scale: scale) else { return nil }
        lock.withLock { homes[root.object] = window.id }
        return await element(object, in: state)
    }

    public func element(at point: Point, in app: AppRef) async throws -> ScreenElement? {
        guard let hit = try await element(at: point), hit.app?.pid == app.pid else { return nil }
        return hit
    }

    public func pin(_ approved: ScreenElement) async throws -> ScreenElement {
        guard let object = Accessible(approved.id), let live = await element(object, id: approved.id, parent: approved.parent, in: try await shell.state()) else {
            throw ApprovedElementError.vanished(approved.id)
        }
        let placed = await reachable(live, object)
        // The place may be the one told by the program or the one put right by an earlier check.
        guard let attribute = ElementIdentity.mismatch(approved: approved, live: live),
              ElementIdentity.mismatch(approved: approved, live: placed) != nil else { return placed }
        throw ApprovedElementError.changed(approved.id, attribute: attribute)
    }

    /// GTK tells the place of what it draws up to a dozen points beside where it is, but it does know what is at a point.
    /// When the middle of the element is not its own, the middle moves to the nearest place that is.
    private func reachable(_ live: ScreenElement, _ object: Accessible) async -> ScreenElement {
        guard live.role.isControl || live.role == .row, let frame = live.frame, frame.size.width > 0, frame.size.height > 0,
              // Chrome tells it right, and names a video for all the controls drawn in it.
              await bus.toolkit(of: object) != "Chromium",
              let state = try? await shell.state(), let home = await window(of: object, in: state) else { return live }
        func isOwn(_ dx: Double, _ dy: Double) async -> Bool {
            let point = home.layout.inWindow(Point(x: frame.center.x + dx, y: frame.center.y + dy))
            guard let hit = await bus.object(at: point, in: home.object, scale: state.scale(of: home.window)) else { return false }
            return await bus.isInside(hit, of: object)
        }
        if await isOwn(0, 0) { return live }
        for step in [6.0, 12, 18] {
            for (x, y) in [(1.0, 1.0), (-1, -1), (1, 0), (-1, 0), (0, 1), (0, -1), (1, -1), (-1, 1)] where await isOwn(x * step, y * step) {
                var moved = live
                moved.frame = Rect(x: frame.minX + x * step, y: frame.minY + y * step, width: frame.size.width, height: frame.size.height)
                return moved
            }
        }
        return live
    }

    public func pin(_ approved: ScreenElement, at point: Point) async throws -> ScreenElement {
        let live = try await pin(approved)
        guard let hit = try await element(at: point), let inner = Accessible(hit.id), let outer = Accessible(live.id) else {
            throw ApprovedElementError.covered(approved.id)
        }
        if await bus.isInside(inner, of: outer) { return live }
        guard try await isPlayersOwn(live, answering: hit, at: point) else { throw ApprovedElementError.covered(approved.id) }
        return live
    }

    /// As on the Mac: whether `bar` is of a player that answers for all that is drawn in it, such as the one Chrome gives a page
    /// (`SettledHitTest.isBlind`). Nothing says then that the bar is covered, and what a click there does is read back from it.
    private func isPlayersOwn(_ bar: ScreenElement, answering hit: ScreenElement, at point: Point) async throws -> Bool {
        guard bar.role == .slider, SettledHitTest.isAPlayer(role: hit.rawRole, frame: hit.frame, of: bar.frame),
              let own = Accessible(bar.id), let player = Accessible(hit.id), await bus.isInside(own, of: player) else { return false }
        let state = try await shell.state()
        guard let home = await window(of: own, in: state) else { return false }
        let scale = state.scale(of: home.window), page = state.isEnlarged ? await bus.page(around: player)?.scale ?? 1 : 1
        // A player has some twenty elements in it.
        let tree = await bus.tree(from: player, maxElements: 60, maxDepth: 12, includeOffscreen: true, isEnlarged: state.isEnlarged, onlyPlaces: true)
        func away(_ place: Point) -> Double { hypot(place.x - point.x, place.y - point.y) }
        let buttons = tree.nodes.compactMap { node -> Point? in
            guard AccessibleKind.of(role: node.role, states: node.states).role == .button, let place = node.extents,
                  place.size.width >= 4, place.size.height >= 4 else { return nil }
            return home.layout.onScreen(place.divided(by: page)).center
        }.filter { bar.frame?.contains($0) != true }.sorted { away($0) < away($1) }
        func holder(at place: Point) async -> Accessible? { await bus.object(at: home.layout.inWindow(place), in: home.object, scale: scale) }
        return try await SettledHitTest.isBlind(
            inside: buttons, ask: { _ = await holder(at: $0) }, answersTheHolder: { await holder(at: $0) == player },
            sleep: { try await Task.sleep(for: $0) })
    }

    // MARK: Acting

    private static func check(_ outcome: AccessibilityBus.Outcome?, _ element: ElementID, _ action: String) throws {
        switch outcome {
        case .done: return
        // It may have happened: repeating it another way could do it twice.
        case .unconfirmed: throw AccessibilityActionError.unconfirmed(element, action: action)
        case .notSent, nil: throw AccessibilityActionError.notSent(element, action: action)
        }
    }

    /// The buttons of a program answer whatever is on the screen: with the screen locked, or under a question of the system,
    /// nothing is pressed or written behind it.
    private func isReachable() async throws { _ = try await shell.state() }

    public func perform(_ actionName: String, on element: ElementID) async throws {
        try await isReachable()
        guard let object = Accessible(element) else { throw AccessibilityActionError.notSent(element, action: actionName) }
        switch actionName {
        case "AXFocus": return try await focus(element)
        case "AXSelect": return try await select(element)
        case "AXIncrement", "AXDecrement":
            // The program's own step starts from where the bar is: the value Chrome tells of a video that plays is an old one.
            if let index = AccessibleAction.index(of: actionName, among: await bus.actions(of: object)) {
                return try Self.check(await bus.perform(index, on: object), element, actionName)
            }
            guard let range = await bus.range(of: object), range[2] > range[1] else { throw AccessibilityActionError.notSent(element, action: actionName) }
            let step = (range[2] - range[1]) / 10 * (actionName == "AXIncrement" ? 1 : -1)
            try Self.check(await bus.set(min(max(range[0] + step, range[1]), range[2]), on: object), element, actionName)
        default:
            guard let index = AccessibleAction.index(of: actionName, among: await bus.actions(of: object)) else {
                throw AccessibilityActionError.notSent(element, action: actionName)
            }
            try Self.check(await bus.perform(index, on: object), element, actionName)
        }
    }

    public func setValue(_ value: String, on element: ElementID) async throws {
        try await isReachable()
        guard let object = Accessible(element), let node = await bus.node(object), !node.isSecret else {
            throw AccessibilityActionError.notSent(element, action: "set-value")
        }
        if node.range != nil, let number = Double(value) {
            return try Self.check(await bus.set(number, on: object), element, "set-value")
        }
        guard node.offers("org.a11y.atspi.EditableText"), node.states.contains(.editable) else {
            throw AccessibilityActionError.notSent(element, action: "set-value")
        }
        try Self.check(await bus.write(value, into: object), element, "set-value")
    }

    public func select(_ element: ElementID) async throws {
        try await isReachable()
        guard let object = Accessible(element), let outcome = await bus.select(object) else {
            throw VersaillesError.unsupported("This element cannot be selected")
        }
        try Self.check(outcome, element, "AXSelect")
    }

    public func focus(_ element: ElementID) async throws {
        try await isReachable()
        guard let object = Accessible(element), await bus.states(of: object) != nil else { throw VersaillesError.elementNotFound(element) }
        try Self.check(await bus.takeKeyboard(object), element, "focus")
    }

    // MARK: Where the keyboard is

    private func focusedObject() async -> (Accessible, ShellState)? {
        guard let state = try? await shell.state(), let front = state.front, !isOwn(front) else { return nil }
        if let last = lock.withLock({ lastFocus }), await bus.states(of: last)?.contains(.focused) == true,
           await window(of: last, in: state)?.window.id == front.id { return (last, state) }
        guard let window = await bus.window(for: front), let found = await bus.focused(in: window.object) else { return nil }
        lock.withLock { (lastFocus, homes[window.object]) = (found, front.id) }
        return (found, state)
    }

    public func focusedElement() async -> ScreenElement? {
        guard let (object, state) = await focusedObject() else { return nil }
        return await element(object, in: state)
    }

    public func focusedElementNow(in app: AppRef) async throws -> ScreenElement? {
        guard let focused = await focusedElement(), focused.app?.pid == app.pid else { return nil }
        return focused
    }

    public func focusedElementBeside(_ approved: ScreenElement) async throws -> ScreenElement? {
        guard let (object, state) = await focusedObject(), let beside = Accessible(approved.id),
              let home = await bus.root(of: object), await bus.root(of: beside) == home else { return nil }
        return await element(object, in: state)
    }

    /// `approved` may be gone, and then nothing tells which window it was in: only the same element or one beside it counts.
    public func pinFocused(inWindowOf approved: ScreenElement) async throws -> ScreenElement? {
        guard let focused = try await focusedElementBeside(approved),
              !WrittenFieldReading.isSecure(rawRole: focused.rawRole, subrole: focused.subrole),
              !WrittenFieldReading.isMasked(focused.value) else { return nil }
        return focused
    }

    public var readsWrittenFields: Bool { true }

    public func readWrittenField(_ element: ScreenElement) async throws -> WrittenFieldReading {
        guard let object = Accessible(element.id), let node = await bus.node(object, wholeText: true) else {
            throw ApprovedElementError.vanished(element.id)
        }
        let kind = AccessibleKind.of(role: node.role, states: node.states)
        return .reading(rawRole: kind.rawRole, subrole: kind.subrole, value: node.text, isFocused: node.states.contains(.focused))
    }

    // MARK: Pages and secrets

    /// The address and the title of the page a browser shows, for the safety gate. Never part of a snapshot.
    func page(of app: AppRef) async -> (url: URL, title: String)? {
        guard let state = try? await shell.state(), let window = state.window(of: app.pid), let root = await bus.window(for: window) else { return nil }
        let tree = await bus.tree(from: root.object, maxElements: 600, maxInPage: 1, maxDepth: 40, includeOffscreen: false,
                                  isEnlarged: state.isEnlarged)
        guard let page = tree.nodes.first(where: { $0.role == AccessibleKind.webDocument }),
              let url = await bus.address(of: page.object).flatMap(URL.init(string:)), url.scheme != nil else { return nil }
        return (url, page.name)
    }

    /// Looks into every window once, which is what makes a browser build its tree.
    func wakePages() async throws { _ = await hiddenRects(in: try await shell.state()) }

    /// What is painted over in every picture: the password fields that show, and the windows of password managers. What
    /// another window covers is left alone.
    func hiddenRects(in state: ShellState) async -> [Rect] {
        var covers: [Rect] = [], hidden: [Rect] = [], toAsk: [ShellWindow] = []
        for window in state.windows where window.shown && window.frame.size.width > 0 && window.frame.size.height > 0 {
            let shown = covers.reduce([window.frame]) { left, cover in left.flatMap { uncovered($0, by: cover) } }
            let app = window.appRef
            if KnownApplications.isPasswordManager(app.bundleID, name: app.name) { hidden += shown; continue }
            if !shown.isEmpty, window.isMain, !ownProcessIDs.contains(window.pid) { toAsk.append(window) }
            covers.append(window.frame)
        }
        return await withTaskGroup(of: [Rect].self) { group in
            for window in toAsk {
                group.addTask { [bus] in
                    guard let root = await bus.window(for: window) else { return [] }
                    return await bus.secrets(in: root.object, isEnlarged: state.isEnlarged).map(window.layout(root: root.extents).onScreen)
                }
            }
            return await group.reduce(into: hidden) { $0 += $1 }
        }
    }

    // MARK: Changes

    public func changes(for app: AppRef?) -> AsyncStream<AccessibilityChange> {
        if let app, ownProcessIDs.contains(app.pid) { return AsyncStream { $0.finish() } }
        return AsyncStream { continuation in
            let listening = Task { [bus] in
                let listening = await bus.changes(of: app?.pid) { kind, _ in
                    continuation.yield(AccessibilityChange(kind: kind, app: app, at: Date()))
                }
                let known = listening.isKnown ? app?.pid : nil
                if let known { lock.withLock { listenedTo[known, default: 0] += 1 } }
                // Held until the stream is let go of.
                while !Task.isCancelled { try? await Task.sleep(for: .seconds(3600 * 24)) }
                if let known { lock.withLock { listenedTo[known, default: 1] -= 1 } }
                withExtendedLifetime(listening.held) {}
            }
            continuation.onTermination = { _ in listening.cancel() }
        }
    }

    public func observesChanges(of app: AppRef) -> Bool? { lock.withLock { listenedTo[app.pid, default: 0] > 0 } }
}

/// The parts of `rect` outside `cover`.
func uncovered(_ rect: Rect, by cover: Rect) -> [Rect] {
    guard let common = rect.intersection(cover), common.size.width > 0, common.size.height > 0 else { return [rect] }
    return [
        Rect(x: rect.minX, y: rect.minY, width: rect.size.width, height: common.minY - rect.minY),
        Rect(x: rect.minX, y: common.maxY, width: rect.size.width, height: rect.maxY - common.maxY),
        Rect(x: rect.minX, y: common.minY, width: common.minX - rect.minX, height: common.size.height),
        Rect(x: common.maxX, y: common.minY, width: rect.maxX - common.maxX, height: common.size.height),
    ].filter { $0.size.width > 0 && $0.size.height > 0 }
}

extension Optional where Wrapped: Sendable {
    func asyncFlatMap<Result>(_ body: (Wrapped) async -> Result?) async -> Result? {
        if let value = self { await body(value) } else { nil }
    }
}
