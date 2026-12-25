import Foundation
import Testing
@testable import VersaillesCore

/// A text that gives way to another: whether anybody is asked goes by whose text it was and by who may have spoken.
@Suite("A text of the assistant's that gives way to another")
struct ItsOwnTextTests {
    private static let app = AppRef(bundleID: "dev.test.notes", name: "Notes", pid: 3)
    private static let poem = "O mar acorda cedo\ne chama a lua\n\nA lua responde\ncom prata e sal"
    private static let editor: Set<SensitiveFlow> = [.documentEditing, .plainReturn]

    /// All of it another, a part of it gone, and all of it set at once.
    enum Way: CaseIterable { case whole, part, value }

    private static func step(_ way: Way, itsOwn: Bool, text: String? = nil) -> ActionStep {
        let new = text ?? (way == .part ? "O mar acorda cedo\ne chama a lua" : "A chuva desce a rua")
        let action = way == .value ? Action.setValue(ElementID(rawValue: "b"), value: new) : .typeText(text: new, into: .focused)
        var step = ActionStep(id: UUID(), action: action, origin: .planner)
        step.textPlacement = way == .whole ? .replacing(poem) : .instead(of: poem)
        // As the loop marks them (`SessionCoordinator`).
        step.takesOnlyItsOwnText = itsOwn
        step.replacesFieldText = way == .value && !itsOwn
        return step
    }

    private static func verdict(
        _ step: ActionStep, _ said: String, by speaker: RequestSpeaker, field: String = "Corpo", flows: Set<SensitiveFlow> = editor, asks: Bool = true
    ) -> SafetyVerdictKind {
        let body = ScreenElement(id: ElementID(rawValue: "b"), role: .textArea, rawRole: "AXTextArea", label: field, value: poem,
                                 frame: Rect(x: 0, y: 0, width: 600, height: 400), isFocused: true, app: app)
        return SafetyGate().evaluate(
            step: step, context: SafetyContext(target: TargetContext(app: app, element: body, sensitiveFlows: flows), now: Date(timeIntervalSince1970: 0)), taint: .clean,
            asksBefore: [.deletePermanently, .passwordManagersAndInstallers], requestText: said, speaker: speaker, asksWithoutShortcut: asks).verdict
    }

    /// The person, or somebody in the room who talks to it, is not asked about what it has just written.
    @Test(arguments: Way.allCases, ["faz um poema maior", "make the poem longer"])
    func whoeverTalksToItIsNotAskedAboutItsOwnText(_ way: Way, _ said: String) {
        for asks in [true, false] {
            for speaker in [RequestSpeaker.person, .caller, .anyone] {
                #expect(Self.verdict(Self.step(way, itsOwn: true), said, by: speaker, asks: asks) == .allow, "\(speaker)")
            }
            // What is not known to be its own is the person's: only a change of that very text goes with no question.
            let isTheChangeTheyAskFor = way != .whole && said == "make the poem longer"
            #expect(Self.verdict(Self.step(way, itsOwn: false), said, by: .anyone, asks: asks) == (isTheChangeTheyAskFor ? .allow : .confirm))
        }
    }

    /// Words that may be for somebody else, and what the Mac may be playing, take nothing away without a yes.
    @Test(arguments: Way.allCases, ["faz um poema maior", "make the poem longer"])
    func wordsThatMayNotBeForItAskAboutAnyText(_ way: Way, _ said: String) {
        for speaker in [RequestSpeaker.overheard, .loudspeaker] {
            for itsOwn in [true, false] { #expect(Self.verdict(Self.step(way, itsOwn: itsOwn), said, by: speaker) == .confirm, "\(speaker) \(itsOwn)") }
        }
    }

    /// Whose text goes answers for that alone: who is paid, and a line break that sends, are asked about as before.
    @Test func anyOtherReasonStillAsks() {
        for field in ["Valor", "Payee"] {
            for way in Way.allCases { #expect(Self.verdict(Self.step(way, itsOwn: true), "faz maior", by: .anyone, field: field) == .confirm, "\(field) \(way)") }
        }
        let twoLines = Self.step(.whole, itsOwn: true, text: "A chuva desce a rua\ne lava o chão")
        #expect(Self.verdict(twoLines, "faz maior", by: .anyone) == .allow)
        #expect(Self.verdict(twoLines, "faz maior", by: .anyone, flows: [.messaging]) == .confirm)
    }

    /// No model, and nothing that was kept, can say that a text is the assistant's.
    @Test func theMarkIsNeverRead() throws {
        let kept = try JSONEncoder().encode(Self.step(.whole, itsOwn: true))
        #expect(try JSONDecoder().decode(ActionStep.self, from: kept).takesOnlyItsOwnText == false)
        #expect(!String(decoding: kept, as: UTF8.self).contains("takesOnlyItsOwnText"))
        var told = try #require(JSONSerialization.jsonObject(with: kept) as? [String: Any])
        told["takesOnlyItsOwnText"] = true
        #expect(try JSONDecoder().decode(ActionStep.self, from: JSONSerialization.data(withJSONObject: told)).takesOnlyItsOwnText == false)
    }
}
