import Foundation
import Testing
import VersaillesPlatform
import VersaillesProviders
import VersaillesTestSupport
@testable import VersaillesCore
@testable import VersaillesRuntime
#if canImport(VersaillesMac)
@testable import VersaillesMac
#else
@testable import VersaillesWindows
#endif

/// Words of the open window, over a video, that the microphone could prove neither way: an order whose target is on this Mac
/// passes, with all the questions of somebody nobody knows; the rest stays out, as before.
@Suite("Wake: an order in doubt, and what it is about", .serialized, .timeLimit(.minutes(3)))
@MainActor
struct OrderWithItsTargetTests {
    @MainActor private final class Bench {
        let clock = SteppedClock(), audio = ScriptedWakeAudio(), session = ScriptedPresence(), status = WakeStatusModel()
        let reader = FakeAccessibilityReader(), second = Locked<(text: String, measured: MeasuredVoice?)?>(nil)
        let asked = Locked<[String]>([]), measured = Locked<MeasuredVoice?>(.partly), lastKey = Locked<Double?>(nil)
        var opened: [WakeActivation] = [], whileAsked: () -> Void = {}
        private(set) lazy var controller: WakeController = {
            let controller = WakeController(status: status, environment: .init(
                makeAudio: { [audio] in audio }, makeRecognizer: { ScriptedWakeRecognizer() }, unavailability: { _ in nil },
                requestMicrophoneOpened: {}, assistantIsSpeaking: { false }, soundPlaying: { true }, clock: clock), presence: session.presence)
            let apps = InstalledAppsCatalog(initialApps: [InstalledApp(displayName: "Notas", bundleID: "com.example.notas.never-runs", path: "/Applications/Notas.app")])
            let fast = wakeFastPath(applications: apps), target = TargetHere(applications: apps, reader: reader, secondsSinceLastKey: { [lastKey] in lastKey.value })
            controller.isForTheAssistant = { HeardVoice.isForTheAssistant($0, fastPath: fast, locale: "pt-BR", soundPlaying: $1) }
            controller.passesWhenNobodyCanTell = { HeardVoice.opensOrClosesByName($0, fastPath: fast, locale: "pt-BR") }
            controller.isItsTargetHere = { [asked] words, measured in
                asked.update { $0.append(words) }
                await MainActor.run { self.whileAsked() }
                return await HeardVoice.hasItsTarget(words, measured: measured, on: target, fastPath: fast, locale: "pt-BR")
            }
            controller.measure = { [measured] _ in measured.value }
            controller.open = { [unowned self] in opened.append($0); return true }
            return controller
        }()

        func turnOn(tabs: [String], buttons: [String] = []) async {
            let app = AppRef(bundleID: "com.apple.Safari", name: "Safari", pid: 1)
            var elements = [ScreenElement(id: ElementID(rawValue: "g"), role: .group, rawRole: "AXTabGroup", frame: Rect(x: 0, y: 0, width: 900, height: 30), app: app)]
            elements += tabs.enumerated().map { index, title in
                var tab = ScreenElement(id: ElementID(rawValue: "t\(index)"), role: .tab, rawRole: "AXRadioButton", title: title,
                                        frame: Rect(x: Double(index) * 200, y: 0, width: 200, height: 30), app: app)
                tab.depth = 1
                return tab
            }
            elements += buttons.enumerated().map { index, title in
                ScreenElement(id: ElementID(rawValue: "b\(index)"), role: .button, rawRole: "AXButton", title: title,
                              frame: Rect(x: 0, y: 100 + Double(index) * 40, width: 100, height: 30), app: app)
            }
            reader.setSnapshots([AccessibilitySnapshot(app: app, windowTitle: tabs.first, elements: elements, capturedAt: .distantPast)])
            controller.apply(WakeSettings(isEnabled: true, phrases: ["Versailles"], followUpEnabled: true, followUpSeconds: 120, preferredLanguages: ["pt-BR"]))
            await controller.settleForTesting()
        }

