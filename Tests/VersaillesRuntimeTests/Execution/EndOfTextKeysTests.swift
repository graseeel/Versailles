import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
import VersaillesTestSupport
@testable import VersaillesRuntime

/// Command-End only scrolls a text of a Mac. What is asked with it is the end of the text, where the next words go.
@Suite("The start and the end of a text, by the keys")
struct EndOfTextKeysTests {
    private static let list = "Lista de compras: arroz, feijão e leite."

    private static func press(
        _ combo: KeyCombo, in app: AppRef, by reader: any AccessibilityReader, _ input: any InputDriver,
        target: ScreenElement? = nil, system: HostSystem = .current
    ) async -> ActionOutcome {
        let executor = ActionExecutor(
            input: input, applications: FakeApplicationController(runningApplications: [app]), accessibility: reader, clock: RecordingClock(),
            style: { ActionStyle(typingMode: .fastTyping, visibility: .foreground) }, system: system)
        let step = ActionStep(id: UUID(), action: .press(combo), origin: .planner)
        return await executor.executeStep(step, approvedTarget: target, approvedDropTarget: nil, approvedApplication: app).outcome
    }

    #if os(Windows)
    /// There Control with Home or End goes to the start or the end of the text, and with Shift selects up to it.
    @Test(arguments: ["home", "end"], [[.command], [.command, .shift], [.control]] as [Set<Modifier>])
    func inATextTheyAreAsTheyCame(_ key: String, _ modifiers: Set<Modifier>) async throws {
        let editor = EditorOnScreen(Self.list, corrections: .none), combo = try KeyCombo(key: key, modifiers: modifiers)
        #expect(await Self.press(combo, in: editor.app, by: editor, editor) == .success)
        let line = try Action.press(combo).line
        #expect(editor.sent.map { "press " + $0 } == [line])
    }
    #else
    /// The model asks for the end of the text with the keys of another system, in a document that was just opened.
    @Test(arguments: ["cmd+end", "ctrl+end"]) func whatIsTypedNextGoesToTheEnd(_ keys: String) async {
        let note = "Fui à feira e esqueci a lista.", editor = EditorOnScreen(note, corrections: .none), desk = Desk(editor, plans: ["press \(keys)\ntype \"macarrão\" focused\ndone"])
        editor.goToTheTop()
        await desk.say("bota macarrão no final")
        #expect(editor.text.hasPrefix(note) && editor.text.hasSuffix("macarrão"), "\(editor.text)")
    }

    @Test func whatIsTypedNextGoesToTheTop() async {
        let editor = EditorOnScreen(Self.list, corrections: .none), desk = Desk(editor, plans: ["press cmd+home\ntype \"Mercado \" focused\ndone"])
        await desk.say("põe Mercado no começo")
        #expect(editor.text.hasPrefix("Mercado") && editor.text.hasSuffix(Self.list), "\(editor.text)")
    }

    @Test(arguments: [("end", Modifier.command, "down"), ("end", .control, "down"), ("home", .command, "up"), ("home", .control, "up")])
    func inATextTheyAreTheArrows(_ key: String, _ modifier: Modifier, _ arrow: String) async throws {
        for shifts in [false, true] {
            let editor = EditorOnScreen(Self.list, corrections: .none), combo = try KeyCombo(key: key, modifiers: shifts ? [modifier, .shift] : [modifier])
            #expect(await Self.press(combo, in: editor.app, by: editor, editor) == .success)
            let expected = try KeyCombo(key: arrow, modifiers: shifts ? [.command, .shift] : [.command])
            let line = try Action.press(expected).line
            #expect(editor.sent.map { "press " + $0 } == [line])
        }
    }

    /// The first cell of a sheet, the last row of a list and the bottom of a page have keys of their own, and so have a shell and the
    /// applications that move their cursor with them.
    @Test(arguments: [
        ("AXTable", ElementRole.other, "com.example.sheet", "end"), ("AXCell", .cell, "com.example.sheet", "end"), ("AXOutline", .list, "com.example.list", "end"),
        ("AXWebArea", .other, "com.example.browser", "end"), ("AXComboBox", .comboBox, "com.example.browser", "end"), ("AXTextArea", .textArea, "com.apple.Terminal", "end"),
        ("AXTextArea", .textArea, "com.microsoft.Word", "end"), ("AXTextArea", .textArea, "com.jetbrains.intellij", "end"), ("AXTextArea", .textArea, "com.example.editor", "down"),
        ("AXTextField", .textField, "com.example.form", "down"),
    ])
    func whereTheFocusIs(_ rawRole: String, _ role: ElementRole, _ bundleID: String, _ sent: String) async throws {
        let app = AppRef(bundleID: bundleID, name: "App", pid: 720), driver = FakeInputDriver()
        let focused = ScreenElement(id: ElementID(rawValue: "e1"), role: role, rawRole: rawRole, label: "Aqui", value: "Um texto", frame: Rect(x: 0, y: 0, width: 400, height: 300),
                                    isEnabled: true, isFocused: true, actions: [], app: app)
        let reader = FakeAccessibilityReader(snapshots: [AccessibilitySnapshot(app: app, windowTitle: "Janela", elements: [focused], capturedAt: Date(timeIntervalSince1970: 0), focusedElement: focused.id)])
        let combo = try KeyCombo(key: "end", modifiers: [.command]), expected = try KeyCombo(key: sent, modifiers: [.command])
        #expect(await Self.press(combo, in: app, by: reader, driver, target: focused) == .success)
        let pressed = driver.recordedPrimitives().compactMap { primitive -> KeyCombo? in if case let .press(combo) = primitive { combo } else { nil } }
        #expect(pressed == [expected])
    }
    #endif

