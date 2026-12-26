import CWinNative
import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
import VersaillesProviders
import VersaillesRuntime
import VersaillesTestSupport
import WinSDK
@testable import VersaillesWindows

/// The real code of the microphone over a device of the test: nothing here opens the one of the computer.
@Suite("the microphone, down to the device", .timeLimit(.minutes(1)))
struct WindowsMicrophoneTests {
    private static let configuration = AudioInputConfiguration(format: AudioFormat(sampleRate: 16_000, channelCount: 1, encoding: .pcmInt16),
                                                               voiceProcessing: false)
    private static let second: UInt64 = 1_000_000_000

    /// 10 ms at 16 kHz, all of the same value.
    private static func packet(_ value: Int16, flags: UInt32 = 0, began: UInt64 = 0) -> FakeWindowsMicrophone.Packet {
        .init(samples: Array(repeating: value, count: 160), flags: flags, began: began)
    }

    private static func samples(_ chunk: AudioChunk) -> [Int16] {
        chunk.data.withUnsafeBytes { Array($0.bindMemory(to: Int16.self)) }
    }

    /// It used to look every 5 ms, with a person speaking or not.
    @Test func itSleepsUntilTheDeviceHasSound() async throws {
        let device = FakeWindowsMicrophone(), input = WindowsAudioInput(device: device.opened)
        let heard = try await input.start(Self.configuration)
        await device.isListenedTo()
        #expect(device.asked.flags & 0x0004_0000 != 0, "AUDCLNT_STREAMFLAGS_EVENTCALLBACK")
        #expect(device.asked.hadAnEventAtTheStart)
        device.hear([Self.packet(1), Self.packet(2)])
        var all = heard.makeAsyncIterator()
        #expect(try await all.next().map(Self.samples) == Array(repeating: 1, count: 160))
        #expect(try await all.next().map(Self.samples) == Array(repeating: 2, count: 160))
        await input.stop()
        #expect(device.asked.stops == 1 && device.references == 0, "closed, and nothing of it is kept")
    }

    /// The moment was the one it came out of Windows, by the time of day: late, and jumping when Windows sets the clock right.
    @Test func whatIsHeardHasTheMomentTheDeviceHeardIt() async throws {
        let device = FakeWindowsMicrophone(), input = WindowsAudioInput(device: device.opened)
        let heard = try await input.start(Self.configuration)
        await device.isListenedTo()
        // Whole units of the clock of Windows, 100 ns each.
        let began = (WindowsAudioInput.hostTimeNanos() - Self.second / 4) / 100 * 100
        device.hear([Self.packet(1, began: began), Self.packet(2, began: began + 10_000_000)])
        var all = heard.makeAsyncIterator()
        #expect(try await all.next()?.hostTimeNanos == began + 10_000_000)
        #expect(try await all.next()?.hostTimeNanos == began + 20_000_000)
        await input.stop()
    }

    /// Some devices tell nothing, or a moment to come, or one of another day.
    @Test func aMomentThatCannotBeIsTheOneTheSoundCame() async throws {
        let device = FakeWindowsMicrophone(), input = WindowsAudioInput(device: device.opened)
        let heard = try await input.start(Self.configuration)
        await device.isListenedTo()
        var all = heard.makeAsyncIterator()
        for (flags, ahead) in [(4, -0.25), (0, nil), (0, 60), (0, -60)] as [(UInt32, Double?)] {
            let before = WindowsAudioInput.hostTimeNanos()
            let began = ahead.map { UInt64(max(0, Double(before) + $0 * 1e9)) } ?? 0
            device.hear([Self.packet(1, flags: flags, began: began)])
            let moment = try #require(try await all.next()?.hostTimeNanos)
            #expect((before...WindowsAudioInput.hostTimeNanos()).contains(moment), "flags \(flags), \(String(describing: ahead)) s ahead")
        }
        await input.stop()
    }

    /// The person let go with the last syllable: what the device already has goes with the rest.
    @Test func whatWasSaidUntilTheStopStillComes() async throws {
        let device = FakeWindowsMicrophone(), input = WindowsAudioInput(device: device.opened)
        let heard = try await input.start(Self.configuration)
        await device.isListenedTo()
        device.hear([Self.packet(7), Self.packet(8)], tells: false)
        await input.stop()
        var values: [Int16?] = []
        for try await chunk in heard { values.append(Self.samples(chunk).first) }
        #expect(values == [7, 8])
    }

