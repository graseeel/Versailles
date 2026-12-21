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
        #expect(ElementIdentity.mismatch(approved: text, live: live, approvedValueIsRedacted: true) == "value")
    }

    @Test func redactedValueMatchesOnlyWhatRedactsToIt() {
        let live = ScreenElement(
            id: ElementID(rawValue: "e1"), role: .staticText, rawRole: "AXStaticText", value: "Cartão 4111 1111 1111 1111"
        )
        var approved = live
        for (value, matches) in [
            (PrivacyRedactor().redactText(live.value!).text, true),
            ("<hidden len=\(live.value!.count)>", true),
            ("<hidden len=3>", false),
            ("Cartão", false),
        ] {
            approved.value = value
            let redacted = ElementIdentity.mismatch(approved: approved, live: live, approvedValueIsRedacted: true)
            #expect((redacted == nil) == matches, "\(value)")
            // Two raw readings are compared as they are.
            #expect(ElementIdentity.mismatch(approved: approved, live: live) == "value")
        }
    }

    /// V6: half of a 1200-point wide area is not "the same place".
    @Test func largeElementsDoNotGetALargeTolerance() {
        var area = approved
        area.frame = Rect(x: 0, y: 0, width: 1200, height: 800)
        var live = area
        live.frame?.origin.x = 48
        live.frame?.origin.y = 48
        #expect(ElementIdentity.mismatch(approved: area, live: live) == nil)
        live.frame?.origin.x = 49
        #expect(ElementIdentity.mismatch(approved: area, live: live) == "position")
    }

    @Test func sameCenterWithAnotherSizeIsAnotherElement() {
        let center = approved.frame!.center
        func resized(_ width: Double, _ height: Double) -> String? {
            changed { $0.frame = Rect(x: center.x - width / 2, y: center.y - height / 2, width: width, height: height) }
        }
        #expect(resized(1, 1) == "size")
        #expect(resized(2000, 1000) == "size")
        #expect(resized(39, 24) == "size")
        #expect(resized(40, 12) == nil)
        // A one-line field that grows by one line of text.
        #expect(resized(80, 48) == nil)
        #expect(resized(80, 49) == "size")
    }

    @Test func framesThatAreNotFiniteNeverMatch() {
        var broken = approved
        broken.frame = Rect(x: 0, y: 0, width: .infinity, height: .infinity)
        #expect(ElementIdentity.mismatch(approved: broken, live: approved) != nil)
        #expect(ElementIdentity.mismatch(approved: broken, live: broken) == "position")
        #expect(ElementIdentity.mismatch(approved: approved, live: broken) == "position")
    }

    @Test func applicationKnownOnOneSideOnlyIsADifference() {
        #expect(changed { $0.app = nil } == "application")
        #expect(changed { $0.app?.bundleID = "com.other" } == "application")
        // The same process seen without its bundle id.
        #expect(changed { $0.app?.bundleID = nil } == nil)
        var unowned = approved
        unowned.app = nil
        #expect(ElementIdentity.mismatch(approved: unowned, live: approved) == "application")
        #expect(ElementIdentity.mismatch(approved: unowned, live: unowned) == nil)
    }

    @Test func fieldsWithoutTitleOrLabelAreNamedByPlaceholderAndHelp() {
        var field = ScreenElement(
            id: ElementID(rawValue: "e1"), role: .textField, rawRole: "AXTextField", placeholder: "Assunto", help: "Mensagem"
        )
        var live = field
        live.placeholder = "Senha"
        #expect(ElementIdentity.mismatch(approved: field, live: live) == "placeholder")
        live.placeholder = "Assunto"
        live.help = nil
        #expect(ElementIdentity.mismatch(approved: field, live: live) == "help")

        // With a name of its own, a placeholder that rotates is not a new field.
        field.title = "Busca"
        live = field
        live.placeholder = "Outra sugestão"
        #expect(ElementIdentity.mismatch(approved: field, live: live) == nil)
    }

    @Test func secureFieldIsNeverThePlainOneItReplaced() {
        #expect(changed { $0.rawRole = "AXSecureTextField" } == "role")
    }
}