        /// The cursor is in a field of the page in front, with something written in it.
        func fillIn(_ value: String, in role: ElementRole = .textField) {
            let app = AppRef(bundleID: "com.apple.Safari", name: "Safari", pid: 1)
            let field = ScreenElement(id: ElementID(rawValue: "f"), role: role, rawRole: role == .textArea ? "AXTextArea" : "AXTextField", title: "Mensagem", value: value,
                                      frame: Rect(x: 0, y: 200, width: 400, height: 30), isFocused: true, app: app)
            reader.setSnapshots([AccessibilitySnapshot(app: app, windowTitle: "Contato", elements: [field], capturedAt: .distantPast, focusedElement: field.id)])
        }

        func say(_ words: String, name: String? = nil) async {
            var call = WakeActivation(source: name == nil ? .followUp : .wakePhrase, phrase: name, request: words, soundWhileSaid: true)
            call.written = (name.map { $0 + ", " } ?? "") + words
            if second.value != nil {
                controller.hearsCallsAgain = { true }
                controller.secondReader = SecondReader(prepare: {}, read: { [second] _ in second.value.map { .init(text: $0.text, wordTimes: [1, 2]) } },
                                                       measure: { [second] _ in second.value?.measured }, actsAtOnce: { _, _ in false })
                call.sound = [AudioChunk(format: AudioFormat(sampleRate: 16_000, channelCount: 1, encoding: .pcmInt16), data: Data(count: 640), hostTimeNanos: 1)]
            }
            await controller.called(call)
        }

        func turnOff() async {
            controller.shutdown()
            await controller.settleForTesting()
        }

        /// Who the safety gate takes the words of the last request for, as the panel hands them over.
        func speaker() async throws -> RequestSpeaker {
            let call = try #require(opened.last)
            let voice = HeardVoice(request: call.request ?? "", origin: call.origin, locale: "pt-BR", soundWhileSaid: call.soundWhileSaid,
                                   isJudgedRequest: call.isJudgedRequest, measured: call.measured, goesOn: call.goesOn)
            try await voice.startListening(locale: "pt-BR", format: AudioFormat(sampleRate: 16_000, channelCount: 1, encoding: .pcmInt16))
            for await event in voice.events { if case let .transcript(said) = event { return said.speaker(soundPlaying: true) } }
            throw CancellationError()
        }
    }

    private let bench = Bench()
    private static let tabs = ["Receitas de pão", "Clube de Xadrez - Aulas e partidas"]

    /// Four words that say something, none of them played, and how much they went up and down with the video.
    @Test("the same order, with the measures of a real afternoon", arguments: [
        (0.44 as Float, true, true), (0.44, false, false), (0.15, true, true), (0.35, false, true), (-0.47, false, true),
    ])
    func asMeasured(rhythm: Float, isOpen: Bool, passes: Bool) async throws {
        bench.measured.value = VoiceEvidence.isSomebody(rhythm: rhythm, knowsTheDelay: true, words: 4) ? .room : .partly
        await bench.turnOn(tabs: isOpen ? Self.tabs : ["Receitas de pão"])
        await bench.say("Feche a aba do Clube de Xadrez")
        #expect(bench.opened.map(\.request) == (passes ? ["Feche a aba do Clube de Xadrez"] : []))
        #expect(bench.opened.allSatisfy { $0.isJudgedRequest })
        if passes {
            let speaker = try await bench.speaker()
            #expect(speaker == (bench.measured.value == .room ? .anyone : .loudspeaker))
        }
        #expect(bench.asked.value.count == (bench.measured.value == .room ? 0 : 1), "nothing is looked for once somebody is proven near")
        await bench.turnOff()
    }

    @Test("what this Mac said stays out, and so does what nobody measured", arguments: [
        (MeasuredVoice.loudspeaker as MeasuredVoice?, false), (.mixed, true), (.partly, true),
    ])
    func byWhoSaidIt(measured: MeasuredVoice?, passes: Bool) async {
        bench.measured.value = measured
        await bench.turnOn(tabs: Self.tabs)
        await bench.say("fecha a aba do clube de xadrez")
        #expect(bench.opened.count == (passes ? 1 : 0) && bench.asked.value.count == (passes ? 1 : 0))
        await bench.say("pare")
        #expect(bench.opened.last?.request == "pare", "a stop waits for no proof")
        await bench.turnOff()
    }

