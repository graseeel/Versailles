import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
import VersaillesProviders
import VersaillesTestSupport
@testable import VersaillesRuntime

private let notes = AppRef(bundleID: "com.apple.Notes", name: "Notas", pid: 4_106)

/// A text of the person's is theirs in another note, on the pill, with a line more and written again, and no version that loses some of it
/// takes its place. And a yes is for the price that was asked about.
@Suite("Whose text it is, after it moves or grows")
struct WhoseTextItIsTests {
    private static let mine = "Leite\nPao integral\nOvos\nCafe", right = "Leite\nPão integral\nOvos\nCafé", half = "Milk\nBread"
    private static let list = "comprar pão, leite, ovos e café"
    private static func lines(_ texts: String...) -> [Substring] { texts.flatMap { $0.split(whereSeparator: \.isNewline) } }

    // MARK: - 1. It grows

    /// A line the model adds below a text of the person's makes it no text of the assistant's: a version that leaves some out is not typed.
    @Test func aLineMoreLeavesItTheirs() async {
        let editor = EditorOnScreen(Self.mine, corrections: .none)
        let desk = Desk(editor, plans: ["press cmd+down\ntype \"Protetor solar\" focused\ndone"], texts: [Self.right, Self.half, Self.half])
        await desk.say("Corrige o texto.")
        await desk.say("Põe protetor também.")
        #expect(Self.lines(editor.text) == Self.lines(Self.right, "Protetor solar"), "\(desk.steps) \(desk.notices)")
        await desk.say("Em inglês.")
        #expect(Self.lines(editor.text) == Self.lines(Self.right, "Protetor solar"), "\(editor.text)")
        #expect(desk.notices.contains(SpokenMessages.newTextLeftSomeOut()), "\(desk.notices)")
    }

    /// So does more of what they dictated.
    @Test(arguments: [("Escreve mais.", "Em inglês.", "pt-BR"), ("Write more.", "Translate it.", "en-US")])
    func moreOfWhatTheyDictatedLeavesItTheirs(_ more: String, _ asked: String, _ locale: String) async {
        let editor = EditorOnScreen(corrections: .none, app: notes), desk = Desk(editor, texts: ["Passar na feira.", "buy bread", "buy bread"])
        await desk.say("Anota nas notas: \(Self.list)")
        await desk.say(more, locale: locale)
        let whole = editor.text
        #expect(whole.contains(Self.list) && whole.contains("Passar na feira."), "\(desk.steps) \(desk.notices)")
        await desk.say(asked, locale: locale)
        #expect(editor.text == whole, "\(editor.text)")
        #expect(desk.notices.contains(SpokenMessages.newTextLeftSomeOut()), "\(desk.notices)")
    }

    // MARK: - 2. It goes somewhere else

    /// Put in another note, it is theirs there too.
    @Test(arguments: [("Corrige o texto.", "Escreva aqui.", "Em inglês.", "pt-BR"), ("Fix the text.", "Write it here.", "Translate it.", "en-US")])
    func itIsTheirsInAnotherNote(_ change: String, _ put: String, _ asked: String, _ locale: String) async {
        let editor = EditorOnScreen(Self.mine, corrections: .none), desk = Desk(editor, texts: [Self.right, Self.half, Self.half])
        await desk.say(change, locale: locale)
        #expect(editor.text == Self.right, "\(desk.notices)")
        // Another note, in the same field of the window.
        editor.change { _ in "" }
        await desk.say(put, locale: locale)
        #expect(Self.lines(editor.text) == Self.lines(Self.right), "\(desk.steps) \(desk.notices)")
        await desk.say(asked, locale: locale)
        #expect(Self.lines(editor.text) == Self.lines(Self.right), "\(editor.text)")
        #expect(desk.notices.contains(SpokenMessages.newTextLeftSomeOut()), "\(desk.notices)")
    }

