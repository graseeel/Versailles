import Testing
import VersaillesCore
import VersaillesPlatform

@Suite("ElementIdentity")
struct ElementIdentityTests {
    private let approved = ScreenElement(
        id: ElementID(rawValue: "e12"),
        role: .button,
        rawRole: "AXButton",
        title: "Save",
        label: "Save document",
        value: "1",
        frame: Rect(x: 100, y: 100, width: 80, height: 24),
        app: AppRef(bundleID: "com.example", name: "Example", pid: 7)
    )

    private func changed(_ body: (inout ScreenElement) -> Void) -> String? {
        var live = approved
        body(&live)
        return ElementIdentity.mismatch(approved: approved, live: live)
    }

    @Test func idValueFocusAndStateAreNotIdentity() {
        #expect(changed {
            $0.id = ElementID(rawValue: "pin-1")
            $0.value = "2"
            $0.isFocused = true
            $0.isEnabled = false
        } == nil)
    }

    @Test func everyIdentityAttributeIsCompared() {
        #expect(changed { $0.rawRole = "AXCheckBox" } == "role")
        #expect(changed { $0.subrole = "AXSecureTextField" } == "subrole")
        #expect(changed { $0.title = "Delete" } == "title")
        #expect(changed { $0.label = nil } == "label")
        #expect(changed { $0.app?.pid = 8 } == "application")
    }

    @Test func positionToleratesSmallMovesOnly() {
        #expect(changed { $0.frame?.origin.y += 12 } == nil)
        #expect(changed { $0.frame?.origin.y += 13 } == "position")
        #expect(changed { $0.frame?.origin.x += 40 } == nil)
        #expect(changed { $0.frame?.origin.x += 41 } == "position")
        #expect(changed { $0.frame = nil } == "position")
    }

    @Test func untitledStaticTextIsNamedByItsValue() {
        let text = ScreenElement(id: ElementID(rawValue: "e1"), role: .staticText, rawRole: "AXStaticText", value: "Inbox")
        var live = text
        live.value = "Trash"
        #expect(ElementIdentity.mismatch(approved: text, live: live) == "value")
        #expect(ElementIdentity.mismatch(approved: text, live: live, comparesTextValue: false) == nil)
    }
}
