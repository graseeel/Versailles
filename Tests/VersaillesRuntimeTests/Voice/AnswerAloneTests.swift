import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
import VersaillesProviders
import VersaillesTestSupport
@testable import VersaillesRuntime

/// What counts as an answer while a question waits, by the words alone.
@Suite("Words that answer a question without the name")
struct AnswerAloneTests {
    private static let names = WakePhraseDetector(phrases: ["Versailles"])

    private func answer(_ text: String, aloud: String? = nil, pauses: Set<Int> = []) -> String? {
        let reading = RequestStopSpotter.reading(
            of: text, isFinal: true, names: Self.names, pauses: pauses, question: ExpectedAnswer(aloud: aloud))
        guard case let .answer(answer, isOver: true) = reading else { return nil }
        return answer.words
    }

    @Test("the whole utterance is the answer", arguments: [
        "confirmar", "Confirma.", "confirmo", "pode confirmar", "confirm", "Confirm!", "pode mandar", "pode fechar", "pode pagar", "yes, send",
        "cancelar", "Cancela.", "não", "Não.", "cancel", "no",
    ])
    func answers(_ text: String) {
        #expect(answer(text) == text.trimmingCharacters(in: .punctuationCharacters))
        // Nothing asked: only a stop may come out of it.
        if case .answer = RequestStopSpotter.reading(of: text, isFinal: true, names: Self.names) { Issue.record("\(text) with no question") }
    }

    @Test("a yes the recognizer made up, or said before the word, changes nothing", arguments: [
        ("Sim. Confirmar", "Confirmar"), ("yes, confirm", "confirm"), ("ok, pode mandar", "pode mandar"), ("Sim. Sim. Cancelar", "Cancelar"),
    ])
    func afterAYes(_ text: String, words: String) {
        #expect(answer(text) == words)
    }

    @Test("a sentence with more in it, or a yes alone, answers nothing", arguments: [
        "confirmar presença no evento", "confirma se ele vem", "cancela a reunião de amanhã", "cancel my subscription", "confirm the booking",
        "sim", "Sim.", "pode", "ok", "yes", "aprovo", "claro", "go ahead", "vou confirmar", "ela disse confirmar", "não confirmar",
        "pode mandar um abraço", "preciso cancelar", "eu acho que não", "tem que confirmar", "please confirm your email",
    ])
    func noAnswer(_ text: String) {
        #expect(answer(text) == nil)
    }

    @Test("a sentence that cancels something else does not stop the request either; cancelling this does")
    func cancellingSomethingElse() {
        func reading(_ text: String, asked: Bool) -> ContinuousCommandSpotter.Reading {
            RequestStopSpotter.reading(of: text, isFinal: true, names: Self.names, question: asked ? ExpectedAnswer() : nil)
        }
        #expect(reading("cancela a reunião de amanhã", asked: true) == .nothing)
        #expect(reading("cancela a reunião de amanhã", asked: false) == .command(.stop), "as before, with no question")
        for text in ["cancela isso", "pare", "para", "stop", "cancel that please"] {
            #expect(reading(text, asked: true) == .command(.stop), "\(text)")
        }
    }

    @Test("what was said before a silence is another sentence")
    func afterASilence() {
        #expect(answer("ela vem amanhã confirmar") == nil)
        #expect(answer("ela vem amanhã confirmar", pauses: [3]) == "confirmar")
        #expect(answer("confirmar presença", pauses: [1]) == nil)
        #expect(answer("que filme bom pode", pauses: [3]) == nil)
    }

