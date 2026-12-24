import Foundation
import Testing
import VersaillesCore
@testable import VersaillesRuntime

/// "Post" is what a button does or what something is done to, by where it stands in the label.
@Suite("Buttons about a post: the ones that publish ask, the others do not")
struct PostButtonsTests {
    private static let app = AppRef(bundleID: "dev.test.browser", name: "Browser", pid: 3)

    private static func field(_ value: String?, label: String = "Escreva algo", role: ElementRole = .textArea, inPage: Bool = true) -> ScreenElement {
        ScreenElement(id: ElementID(rawValue: "field"), role: role, rawRole: role == .textArea ? "AXTextArea" : "AXTextField", label: label, value: value,
                      parent: ElementID(rawValue: inPage ? "page" : "window"), depth: inPage ? 2 : 1, app: app)
    }

    private static func runs(
        _ label: String, help: String? = nil, _ speaker: RequestSpeaker, opensAReply: Bool = false, approved: Bool = false, inDoubt: Bool = false,
        origin: ActionOrigin = .fastPath, beside others: [ScreenElement] = [], injection: Double? = nil
    ) async -> Bool {
        func holder(_ id: String, _ raw: String, _ role: ElementRole, depth: Int, parent: String?) -> ScreenElement {
            ScreenElement(id: ElementID(rawValue: id), role: role, rawRole: raw, parent: parent.map(ElementID.init(rawValue:)), depth: depth, app: app)
        }
        let button = ScreenElement(id: ElementID(rawValue: "button"), role: .button, rawRole: "AXButton", label: label, help: help,
                                   frame: Rect(x: 0, y: 0, width: 90, height: 30), actions: ["AXPress"], parent: ElementID(rawValue: "page"), depth: 2, app: app)
        let outside = others.filter { $0.depth == 1 }, inside = others.filter { $0.depth != 1 }
        let elements = [holder("window", "AXWindow", .window, depth: 0, parent: nil)] + outside
            + [holder("page", "AXWebArea", .other, depth: 1, parent: "window"), button] + inside
        var step = LoopTestFixtures.step(.performElementAction(button.id, name: "AXPress"), origin: origin)
        step.opensAReply = opensAReply
        step.finishesWhatWasApproved = approved
        step.mayBeAnotherItem = inDoubt
        let decision = await SafetyStepGate(preferencesStore: InMemoryConfirmationPreferencesStore()).evaluate(
            step: step,
            context: StepGateContext(
                snapshot: AccessibilitySnapshot(app: app, windowTitle: "Página", elements: elements, capturedAt: Date(timeIntervalSince1970: 1_000)),
                focusedApp: app, injectionProbability: injection, url: URL(string: "https://site.example/"),
                userRequestText: "comenta nesse post: oi", turnID: UUID(), speaker: speaker, isWebPage: true))
        return decision == .allow
    }

    private static let ways: [RequestSpeaker] = [.person, .caller, .anyone, .loudspeaker]

