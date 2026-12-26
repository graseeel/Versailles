import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
import VersaillesProviders
import VersaillesRuntime
import VersaillesTestSupport
import WinSDK
@testable import VersaillesWindows

/// The keys, the rule of the Mac and the microphone, over a device of the test.
@Suite("hold to talk on Windows", .timeLimit(.minutes(2))) struct WindowsHoldToTalkTests {
    private static let configuration = AudioInputConfiguration(format: AudioFormat(sampleRate: 16_000, channelCount: 1, encoding: .pcmInt16),
                                                               voiceProcessing: false)
    private static let ms: UInt64 = 1_000_000

    private final class Bench: @unchecked Sendable {
        let device = FakeWindowsMicrophone()
        let microphone: SharedMicrophone
        /// Half a second ago: what the device tells of must have happened.
        let start = (WindowsAudioInput.hostTimeNanos() - 500 * WindowsHoldToTalkTests.ms) / 100 * 100
        private let clock = Clock()
        private let lock = NSLock()
        private var acts: [ShortcutHold.Action] = []
        private(set) var hold: WindowsHoldToTalk!

        private var waited = 0
        var toldToWait: Int { lock.withLock { waited } }

        init(_ situation: WindowsHoldToTalk.Situation = .init(canHold: true),
             prepare: @escaping @Sendable () async -> Void = {}) {
            clock.now = start
            let input = WindowsAudioInput(device: device.opened), tail = MicrophoneTail(now: { [clock] in clock.now }, latency: { input.latency })
            // Nobody waits for the clock here: what closes by itself does it when the test ends.
            microphone = SharedMicrophone(input, tail: tail, sleep: { _ in try await Task.sleep(for: .seconds(3600)) })
            hold = WindowsHoldToTalk(microphone: microphone, tail: tail, configuration: { WindowsHoldToTalkTests.configuration },
                                     prepare: prepare, situation: { situation },
                                     act: { [weak self] action in self?.lock.withLock { self?.acts.append(action) } },
                                     pressedWhileWaiting: { [weak self] in self?.lock.withLock { self?.waited += 1 } })
        }

        private final class Clock: @unchecked Sendable {
            private let lock = NSLock()
            private var moment: UInt64 = 0
            var now: UInt64 { get { lock.withLock { moment } } set { lock.withLock { moment = newValue } } }
        }

        /// `ms` after the start of the test.
        func shortcut(_ phase: ShortcutPhase, at ms: UInt64) {
            clock.now = start + ms * WindowsHoldToTalkTests.ms
            hold.shortcut(phase, at: clock.now)
        }

        func acted() -> [ShortcutHold.Action] { lock.withLock { defer { acts = [] }; return acts } }

        /// 10 ms each, one after the other from the start of the test.
        func say(_ values: [Int16]) {
            device.hear(values.enumerated().map { index, value in
                .init(samples: Array(repeating: value, count: 160), began: start + UInt64(index) * 10 * WindowsHoldToTalkTests.ms)
            })
        }

        /// All that somebody who starts to listen now gets until the microphone closes.
        func heard() async throws -> [Int16] {
            let stream = try await microphone.requests.start(WindowsHoldToTalkTests.configuration)
            await microphone.requests.stop()
            var values: [Int16] = []
            for try await chunk in stream { values.append(chunk.data.withUnsafeBytes { $0.load(as: Int16.self) }) }
            return values
        }
    }

    @Test func thePressPreparesTheRecognizerOnlyWhenTheMicrophoneOpens() async {
        let prepared = OSAllocatedUnfairLock(initialState: 0)
        let bench = Bench(prepare: { prepared.withLock { $0 += 1 } })
        bench.shortcut(.pressed, at: 0)
        for _ in 0..<100 where prepared.withLock({ $0 }) == 0 { try? await Task.sleep(for: .milliseconds(10)) }
        #expect(prepared.withLock { $0 } == 1)
        bench.shortcut(.released, at: 400)

        let unused = OSAllocatedUnfairLock(initialState: 0)
        let typing = Bench(.init(canHold: false), prepare: { unused.withLock { $0 += 1 } })
        typing.shortcut(.pressed, at: 0)
        typing.shortcut(.released, at: 900)
        try? await Task.sleep(for: .milliseconds(30))
        #expect(unused.withLock { $0 } == 0)
    }

    @Test func whileTheLastRequestIsStillBecomingTextThePressOnlySaysSo() async throws {
        let bench = Bench(.init(canHold: true, requestWaits: true))
        bench.shortcut(.pressed, at: 0)
        bench.shortcut(.released, at: 900)
        #expect(bench.acted() == [])
        #expect(bench.toldToWait == 1)
        #expect(bench.device.asked.buffers == [])
    }

    /// People speak with the key, and the bar, the session and the recognizer come after.
    @Test func theFirstWordSaidWithTheKeyIsHeard() async throws {
        let bench = Bench()
        bench.shortcut(.pressed, at: 0)
        #expect(bench.acted() == [.open])
        await bench.device.isListenedTo()
        let said = (1...10).map(Int16.init)
        bench.say(said)
        #expect(bench.acted() == [])
        bench.hold.opened()
        bench.shortcut(.released, at: 400)
        #expect(bench.acted() == [.end(.talk)])
        #expect(try await bench.heard() == said, "nobody listened yet")
    }

    /// The moment of the sound and the one of the key are on one clock, or this would keep all of it, or nothing.
    @Test func whatIsSaidAfterTheReleaseIsForNobody() async throws {
        let bench = Bench()
        bench.shortcut(.pressed, at: 0)
        await bench.device.isListenedTo()
        bench.say((1...45).map(Int16.init))
        // The keyboard thread delivered the release late. Only the time of the key counts.
        bench.hold.shortcut(.released, at: bench.start + 100 * Self.ms)
        #expect(bench.acted() == [.open], "the end waits for the bar")
        #expect(try await bench.heard() == (1...35).map(Int16.init), "250 ms more, for the last syllable")
    }

    @Test func aTapClosesTheMicrophoneAndLeavesTheBarToType() async throws {
        let bench = Bench()
        bench.shortcut(.pressed, at: 0)
        await bench.device.isListenedTo()
        bench.hold.opened()
        bench.shortcut(.released, at: 300)
        #expect(bench.acted() == [.open, .end(.tap)])
        await bench.device.isClosed()
        #expect(bench.device.references == 0)
    }

    @Test func anotherKeyClosesItAndTheReleaseSaysNothing() async throws {
        let bench = Bench()
        bench.shortcut(.pressed, at: 0)
        await bench.device.isListenedTo()
        bench.hold.opened()
        bench.shortcut(.cancelled, at: 700)
        #expect(bench.acted() == [.open, .cancel])
        await bench.device.isClosed()
        bench.shortcut(.released, at: 900)
        #expect(bench.acted() == [])
    }

    @Test func aCancellationDoesNotWaitForASlowBar() async {
        let bench = Bench()
        bench.shortcut(.pressed, at: 0)
        await bench.device.isListenedTo()
        bench.shortcut(.cancelled, at: 50)
        #expect(bench.hold.isCalledOff)
        await bench.device.isClosed()
        #expect(bench.device.references == 0)
        bench.hold.opened()
        #expect(bench.acted() == [.open, .cancel])
    }

    /// With a request under way, or no voice, the press keeps its old meaning, once the shortcut comes up.
    @Test func whereNothingCanBeSaidNoMicrophoneOpens() async throws {
        let bench = Bench(.init(canHold: false))
        bench.shortcut(.pressed, at: 0)
        #expect(bench.acted() == [])
        bench.shortcut(.released, at: 900)
        #expect(bench.acted() == [.passThrough])
        #expect(bench.device.asked.buffers == [])
    }

    /// The voice that seemed configured is unavailable when the session is ready. Nobody else opens the microphone,
    /// and the reservation ends.
    @Test func theBarOpensTheMicrophoneWithoutWaitingForTheSession() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("versailles-win-tests-\(Foundation.UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let device = FakeWindowsMicrophone()
        let assembly = WindowsSessionAssembly(secrets: InMemorySecretStore(),
                                              configurationStore: ConfigurationStore(fileURL: folder.appendingPathComponent("providers.json")),
                                              microphone: WindowsAudioInput(device: device.opened), voicesFolder: folderWithNoVoices())
        // A configured voice at key down that the first session discovers is no longer available.
        assembly.stateLock.withLock { assembly.voiceState.canListen = true }
        let bar = Task { await assembly.listenForTheBar() }
        await device.isListenedTo()
        bar.cancel()
        _ = await bar.value
        await assembly.stop()
        await device.isClosed()
    }

    @Test func aPressTheVoiceTestTookDoesNothing() async throws {
        let bench = Bench(.init(canHold: true, isTaken: true))
        bench.shortcut(.pressed, at: 0)
        bench.shortcut(.released, at: 900)
        #expect(bench.acted() == [])
        #expect(bench.device.asked.buffers == [])
    }
}

