import ApplicationServices
import Foundation
import VersaillesCore
import VersaillesPlatform
@testable import VersaillesMac

/// A browser that is not there: it answers the requests of a reading, one page tree and one search, and every request
/// takes time on its own clock.
final class FakePageBrowser: @unchecked Sendable {
    final class Node {
        let handle: AXUIElement
        var role: String
        var attributes: [String: CFTypeRef] = [:]
        var actions: [String]
        var children: [Node]
        weak var parent: Node?
        /// Within the part of the page on screen.
        var isVisible = true
        /// The search does not return it, though it is in the tree.
        var isLeftOut = false
        var isGone = false
        var isSilent = false

        fileprivate init(pid: pid_t, role: String, actions: [String], children: [Node]) {
            handle = AXUIElementCreateApplication(pid)
            self.role = role
            self.actions = actions
            self.children = children
        }
    }

    enum Search { case answers, missing, fails, empty }

    static let app = AppRef(bundleID: "org.example.browser", name: "Browser", pid: 900_000)
    var search = Search.answers
    /// Whether the search from the page goes into the pages inside it.
    var entersFrames = true
    var microsecondsPerRequest: UInt64 = 200
    /// Runs before each request, with how many were made.
    var beforeRequest: ((Int) -> Void)?
    /// Runs after a request that named the children of an element, with that element.
    var afterListing: ((Node) -> Void)?
    var focused: Node?
    private(set) var window: Node!
    private(set) var requests = 0
    private(set) var actionsAsked = 0
    private(set) var searches: [WebPageSearch] = []
    private(set) var log: [String] = []
    private var now: UInt64 = 1_000_000_000
    private var nextPID: pid_t = 900_001
    private var nodes: [AccessibilityHandle: Node] = [:]
    private let lock = NSRecursiveLock()

    func node(
        _ role: String, _ title: String? = nil, subrole: String? = nil, frame: Rect = Rect(x: 0, y: 100, width: 200, height: 20),
        actions: [String] = [], visible: Bool = true, _ children: [Node] = []
    ) -> Node {
        let node = Node(pid: nextPID, role: role, actions: actions, children: children)
        nextPID += 1
        node.isVisible = visible
        node.attributes["AXTitle"] = title.map { $0 as CFString }
        node.attributes["AXSubrole"] = subrole.map { $0 as CFString }
        var origin = CGPoint(x: frame.origin.x, y: frame.origin.y)
        var size = CGSize(width: frame.size.width, height: frame.size.height)
        node.attributes["AXPosition"] = AXValueCreate(.cgPoint, &origin)
        node.attributes["AXSize"] = AXValueCreate(.cgSize, &size)
        for child in children { child.parent = node }
        nodes[AccessibilityHandle(node.handle)] = node
        return node
    }

    func node(_ role: String, _ children: [Node]) -> Node { node(role, nil, children) }

    /// Opens a window with `children`.
    func open(_ children: [Node]) {
        window = node("AXWindow", "Window", frame: Rect(x: 0, y: 0, width: 1200, height: 800), children)
    }

    /// What the window only shows once the browser is woken.
    var asleep: Node?

    func wake() {
        lock.withLock {
            guard let page = asleep else { return }
            page.parent = window
            window.children.append(page)
            asleep = nil
        }
    }

    var isShowingItsPage: Bool { lock.withLock { window.children.contains { $0.role == "AXWebArea" && !$0.children.isEmpty } } }

    func reader(webEngines: WebEngineAccessibility? = nil, front: AppRef = FakePageBrowser.app) -> AXAccessibilityReader {
        AXAccessibilityReader(
            logSink: Log(browser: self),
            nowNanoseconds: { self.lock.withLock { self.now } },
            environment: AccessibilityProcessEnvironment(
                isProcessTrusted: { true }, frontmostApplication: { front }, isOwnProcessActive: { false }, windows: { [] }),
            webEngines: webEngines ?? WebEngineAccessibility(environment: .init(
                processStart: { _ in 1 }, bundleURL: { _ in nil }, engine: { _ in .other }, setTrue: { _, _ in .success },
                treeSize: { _ in 0 }, sleep: { _ in })),
            requests: answers()
        )
    }

