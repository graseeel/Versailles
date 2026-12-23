import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
@testable import VersaillesRuntime

/// Time that only moves when the test says so. A sleep ends once it is due.
private final class RoomClock: AgentTestAudioClock, @unchecked Sendable {
    private let lock = NSLock()
    private var time = Duration.zero
    private var sleepers: [UUID: (deadline: Duration, wake: CheckedContinuation<Void, any Error>)] = [:]

    var now: Duration { lock.withLock { time } }

    func advance(by step: Duration) {
        let due = lock.withLock {
            time += step
            let ready = sleepers.filter { $0.value.deadline <= time }
            for id in ready.keys { sleepers[id] = nil }
            return ready.values.map(\.wake)
        }
        for wake in due { wake.resume() }
    }

    func sleep(until deadline: Duration) async throws {
        let id = UUID()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (wake: CheckedContinuation<Void, any Error>) in
                let ready = lock.withLock {
                    guard time < deadline, !Task.isCancelled else { return true }
                    sleepers[id] = (deadline, wake)
                    return false
                }
                if ready { wake.resume() }
            }
        } onCancel: {
            lock.withLock { sleepers.removeValue(forKey: id) }?.wake.resume(throwing: CancellationError())
        }
    }
}

@Suite("Agent test called by name", .timeLimit(.minutes(1)))
struct AgentTestRoomTests {
    private func parse(_ extra: [String]) -> AgentTestOptions.Parsed {
        AgentTestOptions.parse(arguments: ["app", "--agent-test-report", "/tmp/r", "--agent-test-audio", "/tmp/a.wav"] + extra,
                               environment: ["VERSAILLES_AGENT_TEST": "1"])
    }

    // MARK: Options

    @Test func theModeAndTheVoiceAreRead() {
        guard case let .enabled(options) = parse(["--agent-test-audio-mode", "wake", "--agent-test-voice", "parakeet"]) else {
            Issue.record("expected enabled"); return
        }
        #expect(options.audio?.mode == .wake)
        #expect(options.audio?.voice == .parakeetLocal)
        guard case let .enabled(plain) = parse(["--agent-test-audio-mode", "wake"]) else { Issue.record("expected enabled"); return }
        #expect(plain.audio?.voice == nil, "the voice of the settings")
    }

    @Test(arguments: [["--agent-test-voice", "cloud"], ["--agent-test-voice"],
                      ["--agent-test-audio-mode", "wake", "--agent-test-release-after", "10"]])
    func whatIsRefused(extra: [String]) {
        guard case .invalid = parse(extra) else { Issue.record("expected invalid: \(extra)"); return }
    }

    @Test func theVoiceAloneNeedsARecording() {
        let parsed = AgentTestOptions.parse(
            arguments: ["app", "--agent-test-report", "/tmp/r", "--agent-test-command", "abre", "--agent-test-voice", "apple"],
            environment: ["VERSAILLES_AGENT_TEST": "1"])
        guard case .invalid = parsed else { Issue.record("expected invalid"); return }
    }

    // MARK: The room

    /// Each sample says where it is.
    private func ramp(blocks: Int) -> AgentTestWAV {
        AgentTestWAV(samples: (0..<blocks * AgentTestRoom.blockFrames).map { Int16(truncatingIfNeeded: $0 + 1) })
    }

