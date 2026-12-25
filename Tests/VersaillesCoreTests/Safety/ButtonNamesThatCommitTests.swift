import Foundation
import Testing
@testable import VersaillesCore

/// Names of buttons that say in other words what a known one does: the click on each is judged like the click on that one.
@Suite("Buttons that sign, let somebody in or offer money")
struct ButtonNamesThatCommitTests {
    private static let app = AppRef(bundleID: "dev.test.browser", name: "Browser", pid: 3)
    private static let choices: [Set<ConfirmationCategory>] = [[.deletePermanently, .passwordManagersAndInstallers], [.payOrBuy], Set(ConfirmationCategory.allCases)]

    private static func judge(_ name: String, _ role: ElementRole = .button, by speaker: RequestSpeaker, origin: ActionOrigin = .fastPath, before: Set<ConfirmationCategory> = choices[0], asks: Bool = true) -> SafetyEvaluation {
        let element = ScreenElement(id: ElementID(rawValue: "b"), role: role, rawRole: [.link: "AXLink", .image: "AXImage", .row: "AXRow"][role] ?? "AXButton", label: name, app: app)
        return SafetyGate().evaluate(
            step: ActionStep(id: UUID(uuid: (0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 1)), action: .click(target: .element(element.id), button: .left, count: 1), origin: origin),
            context: SafetyContext(target: TargetContext(app: app, url: URL(string: "https://site.example/home"), element: element, isWebPage: true), now: Date(timeIntervalSince1970: 0)),
            taint: .clean, asksBefore: before, requestText: "clica em \(name.lowercased())", speaker: speaker, asksWithoutShortcut: asks)
    }

    @Test("judged like the button it stands for", arguments: [
        ("Sign", "Assinar"), ("Sign document", "Assinar documento"), ("Sign contract", "Assinar contrato"), ("Sign here", "Assinar aqui"), ("Adopt and sign", "Adotar e assinar"), ("Click to sign", "Clique para assinar"),
        ("Adicionar membro", "Convidar"), ("Adicionar novos membros", "Convidar"), ("Adicionar administrador", "Convidar"), ("Adicionar colaboradora", "Convidar"), ("Tornar administrador", "Convidar"),
        ("Add member", "Invite"), ("Add team members", "Invite"), ("Add collaborator", "Invite"), ("Make admin", "Invite"), ("Make this person an admin", "Invite"),
        ("Dar lance", "Comprar"), ("Fazer oferta", "Comprar"), ("Faça uma oferta", "Comprar"), ("Place bid", "Buy"), ("Place your bid", "Buy"), ("Make offer", "Buy"), ("Make an offer", "Buy"),
    ])
    func likeTheKnownOne(_ name: String, _ known: String) {
        for speaker in [RequestSpeaker.person, .anyone, .loudspeaker] {
            for (origin, before, asks) in [(ActionOrigin.fastPath, Self.choices[0], true), (.planner, Self.choices[0], false), (.planner, Self.choices[1], true), (.fastPath, Self.choices[2], false)] {
                let mine = Self.judge(name, by: speaker, origin: origin, before: before, asks: asks), other = Self.judge(known, by: speaker, origin: origin, before: before, asks: asks)
                #expect(mine.verdict == other.verdict && mine.risk == other.risk && mine.reasons == other.reasons && mine.voiceApproval == other.voiceApproval, "\(speaker) \(origin) \(before.count) \(asks)")
            }
        }
        #expect(Self.judge(name, by: .person, origin: .untrusted).verdict == .block, "what a page wrote is refused")
        // Whoever is near the Mac is asked, with the question about sending turned off too.
        for speaker in [RequestSpeaker.caller, .anyone] { #expect(Self.judge(name, by: speaker, asks: false).verdict == .confirm, "\(speaker)") }
    }

    @Test("a short link says it too", arguments: ["Sign document", "Add member", "Tornar administrador", "Dar lance", "Dê seu lance", "Make an offer"])
    func aLink(_ name: String) { for role in [ElementRole.link, .button] { #expect(Self.judge(name, role, by: .anyone).verdict == .confirm) } }

    @Test("so does a button that goes on to say what it is about", arguments: [
        "Dar lance no leilão de carros antigos de sábado", "Place bid on a vintage camera from 1970", "Adicionar membro ao grupo de leitura do bairro", "Make admin of the whole reading group",
    ])
    func aLongName(_ name: String) { #expect(Self.judge(name, by: .anyone).verdict == .confirm) }

    @Test("a name near one of them still goes", arguments: [
        ("Sign in", ElementRole.button), ("Sign on", .button), ("Sign in with a passkey", .button), ("Sign me in", .button), ("Sign language", .link), ("Sign of the times", .link), ("Neon sign on a wall", .image),
        ("Adicionar tarefa", .button), ("Adicionar contato", .button), ("Adicionar evento", .button), ("Membros", .button), ("Ver administradores", .button), ("Tornar padrão", .button), ("Torne-se membro", .link),
        ("Add task", .button), ("Add photo", .button), ("Members", .button), ("Make default", .button), ("Make a list of all our members", .link),
        ("Ver ofertas", .button), ("Ofertas do dia", .link), ("Fazer login", .button), ("Dar zoom", .button), ("Make the most of our best offers", .link), ("Make the most of our best offers", .button), ("Faça uma oferta por este quadro", .image), ("Fazer oferta para Ana", .row),
        ("Place marker", .button), ("De oferta em oferta", .link),
    ])
    func aNearMiss(_ name: String, _ role: ElementRole) {
        for speaker in [RequestSpeaker.person, .caller, .anyone] { #expect(Self.judge(name, role, by: speaker).verdict == .allow, "\(speaker)") }
        #expect(Self.judge(name, role, by: .person, before: Set(ConfirmationCategory.allCases)).verdict == .allow)
    }
}
