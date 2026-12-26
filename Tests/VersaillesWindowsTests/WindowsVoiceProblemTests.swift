import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
import VersaillesProviders
import VersaillesRuntime
import VersaillesTestSupport
@testable import VersaillesWindows

/// A microphone that hears what the test says, for the conversation tests.
private final class Source: WindowsRequestVoice, @unchecked Sendable {
    let (events, input) = AsyncStream<VoiceEvent>.makeStream()
    private let lock = NSLock()
    private var isOpen = false
    private var held = false
    var isHeld: Bool { lock.withLock { held } }
    func setManualEndpointing(_ manual: Bool) async { lock.withLock { held = manual } }
    func finishUtterance() async { input.yield(.endpointReached) }
    func startListening(locale: String, format: AudioFormat) async throws { lock.withLock { isOpen = true } }
    func stopListening() async { lock.withLock { isOpen = false } }
    func speak(_ text: String, voice: String?, locale: String) async throws {}
    func stopSpeaking() async {}
}

private let format = AudioFormat(sampleRate: 16_000, channelCount: 1, encoding: .pcmInt16)

/// V21: the failure of the voice has a name — no voice chosen, no model, no key, no permission.
/// The same `VoiceProblem.describing` rule the Mac uses, in every place where listening does not open or falls.
@Suite struct WindowsVoiceProblemTests {
    /// With no voice at all, the stand-in provider says why by name, and not with a generic error.
    @Test func noVoiceChosenIsNamed() async throws {
        let provider = UnavailableSpeechToTextProvider()
        let format = AudioFormat(sampleRate: 16_000, channelCount: 1, encoding: .pcmInt16)
        do {
            _ = try await provider.makeSession(locale: "pt-BR", format: format)
            Issue.record("makeSession should have thrown")
        } catch let problem as VoiceProblem {
            #expect(problem == .noVoiceChosen)
            #expect(problem.message(preferredLanguages: ["pt-BR"], on: .windows).contains("Nenhuma voz escolhida"))
            #expect(problem.message(preferredLanguages: ["en-US"], on: .windows).contains("No voice chosen"))
        }
    }

    /// The assembly turns that named problem into the words of the pill, in both languages.
    @Test func theAssemblySaysTheNamedProblem() async throws {
        let assembly = WindowsSessionAssembly(secrets: InMemorySecretStore(), voicesFolder: folderWithNoVoices())
        let portuguese = try #require(assembly.describeVoiceFailure(VoiceProblem.noVoiceChosen, preferredLanguages: ["pt-BR"]))
        #expect(portuguese.contains("Nenhuma voz escolhida"))
        let english = try #require(assembly.describeVoiceFailure(VoiceProblem.noVoiceChosen, preferredLanguages: ["en-US"]))
        #expect(english.contains("No voice chosen"))
        // It is kept for Settings, as every other voice trouble.
        let trouble = try #require(assembly.voiceTrouble(for: VoiceProblem.noVoiceChosen, preferredLanguages: ["pt-BR"]))
        #expect(trouble.why.contains("Nenhuma voz escolhida"))
        #expect(trouble.isTheMicrophone == false)
    }

    /// A missing model and a missing key are named too, each with its own sentence.
    @Test func eachCauseHasItsOwnName() async throws {
        let assembly = WindowsSessionAssembly(secrets: InMemorySecretStore(), voicesFolder: folderWithNoVoices())
        let model = try #require(assembly.describeVoiceFailure(VoiceProblem.parakeetNotReady, preferredLanguages: ["pt-BR"]))
        #expect(model.contains("Parakeet"))
        let key = try #require(assembly.describeVoiceFailure(VoiceProblem.providerKeyMissing("Um provedor"), preferredLanguages: ["pt-BR"]))
        #expect(key.contains("chave"))
        let permission = try #require(assembly.describeVoiceFailure(VoiceProblem.permissionMissing(.microphone), preferredLanguages: ["pt-BR"]))
        #expect(permission.contains("permissão"))
    }
}

/// V7: "Ativar escuta" in the tray menu opens a conversation that goes on listening between requests,
/// and not a bar that listens once. `CalledVoiceIO.press(conversation:)` marks the voice as conversing, and
/// `WindowsSessionAssembly.startListening()` calls it before opening the microphone.
@Suite struct WindowsStartListeningConversationTests {
    /// The press of "Ativar escuta" starts a conversation: the microphone goes on between requests.
    @Test func thePressOpensAConversation() async throws {
        let source = Source(), voice = CalledVoiceIO(source)
        #expect(!voice.isConversing)
        voice.press(conversation: true)
        #expect(voice.isConversing, "Ativar escuta keeps the conversation open between requests")
        voice.endConversation()
        #expect(!voice.isConversing)
    }

    /// The bar and the shortcut ask for one request: what may be said after it is heard by the listening for the name (`WakeController`).
    @Test(arguments: [true, false]) func aPressIsNoConversation(held: Bool) async throws {
        let source = Source(), voice = CalledVoiceIO(source)
        voice.press(held: held)
        try await voice.startListening(locale: "pt-BR", format: format)
        #expect(source.isHeld == held, "the held request waits for the key")
        #expect(!voice.isConversing)
        await voice.stopListening()
    }

    /// The tray action has its own branch: it starts the conversation, and does not merely open the bar once.
    @Test func theTrayActionStartsTheConversation() throws {
        let root = (0..<3).reduce(URL(fileURLWithPath: #filePath)) { path, _ in path.deletingLastPathComponent() }
        let main = try String(contentsOf: root.appendingPathComponent("Sources/VersaillesWinApp/main.swift"), encoding: .utf8)
        let listen = try #require(main.range(of: "case .listenRequested:")?.lowerBound)
        let hotkey = try #require(main.range(of: "case .hotkeyPressed", range: listen..<main.endIndex)?.lowerBound)
        let branch = main[listen..<hotkey]
        #expect(branch.contains("assembly.startListening()"))
        #expect(!branch.contains("listenForTheBar"))
    }
}
