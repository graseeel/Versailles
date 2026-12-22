import ApplicationServices
import Testing
import VersaillesCore
import VersaillesPlatform

@testable import VersaillesMac

@Suite("A dead handle is replaced only by the same control")
struct AccessibilityReplacementTests {
    private static let browser = AppRef(bundleID: "com.example.browser", name: "Browser", pid: 7)

    private static func element(
        _ id: String = "e1", role: ElementRole = .link, rawRole: String = "AXLink", title: String? = "Próximo vídeo",
        frame: Rect? = Rect(x: 100, y: 100, width: 200, height: 40), app: AppRef? = browser
    ) -> ScreenElement {
        var element = ScreenElement(id: ElementID(rawValue: id), role: role, rawRole: rawRole, frame: frame, app: app)
        element.title = title
        return element
    }

    /// A tree of numbered nodes: what each one holds up, and what each one is.
    private struct Tree {
        var parents: [Int: Int]
        var elements: [Int: ScreenElement]

        func find(from hit: Int, window: Int = 1, recorded: ScreenElement, outOfTimeAfter: Int = .max) -> Int? {
            var asked = 0
            return AccessibilityReplacement.find(
                from: hit, window: window, recordedRole: recorded.rawRole,
                parent: { parents[$0] },
                isSame: ==,
                role: { elements[$0]?.rawRole },
                matches: { elements[$0].map { ElementIdentity.mismatch(approved: recorded, live: $0) == nil } ?? false },
                isOutOfTime: {
                    asked += 1
                    return asked > outOfTimeAfter
                })
        }
    }

    /// Window 1, web area 2, the link 3, the text inside it 4.
    private func page(link: ScreenElement) -> Tree {
        Tree(parents: [4: 3, 3: 2, 2: 1], elements: [
            1: Self.element("w", role: .window, rawRole: "AXWindow", title: "Vídeos"),
            2: Self.element("a", role: .other, rawRole: "AXWebArea", title: nil),
            3: link,
            4: Self.element("t", role: .staticText, rawRole: "AXStaticText", title: nil),
        ])
    }

    @Test func theNodeRebuiltInTheSamePlaceIsFoundFromWhatIsInsideIt() {
        #expect(page(link: Self.element()).find(from: 4, recorded: Self.element()) == 3)
    }

    @Test("another control in its place is not it", arguments: ["title", "role", "frame"])
    func somethingElse(_ difference: String) {
        var other = Self.element()
        switch difference {
        case "title": other.title = "Vídeo anterior"
        case "role": (other.role, other.rawRole) = (.button, "AXButton")
        default: other.frame = Rect(x: 100, y: 400, width: 200, height: 40)
        }
        #expect(page(link: other).find(from: 4, recorded: Self.element()) == nil)
    }

    @Test func nothingAtThePointThatMatches() {
        #expect(page(link: Self.element()).find(from: 2, recorded: Self.element()) == nil)
    }

    @Test func twoThatMatchAreNoAnswer() {
        var tree = page(link: Self.element())
        tree.elements[4] = Self.element("inner")
        #expect(tree.find(from: 4, recorded: Self.element()) == nil)
    }

    /// The hit test answered with something of another application or window: the walk never meets the recorded one.
    @Test func anotherWindowAtThePointIsNeverUsed() {
        let tree = page(link: Self.element())
        #expect(tree.find(from: 4, window: 9, recorded: Self.element()) == nil)
    }

    @Test func runningOutOfTimeFindsNothing() {
        let tree = page(link: Self.element())
        #expect(tree.find(from: 4, recorded: Self.element(), outOfTimeAfter: 2) == nil)
        #expect(tree.find(from: 4, recorded: Self.element(), outOfTimeAfter: 5) == nil)
    }

    @Test func aSecureFieldIsNeverReplaced() {
        var field = Self.element(role: .textField, rawRole: "AXTextField", title: "Senha")
        #expect(AccessibilityReplacement.mayReplace(field, on: [field]))
        field.subrole = "AXSecureTextField"
        #expect(!AccessibilityReplacement.mayReplace(field, on: [field]))
    }

    @Test("a twin that could move into its place forbids the replacement; one of another size does not")
    func twins() {
        let archive = Self.element("e1", role: .button, rawRole: "AXButton", title: "Arquivar")
        let nextRow = Self.element("e2", role: .button, rawRole: "AXButton", title: "Arquivar",
                                   frame: Rect(x: 100, y: 160, width: 200, height: 40))
        let thumbnail = Self.element("e2", role: .button, rawRole: "AXButton", title: "Arquivar",
                                     frame: Rect(x: 100, y: 300, width: 600, height: 340))
        #expect(!AccessibilityReplacement.mayReplace(archive, on: [archive, nextRow]))
        #expect(AccessibilityReplacement.mayReplace(archive, on: [archive, thumbnail]))
    }

    @Test func aControlWithoutANameIsNotReplacedButAScrollAreaIs() {
        let button = Self.element(role: .button, rawRole: "AXButton", title: nil)
        let scroll = Self.element(role: .scrollArea, rawRole: "AXScrollArea", title: nil)
        #expect(!AccessibilityReplacement.mayReplace(button, on: [button]))
        #expect(AccessibilityReplacement.mayReplace(scroll, on: [scroll]))
        #expect(!AccessibilityReplacement.mayReplace(Self.element(app: nil), on: []))
        #expect(!AccessibilityReplacement.mayReplace(Self.element(frame: nil), on: []))
    }

    @Test("dead is a node with no role, not a busy application", arguments: [
        (AXError.invalidUIElement, nil as String?, true), (.noValue, nil, true), (.attributeUnsupported, nil, true),
        (.success, nil, true), (.success, "", true), (.success, "AXUnknown", true),
        (.success, "AXLink", false), (.success, "AXButton", false), (.cannotComplete, nil, false), (.apiDisabled, nil, false),
    ])
    func death(error: AXError, role: String?, dead: Bool) {
        #expect(AccessibilityReplacement.isDead(error: error, role: role, recordedRole: "AXLink") == dead)
    }

    @Test func anElementRecordedAsUnknownIsNotTakenForDead() {
        #expect(!AccessibilityReplacement.isDead(error: .success, role: "AXUnknown", recordedRole: "AXUnknown"))
    }

    @Test func anOrphanIsWhatItsParentNoLongerLists() {
        func isOrphan(parent: Int?, children: [Int]?) -> Bool {
            AccessibilityReplacement.isOrphan(5, parent: { _ in parent }, children: { _ in children }, isSame: ==)
        }
        #expect(!isOrphan(parent: 2, children: [4, 5]))
        #expect(isOrphan(parent: 2, children: [4, 6]))
        #expect(isOrphan(parent: nil, children: nil))
        #expect(!isOrphan(parent: 2, children: nil))
    }
}