private final class PrewarmingSpeechToText: SpeechToTextProvider, SpeechPrewarming, @unchecked Sendable {
    let id = ProviderID(rawValue: "prewarming-test")
    let kind = ProviderKind.speechToText
    let displayName = "Prewarming test"
    let capabilities: Set<Capability> = [.speechToText]
    private let lock = NSLock()
    private var preparations = 0

    var prepared: Int { lock.withLock { preparations } }
    func supportedLocales() async -> [String] { ["pt-BR"] }
    func makeSession(locale: String, format: AudioFormat) async throws -> any SpeechToTextSession {
        FakeSpeechToTextSession(script: [])
    }
    func prepareForListening(locale: String) async { lock.withLock { preparations += 1 } }
}

extension WindowsHoldToTalkTests {
    @Test func theFirstPressPreparesTheRecognizerBeforeTheSessionExists() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("versailles-win-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let recognizer = PrewarmingSpeechToText()
        let device = FakeWindowsMicrophone()
        let assembly = WindowsSessionAssembly(secrets: InMemorySecretStore(),
                                              configurationStore: ConfigurationStore(fileURL: folder.appendingPathComponent("providers.json")),
                                              microphone: WindowsAudioInput(device: device.opened), voicesFolder: folderWithNoVoices())
        var hooks = WindowsSessionAssembly.TestHooks()
        hooks.recognizer = recognizer
        assembly.use(hooks)
        #expect(assembly.stateLock.withLock { assembly.voiceState.speechToText == nil })
        await assembly.prepareVoiceForListening()
        #expect(recognizer.prepared == 1)
        #expect(assembly.stateLock.withLock { assembly.voiceState.speechToText as? PrewarmingSpeechToText } === recognizer)
        #expect(assembly.currentSession() == nil)
        await assembly.stop()
    }
}

