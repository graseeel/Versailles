import Foundation
import Testing
@testable import VersaillesCore

@Test func canonicalActionLinesMatchDocumentedExamples() throws {
    let clickElementLine = try Action.click(target: .element(ElementID(rawValue: "e12")), button: .left, count: 1).line
    let clickPointLine = try Action.click(target: .point(Point(x: 640, y: 380)), button: .right, count: 2).line
    let typeLine = try Action.typeText(text: "voos para Lisboa", into: .element(ElementID(rawValue: "e7"))).line
    let pressLine = try Action.press(try KeyCombo(key: "t", modifiers: [.command])).line
    let scrollLine = try Action.scroll(target: .element(ElementID(rawValue: "e3")), dx: 0, dy: -400).line
    let openLine = try Action.openApplication(name: "Safari").line
    let waitLine = try Action.wait(milliseconds: 300).line

    #expect(clickElementLine == "click @e12")
    #expect(clickPointLine == "click 640,380 right x2")
    #expect(typeLine == #"type "voos para Lisboa" @e7"#)
    #expect(pressLine == "press cmd+t")
    #expect(scrollLine == "scroll @e3 0,-400")
    #expect(openLine == #"open "Safari""#)
    #expect(waitLine == "wait 300")
}

@Test(arguments: [("down", -600.0), ("up", 600), ("top", 100_000), ("bottom", -100_000)])
func aScrollIsReadInAWordAndKeptInNumbers(_ word: String, _ dy: Double) throws {
    let action = Action.scroll(target: .element(ElementID(rawValue: "e3")), dx: 0, dy: dy)
    #expect(Action(line: "scroll @e3 \(word)") == action)
    #expect(try action.line == "scroll @e3 0,\(Int(dy))")
    #expect(ScrollWay(dx: 0, dy: dy)?.rawValue == word)
}

@Test func onlyAScrollThatGoesUpOrDownHasAWord() {
    #expect(ScrollWay(dx: 0, dy: -20) == .down && ScrollWay(dx: 0, dy: 400) == .up)
    #expect(ScrollWay(dx: 10, dy: -20) == nil && ScrollWay(dx: 0, dy: 0) == nil)
    #expect(Action(line: "scroll @e3 Down") == nil && Action(line: "scroll @e3 left") == nil)
}

@Test func actionLineRoundTripCoversAtLeastTwentyFiveCases() throws {
    let element = ElementID(rawValue: "e42")
    let cases: [Action] = [
        .click(target: .element(element), button: .left, count: 1),
        .click(target: .point(Point(x: 640, y: 380)), button: .right, count: 2),
        .click(target: .focused, button: .middle, count: 3),
        .click(target: .point(Point(x: 12.5, y: -8.25)), button: .left, count: 4),
        .moveMouse(to: Point(x: 1, y: 2)),
        .moveMouse(to: Point(x: -10.5, y: 0)),
        .drag(from: Point(x: 10, y: 20), to: Point(x: 30, y: 40)),
        .drag(from: Point(x: -1.25, y: 2.5), to: Point(x: 300, y: 400.75)),
        .scroll(target: .element(element), dx: 0, dy: -400),
        .scroll(target: .point(Point(x: 100, y: 200)), dx: 15.5, dy: 22.25),
        .scroll(target: .focused, dx: -10, dy: 0),
        .typeText(text: "voos para Lisboa", into: .element(ElementID(rawValue: "e7"))),
        .typeText(text: "Olá, São Paulo! Ção é unicode.", into: nil),
        .typeText(text: "aspas \"duplas\" e barra \\ invertida", into: .focused),
        .typeText(text: "linha um\nlinha dois\tcom tab", into: .element(element)),
        .typeText(text: "", into: nil),
        .press(try KeyCombo(key: "return")),
        .press(try KeyCombo(key: "escape")),
        .press(try KeyCombo(key: "t", modifiers: [.command])),
        .press(try KeyCombo(key: "f5", modifiers: [.control, .option, .shift, .command])),
        .press(try KeyCombo(key: "left", modifiers: [.function])),
        .openApplication(name: "Safari"),
        .openApplication(name: "Aplicativo com espaços e acentuação"),
        .openURL(URL(string: "https://example.com/search?q=versailles")!),
        .activate(AppRef(bundleID: "com.apple.mail", name: "Mail", pid: 431)),
        .activate(AppRef(bundleID: nil, name: "Sem Bundle", pid: 999)),
        .performElementAction(ElementID(rawValue: "e9"), name: "AXPress"),
        .setValue(ElementID(rawValue: "e11"), value: "Texto em português"),
        .wait(milliseconds: 300),
        .wait(milliseconds: 0),
    ]

    #expect(cases.count >= 25)
    for action in cases {
        let line = try action.line
        let parsed = Action(line: line)
        let parsedLine = try parsed?.line
        #expect(parsed == action)
        #expect(parsedLine == line)
    }
}

