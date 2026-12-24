import Foundation
import VersaillesCore
import VersaillesPlatform
import VersaillesTestSupport
@testable import VersaillesRuntime

/// A made-up Mac: the applications installed and open, the texts each one holds, where the cursor is and what Command-N opens.
///
/// It is the screen, the keyboard, the menus and the Dock at once, so that what a note ends with is read from the note and not from the
/// steps. Its time moves with the short waits of the session and never on the real clock.
final class ItemMac: @unchecked Sendable {
    enum Making: Hashable, Sendable {
        /// A page with the cursor in it, this long after the shortcut, and with these words in it already.
        case page(after: Duration = .zero, saying: String = "")
        /// A choice of models, with no field.
        case choice
        /// A window that takes no text.
        case window
        case nothing
    }

    struct App: Sendable {
        var ref: AppRef
        /// How its menu calls what Command-N makes; nil: it does not say.
        var menu: String?
        var making = Making.window
        var isOpen = true
        /// How long it takes to come to the front once opened. Nil: it never does.
        var opensIn: Duration? = .zero
        /// The texts it holds, and the one the cursor is in. Nil: it is in a list, or nowhere.
        var pages: [String] = [] { didSet { caret = nil } }
        var cursor: Int? { didSet { caret = nil } }
        /// How far into that text it is: right after what was typed last. Nil: at the end, as when anything else changed the texts.
        fileprivate(set) var caret: Int?
        /// The one on the screen.
        var shown = 0
        /// What else is on the screen.
        var others: [ScreenElement] = []
        /// What its window is called. Nil: as the application.
        var title: String?
        /// How the field of its texts says what it holds: whole, or by its length alone.
        var tellsLengthAlone = false

        init(_ name: String, _ bundleID: String, pid: Int32, menu: String? = nil, making: Making = .window) {
            ref = AppRef(bundleID: bundleID, name: name, pid: pid)
            (self.menu, self.making) = (menu, making)
        }
    }

    static let own = AppRef(bundleID: "dev.versailles.app", name: "Versailles", pid: 9_001)

    static let oldNote = "Mercado\npão, leite e 2 ovos\n"
    static var notes: App {
        var app = App("Notas", "com.apple.Notes", pid: 501, menu: "Nova Nota", making: .page())
        app.pages = [oldNote]
        return app
    }
    static var browser: App { App("Ardia", "company.thebrowser.browser", pid: 601, menu: "Nova Janela") }
    static var finder: App { App("Finder", "com.apple.finder", pid: 602, menu: "Nova Janela do Finder") }
    static var terminal: App {
        var app = App("Terminal", "com.apple.Terminal", pid: 603, menu: "Nova Janela")
        (app.pages, app.cursor) = (["ls -la\n"], 0)
        return app
    }
    static func editor(_ name: String, _ bundleID: String, pid: Int32, menu: String? = nil) -> App { App(name, bundleID, pid: pid, menu: menu, making: .page()) }

    let time = ManualTimeSource()
    private let lock = NSRecursiveLock()
    private var apps: [App]
    /// The open ones, the one used last first.
    private var order: [String]
    private var ownIsInFront = false
    private var coming: (bundleID: String, at: Duration)?
    private var makings: [(bundleID: String, at: Duration, saying: String)] = []
    private var plans: [(at: Duration, what: (ItemMac) -> Void)] = []
    private var steps: [String] = []
    private var readings: UInt64 = 0
    private var asked: [String] = []
    /// The application whose field the session saw last.
    private var seen: String?
    private var typed = ""
    /// How long a menu takes to say what Command-N makes.
    var menuTakes = Duration.zero
    /// Whether the short check between two steps is there, as on a real Mac.
    var tellsReadiness = true
    /// When the last step ran.
    private(set) var lastStepAt = Duration.zero
    /// Runs after each step, with what it was.
    var after: ((ItemMac, Action) -> Void)?
    /// Runs as the screen is about to be read whole.
    var whileReading: ((ItemMac) async -> Void)?