    /// And in a note made for it.
    @Test(arguments: [("Cria uma nota com isso.", "pt-BR"), ("Create a note with that.", "en-US")])
    func itIsTheirsInANoteMadeForIt(_ said: String, _ locale: String) async throws {
        let apps = [ItemMac.browser, ItemMac.notes], mac = ItemMac(front: "Ardia", apps), catalog = ItemMacCatalog(apps), recent = RecentRequest()
        var theirs = RecentConversation.Text(whole: Self.right, app: AppRef(bundleID: "com.example.editor", name: "Editor", pid: 720))
        theirs.isOfThePerson = true
        recent.conversation.note(.init(said: "Corrige o texto.", outcome: .did(["type"]), thread: nil, text: theirs), at: mac.clock.now())
        let engine = TurnRouterEngine(fastPath: FastPathEngine(appResolver: catalog), generator: WritingByVoiceTests.Model(plans: ["done"], texts: []))
        let coordinator = SessionCoordinator(
            dependencies: .init(
                router: WritingRouter(engine: engine),
                gate: SafetyStepGate(
                    ownProcessIdentity: AgentProcessIdentity(pids: [ItemMac.own.pid], bundleIDPrefixes: ["dev.versailles"], processNames: ["Versailles"]),
                    preferencesStore: InMemoryConfirmationPreferencesStore()),
                executor: FakeStepExecutor(customHandler: { mac.perform($0) }), observer: mac, voice: FakeVoiceIO(),
                overlay: LoopFakeOverlay(confirmationBehavior: .deny()), journal: ActionJournal(), eventBus: EventBus(), frontWaiter: mac,
                newItemMenuProbe: mac, recentRequest: recent, openApplications: mac),
            configuration: SessionCoordinatorConfiguration(interruptedDisplayDuration: .milliseconds(1), speakReplies: false),
            applicationResolver: catalog, timeSource: mac.clock)
        await coordinator.runTurn(transcript: ItemRoom.heard(said, locale: locale))
        #expect(mac.pages("Notas") == [ItemMac.oldNote, Self.right], "\(mac.done)")
        let left = try #require(recent.conversation.exchanges(now: mac.clock.now()).last?.text)
        #expect(left.whole == Self.right && left.isOfThePerson)
        await coordinator.stop()
    }

    // MARK: - 3. The model writes it again

    /// What they dictated, put in capitals by the model that plans, is still what they dictated.
    @Test func whatTheModelWritesAgainIsStillWhatTheyDictated() async {
        let editor = EditorOnScreen(corrections: .none, app: notes), capitals = "BUY BREAD, MILK, EGGS AND COFFEE"
        let desk = Desk(editor, plans: ["set-value @e1 \"\(capitals)\"\ndone"], texts: ["BUY BREAD", "BUY BREAD"])
        await desk.say("Anota nas notas: \(Self.list)")
        await desk.say("Traduz o texto pro inglês e deixa em maiúsculas.")
        #expect(editor.text == capitals, "\(desk.steps) \(desk.notices)")
        await desk.say("Mais formal.")
        #expect(editor.text == capitals, "\(editor.text)")
        #expect(desk.notices.contains(SpokenMessages.newTextLeftSomeOut()), "\(desk.notices)")
    }

    private static let poem = "O mar acorda devagar\ne chama a lua", next = "THE SEA WAKES SLOWLY\nAND CALLS THE MOON", short = "THE SEA WAKES"
    /// Two things at once, which the model plans: of "the text", of the poem by its name, and of whatever is there.
    private static let twoThings = [
        ("Traduz o texto pro inglês e deixa em maiúsculas.", "pt-BR"), ("Traduz o poema pro inglês e deixa em maiúsculas.", "pt-BR"), ("Traduz e deixa em maiúsculas.", "pt-BR"),
        ("Translate the text into English and put it in capitals.", "en-US"), ("Translate the poem into English and put it in capitals.", "en-US"),
        ("Translate it and put it in capitals.", "en-US"),
    ]
    /// All of the field set at once, or selected and typed over.
    private static func plans(_ text: String) -> [String] {
        let said = "\"" + text.replacingOccurrences(of: "\n", with: "\\n") + "\""
        return ["set-value @e1 \(said)\ndone", "press cmd+a\ntype \(said) focused\ndone"]
    }
    private static func first(_ locale: String) -> String { locale == "pt-BR" ? "Escreva um poema." : "Write a poem." }

    /// What the assistant wrote and the model that plans writes again is only the assistant's: nobody is asked, neither now nor for the next change.
    @Test(arguments: twoThings) func whatTheModelWritesAgainOfItsOwnIsStillItsOwn(_ said: String, _ locale: String) async {
        for plan in Self.plans(Self.next) {
            let editor = EditorOnScreen(corrections: .none), desk = Desk(editor, plans: [plan], texts: [Self.poem, Self.short])
            await desk.say(Self.first(locale), locale: locale, origin: .openMicrophone)
            await desk.say(said, locale: locale, origin: .openMicrophone)
            #expect(desk.asked.isEmpty && Self.lines(editor.text) == Self.lines(Self.next), "\(plan): \(desk.asked) \(desk.steps) \(editor.text)")
            // It read what it writes again: the screen tells only how long that is.
            #expect((0..<3).compactMap(desk.told).contains { $0.contains(said) && $0.contains("acorda devagar") })
            await desk.say(locale == "pt-BR" ? "Deixa mais curto." : "Make it shorter.", locale: locale, origin: .openMicrophone)
            #expect(desk.asked.isEmpty && Self.lines(editor.text) == Self.lines(Self.short), "\(plan): \(desk.asked) \(desk.steps) \(editor.text)")
        }
    }