    @Test("the question read aloud and heard back is not what the person says after it", arguments: [
        ("Clicar no botão “Enviar” em Mail?", "clicar no botão enviar em mail confirmar", "confirmar" as String?),
        ("Clicar no botão “Enviar” em Mail?", "clicar no botão viar em mail confirmar", "confirmar"),
        ("Clicar no botão “Enviar” em Mail?", "clicar no botão enviar em mail", nil),
        ("Clicar no botão “Enviar” em Mail?", "então a gente vai confirmar", nil),
        ("Click the “Send” button in Mail?", "click the send button in mail confirm", "confirm"),
        ("Clicar no botão “Enviar” em Mail?", "clicar no botão enviar em mail não confirmar", nil),
        ("Clicar no botão “Enviar” em Mail?", "não clicar no botão enviar em mail confirmar", nil),
        ("Clicar no botão “Enviar” em Mail?", "clicar no botão enviar em mail ele vai confirmar", nil),
        ("Click the “Send” button in Mail?", "click the send button in mail don't confirm", nil),
        ("Clicar no botão “Enviar” em Mail?", "clicar no botão enviar em meio cancelar", "cancelar"),
    ])
    func overTheQuestion(aloud: String, text: String, words: String?) {
        #expect(answer(text, aloud: aloud) == words)
        #expect(answer(text) == nil, "with nothing read out those are words of somebody")
    }
}

@Suite("The microphone of a question", .timeLimit(.minutes(5)))
struct AnswerListeningTests {
    private final class Bench: @unchecked Sendable {
        let time = ManualTimeSource(), heard = HeardCommands(), listener: StopOnlyListener, audio = FakeAudioInput.openMicrophone()
        let session: ScriptedStopSession
        private let reader: Task<Void, Never>
        /// The host clock when the manual one began.
        static let boot: UInt64 = 1_000_000_000_000

        init(during activity: StopListeningActivity = .question) async throws {
            let recognizer = ScriptedOnDeviceRecognizer(), time = time, heard = heard
            listener = StopOnlyListener(
                audioInput: audio, recognizer: recognizer, names: { WakePhraseDetector(phrases: ["Versailles"]) },
                clock: time.source, hostTime: { Self.host(time.elapsed) })
            let commands = await listener.open(locale: "pt-BR", during: activity)
            reader = Task { for await command in commands { heard.add(command) } }
            session = try #require(await recognizer.sessions.first)
            await expect { await $0.listener.gaveAudioForTesting }
        }

        func expect(_ what: Comment? = nil, _ condition: @Sendable (Bench) async -> Bool) async {
            let came = await SignalWait.poll(every: .milliseconds(1)) { await condition(self) }
            #expect(came, what)
        }

        static func host(_ elapsed: Duration) -> UInt64 {
            boot + UInt64(elapsed.components.seconds) * 1_000_000_000 + UInt64(elapsed.components.attoseconds / 1_000_000_000)
        }

        func say(_ texts: String..., isFinal: Bool = false, wordTimes: [UInt64]? = nil) async {
            for text in texts {
                let before = await listener.weighedForTesting
                session.say(text, isFinal: isFinal, wordTimes: wordTimes)
                await expect("\(text)") { await $0.listener.weighedForTesting > before }
            }
        }

        /// Gives the audio and returns once the listener is done with all of it, however busy the machine. It takes one chunk
        /// at a time, so when the empty one after the last reaches the recognizer, what came before was decided.
        func hear(_ chunks: [AudioChunk]) async {
            for chunk in chunks { audio.deliver(chunk) }
            guard let last = chunks.last else { return }
            let end = AudioChunk(format: last.format, data: Data(), hostTimeNanos: last.hostTimeNanos + 1)
            audio.deliver(end)
            await expect("the audio was heard") { $0.session.emptyChunkTaken == end.hostTimeNanos }
        }

        /// Time enough for the last words to be the last ones, and for what they are to come out.
        func settle(expecting count: Int) async {
            time.advance(by: StopOnlyListener.unfinishedStopDelay)
            await audio.goOn(until: listener, reading: session)
            await expect { $0.heard.values.count >= count }
            for _ in 0..<200 { await Task.yield() }
            #expect(heard.values.count == count)
        }

        func close() async {
            await listener.close()
            await reader.value
        }
    }

    @Test("only while a question waits", arguments: [StopListeningActivity.request, .question])
    func onlyWhileAQuestionWaits(activity: StopListeningActivity) async throws {
        let bench = try await Bench(during: activity)
        await bench.say("confirmar")
        await bench.settle(expecting: 0)
        await bench.listener.expectAnswer(ExpectedAnswer())
        bench.time.advance(by: .seconds(2))
        await bench.say("confirmar confirmar")
        await bench.settle(expecting: 1)
        #expect(bench.heard.answers == ["confirmar"])
        await bench.listener.expectAnswer(nil)
        bench.time.advance(by: .seconds(2))
        await bench.say("confirmar confirmar confirmar")
        await bench.settle(expecting: 1)
        await bench.close()
    }