    init(front: String, _ apps: [App]) {
        self.apps = apps
        order = apps.filter(\.isOpen).map(\.ref.name).filter { $0 != front }.compactMap { name in apps.first { $0.ref.name == name }?.ref.bundleID }
        if front == Self.own.name { ownIsInFront = true } else { order.insert(apps.first { $0.ref.name == front }!.ref.bundleID!, at: 0) }
    }

    // MARK: - What the tests look at

    /// What was done, in order and with where: "abre Notas", "cmd+n Notas", "digita Notas". Pieces of one text are one.
    var done: [String] { lock.withLock { steps } }
    /// All that was typed, wherever it went.
    var allTyped: String { lock.withLock { typed } }
    /// The applications whose menus were asked, in order.
    var menusAsked: [String] { lock.withLock { asked } }
    func pages(_ name: String) -> [String] { lock.withLock { apps.first { $0.ref.name == name }?.pages ?? [] } }
    var front: String { lock.withLock { ownIsInFront ? Self.own.name : apps[index(order[0])!].ref.name } }

    // MARK: - What the person does

    func change(_ name: String, _ change: (inout App) -> Void) {
        lock.withLock { change(&apps[apps.firstIndex { $0.ref.name == name }!]) }
    }
    /// The person goes to another application.
    func goes(to name: String) {
        lock.withLock {
            ownIsInFront = false
            bring(apps.first { $0.ref.name == name }!.ref.bundleID!)
        }
    }
    /// `what` happens this long from now.
    func plan(in wait: Duration, _ what: @escaping (ItemMac) -> Void) { lock.withLock { plans.append((time.elapsed + wait, what)) } }

    // MARK: - The machine

    private func index(_ bundleID: String) -> Int? { apps.firstIndex { $0.ref.bundleID == bundleID } }
    private func bring(_ bundleID: String) {
        order.removeAll { $0 == bundleID }
        order.insert(bundleID, at: 0)
    }

    /// Everything whose time has come.
    private func tick() {
        while let due = plans.indices.filter({ plans[$0].at <= time.elapsed }).min(by: { plans[$0].at < plans[$1].at }) { plans.remove(at: due).what(self) }
        if let coming, coming.at <= time.elapsed {
            self.coming = nil
            ownIsInFront = false
            bring(coming.bundleID)
        }
        for made in makings where made.at <= time.elapsed {
            guard let index = index(made.bundleID) else { continue }
            apps[index].pages.append(made.saying)
            (apps[index].shown, apps[index].cursor) = (apps[index].pages.count - 1, apps[index].pages.count - 1)
        }
        makings.removeAll { $0.at <= time.elapsed }
    }

    /// The time of the session: what waits a moment moves it, and a limit waits for it.
    var clock: TextModelWaitClock { time.movedByShortWaits }

    func perform(_ step: ActionStep) -> ActionExecutionResult {
        var result = ActionExecutionResult(step: step, outcome: .success, duration: .zero)
        lock.withLock {
            tick()
            lastStepAt = time.elapsed
            func did(_ what: String) { if steps.last != what || !what.hasPrefix("digita") { steps.append(what) } }
            switch step.action {
            case let .openApplication(name):
                let said = TextNormalizer.normalize(name)
                guard let index = apps.firstIndex(where: { TextNormalizer.normalize($0.ref.name) == said }), let bundleID = apps[index].ref.bundleID else {
                    result = ActionExecutionResult(step: step, outcome: .failed(reason: "no such application"), duration: .zero)
                    return
                }
                did("abre \(apps[index].ref.name)")
                (result.openedApplication, result.openedApplicationWasRunning) = (apps[index].ref, apps[index].isOpen)
                apps[index].isOpen = true
                if let wait = apps[index].opensIn { coming = (bundleID, time.elapsed + wait) }
                tick()
            case let .press(combo) where combo.key == "n" && combo.modifiers == [.command]:
                guard !ownIsInFront, let index = index(order[0]), let bundleID = apps[index].ref.bundleID else { return did("cmd+n \(Self.own.name)") }
                did("cmd+n \(apps[index].ref.name)")
                switch apps[index].making {
                case let .page(after, saying): makings.append((bundleID, time.elapsed + after, saying))
                case .choice: apps[index].cursor = nil
                case .window, .nothing: break
                }
                tick()
            case let .typeText(text, _):
                result.foundItsText = type(text, step.textPlacement, did)
            case let .press(combo) where combo.key == "return":
                result.foundItsText = type("\n", step.textPlacement, did)
            default:
                did(ActionJournal.sanitizedActionLine(for: step.action) ?? "outra ação")
            }
        }
        after?(self, step.action)
        return result
    }

