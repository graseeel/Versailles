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

    private static func display(_ name: String, _ body: (inout ScreenElement) -> Void = { _ in }) -> ScreenElement {
        var display = ScreenElement(
            id: ElementID(rawValue: "42,7,4,4"), role: .staticText, rawRole: "AXStaticText", title: name,
            frame: Rect(x: 10, y: 80, width: 320, height: 70), app: AppRef(bundleID: "calculator", name: "Calculator", pid: 7))
        body(&display)
        return display
    }

    /// The names that Calculator on Windows gives its display while a sum is typed.
    @Test(arguments: [
        ("Display is 0", "Display is 8"), ("A exibição é 8", "A exibição é 85"), ("A exibição é 85", "A exibição é 2"), ("Display is 85", "Display is 2,380"),
        ("A exibição é 28", "A exibição é 2.380"), ("Display is 3", "Display is 3 point"), ("Display is 3 point", "Display is 3.5"),
        ("Display is 5", "Display is -5"), ("Display is 9", "Display is 1.2e+20"), ("0", "8"), ("A exibição é 1.000", "A exibição é 10\u{A0}000"),
    ])
    func aDisplayIsTheSameOneWithAnotherNumber(_ was: String, _ now: String) {
        #expect(ElementIdentity.mismatch(approved: Self.display(was), live: Self.display(now)) == "title", "for a click or a deletion it is another one")
        #expect(ElementIdentity.isDisplay(Self.display(was), nowShowing: Self.display(now)))
    }

    @Test(arguments: [
        ("Display is 8", "Memory is 8"), ("Display is 8", "Display is"), ("Inbox", "Trash"), ("Message 3 of 10", "Message 4 of 10"),
        ("R$ 50 for Ana Lima", "R$ 500 for Bia Reis"), ("R$ 50", "R$ 500 for Bia Reis"), ("Cannot divide by zero", "Display is 8"),
    ])
    func otherWordsAreAnotherElement(_ was: String, _ now: String) {
        #expect(!ElementIdentity.isDisplay(Self.display(was), nowShowing: Self.display(now)))
    }

    @Test func aDisplayHasToBeTheVerySameElementInAllTheRest() {
        let was = Self.display("Display is 8")
        let others: [(inout ScreenElement) -> Void] = [
            { $0.id = ElementID(rawValue: "42,7,4,5") }, { $0.app?.pid = 8 }, { $0.app = nil }, { $0.label = "Total" }, { $0.subrole = "AXSecureTextField" },
            { $0.rawRole = "AXHeading" }, { $0.frame?.origin.y += 200 }, { $0.frame = nil },
        ]
        for (index, other) in others.enumerated() {
            #expect(!ElementIdentity.isDisplay(was, nowShowing: Self.display("Display is 85", other)), "\(index)")
        }
        // Which row, which button and which field it is, the name says.
        for (role, raw) in [(ElementRole.row, "AXRow"), (.cell, "AXCell"), (.button, "AXButton"), (.link, "AXLink"), (.textField, "AXTextField"), (.other, "AXTab")] {
            let kind = { (one: inout ScreenElement) in (one.role, one.rawRole) = (role, raw) }
            #expect(!ElementIdentity.isDisplay(Self.display("Item 3", kind), nowShowing: Self.display("Item 4", kind)), "\(raw)")
        }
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
