import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
import VersaillesTestSupport
@testable import VersaillesRuntime

/// Time that only moves when the test says so.
private final class ManualClock: AgentTestAudioClock, @unchecked Sendable {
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

/// A 440 Hz tone for speech: `(milliseconds, loud)` pieces.
private func recording(_ pieces: [(Int, Bool)]) -> AgentTestWAV {
    var samples: [Int16] = []
    for (milliseconds, loud) in pieces {
        for index in 0..<milliseconds * 16 {
            samples.append(loud ? Int16(8_000 * sin(Double(index) * 2 * .pi * 440 / 16_000)) : 0)
        }
    }
    return AgentTestWAV(samples: samples)
}

private func wav(rate: Int, channels: Int, bits: Int, code: Int, frames: [Double]) -> Data {
    var data = Data()
    func put(_ value: Int, _ width: Int) { for index in 0..<width { data.append(UInt8((value >> (8 * index)) & 0xFF)) } }
    let width = bits / 8, size = frames.count * channels * width
    data.append(contentsOf: Array("RIFF".utf8)); put(36 + size, 4); data.append(contentsOf: Array("WAVE".utf8))
    data.append(contentsOf: Array("fmt ".utf8)); put(16, 4)
    put(code, 2); put(channels, 2); put(rate, 4); put(rate * channels * width, 4); put(channels * width, 2); put(bits, 2)
    data.append(contentsOf: Array("data".utf8)); put(size, 4)
    for frame in frames {
        for _ in 0..<channels {
            if code == 3 { put(Int(Float(frame).bitPattern), 4) } else { put(Int(frame * Double(1 << (bits - 1))), width) }
        }
    }
    return data
}

@Suite("Agent test with a recording", .timeLimit(.minutes(5)))
struct AgentTestAudioTests {
    private let env = ["VERSAILLES_AGENT_TEST": "1"]
    private func parse(_ extra: [String]) -> AgentTestOptions.Parsed {
        AgentTestOptions.parse(arguments: ["app", "--agent-test-report", "/tmp/r"] + extra, environment: env)
    }

    @Test func optionsTakeARecordingInPlaceOfTheCommand() {
        guard case let .enabled(options) = parse(["--agent-test-audio", "/tmp/a.wav"]) else {
            Issue.record("expected enabled"); return
        }
        #expect(options.command.isEmpty)
        #expect(options.audio?.mode == .hold)
        #expect(options.audio?.releaseAfter == .zero)
        guard case let .enabled(held) = parse(["--agent-test-audio", "/tmp/a.wav", "--agent-test-release-after", "250"])
        else { Issue.record("expected enabled"); return }
        #expect(held.audio?.releaseAfter == .milliseconds(250))
    }

    @Test(arguments: [
        ["--agent-test-audio", "/tmp/a.wav", "--agent-test-command", "abre"],
        ["--agent-test-audio", "a.wav"],
        ["--agent-test-audio", "/tmp/a.wav", "--agent-test-audio-mode", "tap"],
        ["--agent-test-audio", "/tmp/a.wav", "--agent-test-audio-mode", "open", "--agent-test-release-after", "1"],
        ["--agent-test-command", "abre", "--agent-test-audio-mode", "open"],
    ])
    func optionsThatAreRefused(extra: [String]) {
        guard case .invalid = parse(extra) else { Issue.record("expected invalid: \(extra)"); return }
    }

