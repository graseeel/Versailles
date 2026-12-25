import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
import VersaillesProviders
import VersaillesTestSupport
@testable import VersaillesRuntime

private let poem = "O mar acorda cedo\ne chama a lua"

/// Something happens on the Mac at the moment the text is asked for.
struct AskedModel: GeneratorProvider {
    let base: WritingByVoiceTests.Model
    let asked: @Sendable () -> Void
    var id: ProviderID { base.id }
    var displayName: String { base.displayName }
    var kind: ProviderKind { base.kind }
    var capabilities: Set<Capability> { base.capabilities }
    var canTurnThinkingOff: Bool { base.canTurnThinkingOff }
    func generate(_ request: GenerationRequest) -> AsyncThrowingStream<GenerationEvent, Error> {
        asked()
        return base.generate(request)
    }
}

/// Nothing is typed until the new note shows itself: empty, in the application that was opened, after the shortcut. What was there before
/// stays as it was, byte by byte.
@Suite("A new item that does not come")
struct NewItemNotOpenedTests {
    private static let request = "Versailles, cria uma nota com o título Teste e escreve um poema curto sobre o mar."
    private static let whole = "Teste\n" + poem
    /// As it is typed: what the model writes ends its last line.
    private static let written = whole + "\n"

    private func room(front: String = "Ardia", texts: [String] = [poem], _ change: (inout ItemMac.App) -> Void = { _ in }) -> ItemRoom {
        var notes = ItemMac.notes
        change(&notes)
        let apps = [ItemMac.browser, ItemMac.finder, ItemMac.terminal, notes]
        return ItemRoom(ItemMac(front: front, apps), installed: apps, texts: texts)
    }

    /// The note that was there and the terminal beside it hold what they held.
    private func nothingTouched(_ mac: ItemMac) -> Bool { mac.pages("Notas").first == ItemMac.oldNote && mac.pages("Terminal") == ItemMac.terminal.pages }

    @Test("While it opens, the pill says so and the text is already being written")
    func closedApplication() async {
        var notes = ItemMac.notes
        (notes.isOpen, notes.opensIn) = (false, .seconds(3))
        let apps = [ItemMac.browser, notes], mac = ItemMac(front: "Ardia", apps), times = LockedLines()
        let base = WritingByVoiceTests.Model(plans: [], texts: [poem])
        let room = ItemRoom(mac, installed: apps, generator: AskedModel(base: base) { times.append("\(mac.time.elapsed.components.seconds)") })
        await room.say(Self.request)
        #expect(mac.pages("Notas") == [ItemMac.oldNote, Self.written])
        #expect(times.all == ["0"], "asked for before the three seconds, and once")
        #expect(mac.time.elapsed >= .seconds(3))
        #expect(await room.said().contains(SpokenMessages.openingForItem("Notas")))
    }

    @Test("What the pill says while it opens", arguments: [("Notas", "Abrindo as Notas…", "Opening Notas…"), ("Pages", "Abrindo o Pages…", "Opening Pages…")])
    func opening(name: String, portuguese: String, english: String) {
        #expect(SpokenMessages.openingForItem(name, preferredLanguages: ["pt-BR"]) == portuguese)
        #expect(SpokenMessages.openingForItem(name, preferredLanguages: ["en-US"]) == english)
    }

    @Test("One that never comes to the front gets no shortcut, and the text is on the pill", arguments: [true, false])
    func neverOpens(isOpen: Bool) async {
        let room = room { ($0.isOpen, $0.opensIn) = (isOpen, nil) }
        await room.say(Self.request)
        #expect(room.mac.done == ["abre Notas"])
        #expect(room.mac.pages("Notas") == [ItemMac.oldNote] && nothingTouched(room.mac))
        #expect(await room.shown() == [SpokenMessages.applicationNotOpened("Notas") + "\n" + Self.whole])
        #expect(room.textsAsked == 1 && room.plansAsked == 0)
        // One that was closed is given longer, and neither is waited for forever.
        #expect(room.mac.time.elapsed >= .seconds(isOpen ? 3 : 8) && room.mac.time.elapsed < .seconds(isOpen ? 4 : 9), "\(room.mac.time.elapsed)")
    }

    @Test("With no text to keep, it only says that it did not open")
    func neverOpensForATitle() async {
        let room = room { $0.opensIn = nil }
        await room.say("Cria uma nota com o título Teste")
        #expect(room.mac.done == ["abre Notas"] && nothingTouched(room.mac))
        #expect(await room.shown().isEmpty)
        let said = await room.said()
        #expect(said.contains(SpokenMessages.openedApplicationNotInFront("Notas")), "\(said)")
        #expect(room.model.requests.isEmpty)
    }

