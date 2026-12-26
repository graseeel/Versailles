import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
import VersaillesProviders
import VersaillesTestSupport
@testable import VersaillesRuntime

private let poem = "O mar acorda cedo\ne chama a lua"
/// As it is typed: what the model writes ends its last line.
private let written = poem + "\n"

/// One Mac and one session over it, through the real grammar, router, gate and loop. Only the model and the applications are made up.
final class ItemRoom: @unchecked Sendable {
    let mac: ItemMac, model: WritingByVoiceTests.Model, overlay = LoopFakeOverlay(confirmationBehavior: .deny()), coordinator: SessionCoordinator
    private let catalog: ItemMacCatalog, kept = LockedLines()
    var lines: [String] { kept.all }

    init(_ mac: ItemMac, installed: [ItemMac.App], plans: [String] = [], texts: [String] = [poem], mail: String? = nil, probes: Bool = true, lists: Bool = true,
         generator: (any GeneratorProvider)? = nil) {
        (self.mac, model) = (mac, WritingByVoiceTests.Model(plans: plans, texts: texts))
        let catalog = ItemMacCatalog(installed, mail: mail), kept = kept
        self.catalog = catalog
        var engine = TurnRouterEngine(fastPath: FastPathEngine(appResolver: catalog, system: .mac), generator: generator ?? model)
        // The answer is made up: the limits on a real one must not end it on a busy machine.
        engine.textModelWait = TextModelWaitLimits(firstText: .seconds(60), betweenText: .seconds(60), firstTextBeforeNewTry: .seconds(60))
        coordinator = SessionCoordinator(
            dependencies: .init(
                router: WritingRouter(engine: engine),
                gate: SafetyStepGate(ownProcessIdentity: AgentProcessIdentity(
                    pids: [ItemMac.own.pid], bundleIDPrefixes: ["dev.versailles"], processNames: ["Versailles"]
                ), preferencesStore: InMemoryConfirmationPreferencesStore()),
                executor: FakeStepExecutor(customHandler: { mac.perform($0) }), observer: mac, voice: FakeVoiceIO(), overlay: overlay, journal: ActionJournal(),
                eventBus: EventBus(), diagnostics: { kept.append($0) }, frontWaiter: mac, newItemMenuProbe: probes ? mac : nil,
                openApplications: lists ? mac : nil),
            configuration: SessionCoordinatorConfiguration(interruptedDisplayDuration: .milliseconds(1), speakReplies: false),
            applicationResolver: catalog, system: .mac, timeSource: mac.clock)
    }

    static func heard(_ text: String, locale: String = "pt-BR", at moment: Date = Date(), provider: String = "apple-speech",
                      origin: RequestOrigin = .shortcut, overSound: Bool = false) -> Transcript {
        Transcript(id: UUID(), text: text, isFinal: true, locale: locale, startedAt: moment, updatedAt: moment, providerID: provider, origin: origin,
                   soundWhileSaid: overSound)
    }

    func say(_ text: String, locale: String = "pt-BR") async { await coordinator.runTurn(transcript: Self.heard(text, locale: locale)) }

    /// The words of a held shortcut, piece by piece with a pause after each: what they already ask runs before the rest is said, as the
    /// panel runs it, and the last piece comes with the release of the key.
    func hold(_ pieces: [String], locale: String = "pt-BR") async {
        let began = Date(), ear = ManualTimeSource(), names = catalog.installed.map(\.displayName)
        var live = LiveSpeechCoordinator(fastPath: FastPathEngine(appResolver: catalog, system: .mac), applicationNames: { names }, now: { ear.source.now() })
        var created: AppRef?
        for index in pieces.indices {
            var transcript = Self.heard(pieces[...index].joined(separator: " "), locale: locale, at: began)
            transcript.isFinal = index == pieces.count - 1
            var requests = live.ingest(transcript)
            if !transcript.isFinal {
                ear.advance(by: .seconds(2))
                requests += live.poll()
            }
            for request in requests {
                switch request.kind {
                case let .immediate(words):
                    if let app = request.application, request.clause.createsItem {
                        _ = await mac.waitUntilFront(AppRef(bundleID: app.bundleID, name: app.displayName, pid: 0), timeout: .seconds(3))
                    }
                    await coordinator.runTurn(transcript: words)
                    created = request.clause.createsItem ? request.application.map { AppRef(bundleID: $0.bundleID, name: $0.displayName, pid: 0) } : nil
                case let .clauseTurn(words):
                    await coordinator.runClauseTurn(transcript: words)
                    created = nil
                case let .finalTurn(words):
                    await coordinator.runTurn(transcript: words, createdItemApplication: created)
                default: break
                }
            }
        }
        await coordinator.endUtterance()
    }

    var plansAsked: Int { model.requests.filter { !WritingByVoiceTests.Model.writes($0) }.count }
    var textsAsked: Int { model.requests.filter(WritingByVoiceTests.Model.writes).count }
    /// What the pill said besides the answers.
    func said() async -> [String] { await overlay.states.compactMap(\.1) }
    func shown() async -> [String] { await overlay.answers.filter(\.isComplete).map(\.text) }
}

