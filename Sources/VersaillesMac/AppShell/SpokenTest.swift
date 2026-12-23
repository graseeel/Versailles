import CoreAudio
import Foundation
import Observation
import VersaillesCore
import VersaillesPlatform
import VersaillesProviders
import VersaillesRuntime

/// The last step of the setup, said out loud: the person holds the shortcut and asks for Calculator with the pill, the
/// microphone and the voice of every day, and the page follows.
///
/// Whatever is said, only Calculator can open: the local grammar judges the whole sentence once the shortcut is let go,
/// and what runs is the fixed command of the test, never the words heard. They live here while the page is open and go
/// to no log, no journal and no model.
@MainActor @Observable
public final class SpokenTest {
    enum Phase: Equatable {
        /// The voice is loading. The shortcut does nothing yet: nobody should talk to nothing.
        case preparing
        case waiting
        case listening
        /// Let go; the words are becoming text, or Calculator is opening.
        case understanding
        case tapped
        case heardNothing(microphone: String?)
        case heardOther(String)
        case problem(String)
        case opened
    }

    private(set) var phase = Phase.waiting
    /// What was heard so far of the sentence being said.
    private(set) var words = ""
    /// The page of the test is on screen and the person can speak on it.
    public private(set) var isOn = false
    /// The shortcut belongs to the test, before the setup is over.
    public var takesTheShortcut: Bool { isOn && phase != .preparing }

    /// Closes the pill the test opened. Set by whoever opens it.
    @ObservationIgnored public var closePill: @MainActor () -> Void = {}
    @ObservationIgnored var succeeded: @MainActor () async -> Void = {}
    @ObservationIgnored var microphoneName: @MainActor () -> String? = { DefaultMicrophone.name() }
    @ObservationIgnored private var preparation: Task<Void, Never>?

    /// `prepare` loads the voice; it returns why it cannot be used, or nil.
    func begin(prepare: @escaping @MainActor () async -> String?) {
        guard !isOn else { return }
        isOn = true
        words = ""
        phase = .preparing
        preparation = Task { [weak self] in
            let problem = await prepare()
            guard !Task.isCancelled, let self, isOn else { return }
            phase = problem.map(Phase.problem) ?? .waiting
        }
    }

    /// The page left, one way or another: the shortcut has its usual meaning again and nothing heard is kept.
    func end() {
        guard isOn else { return }
        isOn = false
        preparation?.cancel()
        preparation = nil
        words = ""
        phase = .waiting
        closePill()
    }

    // MARK: What the pill of the test reports

    public func pressed() {
        guard isOn else { return }
        words = ""
        phase = .listening
    }

    public func released(after held: Duration) {
        guard isOn, phase == .listening else { return }
        phase = held <= ShortcutHold.tapLimit ? .tapped : .understanding
    }

    /// The pill gave up: no words, a microphone that did not answer, words in another language.
    public func failed() {
        guard isOn, phase != .tapped else { return }
        phase = words.isEmpty ? .heardNothing(microphone: microphoneName()) : .heardOther(words)
    }

    /// The pill could not even open: a permission, a voice that is not there.
    public func couldNotListen(_ message: String) {
        guard isOn else { return }
        phase = .problem(message)
    }

    /// The pill closed. Without an ending of its own (Escape, another key), the page waits again.
    public func closed() {
        guard isOn, phase == .listening || phase == .understanding else { return }
        words = ""
        phase = .waiting
    }

    func heard(_ text: String) {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard isOn, !text.isEmpty else { return }
        words = text
    }

    func judge(_ transcript: Transcript, isTheRequest: Bool, open: () async -> CalculatorDemoResult) async {
        guard isOn else { return }
        guard isTheRequest else {
            heard(transcript.text)
            return failed()
        }
        let result = await open()
        guard isOn else { return }
        if let message = DemoFailurePresentation.message(for: result) {
            phase = .problem(message)
        } else {
            phase = .opened
            await succeeded()
        }
    }