    @Test func oneThatIsUnpluggedEndsTheListeningAfterWhatItHeard() async throws {
        let device = FakeWindowsMicrophone(), input = WindowsAudioInput(device: device.opened)
        let heard = try await input.start(Self.configuration)
        await device.isListenedTo()
        device.hear([Self.packet(3)], tells: false)
        device.goAway()
        var values: [Int16?] = []
        // After the only device disappears, capture tries to switch to a fallback and finds no microphone left.
        await #expect(throws: VersaillesError.system(operation: "audio.input", code: Int32(VERSAILLES_WIN_AUDIO_ERR_NO_DEVICE))) {
            for try await chunk in heard { values.append(Self.samples(chunk).first) }
        }
        #expect(values == [3])
    }

    @Test func silenceIsSilenceWhateverIsInTheBuffer() async throws {
        let device = FakeWindowsMicrophone(), input = WindowsAudioInput(device: device.opened)
        let heard = try await input.start(Self.configuration)
        await device.isListenedTo()
        device.hear([Self.packet(9, flags: 2)])
        var all = heard.makeAsyncIterator()
        #expect(try await all.next().map(Self.samples) == Array(repeating: 0, count: 160))
        await input.stop()
    }

    /// The one that waits for the name all day: Swift hears of 80 ms at a time, and what a glitch cut stays apart.
    @Test func aMicrophoneThatStaysOpenHandsItsSoundTogether() async throws {
        let device = FakeWindowsMicrophone(), input = WindowsAudioInput(device: device.opened, piece: .milliseconds(80))
        let heard = try await input.start(Self.configuration)
        await device.isListenedTo()
        let began = (WindowsAudioInput.hostTimeNanos() - Self.second / 4) / 100 * 100
        let packets = (0..<8).map { Self.packet(Int16($0), flags: $0 == 5 ? 1 : 0, began: began + UInt64($0) * 10_000_000) }
        device.hear(packets)
        await input.stop()
        var pieces: [AudioChunk] = []
        for try await chunk in heard { pieces.append(chunk) }
        #expect(pieces.map { Self.samples($0).count } == [800, 480])
        #expect(pieces.map(\.hostTimeNanos) == [began + 50_000_000, began + 80_000_000])
        #expect(pieces.flatMap(Self.samples) == packets.flatMap(\.samples))
    }

    /// With 22 ms of room it would lose most of what it waited 80 for.
    @Test func aDeviceThatInsistsOnItsBufferIsEmptiedAsItHears() async throws {
        let device = FakeWindowsMicrophone(ownBuffer: 22), input = WindowsAudioInput(device: device.opened, piece: .milliseconds(80))
        let heard = try await input.start(Self.configuration)
        await device.isListenedTo()
        #expect(device.asked.buffers == [500, 0], "what the documentation asks for, once the other was refused")
        device.hear([Self.packet(1), Self.packet(2)])
        await input.stop()
        var pieces: [Int] = []
        for try await chunk in heard { pieces.append(Self.samples(chunk).count) }
        #expect(pieces == [160, 160])
        #expect(device.references == 0)
    }

    /// Whoever let go of the shortcut asks as the microphone closes.
    @Test func itsDelayIsKnownWhileItIsOpenAndAfter() async throws {
        let device = FakeWindowsMicrophone(latency: .milliseconds(120)), input = WindowsAudioInput(device: device.opened)
        #expect(input.latency == .zero)
        // Discarding the stream cancels the capture, possibly before the driver has opened.
        let heard = try await input.start(Self.configuration)
        await device.isListenedTo()
        #expect(device.asked.stops == 0)
        #expect(input.latency == .milliseconds(120))
        await input.stop()
        var chunks = heard.makeAsyncIterator()
        #expect(try await chunks.next() == nil)
        #expect(device.asked.stops == 1)
        #expect(input.latency == .milliseconds(120))
    }

    /// The stop waits for the thread of the sound, which may be handing a piece to the very one being cancelled: each waited for the other.
    @Test func cancelingWhoListensDoesNotWaitForTheThreadOfTheSound() async throws {
        let device = FakeWindowsMicrophone(), (stops, stopped) = AsyncStream<DWORD>.makeStream(), (cancels, canceled) = AsyncStream<DWORD>.makeStream()
        var native = device.opened
        let stop = native.stop
        native.stop = { stopped.yield(GetCurrentThreadId()); stop($0) }
        let input = WindowsAudioInput(device: native), heard = try await input.start(Self.configuration)
        let (pieces, piece) = AsyncStream<Void>.makeStream()
        let listening = Task { for try await _ in heard { piece.yield() } }
        await device.isListenedTo()
        device.hear([Self.packet(1)])
        for await _ in pieces { break }
        // Held until the end: its number is nobody else's meanwhile.
        let end = DispatchSemaphore(value: 0)
        Thread {
            listening.cancel()
            canceled.yield(GetCurrentThreadId())
            end.wait()
        }.start()
        var stoppedOn = stops.makeAsyncIterator(), canceledOn = cancels.makeAsyncIterator()
        let (one, other) = (await stoppedOn.next(), await canceledOn.next())
        end.signal()
        #expect(one != other)
        await device.isClosed()
        withExtendedLifetime(input) {}
    }

    @Test func droppingTheInputStopsTheThreadBeforeItsContextGoesAway() async throws {
        let device = FakeWindowsMicrophone()
        var input: WindowsAudioInput? = WindowsAudioInput(device: device.opened)
        let heard = try await input?.start(Self.configuration)
        await device.isListenedTo()
        input = nil
        #expect(device.asked.stops == 1)
        #expect(device.references == 0)
        withExtendedLifetime(heard) {}
    }

    /// The key, the sound and what joins one microphone to the next: it was the time of day, which Windows sets right now and then.
    @Test func theAppHasOneClock() throws {
        let assembly = WindowsSessionAssembly(voicesFolder: folderWithNoVoices())
        let before = WindowsAudioInput.hostTimeNanos()
        assembly.tail.endAtTheRelease()
        #expect(try (before...WindowsAudioInput.hostTimeNanos()).contains(#require(assembly.tail.releasedAt)))
    }

    // MARK: - V15, V16, V17/A76, D21: plain-language failure causes & watchdogs

    @Test func missingMicrophoneReportsPlainCauseInsteadOfGenericInterruption() async throws {
        let input = WindowsAudioInput(
            device: FakeWindowsMicrophone.sequence([]),
            diagnose: { code, _ in
                MicrophoneCircumstances(lidClosed: nil, defaultInputIsBuiltIn: nil,
                                        noMicrophone: code == Int32(VERSAILLES_WIN_AUDIO_ERR_NO_DEVICE))
            }
        )
        let caught: WindowsMicrophoneError?
        do {
            _ = try await input.start(Self.configuration)
            caught = nil
        } catch let error as WindowsMicrophoneError {
            caught = error
        }
        let failure = try #require(caught)
        guard case let .unavailable(circumstances) = failure else {
            Issue.record("expected unavailable, got \(failure)")
            return
        }
        #expect(circumstances.noMicrophone == true)
        let pt = failure.userMessage(preferredLanguages: ["pt-BR"])
        let en = failure.userMessage(preferredLanguages: ["en-US"])
        #expect(pt.contains("Nenhum microfone encontrado"))
        #expect(en.contains("No microphone found"))
        #expect(!en.contains("Listening was interrupted"))
    }

    @Test func accessDeniedAndExclusiveUseReportExactWindowsCauses() async throws {
        let deniedDevice = FakeWindowsMicrophone(initFailure: HRESULT(bitPattern: 0x8007_0005)) // E_ACCESSDENIED
        let deniedInput = WindowsAudioInput(
            device: deniedDevice.opened,
            diagnose: { code, _ in
                MicrophoneCircumstances(lidClosed: nil, defaultInputIsBuiltIn: nil,
                                        accessDenied: code == Int32(VERSAILLES_WIN_AUDIO_ERR_ACCESS_DENIED))
            }
        )
        do {
            _ = try await deniedInput.start(Self.configuration)
            Issue.record("expected E_ACCESSDENIED failure")
        } catch let error as WindowsMicrophoneError {
            let pt = error.userMessage(preferredLanguages: ["pt-BR"])
            #expect(pt.contains("Configurações") && pt.contains("Privacidade"))
        }

        let inUseDevice = FakeWindowsMicrophone(initFailure: HRESULT(bitPattern: 0x8889_000A)) // AUDCLNT_E_DEVICE_IN_USE
        let inUseInput = WindowsAudioInput(
            device: inUseDevice.opened,
            diagnose: { code, _ in
                MicrophoneCircumstances(lidClosed: nil, defaultInputIsBuiltIn: nil,
                                        deviceInUse: code == Int32(VERSAILLES_WIN_AUDIO_ERR_IN_USE))
            }
        )
        do {
            _ = try await inUseInput.start(Self.configuration)
            Issue.record("expected AUDCLNT_E_DEVICE_IN_USE failure")
        } catch let error as WindowsMicrophoneError {
            #expect(error.userMessage(preferredLanguages: ["pt-BR"]).contains("modo exclusivo"))
            #expect(error.userMessage(preferredLanguages: ["en-US"]).contains("exclusive mode"))
        }

        let driverDevice = FakeWindowsMicrophone(initFailure: HRESULT(bitPattern: 0x8000_4005)) // E_FAIL
        let driverInput = WindowsAudioInput(
            device: driverDevice.opened,
            diagnose: { _, _ in .unread }
        )
        do {
            _ = try await driverInput.start(Self.configuration)
            Issue.record("expected generic driver failure")
        } catch let error as WindowsMicrophoneError {
            #expect(error.userMessage(preferredLanguages: ["pt-BR"]) == "Não foi possível abrir o microfone.")
            #expect(error.userMessage(preferredLanguages: ["en-US"]) == "Couldn't open the microphone.")
        }
    }

    @Test func hungOpenAndSilentMicrophoneTriggerWatchdogs() async throws {
        // V16a: driver hangs in Start() past openLimit.
        let gate = DispatchSemaphore(value: 0)
        let hungDevice = FakeWindowsMicrophone(startGate: gate)
        let hungInput = WindowsAudioInput(device: hungDevice.opened, openLimit: .milliseconds(80))
        defer { gate.signal() }
        do {
            _ = try await hungInput.start(Self.configuration)
            Issue.record("expected open timeout")
        } catch let error as WindowsMicrophoneError {
            #expect(error == .didNotRespond)
            #expect(error.userMessage(preferredLanguages: ["pt-BR"]).contains("não respondeu"))
        }
        gate.signal()

        // V16b: microphone opens, but sends zero audio packets past firstSoundLimit.
        let silentDevice = FakeWindowsMicrophone()
        let silentInput = WindowsAudioInput(device: silentDevice.opened, firstSoundLimit: .milliseconds(80))
        let stream = try await silentInput.start(Self.configuration)
        await silentDevice.isListenedTo()
        await #expect(throws: VersaillesError.system(operation: "audio.input", code: WindowsAudioInput.noSoundErrorCode)) {
            for try await _ in stream {}
        }
        let assembly = WindowsSessionAssembly(voicesFolder: folderWithNoVoices())
        let msg = assembly.describeVoiceFailure(
            VersaillesError.system(operation: "audio.input", code: WindowsAudioInput.noSoundErrorCode),
            preferredLanguages: ["pt-BR"]
        )
        #expect(msg?.contains("não está mandando som") == true)
    }

    private struct IgnoreRouter: TurnRouter {
        func warmUp() async {}
        func speculate(transcript: Transcript, context: RoutingContext) async -> PreparedRoute? { nil }
        func cancelSpeculation() async {}
        func route(transcript: Transcript, context: RoutingContext) async throws -> TurnRoute { .ignore }
        func route(transcript: Transcript, context: RoutingContext, preparedRoute: PreparedRoute?) async throws -> TurnRoute { .ignore }
    }

    @Test func sessionCoordinatorShowsPlainMicrophoneMessageInsteadOfListeningInterrupted() async throws {
        let overlay = FakeOverlay()
        let input = WindowsAudioInput(
            device: FakeWindowsMicrophone.sequence([]),
            diagnose: { code, _ in
                MicrophoneCircumstances(lidClosed: nil, defaultInputIsBuiltIn: nil,
                                        noMicrophone: code == Int32(VERSAILLES_WIN_AUDIO_ERR_NO_DEVICE))
            }
        )
        let assembly = WindowsSessionAssembly(secrets: InMemorySecretStore(), microphone: input, voicesFolder: folderWithNoVoices())
        let recognizer = FakeSpeechToText(script: [])
        let pipeline = VoicePipeline(dependencies: .init(audioInput: input, speechToText: recognizer))
        let eventBus = EventBus()
        let coordinator = SessionCoordinator(
            dependencies: .init(
                router: IgnoreRouter(),
                gate: SafetyStepGate(),
                executor: ActionExecutor(
                    input: FakeInputDriver(),
                    applications: FakeApplicationController(),
                    accessibility: FakeAccessibilityReader(snapshots: []),
                    eventBus: eventBus,
                    textInserter: FakeTextInserter(),
                    pointerGuide: FakePointerGuide(),
                    logSink: FakeLogSink()
                ),
                observer: ScreenObserver(accessibilityReader: FakeAccessibilityReader(snapshots: []), screenSource: FakeScreenSource()),
                voice: pipeline,
                overlay: overlay,
                journal: ActionJournal(),
                eventBus: eventBus,
                voiceFailureMessage: { error in
                    guard let trouble = assembly.voiceTrouble(for: error, preferredLanguages: ["en-US"]) else { return nil }
                    assembly.lastVoiceTrouble.keep(trouble)
                    return trouble.why
                }
            )
        )
        await coordinator.start(monitorVoice: true)
        defer { Task { await coordinator.stop() } }
        await coordinator.beginListening(locale: "en-US")
        let errorDetail = overlay.recordedStates().last(where: { $0.state == .error })?.detail
        #expect(errorDetail?.contains("No microphone found") == true, "got: \(String(describing: errorDetail))")
        #expect(errorDetail != "Listening was interrupted.")
        #expect(assembly.lastVoiceTrouble.trouble?.why.contains("No microphone found") == true)
        #expect(assembly.lastVoiceTrouble.trouble?.isTheMicrophone == true)
    }

    @Test func permissionsProviderReadsBothGlobalAndNonPackagedConsentAndOpensSettingsURI() async {
        final class OpenedURIs: @unchecked Sendable {
            private let lock = NSLock()
            private var list: [String] = []
            func append(_ uri: String) { lock.withLock { list.append(uri) } }
            func all() -> [String] { lock.withLock { list } }
        }
        let opened = OpenedURIs()
        let nonPackagedDenied = WindowsPermissionsProvider(
            urlOpener: { uri in opened.append(uri) },
            consentReader: { subkey in subkey == "microphone\\NonPackaged" ? "Deny" : "Allow" },
            hasMicrophone: { true }
        )
        #expect(await nonPackagedDenied.status(.microphone) == .denied)

        let globalDenied = WindowsPermissionsProvider(
            urlOpener: { _ in },
            consentReader: { subkey in subkey == "microphone" ? "Deny" : "Allow" },
            hasMicrophone: { true }
        )
        #expect(await globalDenied.status(.microphone) == .denied)

        let allowedWithMic = WindowsPermissionsProvider(
            urlOpener: { _ in },
            consentReader: { _ in "Allow" },
            hasMicrophone: { true }
        )
        #expect(await allowedWithMic.status(.microphone) == .granted)

        let allowedWithoutMic = WindowsPermissionsProvider(
            urlOpener: { _ in },
            consentReader: { _ in nil },
            hasMicrophone: { false }
        )
        #expect(await allowedWithoutMic.status(.microphone) == .unknown)

        await nonPackagedDenied.openSystemSettings(for: .microphone)
        #expect(opened.all() == ["ms-settings:privacy-microphone"])
    }

    // MARK: - V12: switching headsets mid-phrase without losing prior audio

    @Test func unpluggingAHeadsetSwitchesToTheNextDeviceMidPhraseWithoutLoss() async throws {
        let first = FakeWindowsMicrophone(latency: .milliseconds(30))
        let second = FakeWindowsMicrophone(latency: .milliseconds(50))
        let input = WindowsAudioInput(device: FakeWindowsMicrophone.sequence([first, second]))
        let heard = try await input.start(Self.configuration)
        await first.isListenedTo()

        first.hear([Self.packet(1), Self.packet(2)], tells: false)
        first.goAway()
        await second.isListenedTo()
        #expect(input.latency == .milliseconds(50))

        second.hear([Self.packet(3), Self.packet(4)])
        var all = heard.makeAsyncIterator()
        var values: [Int16?] = []
        for _ in 0..<4 {
            values.append(try await all.next().map(Self.samples)?.first)
        }
        await input.stop()
        #expect(values == [1, 2, 3, 4], "audio before and after the switch must arrive on the same stream")
        #expect(first.references == 0 && second.references == 0)
    }

    @Test func pluggingANewDefaultHeadsetSwitchesMidPhraseWithoutLoss() async throws {
        let first = FakeWindowsMicrophone()
        let second = FakeWindowsMicrophone()
        let input = WindowsAudioInput(device: FakeWindowsMicrophone.sequence([first, second]))
        let heard = try await input.start(Self.configuration)
        await first.isListenedTo()

        first.hear([Self.packet(10), Self.packet(11)], tells: false)
        input.simulateDeviceChange()
        await second.isListenedTo()

        second.hear([Self.packet(12), Self.packet(13)])
        var all = heard.makeAsyncIterator()
        var values: [Int16?] = []
        for _ in 0..<4 {
            values.append(try await all.next().map(Self.samples)?.first)
        }
        await input.stop()
        #expect(values == [10, 11, 12, 13])
        #expect(first.references == 0 && second.references == 0)
    }

    // MARK: - V13: Reduce noise reaches the capture endpoint

    @Test func reduceNoiseAsksForCommunicationsProcessingBeforeInitialize() async throws {
        let device = FakeWindowsMicrophone()
        let input = WindowsAudioInput(device: device.opened)
        var configuration = Self.configuration
        configuration.voiceProcessing = true
        _ = try await input.start(configuration)
        await device.isListenedTo()
        #expect(device.asked.activatedInterfaces == [0x726778CD], "IAudioClient2 only for Reduce noise")
        #expect(device.asked.categories.map(\.category) == [3], "AudioCategory_Communications")
        #expect(device.asked.categories.allSatisfy { !$0.wasInitialized }, "SetClientProperties comes before Initialize")
        await input.stop()

        let plainDevice = FakeWindowsMicrophone()
        let plain = WindowsAudioInput(device: plainDevice.opened)
        _ = try await plain.start(Self.configuration)
        await plainDevice.isListenedTo()
        #expect(plainDevice.asked.activatedInterfaces == [0x1CB9AD4C], "the default keeps the plain IAudioClient path")
        #expect(plainDevice.asked.categories.isEmpty, "the default keeps the raw microphone")
        await plain.stop()
    }

    // MARK: - V14: the voice level learned for each microphone

    @Test func aHeldRequestTeachesTheVoiceMemory() async throws {
        let suite = "voz-aprendida-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let device = FakeWindowsMicrophone()
        let assembly = WindowsSessionAssembly(secrets: InMemorySecretStore(), microphone: WindowsAudioInput(device: device.opened), voicesFolder: folderWithNoVoices())
        let memory = MicrophoneVoiceMemory(defaults: defaults, microphone: { "microfone-de-teste" })
        let now = Date()
        let recognizer = FakeSpeechToText(script: [.init(id: UUID(), text: "teste", isFinal: true, locale: "pt-BR",
                                                        startedAt: now, updatedAt: now, providerID: "fake-stt")])
        var hooks = WindowsSessionAssembly.TestHooks()
        hooks.recognizer = recognizer
        assembly.use(hooks)
        let voice = await assembly.makeVoice(registry: ProviderRegistry(), voiceMemory: memory)
        let events = voice.events
        let finished = Task {
            for await event in events {
                if event == .endpointReached { return true }
            }
            return false
        }
        voice.press(held: true)
        try await voice.startListening(locale: "pt-BR", format: try #require(WindowsHoldToTalk.inputOfARequest.format))
        await device.isListenedTo()
        // HeldVoiceLevel needs 400 ms before it can tell how loud the voice is.
        device.hear(Array(repeating: Self.packet(8_000), count: 40))
        await assembly.finishHeldUtterance()
        #expect(await finished.value, "the held request reached its final transcript")
        #expect(memory.level != nil, "the level of the held request reaches the memory of its microphone")
        await voice.stopListening()
    }

    @Test func aRecordingTeachesNothingOfTheComputerMicrophone() async throws {
        let suite = "voz-gravada-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let recording = AgentTestWAV(samples: Array(repeating: 8_000, count: 6_400))
        let assembly = WindowsSessionAssembly(secrets: InMemorySecretStore(), microphone: AgentTestAudioInput(recording: recording), voicesFolder: folderWithNoVoices())
        let memory = MicrophoneVoiceMemory(defaults: defaults, microphone: { "microfone-de-teste" })
        let now = Date()
        var hooks = WindowsSessionAssembly.TestHooks()
        hooks.recognizer = FakeSpeechToText(script: [.init(id: UUID(), text: "teste", isFinal: true, locale: "pt-BR",
                                                          startedAt: now, updatedAt: now, providerID: "fake-stt")])
        assembly.use(hooks)
        let voice = await assembly.makeVoice(registry: ProviderRegistry(), voiceMemory: memory)
        voice.press(held: true)
        try await voice.startListening(locale: "pt-BR", format: AgentTestAudioInput.format)
        await assembly.finishHeldUtterance()
        await voice.stopListening()
        #expect(memory.level == nil)
    }
}