extension WindowsPillTests {
    /// The request was said and the key let go: until it is text, another press says to wait, and opens no microphone.
    @Test(.timeLimit(.minutes(1))) func aPressBeforeTheWordsArriveSaysToWait() async throws {
        let host = WindowsUIHost(languages: ["pt-BR"]), device = FakeWindowsMicrophone()
        defer { host.stop() }
        let assembly = WindowsSessionAssembly(uiHost: host, secrets: InMemorySecretStore(), microphone: WindowsAudioInput(device: device.opened), voicesFolder: folderWithNoVoices())
        _ = host.followShortcut(for: assembly, situation: { .init(canHold: true) }, act: { _ in })
        let key = try #require(host.onShortcut)

        await assembly.finishHeldUtterance()
        #expect(!assembly.isWaitingForWords, "nothing was listening")
        assembly.noteSession(.stateChanged(.listening))
        await assembly.finishHeldUtterance()
        #expect(assembly.isWaitingForWords)

        key(.pressed, WindowsAudioInput.hostTimeNanos())
        let pill = try #require(await pillSaying("Ainda transcrevendo"))
        #expect(pill == "Ainda transcrevendo\nEsc cancela")
        #expect(device.asked.buffers.isEmpty)

        assembly.noteSession(.stateChanged(.thinking))
        #expect(!assembly.isWaitingForWords)
    }