@Test func actionLineParserRejectsMalformedInput() {
    #expect(Action(line: "") == nil)
    #expect(Action(line: "click") == nil)
    #expect(Action(line: "click @e1 left left") == nil)
    #expect(Action(line: "click @e1 x0") == nil)
    #expect(Action(line: "move nan,0") == nil)
    #expect(Action(line: "move inf,0") == nil)
    #expect(Action(line: "press cmd+") == nil)
    #expect(Action(line: "press cmd+not-a-key") == nil)
    #expect(Action(line: "wait -1") == nil)
    #expect(Action(line: "open-url not-a-url") == nil)
    #expect(Action(line: "open-url example.com/path") == nil)
    #expect(Action(line: #"type "unterminated"#) == nil)
}

@Test func keyComboCanonicalModifierOrderIsStable() throws {
    let combo = try KeyCombo(key: "f5", modifiers: [.command, .shift, .option, .control])
    let line = try Action.press(combo).line

    #expect(line == "press ctrl+opt+shift+cmd+f5")
}

@Test func actionLineRoundTripsCarriageReturnsAndElementIDsWithWhitespace() throws {
    let actions: [Action] = [
        .typeText(text: "linha um\r\nlinha dois", into: nil),
        .click(target: .element(ElementID(rawValue: "ax id with spaces")), button: .left, count: 1),
        .setValue(ElementID(rawValue: "id com espaços e \"aspas\""), value: "valor"),
    ]

    for action in actions {
        let line = try action.line
        let parsed = Action(line: line)
        let parsedLine = try parsed?.line
        #expect(parsed == action, "Line did not round-trip: \(line)")
        #expect(parsedLine == line)
    }
}

@Test func actionLineDistinguishesNilBundleIDFromLiteralDashBundleID() throws {
    let action = Action.activate(AppRef(bundleID: "-", name: "Dash App", pid: 42))
    let line = try action.line
    let parsed = Action(line: line)
    let parsedLine = try parsed?.line

    #expect(parsed == action)
    #expect(parsedLine == line)
}

@Test func keyComboDecodingCanonicalizesUppercaseKeys() throws {
    let data = #"{"key":"T","modifiers":["command"]}"#.data(using: .utf8)!
    let decoded = try JSONDecoder().decode(KeyCombo.self, from: data)
    let expected = try KeyCombo(key: "t", modifiers: [.command])

    #expect(decoded == expected)
}

@Test func keyComboInitThrowsInvalidInputForUnknownKey() {
    do {
        _ = try KeyCombo(key: "not-a-key")
        Issue.record("Unknown key unexpectedly constructed a KeyCombo")
    } catch let error as VersaillesError {
        guard case .invalidInput = error else {
            Issue.record("Expected invalidInput, got \(error)")
            return
        }
    } catch {
        Issue.record("Expected VersaillesError.invalidInput, got \(error)")
    }
}

@Test func actionCanonicalValidationMarksNonSerializableValuesWithoutDroppingThem() throws {
    var invalidCombo = try KeyCombo(key: "t")
    invalidCombo.key = "not-a-key"
    let invalidActions: [Action] = [
        .click(target: .focused, button: .left, count: 0),
        .moveMouse(to: Point(x: .nan, y: 0)),
        .drag(from: Point(x: 0, y: 0), to: Point(x: .infinity, y: 0)),
        .scroll(target: .focused, dx: 0, dy: .nan),
        .typeText(text: "x", into: .point(Point(x: .nan, y: 0))),
        .press(invalidCombo),
        .openURL(URL(string: "relative/path")!),
        .wait(milliseconds: -1),
    ]

    for action in invalidActions {
        #expect(action.canonicalValidationIssue != nil)
        #expect(!action.isCanonicallySerializable)
    }
}

@Test func actionValidateAndLineThrowInvalidInputWithoutCrashing() throws {
    var invalidCombo = try KeyCombo(key: "t")
    invalidCombo.key = "not-a-key"
    let invalidActions: [Action] = [
        .click(target: .focused, button: .left, count: 0),
        .typeText(text: "x", into: .point(Point(x: .infinity, y: 0))),
        .press(invalidCombo),
        .openURL(URL(string: "relative/path")!),
        .wait(milliseconds: -5),
    ]

    for action in invalidActions {
        do {
            try action.validate()
            Issue.record("Invalid action passed validation: \(action)")
        } catch let error as VersaillesError {
            guard case .invalidInput = error else {
                Issue.record("Expected invalidInput from validate, got \(error)")
                continue
            }
        } catch {
            Issue.record("Expected VersaillesError.invalidInput from validate, got \(error)")
        }

        do {
            _ = try action.line
            Issue.record("Invalid action produced a canonical line: \(action)")
        } catch let error as VersaillesError {
            guard case .invalidInput = error else {
                Issue.record("Expected invalidInput from line, got \(error)")
                continue
            }
        } catch {
            Issue.record("Expected VersaillesError.invalidInput from line, got \(error)")
        }
    }
}

