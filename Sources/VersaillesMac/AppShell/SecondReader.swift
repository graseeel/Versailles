import Foundation
import VersaillesCore
import VersaillesProviders
import VersaillesRuntime

/// The recognizer the person chose, for what the one that listens for the name wrote: when that is nothing to do at once,
/// this one reads the same sound, and `SecondHearing` says whose words stand.
///
/// - **Only the sound in memory.** No other microphone opens and no other pause is waited for.
/// - **Nobody waits long.** Past ``limit`` from the end of the sentence the first words stand, and what comes later is
///   thrown away.
/// - **Over sound, its words are measured too.** What the first one misheard of a video is not what the video said, and so
///   passes for somebody's; read right, it is the video's. Not measured in time, the first words stand.
/// - **Loaded when it may be needed.** From the name on, and while the window is open; its own idle rule does the rest.
@MainActor
public final class SecondReader {
    static let limit: Duration = .milliseconds(700)
    /// The same over what this Mac plays, where who spoke is measured as well.
    static let limitOverSound: Duration = .seconds(1)
    /// The same for a sentence with no name written: nobody sees anything waiting.
    static let limitForTheName: Duration = .milliseconds(1_500)
    /// Shorter than the time the model stays loaded with nobody using it.
    static let keepingInterval: Duration = .seconds(45)

    /// Gets it ready, or keeps it so.
    private let prepare: @Sendable () async -> Void
    private let read: @Sendable ([AudioChunk]) async -> Reading?
    /// Who said what was read, with this same recognizer on what this Mac played.
    private let measure: @Sendable (Reading) async -> MeasuredVoice?
    /// Whether the grammar does these words now.
    private let actsAtOnce: (_ request: String, _ calledByName: Bool) -> Bool
    private var keeping: Task<Void, Never>?
    private var brake = UnwrittenNameBrake()

    public struct Reading: Sendable {
        public var text: String
        /// As in `Transcript.wordTimes`.
        public var wordTimes: [UInt64]?

        public init(text: String, wordTimes: [UInt64]? = nil) {
            self.text = text
            self.wordTimes = wordTimes
        }
    }

    /// A sentence being heard again. Nobody cancels it: that would stop the loading too, and the next sentence would find
    /// nothing again.
    typealias Hearing = Task<(reading: Reading, measured: MeasuredVoice?)?, Never>

    public init(prepare: @escaping @Sendable () async -> Void, read: @escaping @Sendable ([AudioChunk]) async -> Reading?,
                measure: @escaping @Sendable (Reading) async -> MeasuredVoice? = { _ in nil },
                actsAtOnce: @escaping (_ request: String, _ calledByName: Bool) -> Bool) {
        self.prepare = prepare
        self.read = read
        self.measure = measure
        self.actsAtOnce = actsAtOnce
    }

    func nameHeard() {
        Task { [prepare] in await prepare() }
    }

    /// Nil: the window closed.
    func windowChanged(until: ContinuousClock.Instant?, clock: any WakeClock) {
        keeping?.cancel()
        keeping = until.map { until in
            Task { [prepare] in
                await prepare()
                while until - clock.now > Self.keepingInterval {
                    do { try await clock.sleep(for: Self.keepingInterval) } catch { return }
                    await prepare()
                }
            }
        }
    }

    /// Begins to hear a sentence said over sound while who said it is measured, unless its words may be done at once.
    func begin(_ call: WakeActivation) -> Hearing? {
        guard let sound = call.sound else { return nil }
        if !call.isMention, let request = call.request, actsAtOnce(request, call.phrase != nil) { return nil }
        return hearing(sound, isOverSound: true)
    }

    private func hearing(_ sound: [AudioChunk], isOverSound: Bool) -> Hearing {
        Task(priority: .userInitiated) { [read, measure] in
            guard let reading = await read(sound) else { return nil }
            return (reading, isOverSound ? await measure(reading) : nil)
        }
    }