    func answers() -> AccessibilityRequests {
        AccessibilityRequests(
            attribute: { element, name in self.answer { self.attribute(name, of: element) } },
            attributes: { element, names in
                self.answer {
                    let read = names.map { self.attribute($0, of: element) }
                    guard let failure = read.first(where: { $0.error == .invalidUIElement || $0.error == .cannotComplete })
                    else { return (read.map { $0.value ?? kCFNull }, .success) }
                    return (nil, failure.error)
                }
            },
            actionNames: { element in
                self.answer {
                    self.actionsAsked += 1
                    return self.nodes[AccessibilityHandle(element)]?.actions
                }
            },
            search: { page, search in self.answer { self.find(search, in: page) } }
        )
    }

    static let observation = AccessibilityQuery(
        app: app, maxElements: 500, maxDepth: 40, interactiveOnly: false, includeOffscreen: false)

    private struct Log: LogSink {
        let browser: FakePageBrowser
        func log(_: LogLevel, category _: String, _ message: String) { browser.lock.withLock { browser.log.append(message) } }
    }

    private func answer<T>(_ body: () -> T) -> T {
        lock.withLock {
            requests += 1
            now += microsecondsPerRequest * 1_000
            beforeRequest?(requests)
            return body()
        }
    }

    private func attribute(_ name: String, of element: AXUIElement) -> (value: CFTypeRef?, error: AXError) {
        guard let node = nodes[AccessibilityHandle(element)] else {
            switch name {
            case "AXFocusedWindow": return (window.handle, .success)
            case "AXFocusedUIElement": return focused.map { ($0.handle, .success) } ?? (nil, .noValue)
            case "AXWindows": return ([window.handle] as CFArray, .success)
            default: return (nil, .noValue)
            }
        }
        if node.isGone { return (nil, .invalidUIElement) }
        if node.isSilent { return (nil, .cannotComplete) }
        switch name {
        case "AXRole": return (node.role as CFString, .success)
        case "AXChildren":
            defer { afterListing?(node) }
            return (node.children.filter { !$0.isGone }.map(\.handle) as CFArray, .success)
        case "AXParent": return node.parent.map { ($0.handle, .success) } ?? (nil, .noValue)
        default: return node.attributes[name].map { ($0, .success) } ?? (nil, .noValue)
        }
    }

    private func find(_ asked: WebPageSearch, in page: AXUIElement) -> (found: [AXUIElement]?, error: AXError) {
        searches.append(asked)
        switch search {
        case .missing: return (nil, .parameterizedAttributeUnsupported)
        case .fails: return (nil, .cannotComplete)
        case .empty: return ([], .success)
        case .answers: break
        }
        guard let page = nodes[AccessibilityHandle(page)] else { return (nil, .invalidUIElement) }
        var found: [AXUIElement] = []
        func visit(_ node: Node) {
            for child in node.children where !child.isGone {
                if child.role == "AXWebArea", !entersFrames { continue }
                let isWanted = switch asked.kind {
                case .everything: true
                case .controls: Self.controls.contains(child.role)
                case .links: child.role == "AXLink"
                case .texts: child.role == "AXStaticText"
                case .textFields: ["AXTextField", "AXTextArea", "AXComboBox"].contains(child.role)
                case .frames: child.role == "AXWebArea"
                }
                if isWanted, !child.isLeftOut, child.isVisible || !asked.visibleOnly { found.append(child.handle) }
                visit(child)
            }
        }
        visit(page)
        return (Array(found.prefix(asked.limit)), .success)
    }

    private static let controls: Set<String> = ["AXButton", "AXSlider", "AXCheckBox", "AXPopUpButton", "AXTextField"]
}