@Test func actionDecodingRejectsInvalidPlannerJSONAsDataCorrupted() {
    let invalidJSON = [
        #"{"wait":{"milliseconds":-5}}"#,
        #"{"click":{"target":{"focused":{}},"button":"left","count":0}}"#,
        #"{"openURL":{"_0":"relative/path"}}"#,
        #"{"press":{"_0":{"key":"not-a-key","modifiers":[]}}}"#,
    ]

    for json in invalidJSON {
        guard let data = json.data(using: .utf8) else {
            Issue.record("Fixture was not UTF-8")
            continue
        }
        do {
            _ = try JSONDecoder().decode(Action.self, from: data)
            Issue.record("Invalid action JSON decoded successfully: \(json)")
        } catch {
            guard let decodingError = error as? DecodingError else {
                Issue.record("Expected DecodingError for \(json), got \(error)")
                continue
            }
            guard case .dataCorrupted = decodingError else {
                Issue.record("Expected dataCorrupted for \(json), got \(decodingError)")
                continue
            }
        }
    }
}

@Test func actionDecodingAcceptsValidPlannerJSON() throws {
    let data = #"{"wait":{"milliseconds":300}}"#.data(using: .utf8)!
    let decoded = try JSONDecoder().decode(Action.self, from: data)

    #expect(decoded == .wait(milliseconds: 300))
}

@Test func actionLineRoundTripsEmptyAndQuotedElementAndBundleIdentifiers() throws {
    let actions: [Action] = [
        .click(target: .element(ElementID(rawValue: "")), button: .left, count: 1),
        .performElementAction(ElementID(rawValue: "ax id\\with\"specials"), name: "AXPress"),
        .activate(AppRef(bundleID: "bundle id with spaces", name: "Odd App", pid: 7)),
        .activate(AppRef(bundleID: "", name: "Empty Bundle", pid: 8)),
    ]

    for action in actions {
        let line = try action.line
        let parsed = Action(line: line)
        let parsedLine = try parsed?.line
        #expect(action.canonicalValidationIssue == nil)
        #expect(parsed == action)
        #expect(parsedLine == line)
    }
}

@Test func actionCanonicalValidationRejectsNonNormalizedMutatedKeyCase() throws {
    var combo = try KeyCombo(key: "t", modifiers: [.command])
    combo.key = "T"
    let action = Action.press(combo)

    #expect(action.canonicalValidationIssue != nil)
    #expect(!action.isCanonicallySerializable)
}

@Test func keyComboDecodingRejectsUnknownCanonicalKey() {
    let data = #"{"key":"not-a-key","modifiers":[]}"#.data(using: .utf8)!
    var threw = false

    do {
        _ = try JSONDecoder().decode(KeyCombo.self, from: data)
    } catch {
        threw = true
    }

    #expect(threw)
}

@Test func windowsCommandValidationDependsOnSystem() throws {
    for command in WindowsCommand.allCases {
        let action = Action.press(KeyCombo(command))
        #expect(action.canonicalValidationIssue(on: .mac) != nil, "\(command)")
        #expect(!action.isCanonicallySerializable(on: .mac), "\(command)")
        #expect(throws: VersaillesError.self) { try action.validate(on: .mac) }
        #expect(throws: VersaillesError.self) { _ = try action.line(on: .mac) }

        #expect(action.canonicalValidationIssue(on: .windows) == nil, "\(command)")
        #expect(action.isCanonicallySerializable(on: .windows), "\(command)")
        try action.validate(on: .windows)
        #expect(try action.line(on: .windows) == "press \(command.rawValue)")
        #expect(Action(line: "press \(command.rawValue)", on: .windows) == action)
        #expect(Action(line: "press \(command.rawValue)", on: .mac) == nil)
        #expect(action.isCanonicallySerializable(on: .linux) == [.printScreen, .showDesktop, .startMenu].contains(command), "\(command)")
        #expect(action.isCanonicallySerializable == action.isCanonicallySerializable(on: .current), "\(command)")
    }

    var modified = KeyCombo(.hideApp)
    modified.modifiers = [.command]
    let withModifier = Action.press(modified)
    #expect(withModifier.canonicalValidationIssue(on: .mac) != nil)
    #expect(withModifier.canonicalValidationIssue(on: .windows) != nil)

    let data = #"{"press":{"_0":{"key":"hide-app","modifiers":[]}}}"#.data(using: .utf8)!
    if HostSystem.current == .windows {
        #expect(try JSONDecoder().decode(Action.self, from: data) == .press(KeyCombo(.hideApp)))
    } else {
        #expect(throws: DecodingError.self) { _ = try JSONDecoder().decode(Action.self, from: data) }
    }
}