    /// `call` with the words that stand, and with who said them. `closed`: when its sentence was over. `begun`: by
    /// ``begin(_:)``. `asks`: whether words without the name are for the assistant, by the rules of the moment and by who
    /// said them.
    func hear(_ call: WakeActivation, begun: Hearing? = nil, isOverSound: Bool, names: WakePhraseDetector,
              closed: ContinuousClock.Instant, clock: any WakeClock, asks: (String, MeasuredVoice?) -> Bool) async -> WakeActivation {
        var call = call
        guard let sound = call.sound else { return call }
        call.sound = nil
        let isByName = call.phrase != nil, isMention = call.isMention, first = call.measured
        func isDoneNow(_ request: String) -> Bool { !isMention && actsAtOnce(request, isByName) && asks(request, first) }
        if let request = call.request, isDoneNow(request) { return call }
        let limit = (isOverSound ? Self.limitOverSound : Self.limit) - (clock.now - closed)
        let heard = limit > .zero ? await answer(of: begun ?? hearing(sound, isOverSound: isOverSound), within: limit, clock: clock) : nil
        // The first words were measured and these could not be: they may be anybody's.
        let isKnown = heard.map { $0.measured != nil || first == nil } == true
        let second = isKnown ? heard?.reading.text : nil, measured = heard?.measured
        func choice(actsAtOnce: (String) -> Bool, isRequest: (String) -> Bool) -> SecondHearing.Choice {
            SecondHearing.choose(first: call.written, second: second, calledByName: isByName, names: names, actsAtOnce: actsAtOnce,
                                 isRequest: isRequest)
        }
        let after = Int((clock.now - closed) / .milliseconds(1))
        func log(_ result: String) {
            ShortcutTrace.log("second hearing: \(result) read=\(heard != nil) after=\(after) ms", category: "wake")
        }
        // The name alone opens the pill whoever says it; a request does not.
        if measured == .loudspeaker, choice(actsAtOnce: { _ in false }, isRequest: { _ in true }).request != nil {
            log("loudspeaker")
            call.measured = measured
            return call
        }
        let choice = choice(actsAtOnce: isDoneNow, isRequest: { asks($0, measured) })
        log(choice.source == .second ? "used" : "kept")
        guard choice.source == .second else { return call }
        call.request = choice.request
        call.measured = measured
        // They were of the words that do not stand.
        call.wordTimes = nil
        call.isUnfinished = false
        call.isMention = false
        return call
    }

    /// Whether the name may have been said in a sentence it was not written in, as far as its words tell.
    func mayHoldTheName(_ call: WakeActivation, names: WakePhraseDetector, at now: ContinuousClock.Instant) -> Bool {
        call.sound != nil && brake.mayRead(at: now)
            && UnwrittenName.isWorthReading(call.written, names: names) { actsAtOnce($0, true) }
    }

    /// `call` with the name and the request, when this recognizer hears both. Loading may take longer than anybody waits: the
    /// sentence is lost then, and the next one finds the model ready.
    func hearTheName(in call: WakeActivation, isOverSound: Bool, names: WakePhraseDetector, closed: ContinuousClock.Instant,
                     clock: any WakeClock) async -> WakeActivation? {
        guard let sound = call.sound else { return nil }
        let limit = Self.limitForTheName - (clock.now - closed)
        guard limit > .zero else { return nil }
        func name(in heard: (reading: Reading, measured: MeasuredVoice?)?) -> (phrase: String, request: String)? {
            // The name comes from this recognizer alone: with sound playing, it has to know who said it.
            guard let heard, !isOverSound || heard.measured != nil, heard.measured != .loudspeaker else { return nil }
            return UnwrittenName.call(in: heard.reading.text, names: names)
        }
        let reading = hearing(sound, isOverSound: isOverSound), heard = await answer(of: reading, within: limit, clock: clock)
        let found = name(in: heard)
        if heard != nil {
            brake.read(foundName: found != nil, at: clock.now)
        } else {
            // Too late for this sentence, and it counts all the same: a television must not load the model again and again.
            Task { brake.read(foundName: name(in: await reading.value) != nil, at: clock.now) }
        }
        ShortcutTrace.log("name read again: \(found == nil ? "no call" : "called") read=\(heard != nil) "
            + "after=\(Int((clock.now - closed) / .milliseconds(1))) ms", category: "wake")
        guard let found else { return nil }
        var called = WakeActivation(source: .wakePhrase, phrase: found.phrase, request: found.request, soundWhileSaid: call.soundWhileSaid)
        called.measured = heard?.measured
        called.voiceSince = call.voiceSince
        called.voiceLevel = call.voiceLevel
        return called
    }

    private func answer(of hearing: Hearing, within limit: Duration, clock: any WakeClock) async -> (reading: Reading, measured: MeasuredVoice?)? {
        let (answers, answer) = AsyncStream<(reading: Reading, measured: MeasuredVoice?)?>.makeStream(bufferingPolicy: .bufferingOldest(1))
        Task(priority: .userInitiated) {
            answer.yield(await hearing.value)
            answer.finish()
        }
        let waiting = Task {
            try? await clock.sleep(for: limit)
            answer.finish()
        }
        defer { waiting.cancel() }
        for await heard in answers { return heard }
        return nil
    }
}

extension ShellModel {
    /// Reads a whole sentence with the local model, when it is the voice the person chose. Loads it if needed.
    public func readAgain(_ sound: [AudioChunk]) async -> SecondReader.Reading? { await secondRecognizer()?.read(sound) }

    /// Who said it, over what this Mac played, which the same model reads.
    public func measureAgain(_ reading: SecondReader.Reading) async -> MeasuredVoice? {
        guard let provider = await secondRecognizer() else { return nil }
        return await MusicFilter.shared.whoSaid(reading.text, at: reading.wordTimes, from: .wake, comparingWith: .parakeet(provider))
    }

    private func secondRecognizer() async -> ParakeetSpeechToTextProvider? {
        guard state.selectedSpeechEngine == .parakeetLocal else { return nil }
        return await parakeet.service.readyProvider() as? ParakeetSpeechToTextProvider
    }
}
