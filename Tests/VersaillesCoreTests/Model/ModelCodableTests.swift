import Foundation
import Testing
@testable import VersaillesCore

@Test func modelTypesRoundTripThroughJSON() throws {
    let app = AppRef(bundleID: "com.apple.mail", name: "Mail", pid: 431)
    let element = ScreenElement(
        id: ElementID(rawValue: "e1"),
        role: .button,
        rawRole: "AXButton",
        title: "Responder",
        frame: Rect(x: 10, y: 20, width: 30, height: 40),
        actions: ["AXPress"],
        parent: ElementID(rawValue: "root"),
        depth: 2,
        app: app
    )
    let snapshot = AccessibilitySnapshot(
        app: app,
        windowTitle: "Caixa de Entrada",
        elements: [element],
        capturedAt: Date(timeIntervalSince1970: 1_800_000_000),
        truncated: false,
        focusedElement: element.id
    )
    let frame = ScreenFrame(
        id: 7,
        display: DisplayID(rawValue: 1),
        capturedAt: Date(timeIntervalSince1970: 1_800_000_001),
        frameInPoints: Rect(x: 0, y: 0, width: 1440, height: 900),
        scale: 2,
        image: ImagePayload(data: Data([1, 2, 3]), mimeType: "image/jpeg", pixelWidth: 2880, pixelHeight: 1800),
        changeRatio: 0.5
    )
    let transcript = Transcript(
        id: UUID(uuidString: "00000000-0000-0000-0000-000000000001")!,
        text: "abrir o Mail",
        isFinal: true,
        locale: "pt-BR",
        confidence: 0.98,
        startedAt: Date(timeIntervalSince1970: 1_800_000_002),
        updatedAt: Date(timeIntervalSince1970: 1_800_000_003),
        providerID: "fake-stt"
    )
    let step = ActionStep(
        id: UUID(uuidString: "00000000-0000-0000-0000-000000000002")!,
        action: .click(target: .element(element.id), button: .left, count: 1),
        rationale: "Responder à mensagem",
        risk: .low,
        origin: .planner
    )

    try assertRoundTrip(snapshot)
    try assertRoundTrip(frame)
    try assertRoundTrip(transcript)
    try assertRoundTrip(step)
    try assertRoundTrip(ActionOutcome.failed(reason: "sem foco"))
    try assertRoundTrip(VersaillesError.elementNotFound(element.id))
    try assertRoundTrip(VersaillesError.system(operation: "keychain.write", code: -34_018))
}

@Test func systemErrorDescriptionContainsOnlySafeOperationAndCode() {
    let error = VersaillesError.system(operation: "keychain.write", code: -34_018)
    let description = String(describing: error)

    #expect(description.contains("keychain.write"))
    #expect(description.contains("-34018"))
    #expect(!description.contains("secret"))
    #expect(!description.contains("password"))
}


@Test func remainingCoreModelTypesRoundTripThroughJSON() throws {
    let point = Point(x: 12.5, y: -8.25)
    let size = Size(width: 640, height: 480)
    let rect = Rect(origin: point, size: size)
    let display = DisplayInfo(id: DisplayID(rawValue: 2), frame: rect, scale: 2, isMain: true)
    let app = AppRef(bundleID: "com.apple.mail", name: "Mail", pid: 431)
    let audioFormat = AudioFormat(sampleRate: 16_000, channelCount: 1, encoding: .pcmInt16)
    let audioChunk = AudioChunk(format: audioFormat, data: Data([0, 1]), hostTimeNanos: 42)
    let audioPayload = AudioPayload(data: Data([1, 2, 3]), mimeType: "audio/wav")
    let combo = try KeyCombo(key: "f5", modifiers: [.command, .shift])
    let step = ActionStep(
        id: UUID(uuidString: "00000000-0000-0000-0000-000000000030")!,
        action: .setValue(ElementID(rawValue: "e1"), value: "olá"),
        origin: .fastPath
    )
    let confirmation = ConfirmationRequest(
        id: UUID(uuidString: "00000000-0000-0000-0000-000000000031")!,
        summary: "Confirmar ação",
        risk: .medium,
        step: step,
        expiresAt: Date(timeIntervalSince1970: 1_800_000_004)
    )

    try assertRoundTrip(point)
    try assertRoundTrip(size)
    try assertRoundTrip(rect)
    try assertRoundTrip(display)
    try assertRoundTrip(app)
    try assertRoundTrip(audioFormat)
    try assertRoundTrip(audioChunk)
    try assertRoundTrip(audioPayload)
    try assertRoundTrip(combo)
    try assertRoundTrip(ActionTarget.focused)
    try assertRoundTrip(Action.press(combo))
    try assertRoundTrip(RiskLevel.high)
    try assertRoundTrip(ActionOrigin.untrusted)
    try assertRoundTrip(confirmation)
    try assertRoundTrip(AgentState.awaitingConfirmation)
    try assertRoundTrip(InterruptSource.escapeKey)
    try assertRoundTrip(InterruptSource.shortcut)
    try assertRoundTrip(Permission.inputMonitoring)
    for status in PermissionStatus.allCases {
        try assertRoundTrip(status)
    }
    #expect(PermissionStatus.allCases.contains(.unknown))
}