    @Test("twenty orders of a film, over a page with tabs and buttons of its own")
    func aFilm() async {
        await bench.turnOn(tabs: Self.tabs, buttons: ["Buscar", "Menu"])
        for words in ["fecha a porta", "abre a janela do quarto", "fecha o portão do quintal", "abre o segundo envelope", "fecha a conta", "abre o cofre",
                      "manda a mensagem pro chefe", "apaga a luz", "fecha a boca", "abre o jogo", "fecha a aba do banco", "abre o porta-malas", "fecha a janela",
                      "envia o relatório", "clica no botão de inscrever", "abre o link na descrição", "ativa o sininho", "abre o Notas", "close the door",
                      "open the second envelope", "send the money", "close the bank tab", "shut the gate", "delete the file"] {
            await bench.say(words)
            #expect(bench.opened.isEmpty, "\(words)")
        }
        #expect(bench.status.hearing == .setAside("delete the file", .soundPlaying))
        await bench.turnOff()
    }

    @Test("sending and deleting pass only as words that are always asked about", arguments: ["clica em enviar", "envia a mensagem", "apaga essa mensagem"])
    func sending(words: String) async throws {
        await bench.turnOn(tabs: Self.tabs, buttons: ["Enviar", "Apagar"])
        await bench.say(words)
        let speaker = try await bench.speaker()
        #expect(speaker == .loudspeaker)
        await bench.turnOff()
    }

    @Test("the second recognizer may be the one that wrote the name of the tab", arguments: [
        ("fecha a aba do que lhe dizes", "fecha a aba do Clube de Xadrez", MeasuredVoice.partly, ["fecha a aba do Clube de Xadrez"]),
        ("fecha a aba do Clube de Xadrez", "fecha a aba do que lhe dizes", .partly, ["fecha a aba do Clube de Xadrez"]),
        ("fecha a aba do Clube de Xadrez", "fecha a aba do Clube de Xadrez", .partly, ["fecha a aba do Clube de Xadrez"]),
        ("fecha a aba do Clube de Xadrez", "fecha a aba do Clube de Xadrez", .loudspeaker, []),
        ("fecha a aba do Clube de Xadrez", "fecha a aba do clube que eu abri", .loudspeaker, []),
        ("fecha a aba do que lhe dizes", "fecha a aba que lhe disse", .partly, []),
    ])
    func readTwice(first: String, second: String, measured: MeasuredVoice, runs: [String]) async {
        bench.second.value = (second, measured)
        await bench.turnOn(tabs: Self.tabs)
        await bench.say(first)
        #expect(bench.opened.map(\.request) == runs)
        #expect(bench.opened.allSatisfy { $0.isJudgedRequest && $0.measured == .partly })
        await bench.turnOff()
    }

    /// The same sentence, read and measured twice. `mixed`: some of the words were being played, and then only the name of a tab
    /// is more than a video says by chance.
    @Test("of two measures of a sentence the one that heard this Mac in it counts, whichever words stand", arguments: [
        ("clica em continuar", "clica em continuar"), ("clica em continuar", "clica em continuar agora"), ("clica em continuar", "o que ele quer é continuar"),
        ("clica em continua", "clica em continuar"), ("click continue", "click continue"),
    ], [(MeasuredVoice.partly, MeasuredVoice.mixed), (.mixed, .partly)])
    func measuredTwice(texts: (String, String), measures: (MeasuredVoice, MeasuredVoice)) async {
        (bench.measured.value, bench.second.value) = (measures.0, (texts.1, measures.1))
        await bench.turnOn(tabs: Self.tabs, buttons: ["Continuar", "Continue"])
        await bench.say(texts.0)
        #expect(bench.opened.isEmpty)
        // The name of a tab still is enough, with the measure that counts.
        bench.second.value = ("fecha a aba do Clube de Xadrez", measures.1)
        await bench.say("fecha a aba do clube de xadrez")
        #expect(bench.opened.count == 1 && bench.opened.map(\.measured) == [.mixed])
        await bench.turnOff()
    }

    @Test("words somebody near said are not changed for others nobody knows who said")
    func theProvenOnesStand() async {
        bench.measured.value = .room
        bench.second.value = ("fecha a aba do banco", .partly)
        await bench.turnOn(tabs: Self.tabs)
        await bench.say("fecha a aba do clube de xadrez")
        #expect(bench.opened.map(\.request) == ["fecha a aba do clube de xadrez"] && bench.opened.map(\.measured) == [.room])
        #expect(bench.asked.value.isEmpty)
        await bench.turnOff()
    }