    /// Types as an editor does, where the step says; whether the text it goes by was there.
    private func type(_ text: String, _ placement: TextPlacement?, _ did: (String) -> Void) -> Bool? {
        if let seen, seen != order[0] {
            // The real executor brings back the application of the approved field before the keys.
            bring(seen)
            did("volta \(apps[index(seen)!].ref.name)")
        }
        let index = index(order[0])!, app = apps[index]
        did("digita \(ownIsInFront ? Self.own.name : app.ref.name)")
        typed += text
        guard !ownIsInFront, let cursor = app.cursor else { return nil }
        let kept = app.pages[cursor], caret = app.caret ?? kept.utf16.count
        let place = placement?.selection(in: kept, selected: caret..<caret), range = place?.range ?? caret..<caret
        let new = Array(((place?.before ?? "") + text).utf16)
        var units = Array(kept.utf16)
        units.replaceSubrange(range, with: new)
        apps[index].pages[cursor] = String(decoding: units, as: UTF16.self)
        // A text comes in one piece or in several, by how busy the machine is. As in an editor, the next one goes right after this one.
        apps[index].caret = range.lowerBound + new.count
        return place?.foundText
    }

    var screen: ObservationUpdate {
        lock.withLock {
            tick()
            readings += 1
            seen = order[0]
            let app = apps[index(order[0])!], ref = app.ref
            var elements = [ScreenElement(id: ElementID(rawValue: "e1"), role: .window, rawRole: "AXWindow", title: ref.name,
                                          frame: Rect(x: 0, y: 0, width: 1400, height: 900), app: ref)]
            elements += app.others
            if app.pages.indices.contains(app.shown) {
                let text = app.pages[app.shown]
                elements.append(ScreenElement(
                    id: ElementID(rawValue: "e7"), role: .textArea, rawRole: "AXTextArea", label: "Corpo",
                    value: app.tellsLengthAlone ? "<hidden len=\(text.count)>" : text, frame: Rect(x: 300, y: 80, width: 700, height: 600),
                    isFocused: app.cursor == app.shown, app: ref))
            }
            if app.cursor == nil {
                elements.append(ScreenElement(id: ElementID(rawValue: "e3"), role: .list, rawRole: "AXTable", label: "Lista",
                                              frame: Rect(x: 0, y: 80, width: 280, height: 600), isFocused: true, app: ref))
            }
            let snapshot = AccessibilitySnapshot(app: ref, windowTitle: app.title ?? ref.name, elements: elements, capturedAt: Date(timeIntervalSince1970: 1_700_000_000),
                                                 focusedElement: elements.first(where: \.isFocused)?.id)
            let metadata = ObservationMetadataExtractor.make(
                snapshot: snapshot, frontmost: ownIsInFront ? .ownProcess(Self.own) : .external(ref), image: nil,
                ownProcessID: Self.own.pid, ownBundleIdentifiers: ["dev.versailles.app"])
            return ObservationUpdate(snapshot: snapshot, elementsInvalidated: false, generation: readings, metadata: metadata)
        }
    }
}

extension ItemMac: Observer {
    func currentObservation() async throws -> ObservationUpdate {
        await whileReading?(self)
        return screen
    }
    func reobserve(after action: Action) async throws -> ObservationUpdate { try await currentObservation() }