@Test func everyActionCaseRoundTripsThroughJSON() throws {
    let element = ElementID(rawValue: "e1")
    let combo = try KeyCombo(key: "t", modifiers: [.command])
    let actions: [Action] = [
        .click(target: .element(element), button: .right, count: 2),
        .moveMouse(to: Point(x: 10, y: 20)),
        .drag(from: Point(x: 10, y: 20), to: Point(x: 30, y: 40)),
        .scroll(target: .focused, dx: 0, dy: -400),
        .typeText(text: "olá", into: .element(element)),
        .typeText(text: "solto", into: nil),
        .press(combo),
        .openApplication(name: "Safari"),
        .openURL(URL(string: "https://example.com/search?q=versailles")!),
        .activate(AppRef(bundleID: "com.apple.mail", name: "Mail", pid: 431)),
        .performElementAction(element, name: "AXPress"),
        .setValue(element, value: "novo valor"),
        .wait(milliseconds: 300),
    ]

    #expect(actions.count == 13)
    for action in actions {
        try assertRoundTrip(action)
    }
}

@Test func identifiersEncodeAsSingleJSONValues() throws {
    let encoder = JSONEncoder()
    #expect(String(data: try encoder.encode(ElementID(rawValue: "e1")), encoding: .utf8) == #""e1""#)
    #expect(String(data: try encoder.encode(DisplayID(rawValue: 3)), encoding: .utf8) == "3")
    #expect(String(data: try encoder.encode(SecretRef(name: "provider.jev.apiKey")), encoding: .utf8) == #""provider.jev.apiKey""#)
}

@Test func stepProvenanceNormalizesReferencesToSortedUnique() {
    let provenance = StepProvenance(
        referencedElementIDs: [
            ElementID(rawValue: "e2"),
            ElementID(rawValue: "e1"),
            ElementID(rawValue: "e2"),
        ],
        textFromScreen: true,
        snapshotGeneration: 42
    )

    #expect(provenance.referencedElementIDs == [ElementID(rawValue: "e1"), ElementID(rawValue: "e2")])
    #expect(provenance.textFromScreen)
    #expect(provenance.snapshotGeneration == 42)
}

@Test func actionStepDecodesJSONWrittenBeforeProvenanceExisted() throws {
    // JSON sem a chave `provenance` (formato anterior a este campo) continua decodificando.
    let current = ActionStep(
        id: UUID(uuidString: "00000000-0000-0000-0000-000000000040")!,
        action: .wait(milliseconds: 1),
        origin: .planner,
        provenance: StepProvenance(snapshotGeneration: 3)
    )
    let data = try JSONEncoder().encode(current)
    var fields = try JSONSerialization.jsonObject(with: data) as? [String: Any]
    #expect(fields != nil)
    fields?.removeValue(forKey: "provenance")
    let legacyData = try JSONSerialization.data(withJSONObject: fields ?? {})
    let decoded = try JSONDecoder().decode(ActionStep.self, from: legacyData)

    #expect(decoded.provenance == nil)
    #expect(decoded.origin == .planner)
}

@Test func actionStepWithProvenanceRoundTripsThroughJSON() throws {
    let step = ActionStep(
        id: UUID(uuidString: "00000000-0000-0000-0000-000000000041")!,
        action: .setValue(ElementID(rawValue: "e7"), value: "texto"),
        origin: .fastPath,
        provenance: StepProvenance(
            referencedElementIDs: [ElementID(rawValue: "e7")],
            textFromScreen: true,
            snapshotGeneration: 9
        )
    )

    try assertRoundTrip(step)
}

private func assertRoundTrip<T: Codable & Equatable>(_ value: T) throws {
    let data = try JSONEncoder().encode(value)
    let decoded = try JSONDecoder().decode(T.self, from: data)
    #expect(decoded == value)
}