    @Test("nothing is looked for when it is talk, passes anyway, or was called by name")
    func notAsked() async {
        await bench.turnOn(tabs: Self.tabs)
        await bench.say("o jogo de ontem foi bom")
        #expect(bench.opened.isEmpty)
        await bench.say("pausa o vídeo")
        await bench.say("fecha a aba do clube de xadrez", name: "Versailles")
        #expect(bench.opened.count == 2 && bench.opened.allSatisfy { !$0.isJudgedRequest }, "as before, each by its own rule")
        #expect(bench.asked.value.isEmpty && bench.reader.recordedQueries().isEmpty)
        await bench.turnOff()
    }

    @Test("an app that is asked for comes in front of a note, unless somebody is writing it", arguments: [
        (nil as MeasuredVoice?, 10 as Double?, true), (nil, 1, false), (nil, nil, false), (.room, 1, true), (.silence, 1, true), (.room, nil, true),
    ])
    func inFrontOfANote(measured: MeasuredVoice?, lastKey: Double?, opens: Bool) async {
        (bench.measured.value, bench.lastKey.value) = (measured, lastKey)
        await bench.turnOn(tabs: Self.tabs)
        bench.fillIn("Lista de compras", in: .textArea)
        await bench.say("abre o Notas")
        #expect(bench.opened.map(\.request) == (opens ? ["abre o Notas"] : []))
        #expect(bench.opened.allSatisfy { $0.measured == measured && $0.isJudgedRequest == (measured != nil) }, "with the authority it had")
        #expect(bench.asked.value.count == (measured?.isSomebodyNear == true ? 0 : 1), "somebody proven near is asked nothing")
        if !opens { #expect(bench.status.hearing == .setAside("abre o Notas", .soundPlaying)) }
        await bench.turnOff()
    }

    @Test("what nobody measured opens nothing in front of a form, and all the rest is as it was", arguments: [
        ("abre o Notas", false, 1), ("abre o YouTube", false, 1), ("fecha o YouTube", true, 1), ("Feche a aba do Clube de Xadrez", true, 1),
        ("pausa a música", true, 0), ("rola pra baixo", true, 0), ("pare", true, 0), ("fecha a janela", false, 0), ("o jogo de ontem foi bom", false, 0),
    ])
    func inFrontOfAForm(words: String, opens: Bool, asked: Int) async {
        bench.measured.value = nil
        await bench.turnOn(tabs: Self.tabs)
        bench.fillIn("Rua das Flores, 1")
        await bench.say(words)
        #expect(bench.opened.map(\.request) == (opens ? [words] : []))
        #expect(bench.opened.allSatisfy { $0.measured == nil && !$0.isJudgedRequest })
        #expect(bench.asked.value.count == asked)
        let before = bench.opened.count
        await bench.say(words, name: "Versailles")
        #expect(bench.opened.count == before + 1 && bench.asked.value.count == asked, "called by name, nothing is asked")
        await bench.turnOff()
    }

    @Test("turned off while the field is read, what nobody measured opens nothing and shows nothing", arguments: ["Rua das Flores, 1", ""])
    func turnedOffOverAField(value: String) async {
        bench.measured.value = nil
        await bench.turnOn(tabs: Self.tabs)
        bench.fillIn(value)
        bench.whileAsked = { [bench] in bench.controller.apply(WakeSettings(isEnabled: false)) }
        await bench.say("abre o Notas")
        #expect(bench.asked.value.count == 1 && bench.opened.isEmpty)
        #expect(bench.status.hearing != .setAside("abre o Notas", .soundPlaying))
        await bench.turnOff()
    }

    @Test("turned off while the screen is read, it opens nothing and shows nothing", arguments: [true, false])
    func turnedOff(isOpen: Bool) async {
        await bench.turnOn(tabs: isOpen ? Self.tabs : ["Receitas de pão"])
        bench.whileAsked = { [bench] in bench.controller.apply(WakeSettings(isEnabled: false)) }
        await bench.say("fecha a aba do clube de xadrez")
        #expect(bench.asked.value.count == 1 && bench.opened.isEmpty)
        #expect(bench.status.hearing != .setAside("fecha a aba do clube de xadrez", .soundPlaying))
        await bench.turnOff()
    }
}