final class LockedLines: @unchecked Sendable {
    private let lock = NSLock()
    private var lines: [String] = []
    func append(_ line: String) { lock.withLock { lines.append(line) } }
    var all: [String] { lock.withLock { lines } }
}

/// "Cria uma nota", with any application in front: the one that makes it opens, and the note is made and written by the same local steps as
/// "abre as Notas e cria uma nota".
@Suite("A new item made in the application that makes it")
struct NewItemElsewhereTests {
    /// What a request leaves: the text of the new note, and what the model was asked for.
    struct Asked: Sendable, CustomTestStringConvertible {
        var words: String, locale = "pt-BR", note: String, texts: Int
        var testDescription: String { words }
    }

    static let requests = [
        Asked(words: "Versailles, cria uma nota.", note: "", texts: 0),
        Asked(words: "Cria uma nota com o título Teste.", note: "Teste", texts: 0),
        Asked(words: "Cria uma nota chamada Pão e leite", note: "Pão e leite", texts: 0),
        Asked(words: "Versailles, cria uma nota com o título Teste e escreve um poema curto sobre o mar.", note: "Teste\n" + written, texts: 1),
        Asked(words: "Cria uma nota intitulada Mar com um poema sobre o mar", note: "Mar\n" + written, texts: 1),
        Asked(words: "Cria uma nota e escreve um poema curto sobre o mar", note: written, texts: 1),
        Asked(words: "Cria uma nota com o título Teste nas notas", note: "Teste", texts: 0),
        Asked(words: "Escreve um poema sobre o mar nas notas.", note: written, texts: 1),
        Asked(words: "Cria um poema pra mim nas notas", note: written, texts: 1),
        Asked(words: "Faz uma lista de compras no bloco de notas", note: written, texts: 1),
        Asked(words: "Anota nas notas: comprar pão", note: "comprar pão", texts: 0),
        Asked(words: "Abre as Notas e escreve um poema sobre o mar", note: written, texts: 1),
        Asked(words: "Abre as Notas e cria uma nota com o título Teste e escreve um poema sobre o mar", note: "Teste\n" + written, texts: 1),
        Asked(words: "Create a note titled Test and write a short poem about the sea", locale: "en-US", note: "Test\n" + written, texts: 1),
        Asked(words: "Create a note called Test", locale: "en-US", note: "Test", texts: 0),
        Asked(words: "Write a poem about the sea in Notes", locale: "en-US", note: written, texts: 1),
        Asked(words: "Make a shopping list in my notes", locale: "en-US", note: written, texts: 1),
    ]

    enum Front: String, CaseIterable, Sendable { case browser = "Ardia", finder = "Finder", notes = "Notas", terminal = "Terminal", own = "Versailles" }

    @Test("In any application, with the one for notes open or closed", arguments: Front.allCases, requests)
    func theNoteIsMade(front: Front, asked: Asked) async {
        for isOpen in front == .notes ? [true] : [true, false] {
            var notes = ItemMac.notes
            (notes.isOpen, notes.opensIn) = (isOpen, isOpen ? .milliseconds(300) : .seconds(3))
            let apps = [ItemMac.browser, ItemMac.finder, ItemMac.terminal, notes], mac = ItemMac(front: front.rawValue, apps)
            let room = ItemRoom(mac, installed: apps)
            await room.say(asked.words, locale: asked.locale)
            let what = "\(front) open=\(isOpen) \(asked.words): \(mac.done) \(room.lines)"
            #expect(mac.pages("Notas") == [ItemMac.oldNote, asked.note], "\(what)")
            #expect(mac.pages("Terminal") == ItemMac.terminal.pages, "\(what)")
            // In order, each once: open, make, write. In the one already in front, nothing is opened unless they say so.
            let opens = front != .notes || asked.words.hasPrefix("Abre") || asked.words == "Cria uma nota com o título Teste nas notas"
            #expect(mac.done == (opens ? ["abre Notas"] : []) + ["cmd+n Notas"] + (asked.note.isEmpty ? [] : ["digita Notas"]), "\(what)")
            #expect(room.plansAsked == 0, "\(what)")
            // In front already, it is as it was: its own menu is asked, nothing else is, and nothing is waited for.
            if front == .notes { #expect(Set(mac.menusAsked).isSubset(of: ["Notas"]) && mac.lastStepAt == .zero, "\(what) \(mac.menusAsked) \(mac.lastStepAt)") }
            #expect(room.textsAsked == asked.texts, "\(what)")
            #expect(await room.overlay.confirmationRequests.isEmpty, "\(what)")
            #expect(await room.overlay.states.last?.0 == .idle, "\(what)")
            // Nothing of what was said or written is in the log.
            let logged = Set(room.lines.flatMap { $0.split { !$0.isLetter }.map(String.init) })
            #expect(logged.isDisjoint(with: ["Teste", "Test", "Mar", "mar", "sea", "poema", "poem", "acorda", "lua", "comprar", "compras", "leite"]), "\(what)")
        }
    }
}