    /// Nobody knows where the focus is, or the Finder is there, where the arrow opens what is selected: the field that had it before says nothing.
    @Test func withNoAnswerItGoesAsItCame() async throws {
        let combo = try KeyCombo(key: "end", modifiers: [.command]), line = try Action.press(combo).line
        let busy = EditorOnScreen(Self.list, corrections: .none), field = busy.screen.snapshot.elements.first
        busy.stopsAnsweringTheFocus()
        #expect(await Self.press(combo, in: busy.app, by: busy, busy, target: field) == .success)
        #expect(busy.sent.map { "press " + $0 } == [line])
        let finder = EditorOnScreen("Relatório.txt", corrections: .none, app: AppRef(bundleID: "com.apple.finder", name: "Finder", pid: 720))
        #expect(await Self.press(combo, in: finder.app, by: finder, finder) == .success)
        #expect(finder.sent.map { "press " + $0 } == [line])
    }

    /// In an empty box of a chat the arrow up opens the last message that was sent, and a cell of a sheet has a last cell to go to.
    @Test func whereThereIsNoTextToGoTo() async throws {
        for (text, label, app) in [("", "Mensagem", "com.example.chat"), ("  \n", nil, "com.example.chat"), ("Total", "B12", "com.google.Chrome"), ("Total", "Célula AA7", "com.example.sheet")] as [(String, String?, String)] {
            for key in ["home", "end"] {
                let combo = try KeyCombo(key: key, modifiers: [.command]), line = try Action.press(combo).line
                let editor = EditorOnScreen(text, label: label, height: 40, corrections: .none, app: AppRef(bundleID: app, name: "App", pid: 720))
                #expect(await Self.press(combo, in: editor.app, by: editor, editor) == .success)
                #expect(editor.sent.map { "press " + $0 } == [line], "\(text) \(label ?? "")")
            }
        }
    }

    /// Any other key goes as it came: End by itself, a page further, a shortcut.
    @Test(arguments: [("page-down", [Modifier.command]), ("down", [.command]), ("s", [.command]), ("end", [.command, .option]), ("end", []), ("home", []), ("end", [.shift])] as [(String, [Modifier])])
    func anyOtherKeyIsAsItCame(_ key: String, _ modifiers: [Modifier]) async throws {
        let editor = EditorOnScreen(Self.list, corrections: .none), combo = try KeyCombo(key: key, modifiers: Set(modifiers))
        #expect(await Self.press(combo, in: editor.app, by: editor, editor, target: editor.screen.snapshot.elements.first) == .success)
        let line = try Action.press(combo).line
        #expect(editor.sent.map { "press " + $0 } == [line])
    }

    @Test("Page-end keys read the screen to focus the page only on Windows")
    func pageEndReadsTheScreenOnlyOnWindows() async throws {
        let app = AppRef(bundleID: "com.example.browser", name: "Browser", pid: 721)
        let page = ScreenElement(
            id: ElementID(rawValue: "page"), role: .other, rawRole: "AXWebArea", label: "Página",
            frame: Rect(x: 0, y: 80, width: 1200, height: 800), isEnabled: true, actions: ["AXFocus"], app: app
        )
        let button = ScreenElement(
            id: ElementID(rawValue: "b1"), role: .button, rawRole: "AXButton", label: "Menu",
            frame: Rect(x: 20, y: 10, width: 80, height: 30), isEnabled: true, isFocused: true, actions: ["AXPress"], app: app
        )
        let screen = AccessibilitySnapshot(
            app: app, windowTitle: "Página", elements: [page, button],
            capturedAt: Date(timeIntervalSince1970: 0), focusedElement: button.id
        )
        let cases: [(KeyCombo, ScreenElement?)] = [
            (try KeyCombo(key: "down", modifiers: [.command]), nil),
            (try KeyCombo(key: "end"), button),
        ]
        for (combo, target) in cases {
            for system in HostSystem.allCases {
                let reader = FakeAccessibilityReader(snapshots: [screen], frontmost: app)
                let driver = FakeInputDriver()
                #expect(await Self.press(combo, in: app, by: reader, driver, target: target, system: system) == .success, "\(system) \(combo)")
                #expect(driver.recordedPrimitives() == [.press(combo)], "\(system) \(combo)")
                if system != .windows {
                    #expect(reader.recordedQueries().isEmpty, "\(combo)")
                    #expect(reader.recordedActions().isEmpty, "\(combo)")
                } else {
                    #expect(reader.recordedQueries().count == 1, "\(combo)")
                    #expect(reader.recordedActions() == [RecordedAccessibilityAction(kind: .perform, element: page.id, value: "AXFocus")], "\(combo)")
                }
            }
        }
    }
}