    /// Audio of `milliseconds`, in chunks of 20 ms, on a clock that begins at one second.
    private static func sound(_ loud: Bool, _ milliseconds: Int, from start: Int) -> [AudioChunk] {
        let format = AudioFormat(sampleRate: 16_000, channelCount: 1, encoding: .pcmInt16)
        return stride(from: 0, to: milliseconds, by: 20).map { offset in
            let samples = (0..<320).map { Int16(loud ? ($0 % 40 < 20 ? 8_000 : -8_000) : 0) }
            return AudioChunk(format: format, data: samples.withUnsafeBufferPointer { Data(buffer: $0) },
                              hostTimeNanos: UInt64(1_000 + start + offset + 20) * 1_000_000)
        }
    }

    @Test("0.7 s after the voice ends the final text is asked for, with nothing else to wait for", arguments: [true, false])
    func howLongItWaits(isWrittenInTime: Bool) async throws {
        let bench = try await Bench()
        await bench.listener.expectAnswer(ExpectedAnswer())
        if isWrittenInTime { await bench.say("Confirmar") }
        await bench.hear(Self.sound(false, 400, from: 0) + Self.sound(true, 600, from: 400) + Self.sound(false, 680, from: 1_000))
        #expect(bench.session.finalsAsked == 0, "the person may go on")
        await bench.hear(Self.sound(false, 40, from: 1_680))
        if !isWrittenInTime {
            #expect(bench.session.finalsAsked == 0, "no words yet")
            await bench.say("Confirmar")
            bench.audio.deliver(Self.sound(false, 20, from: 1_720)[0])
        }
        await bench.expect { $0.heard.answers == ["Confirmar"] }
        #expect(bench.session.finalsAsked == 1)
        await bench.close()
    }

    @Test("a noise with no words is forgotten: what is said later is heard to its end")
    func aNoiseBefore() async throws {
        let bench = try await Bench()
        await bench.listener.expectAnswer(ExpectedAnswer())
        await bench.hear(Self.sound(false, 400, from: 0) + Self.sound(true, 300, from: 400) + Self.sound(false, 800, from: 700))
        bench.time.advance(by: .seconds(2))
        await bench.hear(Self.sound(false, 20, from: 1_500))
        await bench.say("confirmar")
        await bench.hear(Self.sound(false, 20, from: 1_520))
        #expect(bench.session.finalsAsked == 0)
        await bench.close()
    }

    @Test("over sound, the end of a sentence cut in two is no answer; after a silence it is", arguments: [false, true])
    func cutInTwo(silence: Bool) async throws {
        let bench = try await Bench()
        await bench.listener.expectAnswer(ExpectedAnswer())
        bench.session.hears("pode mandar que eu vou")
        await bench.say("pode mandar")
        await bench.settle(expecting: 0)
        if silence { bench.time.advance(by: .seconds(2)) }
        await bench.say("confirmar")
        await bench.settle(expecting: silence ? 1 : 0)
        await bench.close()
    }

    @Test("the end of a sentence said after a hesitation is no approval; after a silence, a yes or the name it is", arguments: [
        ("a gente precisa", 800, "confirmar", false), ("você tem que", 950, "confirmar", false), ("a gente precisa", 1_200, "confirmar", true),
        ("sim", 800, "confirmar", true), ("Versailles", 800, "confirmar", true), ("a gente precisa", 800, "cancelar", true),
    ])
    func afterAHesitation(before: String, gap: Int, words: String, answers: Bool) async throws {
        let bench = try await Bench()
        await bench.listener.expectAnswer(ExpectedAnswer())
        func at(_ milliseconds: Int) -> UInt64 { Bench.boot + UInt64(milliseconds) * 1_000_000 }
        bench.time.advance(by: .seconds(1))
        let count = before.split(separator: " ").count
        await bench.say(before, wordTimes: (0..<count).map { at(400 + $0 * 100) } + [at(1_000)])
        for chunk in Self.sound(false, 400, from: 0) + Self.sound(true, 600, from: 400) + Self.sound(false, 740, from: 1_000) { bench.audio.deliver(chunk) }
        await bench.expect { $0.session.finalsAsked == 1 }
        await bench.expect { await $0.listener.weighedForTesting == 2 }
        bench.time.advance(by: .seconds(2))
        await bench.say(words, wordTimes: [at(1_000 + gap), at(1_600 + gap)])
        await bench.settle(expecting: answers ? 1 : 0)
        await bench.close()
    }