    /// With a line of theirs in the note, all of it written again takes that line too, and what they changed by hand: they asked for it, and Undo
    /// brings it back. With words that may be for somebody else it asks, unless all of it is the assistant's own, and with ones that name another
    /// text. A no leaves it all there.
    @Test(arguments: twoThings) func whatIsNotOnlyItsOwnAsksWhenTheModelWritesItAgain(_ said: String, _ locale: String) async {
        let list = said.replacingOccurrences(of: "o texto", with: "a lista").replacingOccurrences(of: "the text", with: "the list")
        let byHand = { (text: String) in text.replacingOccurrences(of: "e chama a lua", with: "e o barco volta pra casa") }
        for (what, before, change, inDoubt, words) in [
            ("a line of theirs", "Comprar pão", nil, false, said), ("a line of theirs, in doubt", "Comprar pão", nil, true, said), ("in doubt", "", nil, true, said),
            ("changed by hand", "", byHand, false, said), ("changed by hand, in doubt", "", byHand, true, said),
        ] + (list == said ? [] : [("another text", "", nil, false, list), ("another text, in doubt", "", nil, true, list)])
            as [(String, String, ((String) -> String)?, Bool, String)] {
            let next = before.isEmpty ? Self.next : "BUY BREAD\n" + Self.next, isItsOwn = before.isEmpty && change == nil, asks = inDoubt && !isItsOwn || words != said
            for plan in Self.plans(next) {
                let editor = EditorOnScreen(before, corrections: .none), desk = Desk(editor, plans: [plan], texts: [Self.poem])
                await desk.say(Self.first(locale), locale: locale, origin: .openMicrophone)
                if let change { editor.change(change) }
                let held = editor.text
                await desk.say(words, locale: locale, origin: .openMicrophone, inDoubt: inDoubt)
                #expect(desk.asked.count == (asks ? 1 : 0) && Self.lines(editor.text) == Self.lines(asks ? held : next), "\(what), \(plan): \(desk.asked) \(desk.steps) \(editor.text)")
            }
        }
    }

    /// The same with one thing alone to do, which the assistant writes by itself.
    @Test(arguments: [("Traduz a lista pro inglês.", "pt-BR"), ("Translate the list into English.", "en-US")])
    func aTextByAnotherNameAsks(_ said: String, _ locale: String) async {
        let editor = EditorOnScreen(corrections: .none), desk = Desk(editor, texts: [Self.poem, Self.next])
        await desk.say(Self.first(locale), locale: locale, origin: .openMicrophone)
        let held = editor.text
        await desk.say(said, locale: locale, origin: .openMicrophone)
        #expect(desk.asked.count == 1 && editor.text == held, "\(desk.asked) \(desk.steps) \(editor.text)")
    }

    /// Later on it is the same, also with words that do not say which text they are of: they ask for a change, of the one they are in. Those that
    /// may be somebody's talk ask then, unless they say it.
    @Test(arguments: twoThings) func soMuchLaterWordsInDoubtHaveToSayWhichText(_ said: String, _ locale: String) async {
        let sayWhich = !["Traduz e deixa em maiúsculas.", "Translate it and put it in capitals."].contains(said)
        for inDoubt in [false, true] {
            let asks = inDoubt && !sayWhich
            for plan in Self.plans(Self.next) {
                let editor = EditorOnScreen(corrections: .none), desk = Desk(editor, plans: [plan], texts: [Self.poem])
                await desk.say(Self.first(locale), locale: locale, origin: .openMicrophone)
                await desk.say(said, locale: locale, after: .seconds(100), origin: .openMicrophone, inDoubt: inDoubt)
                #expect(desk.asked.isEmpty != asks && Self.lines(editor.text) == Self.lines(asks ? Self.poem : Self.next), "\(plan): \(desk.asked) \(desk.steps) \(editor.text)")
            }
        }
    }