    @Test(arguments: ["Salvar post", "Salvar este post", "Guardar post", "Save post", "Save this post", "Bookmark post", "Unsave post", "Salvar post (s)",
                      "Salvar post de Débora Lima"])
    func savingAPostRuns(_ label: String) async {
        for way in Self.ways { #expect(await Self.runs(label, way), "\(label) \(way)") }
    }

    /// Nothing is published by them; over sound they wait like any button not known to be harmless.
    @Test(arguments: ["Curtir comentário", "Like comment", "Like this reply", "Traduzir post", "Translate post", "Explique este post", "Explain this post",
                      "Ocultar tweet", "Hide reply"])
    func whatIsDoneToAPostSendsNothing(_ label: String) async {
        for way in [RequestSpeaker.person, .caller, .anyone] { #expect(await Self.runs(label, way), "\(label) \(way)") }
    }

    @Test(arguments: ["Post", "Post reply", "Postar", "Tweet", "Save and post", "Save & post", "Save, post", "Save / Post", "Save. Post",
                      "Salvar e publicar", "Salvar post e responder", "Save post and reply", "Post comment", "Save comment", "Like and comment",
                      "Curtir e comentar", "Delete post", "Pin post", "Share post"])
    func whatPublishesAsks(_ label: String) async {
        for way in [RequestSpeaker.caller, .anyone, .loudspeaker] { #expect(await !Self.runs(label, way), "\(label) \(way)") }
        #expect(await Self.runs(label, .person), "with the shortcut it runs as before")
    }

    /// By the name alone they may publish or open where to write. With nothing written on the page they open.
    @Test(arguments: ["Responder", "Comentar", "Reply", "Comment"])
    func withNothingWrittenTheyOnlyOpen(_ label: String) async {
        for way in [RequestSpeaker.person, .caller, .anyone] {
            for origin in [ActionOrigin.fastPath, .planner] {
                #expect(await Self.runs(label, way, origin: origin), "\(way) \(origin)")
                #expect(await Self.runs(label, way, origin: origin, beside: [Self.field("")]), "\(way) \(origin)")
            }
        }
        for way in [RequestSpeaker.caller, .anyone] {
            #expect(await !Self.runs(label, way, beside: [Self.field("Rascunho")]), "\(way)")
            #expect(await !Self.runs(label, way, beside: [Self.field(nil)]), "\(way): the field does not say what it holds")
            #expect(await !Self.runs(label, way, injection: 0.6), "\(way): a suspicious page")
        }
        for way in [RequestSpeaker.overheard, .loudspeaker] { #expect(await !Self.runs(label, way), "\(way)") }
        #expect(await !Self.runs(label, .person, origin: .untrusted))
    }

    @Test func aButtonWithTwoNamesIsTheOneThatPublishes() async {
        #expect(await !Self.runs("Salvar post", help: "Post now", .caller))
        #expect(await Self.runs("Salvar post", help: "Para ler depois", .caller))
    }

    @Test func openingAReplyRunsWhenNothingCouldBeSent() async {
        let address = Self.field("site.example", label: "Endereço", role: .textField, inPage: false)
        let search = Self.field("foguete", label: "Buscar", role: .textField)
        for way in Self.ways {
            #expect(await Self.runs("Responder", way, opensAReply: true, beside: [Self.field("")]), "\(way)")
            #expect(await Self.runs("10 respostas. Responder", way, opensAReply: true, beside: [address]), "\(way)")
            #expect(await Self.runs("Reply", way, opensAReply: true, beside: [search]), "\(way)")
        }
    }

    @Test func openingAReplyAsksOtherwise() async {
        let dialog = ScreenElement(id: ElementID(rawValue: "dialog"), role: .group, rawRole: "AXGroup", subrole: "AXApplicationDialog",
                                   parent: ElementID(rawValue: "page"), depth: 2, app: Self.app)
        for way in [RequestSpeaker.caller, .anyone, .loudspeaker] {
            #expect(await !Self.runs("Responder", way, opensAReply: true, beside: [Self.field("Rascunho")]), "\(way)")
            #expect(await !Self.runs("Responder", way, opensAReply: true, beside: [dialog]), "\(way)")
            #expect(await !Self.runs("Responder", way, opensAReply: true, origin: .planner, beside: [Self.field("Rascunho")]), "a model cannot say so")
            #expect(await !Self.runs("Pagar", way == .caller ? .caller : .loudspeaker, opensAReply: true), "another reason still asks")
        }
    }

    @Test func aYesCoversTheSameActOnly() async {
        for way in Self.ways { #expect(await Self.runs("Repostar", way, approved: true, origin: .planner), "\(way)") }
        #expect(await !Self.runs("Repostar", .caller, origin: .planner))
        #expect(await !Self.runs("Pagar", .caller, approved: true, origin: .planner))
        #expect(await !Self.runs("Repostar", .caller, approved: true, origin: .untrusted))
        #expect(await !Self.runs("Responder", .caller, opensAReply: true, injection: 0.99))
    }

    /// The page was read halfway: what would run asks, and what asks or is refused still does.
    @Test(arguments: ["Repostar", "Responder", "Repost", "Reply"])
    func aDoubtOnlyAddsAQuestion(_ label: String) async {
        for way in Self.ways {
            #expect(await !Self.runs(label, way, inDoubt: true), "\(way)")
            #expect(await !Self.runs(label, way, approved: true, inDoubt: true, origin: .planner), "\(way)")
        }
        #expect(await Self.runs(label, .person))
    }

    @Test func nothingWrittenCanGrantIt() throws {
        var step = LoopTestFixtures.step(.wait(milliseconds: 1), origin: .fastPath)
        (step.opensAReply, step.finishesWhatWasApproved, step.mayBeAnotherItem) = (true, true, true)
        let decoded = try JSONDecoder().decode(ActionStep.self, from: JSONEncoder().encode(step))
        #expect(!decoded.opensAReply && !decoded.finishesWhatWasApproved && !decoded.mayBeAnotherItem)
    }
}