    /// The same voice, telling the page what it hears before the pill acts on it.
    public func following(_ voice: any InvocationVoiceControlling) -> any InvocationVoiceControlling {
        FollowedVoice(base: voice) { [weak self] in self?.heard($0) }
    }

    /// Stands between the pill and the session: the session is asked for nothing but `open`.
    public func coordinator(
        fastPath: FastPathEngine, applications: any FastPathApplicationResolving,
        open: @escaping @Sendable () async -> CalculatorDemoResult,
        interrupt: @escaping @Sendable (InterruptSource) async -> Void
    ) -> any InvocationTurnCoordinating {
        SpokenTestCoordinator(test: self, fastPath: fastPath, applications: applications, open: open, stop: interrupt)
    }
}

enum SpokenTestRequest {
    static let calculator = "com.apple.calculator"

    /// The whole sentence is one local order, and it opens Calculator.
    static func opensCalculator(_ transcript: Transcript, fastPath: FastPathEngine,
                                applications: any FastPathApplicationResolving) -> Bool {
        let decision = fastPath.evaluate(transcript: transcript, sessionOpen: true, snapshot: nil, lastActionLine: nil)
        guard decision.route == .local, !decision.stop, decision.clarification == nil, decision.remainder == nil,
              decision.intent == nil, decision.actions.count == 1,
              case let .openApplication(name) = decision.actions[0] else { return false }
        return applications.resolveApplication(named: name)?.bundleID == calculator
    }
}

private struct SpokenTestCoordinator: InvocationTurnCoordinating {
    let test: SpokenTest
    let fastPath: FastPathEngine
    let applications: any FastPathApplicationResolving
    let open: @Sendable () async -> CalculatorDemoResult
    let stop: @Sendable (InterruptSource) async -> Void

    func runTurn(transcript: Transcript) async {
        await test.judge(transcript, isTheRequest: SpokenTestRequest.opensCalculator(
            transcript, fastPath: fastPath, applications: applications), open: open)
    }

    func interrupt() async { await stop(.escapeKey) }
    func interrupt(source: InterruptSource) async { await stop(source) }
}

private struct FollowedVoice: InvocationVoiceControlling {
    let base: any InvocationVoiceControlling
    let heard: @MainActor @Sendable (String) -> Void

    /// Single consumer, like the stream it wraps.
    var events: AsyncStream<VoiceEvent> {
        let (events, followed) = AsyncStream<VoiceEvent>.makeStream()
        let forwarding = Task { [source = base.events, heard] in
            for await event in source {
                if case let .transcript(transcript) = event { await heard(transcript.text) }
                followed.yield(event)
            }
            followed.finish()
        }
        followed.onTermination = { _ in forwarding.cancel() }
        return events
    }

    var errors: AsyncStream<VersaillesError> { base.errors }
    var level: AsyncStream<Float> { base.level }
    var isListeningNow: Bool { get async { await base.isListeningNow } }
    func startListening(locale: String, format: AudioFormat) async throws {
        try await base.startListening(locale: locale, format: format)
    }
    func stopListening() async { await base.stopListening() }
    func stopListeningAfterTheRequest() async { await base.stopListeningAfterTheRequest() }
    func setManualEndpointing(_ manual: Bool) async { await base.setManualEndpointing(manual) }
    func finishUtterance() async { await base.finishUtterance() }
}

/// The input the Mac listens with, by the name System Settings shows. Reads one property: no capture, no permission.
enum DefaultMicrophone {
    static let soundSettings = URL(string: "x-apple.systempreferences:com.apple.Sound-Settings.extension?input")

    static func name() -> String? {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultInputDevice, mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain)
        var device = AudioObjectID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &device) == noErr,
              device != kAudioObjectUnknown else { return nil }
        address.mSelector = kAudioObjectPropertyName
        var name: Unmanaged<CFString>?
        size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(device, &address, 0, nil, &size, &name) == noErr,
              let name = name?.takeRetainedValue() as String?, !name.isEmpty else { return nil }
        return name
    }
}