    /// "O texto", right below a line of theirs, is the one the assistant wrote: only that one is written again, and nobody is asked.
    @Test(arguments: [("Traduz o texto pro inglês.", "pt-BR"), ("Translate the text into English.", "en-US")], ["", "Comprar pão"])
    func theTextIsTheOneItWroteAndTheirLineStays(_ asked: (said: String, locale: String), _ before: String) async {
        let editor = EditorOnScreen(before, corrections: .none), desk = Desk(editor, texts: [Self.poem, Self.next])
        await desk.say(Self.first(asked.locale), locale: asked.locale, origin: .openMicrophone)
        await desk.say(asked.said, locale: asked.locale, origin: .openMicrophone)
        #expect(desk.asked.isEmpty && Self.lines(editor.text) == Self.lines(before, Self.next), "\(desk.asked) \(desk.steps) \(editor.text)")
    }

    // MARK: - 4. It only gets to the pill

    /// A draft of theirs whose new version has to be copied from the pill: that version is theirs.
    @Test(arguments: [("Corrige o texto.", "pt-BR"), ("Fix the text.", "en-US")])
    func whatIsLeftToCopyIsTheirs(_ said: String, _ locale: String) async throws {
        let line = "pao, leite e cafe para sabado", list = "Para sábado:\npão\nleite\ncafé"
        let box = EditorOnScreen(line, height: 60, corrections: .none, takesInsertion: false, returnSends: true), desk = Desk(box, texts: [list])
        #expect(await desk.say(said, locale: locale) == [list])
        let past = desk.recent.conversation.exchanges(now: desk.time.source.now()), left = try #require(past.last?.text)
        #expect(left.whole == list && left.isOfThePerson)
        // And its words go in no request about something else.
        #expect(try #require(PlannerPromptBuilder().earlierBlock(past, for: "E amanhã?", goesOn: .surely)).contains("café") == false)
    }

    // MARK: - 5. The line after it

    /// Corrected, a line kept in a note is still on a line of its own: what is dictated next starts another.
    @Test(arguments: [
        ("Anota nas notas: comprar pao, leite, ovos e cafe", "Corrige.", list, "Digita: queijo", "queijo", "pt-BR"),
        ("Write this down in my notes: buy bread, milk and eggs", "Fix it.", "Buy bread, milk and eggs.", "Type: cheese", "cheese", "en-US"),
    ]) func theNextLineIsAnotherAfterACorrection(first: String, change: String, corrected: String, next: String, added: String, locale: String) async {
        let editor = EditorOnScreen(corrections: .none, app: notes), desk = Desk(editor, texts: [corrected])
        await desk.say(first, locale: locale)
        await desk.say(change, locale: locale)
        #expect(Self.lines(editor.text) == Self.lines(corrected), "\(desk.notices)")
        await desk.say(next, locale: locale)
        #expect(Self.lines(editor.text) == Self.lines(corrected, added), "\(editor.text)")
    }

    // MARK: - 6. What could not be typed

    /// In a chat, a model that plans is told why its lines were not typed over what they selected, and nothing is sent.
    @Test func theModelIsToldThatALineBreakMaySend() async {
        let box = EditorOnScreen("pao, leite e cafe para sabado", height: 60, corrections: .none, takesInsertion: false, returnSends: true)
        let desk = Desk(box, plans: ["type \"leite\\ncafé\" focused\ndone", "done"])
        box.select("leite e cafe")
        await desk.say("Substitui isso por uma frase curta.", approves: true)
        #expect(box.text == "pao, leite e cafe para sabado" && box.messages.isEmpty, "\(desk.steps)")
        #expect(desk.told(1)?.contains(ExistingTextProtection.lineBreakReason) == true, "\(desk.steps)")
    }

    // MARK: - 7. What the yes was for

    private static func pressed(_ asked: ItemFlow.Asked) -> ElementID? {
        guard case let .press(button) = asked else { return nil }
        return button.id
    }

    /// A price that names no currency is a price all the same: with another one, it is not what the yes was for.
    @Test(arguments: [("Inscrever-se · 9,90", "Inscrever-se · 19,90"), ("Subscribe (4.99 CAD)", "Subscribe (49.99 CAD)")])
    func theYesWasForThePriceWithNoSignToo(_ label: String, _ other: String) throws {
        func channel(_ label: String) throws -> AccessibilitySnapshot {
            var screen = PostScreens.video()
            screen.elements[try #require(screen.elements.firstIndex { PostScreens.name($0.id) == "follow" })].label = label
            return screen
        }
        let before = try channel(label), button = try #require(before.elements.first { PostScreens.name($0.id) == "follow" })
        var flow = try #require(ItemFlow(ItemRequest(action: .follow), button: button.id, on: before))
        #expect(Self.pressed(flow.buttonAskedAbout(on: before)) != nil)
        #expect(Self.pressed(flow.buttonAskedAbout(on: try channel(other))) == nil)
    }
}