    @Test("words that go on are no answer, in either language", arguments: [
        ["confirmar", "confirmar presença", "confirmar presença no evento"], ["cancela", "cancela a", "cancela a reunião de amanhã"],
        ["confirm", "confirm the", "confirm the booking"],
    ])
    func wordsThatGoOn(texts: [String]) async throws {
        let bench = try await Bench()
        await bench.listener.expectAnswer(ExpectedAnswer())
        for text in texts {
            await bench.say(text)
            bench.time.advance(by: .milliseconds(300))
        }
        await bench.settle(expecting: 0)
        await bench.close()
    }

    @Test("one answer comes out once, however often it is written again; said again, it is another")
    func once() async throws {
        let bench = try await Bench()
        await bench.listener.expectAnswer(ExpectedAnswer())
        await bench.say("confirmar", "Confirmar", "Confirmar.", "Sim. Confirmar.")
        await bench.settle(expecting: 1)
        // The next question: nothing was said to it.
        await bench.listener.expectAnswer(ExpectedAnswer())
        await bench.settle(expecting: 1)
        await bench.say("Confirmar")
        await bench.settle(expecting: 2)
        await bench.close()
    }

    @Test("an answer waiting for its next word is not given to the question that comes meanwhile")
    func replacedWhileWaiting() async throws {
        let bench = try await Bench()
        await bench.listener.expectAnswer(ExpectedAnswer())
        await bench.say("confirmar")
        await bench.time.waitForSleepers()
        await bench.listener.expectAnswer(ExpectedAnswer(aloud: "Pagar?"))
        await bench.settle(expecting: 0)
        await bench.close()
    }

    @Test("it began when its word was said, or as early as it may have been when nobody knows")
    func whenItBegan() async throws {
        let bench = try await Bench()
        await bench.listener.expectAnswer(ExpectedAnswer())
        bench.time.advance(by: .seconds(10))
        let said = Bench.host(bench.time.elapsed - .milliseconds(400)), now = bench.time.source.now()
        await bench.say("confirmar", wordTimes: [said, said + 300_000_000])
        await bench.settle(expecting: 1)
        guard case let .answer(timed)? = bench.heard.values.last else { return }
        #expect(timed.began == now - .milliseconds(400) - StopOnlyListener.wordStartError)
        #expect(timed.wordTimes == [said, said + 300_000_000] && !timed.isByName)
        await bench.close()

        let untimed = try await Bench()
        await untimed.listener.expectAnswer(ExpectedAnswer())
        let arrival = untimed.time.source.now()
        // Times that are not one for each word, and one for the end, say nothing.
        await untimed.say("pode confirmar", wordTimes: [said, said + 300_000_000])
        await untimed.settle(expecting: 1)
        guard case let .answer(answer)? = untimed.heard.values.last else { return }
        #expect(answer.began == arrival - StopOnlyListener.recognitionDelay && answer.wordTimes == nil)
        await untimed.close()
    }

    @Test("a silence between the words is told by when they were said", arguments: [(UInt64(400), false), (1_500, true)])
    func silenceByTheWordTimes(milliseconds: UInt64, answers: Bool) async throws {
        let bench = try await Bench()
        await bench.listener.expectAnswer(ExpectedAnswer())
        bench.time.advance(by: .seconds(20))
        let first = Bench.host(.seconds(15))
        let vou = first + 300_000_000, confirmar = vou + milliseconds * 1_000_000
        await bench.say("eu vou confirmar", wordTimes: [first, vou, confirmar, confirmar + 2_000_000_000])
        await bench.settle(expecting: answers ? 1 : 0)
        await bench.close()
    }
}