    /// As the real one: the window and the field with the focus, with no values and no whole reading.
    func readiness(of app: AppRef, forTyping: Bool) async -> StepReadiness? {
        guard tellsReadiness else { return nil }
        let screen = screen, focused = screen.snapshot.elements.first(where: \.isFocused)
        guard screen.metadata?.focusedApp.map({ SessionCoordinator.sameApplication($0, app) }) == true, var window = screen.snapshot.elements.first,
              !forTyping || focused?.role == .textArea else { return .notReady }
        window.value = nil
        var field = focused
        field?.value = nil
        field?.id = ElementID(rawValue: "ready-focus")
        let target = field ?? window
        return .ready(ObservationUpdate(
            snapshot: AccessibilitySnapshot(app: screen.snapshot.app, windowTitle: screen.snapshot.windowTitle, elements: [window] + [field].compactMap { $0 },
                                            capturedAt: screen.snapshot.capturedAt),
            metadata: ObservationMetadata(
                focusedApp: screen.snapshot.app,
                focusedElement: ObservedFocusedElement(id: target.id, owner: screen.snapshot.app, rawRole: target.rawRole, subrole: target.subrole))))
    }
}

extension ItemMac: FrontApplicationWaiting {
    func waitUntilFront(_ app: AppRef, timeout: Duration) async -> Bool {
        let limit = time.elapsed + timeout
        while true {
            let isThere = lock.withLock { () -> Bool in
                tick()
                return !ownIsInFront && SessionCoordinator.sameApplication(apps[index(order[0])!].ref, app)
            }
            if isThere { return true }
            // To the next thing that happens, or to the end of the wait.
            let next = lock.withLock { ([coming?.at].compactMap { $0 } + plans.map(\.at)).filter { $0 > time.elapsed }.min() }
            guard let next, next <= limit else {
                time.advance(by: max(limit - time.elapsed, .zero))
                return false
            }
            time.advance(by: next - time.elapsed)
        }
    }
}

extension ItemMac: NewItemMenuProbing {
    func commandNMenuItemTitle(in app: AppRef, timeout: Duration) async -> String? {
        time.advance(by: min(menuTakes, timeout))
        return lock.withLock {
            asked.append(app.name)
            return menuTakes > timeout ? nil : apps.first { SessionCoordinator.sameApplication($0.ref, app) }?.menu
        }
    }
}

extension ItemMac: OpenApplicationsListing {
    func openApplications() async -> [AppRef] { lock.withLock { (ownIsInFront ? [Self.own] : []) + order.compactMap { index($0).map { apps[$0].ref } } } }
}

/// What is installed on it, by the names people say.
struct ItemMacCatalog: FastPathApplicationResolving {
    var installed: [FastPathApplication]
    var mail: String?
    private static let otherNames = ["notes": "com.apple.Notes", "word": "com.microsoft.Word", "textedit": "com.apple.TextEdit"]

    init(_ apps: [ItemMac.App], mail: String? = nil) {
        installed = apps.map { FastPathApplication(displayName: $0.ref.name, bundleID: $0.ref.bundleID ?? "") }
        self.mail = mail
    }

    func resolveApplication(named name: String) -> FastPathApplication? { resolveExactApplication(named: name) }
    func resolveExactApplication(named name: String) -> FastPathApplication? {
        let said = TextNormalizer.normalize(name)
        return installed.first { $0.bundleID == name || TextNormalizer.normalize($0.displayName) == said || $0.bundleID == Self.otherNames[said] }
    }
    func defaultMailApplication() -> FastPathApplication? { mail.flatMap(resolveExactApplication) }
}

extension ManualTimeSource {
    /// Time that the short waits of the session move by themselves. A limit sleeps on it until something moves it that far.
    var movedByShortWaits: TextModelWaitClock {
        let source = source
        return TextModelWaitClock(now: source.now, sleep: { deadline in
            let left = source.now().duration(to: deadline)
            guard left <= .milliseconds(200) else { return try await source.sleep(deadline) }
            try Task.checkCancellation()
            self.advance(by: max(left, .zero))
        })
    }
}