    @Test func aRecordingIsNamedAsItsSystemNamesFiles() {
        func parse(_ audio: String, _ report: String, on system: HostSystem) -> AgentTestOptions.Parsed {
            AgentTestOptions.parse(arguments: ["app", "--agent-test-audio", audio, "--agent-test-report", report], environment: env, on: system)
        }
        for path in [#"C:\gravacoes\a.wav"#, "c:/gravacoes/a.wav"] {
            guard case let .enabled(options) = parse(path, #"C:\relatorio"#, on: .windows) else { Issue.record("refused \(path)"); continue }
            #expect(options.audio?.mode == .hold)
            guard case .invalid = parse(path, "/tmp/r", on: .mac) else { Issue.record("on the Mac \(path) is relative"); continue }
        }
        for relative in ["a.wav", #"gravacoes\a.wav"#, "C:a.wav"] {
            guard case .invalid = parse(relative, #"C:\relatorio"#, on: .windows) else { Issue.record("took \(relative)"); continue }
        }
        guard case .invalid = parse(#"C:\a.wav"#, #"C:\"#, on: .windows) else { Issue.record("a drive is no folder for a report"); return }
    }

    @Test func withoutTheEnvironmentNothingChanges() {
        let arguments = ["app", "--agent-test-audio", "/tmp/a.wav", "--agent-test-report", "/tmp/r"]
        #expect(AgentTestOptions.parse(arguments: arguments, environment: [:]) == .disabled)
    }

    @Test func otherPCMFormatsBecomeTheMicrophoneFormat() throws {
        let tone = (0..<4_800).map { 0.5 * sin(Double($0) * 2 * .pi * 440 / 48_000) }
        let decoded = try AgentTestWAV.decode(wav(rate: 48_000, channels: 2, bits: 32, code: 3, frames: tone))
        #expect(decoded.samples.count == 1_600)
        #expect(abs(Int(decoded.samples.max() ?? 0) - 16_384) < 600)
        let same = try AgentTestWAV.decode(wav(rate: 16_000, channels: 1, bits: 16, code: 1, frames: [0, 0.5, -0.5]))
        #expect(same.samples == [0, 16_384, -16_384])
        let wide = try AgentTestWAV.decode(wav(rate: 16_000, channels: 1, bits: 24, code: 1, frames: [-0.25]))
        #expect(wide.samples == [-8_192])
    }

    @Test func filesThatAreNotReadablePCMAreRefused() {
        let good = wav(rate: 16_000, channels: 1, bits: 16, code: 1, frames: [0, 0, 0, 0])
        for bad in [Data("ID3 not a wave".utf8), good.dropLast(4),
                    wav(rate: 16_000, channels: 1, bits: 16, code: 7, frames: [0]),
                    wav(rate: 16_000, channels: 1, bits: 16, code: 1, frames: [])] {
            #expect(throws: VersaillesError.self) { try AgentTestWAV.decode(Data(bad)) }
        }
    }

    @Test func aLongPauseSeparatesUtterances() {
        let spans = recording([(200, false), (400, true), (300, false), (200, true), (900, false), (300, true)])
            .speechSpans()
        #expect(spans == [.init(startMs: 200, endMs: 1_100), .init(startMs: 2_000, endMs: 2_300)])
    }

    /// The last syllables are lower than the loudest one: a fixed floor would end the speech before them.
    @Test(arguments: [1.0, 0.05]) func theEndOfALowVoiceIsWhereItIs(gain: Double) {
        var samples: [Int16] = []
        for (ms, level) in [(300, 0.0004), (600, 0.2), (400, 0.03), (500, 0.0004)] {
            samples += (0..<ms * 16).map { Int16((level * gain * 32_768 * sin(Double($0) * 2 * .pi * 220 / 16_000)).rounded()) }
        }
        #expect(AgentTestWAV(samples: samples).speechSpans() == [.init(startMs: 300, endMs: 1_300)])
    }

    @Test func blocksComeAtRealTimeAndAReopeningGoesOnFromTheClock() async throws {
        let clock = ManualClock()
        let samples = (0..<16_000).map { Int16($0 / 1360 + 1) }
        let input = AgentTestAudioInput(recording: AgentTestWAV(samples: samples), clock: clock)
        let config = AudioInputConfiguration(format: AgentTestAudioInput.format, voiceProcessing: true)
        #expect(!input.hasStarted)
        var chunks = try await input.start(config).makeAsyncIterator()
        await #expect(throws: VersaillesError.self) { _ = try await input.start(config) }
        func marker(_ chunk: AudioChunk?) -> Int { Int(chunk?.data.first ?? 255) }

        clock.advance(by: .milliseconds(85))
        let first = try await chunks.next()
        #expect(first?.data.count == 2_720)
        #expect(marker(first) == 1)
        clock.advance(by: .milliseconds(85))
        #expect(marker(try await chunks.next()) == 2)
        await input.stop()
        #expect(try await chunks.next() == nil)

        // Closed for five blocks: what was said meanwhile is gone.
        clock.advance(by: .milliseconds(425))
        var again = try await input.start(config).makeAsyncIterator()
        clock.advance(by: .milliseconds(85))
        #expect(marker(try await again.next()) == 8)
        // Past the end of the file the microphone stays open and silent.
        clock.advance(by: .seconds(1))
        var last: AudioChunk?
        // Blocks 8 to 18 are due by now; asking for one more would wait for the clock.
        for _ in 0..<11 { last = try await again.next() }
        #expect(marker(last) == 0)
        await input.stop()
        #expect(input.openedSpans.map(\.startMs) == [0, 595])
    }

    @Test func theProductionPipelineHearsTheRecording() async throws {
        let input = AgentTestAudioInput(recording: recording([(200, false), (600, true)]))
        let speech = FakeOpenAISpeechToTextProvider(finalText: "rola pra baixo")
        let pipeline = VoicePipeline(dependencies: .init(
            audioInput: input, speechToText: speech, voiceInput: { .init(reduceNoise: true) }))
        let events = await pipeline.events
        try await pipeline.start(locale: "pt-BR", format: AgentTestAudioInput.format)
        var order: [String] = []
        for await event in events {
            switch event {
            case .userSpeechStarted: order.append("started")
            case .endpointReached: order.append("endpoint")
            case let .transcript(transcript) where transcript.isFinal: order.append(transcript.text)
            default: break
            }
            if order.count == 3 { break }
        }
        await pipeline.stop()
        // The recognizer's final and the endpoint come from two tasks, in either order.
        #expect(order.first == "started")
        #expect(order.sorted() == ["endpoint", "rola pra baixo", "started"])
    }

    @MainActor
    private final class Surface: AgentTestVoiceSurface {
        let input: AgentTestAudioInput
        var log: [(String, Int)] = []
        var isIdle = true
        /// How long a pill stays up once opened, in the recording's time; `nil` waits to be released or closed.
        var requestMs: Int?
        var openedAt = 0
        var opensMicrophone = true
        init(_ input: AgentTestAudioInput) { self.input = input }

        private func open(_ name: String) {
            log.append((name, input.positionMs))
            guard opensMicrophone else { return }
            isIdle = false
            openedAt = input.positionMs
            Task { _ = try? await input.start(.init(voiceProcessing: true)) }
        }
        func pressShortcut() { open("press") }
        func activateListening() { open("listen") }
        func releaseShortcut() {
            log.append(("release", input.positionMs))
            isIdle = true
        }
        func isQuiet() async -> Bool { true }
        func close() {
            log.append(("close", input.positionMs))
            isIdle = true
        }
        func tick() {
            if let requestMs, !isIdle, input.hasStarted, input.positionMs - openedAt >= requestMs {
                log.append(("done", input.positionMs))
                isIdle = true
                Task { await input.stop() }
            }
        }
    }

    @MainActor
    private func run(_ surface: Surface, mode: AgentTestAudioMode, releaseAfter: Duration = .zero,
                     clock: ManualClock) async throws -> Bool {
        let options = AgentTestAudioOptions(file: URL(fileURLWithPath: "/tmp/a.wav"), mode: mode,
                                            releaseAfter: releaseAfter)
        let script = AgentTestVoiceScript(options: options, input: surface.input) { @MainActor step in
            try Task.checkCancellation()
            for _ in 0..<5 { await Task.yield() }
            clock.advance(by: step)
            surface.tick()
        }
        return try await script.run(on: surface)
    }

    @MainActor @Test func holdPressesAtTheStartAndReleasesAfterTheEnd() async throws {
        let clock = ManualClock()
        let surface = Surface(AgentTestAudioInput(recording: recording([(1_000, true)]), clock: clock))
        #expect(try await run(surface, mode: .hold, releaseAfter: .milliseconds(200), clock: clock))
        #expect(surface.log.map(\.0) == ["press", "release"])
        #expect(surface.log.last.map { (1_200...1_300).contains($0.1) } == true)
    }

    /// The script used to call the pill again after each request, and so hid that the listening did not stay open.
    @MainActor @Test func openAsksForTheListeningOnlyOnce() async throws {
        let clock = ManualClock()
        let file = recording([(300, true), (2_000, false), (300, true), (200, false)])
        let surface = Surface(AgentTestAudioInput(recording: file, clock: clock))
        surface.requestMs = 1_200
        #expect(try await run(surface, mode: .open, clock: clock))
        #expect(surface.log.map(\.0) == ["listen", "done"])
    }

    @MainActor @Test func openClosesAPillLeftListeningAfterTheFile() async throws {
        let clock = ManualClock()
        let surface = Surface(AgentTestAudioInput(recording: recording([(300, true)]), clock: clock))
        #expect(try await run(surface, mode: .open, clock: clock))
        #expect(surface.log.map(\.0) == ["listen", "close"])
        #expect(surface.log.last.map { $0.1 >= 4_300 } == true)
    }

    @MainActor @Test func aMicrophoneThatNeverOpensIsReported() async throws {
        let clock = ManualClock()
        let surface = Surface(AgentTestAudioInput(recording: recording([(300, true)]), clock: clock))
        surface.opensMicrophone = false
        #expect(try await run(surface, mode: .hold, clock: clock) == false)
    }

    @Test func measuresBelongToTheUtteranceTheyHappenedIn() {
        let file = recording([(200, false), (400, true), (900, false), (300, true), (500, false)])
        var timeline = AgentTestVoiceTimeline()
        timeline.heard("rola", isFinal: false, atMs: 500)
        timeline.heard("rola pra baixo", isFinal: true, atMs: 900)
        for (stage, at) in [(LoopTimingStage.routeDecided, 950), (.actionStarted, 1_000)] {
            timeline.record(LoopTimingEvent(turnID: UUID(), stage: stage, timestamp: .now,
                                            elapsedSinceTurnStart: .zero), atMs: at)
        }
        timeline.record(.interrupted(.voice), atMs: 1_900)
        let report = timeline.report(
            options: .init(file: URL(fileURLWithPath: "/tmp/a.wav"), mode: .open), recording: file, microphone: [])
        #expect(report.utterances.map(\.startMs) == [200, 1_500])
        #expect(report.utterances.first == .init(startMs: 200, endMs: 600, firstPartialMs: 300, finalMs: 300,
                                                 routeMs: 350, firstActionMs: 400))
        #expect(report.utterances.last?.firstActionMs == nil)
        #expect(report.stops == [.init(atMs: 1_900, source: "voice", afterSpeechEndMs: 100)])
    }

    /// A voice of 900 ms and then `after` ms of what was behind it, with the shortcut held to the end of the file.
    private func heldRun(background: Double, after: Int, mode: AgentTestAudioMode = .hold) -> AgentTestAudioReport {
        let levels = [(200, background), (900, 0.2), (after, background)]
        var samples: [Int16] = []
        for (ms, level) in levels {
            for index in 0..<ms * 16 {
                let wave: Double = sin(Double(index) * 2 * .pi * 220 / 16_000)
                samples.append(Int16((level * 32_768 * wave).rounded()))
            }
        }
        let end = 1_100 + after
        var timeline = AgentTestVoiceTimeline()
        timeline.heard("abre o exemplo.com", isFinal: false, atMs: 1_400)
        timeline.heard("abre o exemplo.com", isFinal: true, atMs: end + 60)
        for (stage, at) in [(LoopTimingStage.routeDecided, end + 150), (.actionStarted, end + 160)] {
            timeline.record(LoopTimingEvent(turnID: UUID(), stage: stage, timestamp: .now, elapsedSinceTurnStart: .zero), atMs: at)
        }
        return timeline.report(options: .init(file: URL(fileURLWithPath: "/tmp/a.wav"), mode: mode), recording: AgentTestWAV(samples: samples),
                               microphone: [.init(startMs: 0, endMs: end)])
    }

    /// The same app, as quick after the key comes up: how long the recording goes on, or what is behind the voice, does
    /// not make it look slower.
    @Test(arguments: [(0.0002, 1_000), (0.02, 1_000), (0.1, 1_000), (0.02, 200), (0.02, 3_000)])
    func aHeldRunIsTimedFromTheRelease(background: Double, after: Int) {
        let lines = heldRun(background: background, after: after).summary
        #expect(lines.contains("audio release: \(1_100 + after) ms final=60 route=150 firstAction=160 (from release)"), "\(lines)")
    }

    @Test func withoutTheShortcutThereIsNoRelease() {
        let report = heldRun(background: 0.02, after: 1_000, mode: .open)
        #expect(!report.summary.contains { $0.contains("release") })
        #expect(report.utterances.map(\.firstActionMs) == [1_160])
    }

    @Test("a sound as loud as a voice to the end of the file is said, noise under the voice is not", arguments: [(0.02, false), (0.1, true)])
    func theEndOfSpeechThatCannotBeHeard(background: Double, hidden: Bool) {
        let report = heldRun(background: background, after: 1_000)
        #expect(report.summary.contains { $0.contains("may hide it") } == hidden)
        #expect(report.utterances.last?.endMs == (hidden ? 2_100 : 1_100))
    }

    @Test func aReportFromBeforeTheReleaseWasNotedStillOpens() throws {
        var report = heldRun(background: 0.02, after: 1_000)
        report.release = nil
        let data = try JSONEncoder().encode(report)
        #expect(!String(decoding: data, as: UTF8.self).contains("firstActionMs\":160"))
        #expect(try JSONDecoder().decode(AgentTestAudioReport.self, from: data) == report)
    }
}