    @Test("Opened by its name and never in front, it is waited for once", arguments: ["Abre as Notas e cria uma nota com o título Teste", "Open Notes and create a note called Test"])
    func waitedForOnce(words: String) async {
        let room = room { $0.opensIn = nil }
        await room.say(words, locale: words.hasPrefix("Open") ? "en-US" : "pt-BR")
        #expect(room.mac.done == ["abre Notas"] && nothingTouched(room.mac), "\(room.mac.done) \(room.lines)")
        #expect(room.mac.time.elapsed >= .seconds(3) && room.mac.time.elapsed < .seconds(4), "\(room.mac.time.elapsed)")
    }

    /// What is in front instead of the new note.
    enum Instead: String, CaseIterable, Sendable { case theListOfNotes, theOldNote, theOldNoteByItsLength, aNoteWithWords, aSheet }

    @Test("With the shortcut making nothing, the text goes whole to the pill and to no note", arguments: Instead.allCases, [request, "Cria uma nota com o título Teste"])
    func nothingIsMade(instead: Instead, words: String) async {
        for front in ["Ardia", "Notas"] {
            let room = room(front: front) { notes in
                notes.making = .nothing
                switch instead {
                case .theListOfNotes: break
                case .theOldNote: notes.cursor = 0
                case .theOldNoteByItsLength: (notes.cursor, notes.tellsLengthAlone) = (0, true)
                case .aNoteWithWords: notes.making = .page(saying: "Modelo de reunião")
                case .aSheet:
                    notes.others = [ScreenElement(id: ElementID(rawValue: "e8"), role: .button, rawRole: "AXButton", label: "Continuar",
                                                  frame: Rect(x: 500, y: 700, width: 120, height: 40), isFocused: true, app: notes.ref)]
                    notes.pages = []
                }
            }
            await room.say(words)
            let what = "\(instead) \(front): \(room.mac.done) \(room.lines)", hasText = words == Self.request
            #expect(room.mac.allTyped.isEmpty, "\(what)")
            #expect(room.mac.pages("Notas").first == (instead == .aSheet ? nil : ItemMac.oldNote), "\(what)")
            #expect(room.mac.done == (front == "Notas" ? [] : ["abre Notas"]) + ["cmd+n Notas"], "\(what)")
            // A title alone is no text to keep: it is told, and that is all.
            let shown = await room.shown(), said = await room.said()
            #expect(shown == (hasText ? [SpokenMessages.newItemNotOpened(.note, hasText: true) + "\n" + Self.whole] : []), "\(what) \(shown)")
            #expect(hasText || said.contains(SpokenMessages.newItemNotOpened(.note, hasText: false)), "\(what) \(said)")
            #expect(room.textsAsked == (hasText ? 1 : 0) && room.plansAsked == 0, "\(what)")
            // A second and a half, and no more.
            #expect(room.mac.time.elapsed >= .milliseconds(1500) && room.mac.time.elapsed < .milliseconds(2000), "\(what) \(room.mac.time.elapsed)")
        }
    }

    @Test("A note that takes a moment is waited for, with the cursor still in the old one", arguments: [(300, true), (1200, true), (2000, false)])
    func aSlowNote(milliseconds: Int, isWritten: Bool) async {
        for front in ["Ardia", "Notas"] {
            let room = room(front: front) { ($0.making, $0.cursor) = (.page(after: .milliseconds(milliseconds)), 0) }
            await room.say(Self.request)
            #expect(room.mac.pages("Notas").prefix(2) == (isWritten ? [ItemMac.oldNote, Self.written] : [ItemMac.oldNote]), "\(front): \(room.lines)")
            #expect(nothingTouched(room.mac))
            #expect(await room.shown().isEmpty == isWritten)
        }
    }

    @Test("The person who goes elsewhere right after it is made is left alone", arguments: [request, "Anota nas notas: comprar pão"])
    func theyLeaveBeforeTheText(words: String) async {
        let room = room()
        room.mac.after = { mac, action in if case .press = action { mac.goes(to: "Terminal") } }
        await room.say(words)
        #expect(room.mac.allTyped.isEmpty && nothingTouched(room.mac), "\(room.mac.done)")
        #expect(room.mac.done == ["abre Notas", "cmd+n Notas"])
        let said = await room.said()
        #expect(said.contains(SpokenMessages.anotherApplicationInFront()), "\(said)")
        #expect(room.plansAsked == 0, "no model goes on in what they went to")
        #expect(await room.overlay.states.last?.0 == .idle)
    }