    @Test func bothMicrophonesHearTheSameInstantAndTheRecordingNeverStartsAgain() async throws {
        let clock = RoomClock()
        let room = AgentTestRoom(recording: ramp(blocks: 20), clock: clock, hostTime: { 7_000_000_000 })
        let first = AgentTestAudioInput(room: room), second = AgentTestAudioInput(room: room)
        #expect(!room.hasStarted)
        var one = try await first.start(.init(voiceProcessing: true)).makeAsyncIterator()
        clock.advance(by: .milliseconds(85 * 3 + 40))
        var heard: [AudioChunk] = []
        for _ in 0..<3 { heard.append(try #require(try await one.next())) }
        // Opened in the middle of the fourth block, beside the other.
        var two = try await second.start(.init(voiceProcessing: true)).makeAsyncIterator()
        clock.advance(by: .milliseconds(85))
        let same = try #require(try await two.next())
        heard.append(try #require(try await one.next()))
        #expect(same == heard[3], "the same samples and the same moment")
        await first.stop()
        clock.advance(by: .milliseconds(85))
        heard.append(try #require(try await two.next()))
        await second.stop()
        // Nobody listens for two blocks: they are gone, and the recording is not.
        clock.advance(by: .milliseconds(170))
        one = try await first.start(.init(voiceProcessing: true)).makeAsyncIterator()
        clock.advance(by: .milliseconds(85))
        let later = try #require(try await one.next())
        await first.stop()

        let samples = heard.flatMap { chunk in ChunkRMSLevel.samples(of: chunk).map { Int(($0 * 32_768).rounded()) } }
        #expect(samples == Array(1...5 * AgentTestRoom.blockFrames), "nothing twice and nothing missing")
        #expect(heard.map(\.hostTimeNanos) == (1...5).map { 7_000_000_000 + UInt64($0) * 85_000_000 })
        #expect(later.hostTimeNanos == 7_000_000_000 + 8 * 85_000_000)
        #expect(room.positionMs(ofHostTime: later.hostTimeNanos) == 680)
        #expect(second.openedSpans == [.init(startMs: 295, endMs: 465)])
    }

    // MARK: The script

    @MainActor private final class Surface: AgentTestVoiceSurface {
        let input: AgentTestAudioInput
        var log: [(String, Int)] = []
        var listeningProblem: String?
        var opensMicrophone = true
        /// Busy with a request until this moment of the recording.
        var busyUntil = 0
        var pillListens = false
        init(_ input: AgentTestAudioInput) { self.input = input }

        func pressShortcut() { log.append(("press", input.positionMs)) }
        func releaseShortcut() { log.append(("release", input.positionMs)) }
        func activateListening() { log.append(("open", input.positionMs)) }
        func listenForTheName() {
            log.append(("listen", input.positionMs))
            if opensMicrophone { Task { _ = try? await input.start(.init(voiceProcessing: true)) } }
        }
        var isIdle: Bool { !pillListens && input.positionMs >= busyUntil }
        func isAtRest() async -> Bool { isIdle }
        func isQuiet() async -> Bool { pillListens }
        func close() {
            log.append(("close", input.positionMs))
            pillListens = false
        }
    }

    @MainActor private func run(_ surface: Surface, _ clock: RoomClock) async throws -> Bool {
        let options = AgentTestAudioOptions(file: URL(fileURLWithPath: "/tmp/a.wav"), mode: .wake)
        return try await AgentTestVoiceScript(options: options, input: surface.input) { @MainActor step in
            for _ in 0..<5 { await Task.yield() }
            clock.advance(by: step)
        }.run(on: surface)
    }

    @MainActor @Test(arguments: [(0, 1_700), (3_000, 3_000)])
    func theRunEndsOnceTheRecordingDidAndTheAppStopped(busyUntil: Int, restsFrom: Int) async throws {
        let clock = RoomClock()
        let surface = Surface(AgentTestAudioInput(recording: ramp(blocks: 20), clock: clock))
        surface.busyUntil = busyUntil
        #expect(try await run(surface, clock))
        #expect(surface.log.map(\.0) == ["listen"], "nobody presses anything")
        #expect((restsFrom + 4_000...restsFrom + 4_100).contains(surface.input.positionMs), "\(surface.input.positionMs)")
    }

    @MainActor @Test func aPillLeftListeningIsClosedAfterTheRecording() async throws {
        let clock = RoomClock()
        let surface = Surface(AgentTestAudioInput(recording: ramp(blocks: 20), clock: clock))
        surface.pillListens = true
        #expect(try await run(surface, clock))
        #expect(surface.log.map(\.0) == ["listen", "close"])
    }

    @MainActor @Test(arguments: ["the screen is locked", nil])
    func aListeningThatNeverOpensEndsTheRun(problem: String?) async throws {
        let clock = RoomClock()
        let surface = Surface(AgentTestAudioInput(recording: ramp(blocks: 20), clock: clock))
        surface.opensMicrophone = false
        surface.listeningProblem = problem
        #expect(try await run(surface, clock) == false)
        #expect(clock.now <= .seconds(16))
    }

    // MARK: Each utterance

    private let spans: [AgentTestSpeechSpan] = [.init(startMs: 1_000, endMs: 2_500), .init(startMs: 5_000, endMs: 6_000),
                                                .init(startMs: 9_000, endMs: 9_700), .init(startMs: 12_000, endMs: 13_000)]

    private func timing(_ stage: LoopTimingStage) -> LoopTimingEvent {
        .init(turnID: UUID(), stage: stage, timestamp: .now, elapsedSinceTurnStart: .zero)
    }

    private func entry(_ step: ActionStep, _ line: String, _ outcome: ActionOutcome = .success) -> JournalEntry {
        JournalEntry(stepID: step.id, origin: .fastPath, redactedLine: line, outcome: outcome, duration: .zero, undoStrategy: .none(reason: "test"))
    }

    private func step() -> ActionStep { ActionStep(id: UUID(), action: .openApplication(name: "x"), origin: .fastPath) }

    @Test func whatIsDoneBelongsToTheWordsItCameFrom() {
        var calls = AgentTestCallTimeline()
        let open = step(), front = step(), close = step()
        calls.called(phrase: "Versailles", request: "abre a Calculadora", opened: true, lastWordMs: 2_480, atMs: 3_100)
        // The panel says the call's request again, with no times.
        calls.heard("abre a Calculadora", isFinal: true, lastWordMs: nil, atMs: 3_200)
        calls.record(timing(.routeDecided), atMs: 3_250)
        calls.record(.stepProposed(open), atMs: 3_260)
        // Late: the next one is being said already.
        calls.record(timing(.actionStarted), atMs: 5_100)
        calls.called(phrase: nil, request: "que horas são", opened: true, lastWordMs: 5_950, atMs: 6_700)
        calls.heard("que horas são", isFinal: true, lastWordMs: nil, atMs: 6_750)
        calls.answered(atMs: 6_900)
        // Only the name, and the pill that opened for it hears the rest.
        calls.called(phrase: "Versailles", request: nil, opened: true, lastWordMs: 9_650, atMs: 10_300)
        calls.heard("fecha a", isFinal: false, lastWordMs: nil, atMs: 12_600)
        calls.heard("fecha a Calculadora", isFinal: true, lastWordMs: 12_950, atMs: 13_600)
        calls.record(.stepProposed(front), atMs: 13_700)
        calls.record(timing(.actionStarted), atMs: 13_750)
        calls.record(.stepProposed(close), atMs: 13_900)
        calls.record(timing(.actionStarted), atMs: 13_950)

        let said = calls.utterances(of: spans, journal: [entry(open, "open Calculator"), entry(front, "open Calculator"),
                                                         entry(close, "press cmd+q")])
        #expect(said.map(\.heard) == ["Versailles, abre a Calculadora", "que horas são", "Versailles", "fecha a Calculadora"])
        #expect(said.map(\.action) == ["open Calculator", "answer", nil, "open Calculator"])
        #expect(said[3].actions == ["open Calculator", "press cmd+q"])
        #expect(said[1].actions == nil)
        #expect(said.map(\.firstActionMs) == [2_600, 900, nil, 750])
        #expect(said.map(\.openedPill) == [true, true, true, false])
        #expect(said.map(\.finalMs) == [600, 700, nil, 600])
        #expect(said[3].firstPartialMs == 600)
        #expect(said.map(\.startMs) == spans.map(\.startMs))
    }

    @Test func whyNothingHappenedIsSaid() {
        var calls = AgentTestCallTimeline()
        calls.refused("vamos jantar", reason: "words", atMs: 3_000)
        calls.listening("checking ended by=text after=1240 ms floor=0.0110", atMs: 3_000)
        calls.listening("called source=followUp byName=false words=4", atMs: 6_600)
        calls.called(phrase: nil, request: "a Calculadora é boa", opened: false, lastWordMs: nil, atMs: 6_650)
        calls.listening("not for the assistant; the window goes on", atMs: 6_700)
        calls.called(phrase: "Versailles", request: "abre o Zzz", opened: true, lastWordMs: nil, atMs: 10_300)
        calls.heard("abre o Zzz", isFinal: true, lastWordMs: nil, atMs: 10_320)
        calls.failed("Não encontrei esse app.", atMs: 10_500)
        let said = calls.utterances(of: spans, journal: [])
        #expect(said.map(\.reason) == ["the listening left the words out: words", "not for the assistant; the window goes on",
                                       "Não encontrei esse app.", "the listening heard no voice"])
        #expect(said.map(\.openedPill) == [false, false, true, false])
        #expect(said.allSatisfy { $0.action == nil && $0.firstActionMs == nil })
        #expect(said[0].heard == "vamos jantar")
        #expect(said[3].heard == nil)
    }

    @Test func aConfirmationIsAQuestionAndAFailedActionSaysWhy() {
        var calls = AgentTestCallTimeline()
        let failed = step()
        calls.called(phrase: "Versailles", request: "apaga tudo", opened: true, lastWordMs: nil, atMs: 3_000)
        calls.record(.confirmationRequested(.init(id: UUID(), summary: "Apagar?", risk: .high, step: step(), expiresAt: .now)), atMs: 3_300)
        calls.called(phrase: nil, request: "abre a Calculadora", opened: true, lastWordMs: nil, atMs: 6_500)
        calls.record(.stepProposed(failed), atMs: 6_600)
        calls.record(timing(.actionStarted), atMs: 6_610)
        let said = calls.utterances(of: spans, journal: [entry(failed, "open-app Calculator", .failed(reason: "not installed"))])
        #expect(said[0].question == "Apagar?")
        #expect(said[0].action == nil && said[0].reason == nil)
        #expect(said[1].action == "open-app Calculator")
        #expect(said[1].reason == "not installed")
    }

    @Test func theLogHasNoWordOfWhatWasHeard() {
        var calls = AgentTestCallTimeline()
        let open = step()
        calls.called(phrase: "Versailles", request: "abre a Calculadora", opened: true, lastWordMs: nil, atMs: 3_000)
        calls.record(.stepProposed(open), atMs: 3_100)
        calls.refused("vamos jantar", reason: "words", atMs: 6_600)
        var report = AgentTestVoiceTimeline().report(
            options: .init(file: URL(fileURLWithPath: "/tmp/a.wav"), mode: .wake), recording: ramp(blocks: 2), microphone: [])
        report.utterances = calls.utterances(of: spans, journal: [entry(open, "open-app Calculadora")])
        let lines = report.summary.joined(separator: "\n")
        #expect(lines.contains("pill=opened action=open-app asked=false"))
        #expect(!lines.contains("Calculadora") && !lines.contains("jantar"))
    }

    // MARK: Nothing is saved

    @Test func theNameIsTurnedOnOnlyInMemory() throws {
        let suite = "agent-test-room-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { UserDefaults.standard.removePersistentDomain(forName: suite) }
        WakeSettings(isEnabled: false, phrases: ["Oi Versailles"], followUpEnabled: false, followUpSeconds: 20).save(to: defaults)
        func saved() throws -> Data {
            try PropertyListSerialization.data(fromPropertyList: try #require(defaults.persistentDomain(forName: suite)),
                                               format: .xml, options: 0)
        }
        let before = try saved()
        let run = WakeSettings.load(from: defaults).listeningForThisRun()
        #expect(run.isActive)
        #expect(run.followUpDuration == .seconds(20))
        #expect(run.phrases == ["Oi Versailles"], "the person's own name for it")
        #expect(try saved() == before)
        #expect(!WakeSettings.load(from: defaults).isEnabled)
    }

    @Test func wordsHandedOverAreNotWritten() {
        let collected = LockedTexts()
        TranscriptDebugLog(handingOver: { collected.append("\($0.rawValue)|\($1)|\($2 ?? "-")") }).record(.wake, "oi", reason: "words")
        #expect(collected.all == ["wake|oi|words"])
    }
}

private final class LockedTexts: @unchecked Sendable {
    private let lock = NSLock()
    private var texts: [String] = []
    var all: [String] { lock.withLock { texts } }
    func append(_ text: String) { lock.withLock { texts.append(text) } }
}