    /// The line of the bar that teaches to hold the shortcut leaves with the first request said so.
    @Test(.timeLimit(.minutes(1))) func talkingWithTheShortcutTeachesItOnce() async throws {
        let host = WindowsUIHost(languages: ["pt-BR"]), device = FakeWindowsMicrophone()
        defer { host.stop() }
        let suite = "talk-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let assembly = WindowsSessionAssembly(uiHost: host, secrets: InMemorySecretStore(), microphone: WindowsAudioInput(device: device.opened), voicesFolder: folderWithNoVoices())
        let (actions, send) = AsyncStream<ShortcutHold.Action>.makeStream()
        var received = actions.makeAsyncIterator()
        let hold = host.followShortcut(for: assembly, situation: { .init(canHold: true) }, act: { send.yield($0) }, defaults: defaults)
        let key = try #require(host.onShortcut)
        let pressed = WindowsAudioInput.hostTimeNanos() - 3_000_000_000
        key(.pressed, pressed)
        #expect(await received.next() == .open)
        key(.released, pressed + 1_800_000_000)
        #expect(!defaults.bool(forKey: TalkHint.learnedKey), "nothing is heard yet")
        hold.opened()
        #expect(await received.next() == .end(.talk))
        #expect(defaults.bool(forKey: TalkHint.learnedKey))
    }

    private func pillSaying(_ words: String) async -> String? {
        for _ in 0..<200 {
            let window = ownWindow("VersaillesPill")
            var text = [WCHAR](repeating: 0, count: 256)
            let count = GetWindowTextW(window, &text, 256)
            let said = String(decoding: text.prefix(Int(count)), as: UTF16.self)
            if said.contains(words) { return said }
            try? await Task.sleep(for: .milliseconds(50))
        }
        return nil
    }

    /// The shortcut, the capture thread, the real pipeline and an invented transcript. The recognizer comes after the release.
    @Test(.timeLimit(.minutes(1))) func theHeldRequestReachesTheRecognizerOnce() async throws {
        let host = WindowsUIHost(), device = FakeWindowsMicrophone()
        defer { host.stop() }
        let assembly = WindowsSessionAssembly(uiHost: host, secrets: InMemorySecretStore(), microphone: WindowsAudioInput(device: device.opened), voicesFolder: folderWithNoVoices())
        let (actions, send) = AsyncStream<ShortcutHold.Action>.makeStream()
        var received = actions.makeAsyncIterator()
        let hold = host.followShortcut(for: assembly, situation: { .init(canHold: true) }, act: { send.yield($0) })
        let key = try #require(host.onShortcut)
        let pressed = (WindowsAudioInput.hostTimeNanos() - 3_000_000_000) / 100 * 100
        key(.pressed, pressed)
        #expect(await received.next() == .open)
        await device.isListenedTo()
        // A pause that would end a plain request. Both sides belong to this one.
        let packets = (0..<180).map { index in
            FakeWindowsMicrophone.Packet(samples: Array(repeating: index < 30 || index >= 150 ? 12_000 : 0, count: 160),
                                         began: pressed + UInt64(index) * 10_000_000)
        }
        device.hear(packets)
        key(.released, pressed + 1_800_000_000)
        #expect(assembly.tail.releasedAt == pressed + 1_800_000_000)

        let now = Date()
        let recognizer = FakeSpeechToText(script: [.init(id: UUID(), text: "teste", isFinal: true, locale: "pt-BR",
                                                        startedAt: now, updatedAt: now, providerID: "fake-stt")])
        let pipeline = VoicePipeline(dependencies: .init(audioInput: assembly.listening.requests, speechToText: recognizer,
                                                        hostTime: { WindowsAudioInput.hostTimeNanos() },
                                                        releasedAt: { assembly.tail.releasedAt }))
        let voice = CalledVoiceIO(pipeline)
        assembly.stateLock.withLock { assembly.voiceState.called = voice }
        let events = voice.events
        voice.press(held: true)
        try await voice.startListening(locale: "pt-BR", format: try #require(WindowsHoldToTalk.inputOfARequest.format))
        hold.opened()
        #expect(await received.next() == .end(.talk))
        await assembly.finishHeldUtterance()
        var finals: [RequestOrigin] = []
        for await event in events {
            if case let .transcript(words) = event, words.isFinal { finals.append(words.origin) }
            if event == .endpointReached { break }
        }
        #expect(finals == [.shortcut])
        let session = try #require(await recognizer.createdSessions().first)
        #expect(session.didFinishInput())
        #expect(session.appendedChunks().count == packets.count)
        #expect(device.asked.buffers.count == 1)
        #expect(device.asked.stops == 1)
        await voice.stopListening()
    }
}