    @Test("Nor is anything typed where they went in the middle of the text")
    func theyLeaveInTheMiddle() async {
        let room = room()
        room.mac.after = { mac, action in if case .typeText = action { mac.goes(to: "Terminal") } }
        await room.say(Self.request)
        #expect(nothingTouched(room.mac), "\(room.mac.done) \(room.lines)")
        #expect(room.mac.done == ["abre Notas", "cmd+n Notas", "digita Notas"], "not brought back over what they went to")
        #expect(Self.whole.hasPrefix(room.mac.pages("Notas").last ?? "-"), "only what was typed before")
        let said = await room.said()
        #expect(said.contains(SpokenMessages.anotherApplicationInFront(hasWritten: true)), "\(said)")
        #expect(room.plansAsked == 0 && room.textsAsked == 1)
    }

    @Test("Nor when they leave while the model still thinks")
    func theyLeaveBeforeTheFirstWord() async {
        let apps = [ItemMac.notes, ItemMac.terminal], mac = ItemMac(front: "Notas", apps)
        let model = AskedModel(base: WritingByVoiceTests.Model(plans: [], texts: [poem])) { mac.goes(to: "Terminal") }
        let room = ItemRoom(mac, installed: apps, generator: model)
        await room.say("Cria uma nota e escreve um poema curto sobre o mar")
        #expect(mac.done == ["cmd+n Notas"] && mac.allTyped.isEmpty && nothingTouched(mac), "\(mac.done) \(room.lines)")
        let said = await room.said()
        #expect(said.contains(SpokenMessages.anotherApplicationInFront()), "\(said)")
    }

    @Test("While it opens, they may go elsewhere too")
    func theyLeaveWhileItOpens() async {
        let room = room { ($0.isOpen, $0.opensIn) = (false, nil) }
        room.mac.plan(in: .seconds(1)) { $0.goes(to: "Terminal") }
        await room.say(Self.request)
        #expect(room.mac.done == ["abre Notas"] && room.mac.allTyped.isEmpty && nothingTouched(room.mac), "\(room.mac.done)")
    }

    @Test("Words said for the note go to the pill as they were said", arguments: ["Anota nas notas: comprar pão", "Write this down in my notes: comprar pão"])
    func dictatedWords(words: String) async {
        let room = room { ($0.making, $0.cursor) = (.nothing, 0) }
        await room.say(words)
        #expect(room.mac.allTyped.isEmpty && nothingTouched(room.mac))
        #expect(await room.shown() == [SpokenMessages.newItemNotOpened(.note, hasText: true) + "\ncomprar pão"], "\(room.lines)")
        #expect(room.model.requests.isEmpty)
    }

    @Test("What is said in Portuguese and in English")
    func messages() {
        #expect(SpokenMessages.newItemNotOpened(.note, hasText: true, preferredLanguages: ["pt-BR"]) == "A nota nova não abriu. Aqui está o texto:")
        #expect(SpokenMessages.newItemNotOpened(.document, hasText: false, preferredLanguages: ["pt-BR"]) == "O documento novo não abriu, então não escrevi nada.")
        #expect(SpokenMessages.newItemNotOpened(.file, hasText: false, preferredLanguages: ["en-US"]) == "The new file didn't open, so I wrote nothing.")
        #expect(SpokenMessages.applicationNotOpened("Notas", preferredLanguages: ["pt-BR"]) == "O app Notas não abriu a tempo. Aqui está o texto:")
        #expect(SpokenMessages.applicationNotOpened("Notes", preferredLanguages: ["en-US"]) == "Notes did not open in time. Here is the text:")
        #expect(SpokenMessages.anotherApplicationInFront(preferredLanguages: ["pt-BR"]) == "Outro app veio para a frente, então parei e não escrevi nada.")
        #expect(SpokenMessages.hereIsTheText(preferredLanguages: ["en-US"]) == "Here is the text:")
    }

    // MARK: - What the field holds

    @Test("The field holds what was typed there, and nothing else")
    func whatItHolds() {
        #expect(NewItemPlace.holds("Teste\n", only: "Teste"))
        #expect(NewItemPlace.holds("Pão e Leite", only: "pão e leite"))
        #expect(!NewItemPlace.holds("Teste\nMercado", only: "Teste"))
        #expect(!NewItemPlace.holds("", only: "Teste") && !NewItemPlace.holds(nil, only: "Teste"))
        // By its length alone, with a letter more or less for a word the editor corrected.
        #expect(NewItemPlace.holds("<hidden len=6>", only: "Teste"))
        #expect(!NewItemPlace.holds("<hidden len=40>", only: "Teste"))
        #expect(!NewItemPlace.holds("<hidden len=0>", only: "ab"))
    }
}
