#if canImport(AVFoundation)
import AVFoundation
#endif
import Foundation
import VersaillesCore
import VersaillesRuntime

/// Takes the music out of what the microphones of the app hear (``MicrophoneLane``): decides when that is worth it,
/// keeps the capture of the Mac's sound (``SystemAudioReference``) and the echo canceller.
///
/// - **Only when it matters.** With a microphone open, another app sounding, and the sound coming out of a loudspeaker.
///   That includes the microphone that waits for the name (``cleansAtRestByDefault``): said over music in a real room,
///   the name was heard 0 times in 6 in the raw sound. While the capture runs the system shows its recording sign.
/// - **Nothing in silence.** The system says when the output starts playing; until then there is no timer.
/// - **Never in the way.** Without the permission, on a failure or while the capture starts, the microphone goes on as
///   it was. Nothing here asks for a permission. A tap that was refused gives zeros: it is turned off and left alone for
///   a while (``SystemAudioTapPermission``).
/// - **It remembers.** What the canceller learned of the room stays from one listening to the next, while the
///   loudspeaker and the microphone are the same.
/// - **An open output is not a sound.** A page may open it every minute and play nothing. The capture that is on hears that,
///   and words said meanwhile are of somebody there (``PlayedSilence``).
///
/// The log (category `music`) has numbers only.
final class MusicFilter: @unchecked Sendable {
    enum Microphone: Sendable {
        /// Open for a request: always worth cleaning.
        case request
        /// Open for the name: during the open window, and at rest only with ``Environment/cleansAtRest``.
        case wake
    }

    /// What the filter reads from the Mac, replaceable in tests.
    struct Environment: Sendable {
        /// The host clock, in seconds.
        var now: @Sendable () -> Double
        /// Whether another app is sending sound out; nil when the system cannot say.
        var soundPlaying: @Sendable () -> Bool?
        var output: @Sendable () -> SystemOutput?
        /// Calls back, on the queue given, when the output or its volume changes; returns how to stop.
        var watchOutput: @Sendable (DispatchQueue, @escaping @Sendable () -> Void) -> @Sendable () -> Void
        var reference: SystemAudioReference.Driver
        var makeCanceller: @Sendable () -> any EchoCancelling
        /// Runs something on the queue after so many seconds.
        var after: @Sendable (DispatchQueue, Double, @escaping @Sendable () -> Void) -> Void
        /// Between two looks at whether something sounds, while the output plays; nil in tests, which call
        /// ``MusicFilter/look()``.
        var interval: Double?
        /// Cleans the microphone that waits for the name too, not only the one of a request or of the open window.
        var cleansAtRest: Bool
        /// Whether what this microphone hears may be compared from now on with what this Mac plays.
        var compares: @Sendable (Microphone, Bool) -> Void = { _, _ in }
        /// What to add to ``now`` for the clock of `Transcript.wordTimes`, which goes on while the Mac sleeps.
        var wordsAhead: @Sendable () -> Double = { 0 }
        /// What plays now that a capture may not hear, for the log; nil when there is no sign of any
        /// (``CoreAudioPlaybackProbe/mayBeUnheard(_:)``).
        var unheard: @Sendable (PlayedSilence.Reading) -> String? = { _ in nil }
        var log: @Sendable (String, LogLevel) -> Void

        #if canImport(AVFoundation)
        static let live = Environment(
            now: { AVAudioTime.seconds(forHostTime: mach_absolute_time()) },
            soundPlaying: { CoreAudioPlaybackProbe.anotherProcessIsPlaying() },
            output: { SystemOutput.current() },
            watchOutput: { queue, changed in
                let watch = SystemOutputWatch(queue: queue, changed: changed)
                return { watch.cancel() }
            },
            reference: .live, makeCanceller: { EchoCanceller() },
            after: { queue, seconds, work in queue.asyncAfter(deadline: .now() + seconds, execute: work) },
            interval: 0.2,
            cleansAtRest: UserDefaults.standard.object(forKey: cleansAtRestKey) as? Bool ?? cleansAtRestByDefault,
            compares: { VoiceInTheRoom.player(for: $0)?.keepReady($1) },
            wordsAhead: {
                Double(EngineAudioInput.hostTimeNanos()) / 1e9 - AVAudioTime.seconds(forHostTime: mach_absolute_time())
            },
            unheard: { CoreAudioPlaybackProbe.mayBeUnheard($0) },
            log: { ShortcutTrace.log($0, level: $1, category: "music") })
        #endif
    }

    /// Whether the music is also taken out while the app only waits for its name, with another app sounding.
    /// This is the one place to change it; `defaults write dev.versailles.app Versailles.music.cleansAtRest -bool false`
    /// turns it off on one Mac, from the next launch on.
    static let cleansAtRestByDefault = true
    static let cleansAtRestKey = "Versailles.music.cleansAtRest"

    /// Silence for this long turns the capture off.
    static let silenceLimit = 3.0
    /// Kept on this long with no microphone asking for it: the open window hands over to the request's microphone, and
    /// starting again would lose the first words.
    static let handoverLimit = 2.0
    static let startLimit = 3.0
    static let retryDelay = 5.0
    static let failuresAllowed = 3
    /// Only zeros for this long, with another app sounding all the while: the capture was not allowed.
    static let zerosLimit = 4.0
    /// A capture with nothing new for this long is not waited for.
    static let stalledAfter = 0.25

    /// A capture that starts this soon after the sound lost no word of it.
    static let shortestWord = 0.25

    static let shared = MusicFilter(environment: .live)

    private enum Phase { case off, starting(since: Double), on(since: Double) }
    /// The way from the loudspeaker to the microphone, which is what the canceller learns.
    private struct EchoPath: Equatable {
        var output: UInt32
        var input: UInt32?
        var voiceProcessing: Bool
    }

    let environment: Environment
    /// Everything below runs on it, the canceller too; the readings of the system, which may block, on `control`.
    let queue = DispatchQueue(label: "dev.versailles.audio.music", qos: .userInteractive)
    private let control = DispatchQueue(label: "dev.versailles.audio.music.control", qos: .userInitiated)

    // Read from the audio threads.
    private let flagLock = NSLock()
    private var filteringFlag = false

    /// Of the microphone of a request and of the one of the open window, for ``voiceOrigin(ofWordsAt:from:)``. At rest
    /// only the name counts, whoever says it, and nothing is kept.
    private let requestEvidence = VoiceEvidence()
    private let windowEvidence = VoiceEvidence(keepsAudio: false)

    // On `queue` only.
    let reference: SystemAudioReference
    /// Made at the first use, and kept for what the canceller learned.
    private(set) lazy var room = EchoRoom(environment.makeCanceller())
    private var phase = Phase.off
    private var lanes: [ObjectIdentifier: MicrophoneLane] = [:]
    /// The microphone that opened last: the canceller follows one at a time.
    private weak var owner: MicrophoneLane?
    private var windowIsOpen = false
    private var isRecording = false
    /// The microphones whose words may be compared now.
    private var compared: Set<Microphone> = []
    private var output: SystemOutput?
    private var stopWatching: (@Sendable () -> Void)?
    private var timer: (any DispatchSourceTimer)?
    private var timerInterval: Double?
    /// Whether the timer runs (or would, in a test).
    private(set) var looksAgain = false
    private var unwantedSince: Double?
    private var lastSound: Double?
    /// When the sound that plays now began; nil when it played before anybody looked.
    private var soundBegan: Double?
    private var wasSilent = false
    /// Since when another app sounds and the capture gives only zeros.
    private var zerosSince: Double?
    private var lastAudio = -Double.infinity
    private var retryAfter = -Double.infinity
    private var failures = 0
    private var saidWhyNot: String?
    private var path: EchoPath?
    /// Where the next block has to start in the reference for the canceller to have all that came before it.
    var heardUpTo: ReferenceRing.Position?
    /// The volume at the last block asked about, and the changes after it, each at its moment.
    private var gain: Float?
    private var gainChanges: [(time: Double, gain: Float)] = []
    var tally = MusicFilterTally()

    init(environment: Environment) {
        self.environment = environment
        reference = SystemAudioReference(driver: environment.reference, wordsAhead: environment.wordsAhead)
    }

    // MARK: - For the microphones

    /// A microphone is opening. It counts as open from its first audio on, so a start that fails costs nothing.
    func lane(
        for microphone: Microphone, voiceProcessing: Bool = false,
        emit: @escaping @Sendable (AudioChunk, Float) -> Void
    ) -> MicrophoneLane {
        MicrophoneLane(filter: self, microphone: microphone, voiceProcessing: voiceProcessing, emit: emit)
    }

    /// The open window after a request started or ended.
    func setWindowOpen(_ isOpen: Bool) {
        queue.async { [self] in
            windowIsOpen = isOpen
            windowEvidence.keepsAudio(isOpen)
            reconsider()
        }
    }

    /// Words come from a recording and not from a microphone (the agent test mode): no lane opens, but what this Mac plays
    /// meanwhile is looked at as with one.
    func hearsARecording(_ isOn: Bool) {
        queue.async { [self] in
            isRecording = isOn
            reconsider()
        }
    }

    /// Whether audio goes through the filter now. Any thread.
    var isFiltering: Bool { flagLock.withLock { filteringFlag } }

    func evidence(of microphone: Microphone) -> VoiceEvidence {
        switch microphone {
        case .request: requestEvidence
        case .wake: windowEvidence
        }
    }

    /// Whether words heard by a microphone were said in the room or by this Mac, from their times
    /// (`Transcript.wordTimes`), the ones it got from the microphone before it included (`MicrophoneTail`). Any thread; some
    /// milliseconds of work. One line in the log, without the words.
    func voiceOrigin(ofWordsAt times: [UInt64]?, from microphone: Microphone) -> VoiceOrigin {
        let reading = soundReading(ofWordsAt: times, from: microphone)
        log(reading, origin: reading.origin.rawValue, by: "sound", timed: times?.isEmpty == false)
        return reading.origin
    }

    /// Who said `words`, heard by a microphone. The sound tells first. When it does not prove somebody near, `player`
    /// writes down what the Mac played at that moment, and the words are compared (``PlayedWords``). Nil: nobody can tell.
    func whoSaid(_ words: String, at times: [UInt64]?, from microphone: Microphone, comparingWith player: PlayedSpeech?) async -> MeasuredVoice? {
        let reading = soundReading(ofWordsAt: times, from: microphone), timed = times?.isEmpty == false
        if let measured = reading.origin.measured {
            log(reading, origin: reading.origin.rawValue, by: "sound", timed: timed)
            return measured
        }
        let evidence = evidence(of: microphone), former = self.evidence(of: microphone == .request ? .wake : .request)
        // Sound that comes out late looks like nothing the Mac plays now: what it played before is read, at the moment the
        // sound itself shows. With none in it, all that may still be on its way.
        let knowsTheDelay = evidence.knowsTheDelay(ofWordsAt: times ?? [])
        let known = knowsTheDelay ? reading.rhythm : nil
        // The canceller has no rhythm to tell in the first second of a sound either.
        let found = known == nil ? evidence.delay(ofWordsAt: times ?? [], after: former) : nil
        let late = knowsTheDelay ? 0 : found?.seconds, rhythm = known ?? found?.rhythm
        let before = late == nil ? PlayedWords.beforeWhenLate : PlayedWords.before
        guard let player, let times, let played = evidence.played(
            around: times.map { $0 - min($0, UInt64((late ?? 0) * 1e9)) }, lead: before + PlayedSpeech.margin, trail: PlayedWords.after,
            needsTheLead: late == nil, after: former),
            let spoken = await player.words(in: played.samples, startingAt: played.start + (late ?? 0)),
            let comparison = PlayedWords.compare(SpokenWord.words(of: words, times: times.map { Double($0) / 1e9 }), played: spoken,
                                                 before: before)
        else {
            log(reading, origin: reading.origin.rawValue, by: "sound", timed: timed)
            return nil
        }
        let measured: MeasuredVoice = switch comparison.origin {
        case .loudspeaker: .loudspeaker
        case .partly: .mixed
        case .room where comparison.compared < player.wordsForProof && !comparison.isOneClearWord: .partly
        // Over what has no words, whatever is heard is somebody's. Too few of them may still be sung, or said too low to be read:
        // the rhythm tells.
        case .room where spoken.isEmpty && comparison.compared >= player.wordsForProof: .room
        // One word may be the played one written another way ("OK" for "Okay").
        case .room where comparison.compared < 2 && !comparison.isOneClearWord: .partly
        case .room:
            VoiceEvidence.isSomebody(rhythm: rhythm, knowsTheDelay: knowsTheDelay, words: comparison.compared) ? .room : .partly
        }
        log(reading, origin: measured.rawValue, by: "words compared=\(comparison.compared)", timed: timed)
        return measured
    }

    /// The sound proves somebody near only where the canceller follows the loudspeaker.
    private func soundReading(ofWordsAt times: [UInt64]?, from microphone: Microphone) -> VoiceEvidence.Reading {
        var reading = evidence(of: microphone)
            .reading(ofWordsAt: times ?? [], after: evidence(of: microphone == .request ? .wake : .request))
        if reading.origin == .room, !evidence(of: microphone).knowsTheDelay(ofWordsAt: times ?? []) { reading.origin = .unknown }
        // Nobody near is proven, but there may have been nothing else to hear.
        if reading.origin.measured == nil, let times {
            reading.quiet = quiet(whileSaid: times.sorted().map { Double($0) / 1e9 })
            if case .silence = reading.quiet { reading.origin = .silence }
        }
        return reading
    }

    /// Whether nothing of this Mac could be heard while words were said, from their times in seconds; nil when no capture tells.
    private func quiet(whileSaid marks: [Double]) -> PlayedSilence.Verdict? {
        guard let reading = reference.silence.reading(ofWordsAt: marks, now: onWordsClock(environment.now())) else { return nil }
        guard case .silence = reading.verdict, let unheard = environment.unheard(reading) else { return reading.verdict }
        return .doubt(unheard)
    }

    private func onWordsClock(_ moment: Double) -> Double { moment + environment.wordsAhead() }

    /// Whether what plays now cannot be heard: the capture is on, and gets silence. With its numbers, for the log. Any thread.
    var hearsNothing: String? {
        guard isFiltering else { return nil }
        // The last pieces are still on their way.
        let now = onWordsClock(environment.now())
        guard case .silence(let loudest, let gap) = quiet(whileSaid: [now - 0.45, now - 0.25]) else { return nil }
        return Self.numbers(loudest: loudest, gap: gap)
    }

    private static func numbers(loudest: Float, gap: Double) -> String {
        String(format: "loudest=%.0f dB gap=%.2f s", 20 * log10(loudest), gap)
    }

    private func log(_ reading: VoiceEvidence.Reading, origin: String, by proof: String, timed: Bool) {
        func number(_ value: Float?, _ format: String) -> String { value.map { String(format: format, $0) } ?? "unknown" }
        var proof = proof, doubt = ""
        switch reading.quiet {
        case .silence(let loudest, let gap): proof = "quiet \(Self.numbers(loudest: loudest, gap: gap))"
        case .doubt(let why): doubt = " doubt=\(why)"
        case nil: break
        }
        environment.log("voice origin=\(origin) margin=\(number(reading.margin, "%.1f dB")) "
            + "rhythm=\(number(reading.rhythm, "%.2f")) timed=\(timed) by=\(proof)\(doubt)", .info)
    }

    // MARK: - On the queue

    func opened(_ lane: MicrophoneLane) {
        evidence(of: lane.microphone).clear()
        lanes[ObjectIdentifier(lane)] = lane
        owner = lane
        reconsider()
    }

    func closed(_ lane: MicrophoneLane) {
        guard lanes.removeValue(forKey: ObjectIdentifier(lane)) != nil else { return }
        if owner === lane { owner = lanes.values.first }
        reconsider()
    }

    /// Whether this microphone is the one to clean.
    func cleans(_ lane: MicrophoneLane) -> Bool {
        guard case .on = phase, owner === lane else { return false }
        return isWorthCleaning(lane)
    }

    /// The rule of when: the one place that knows it.
    private func isWorthCleaning(_ lane: MicrophoneLane) -> Bool {
        lane.microphone == .request || windowIsOpen || environment.cleansAtRest
    }

    /// Whether the reference is still arriving, and so worth waiting for.
    var referenceArrives: Bool { environment.now() - lastAudio < Self.stalledAfter }

    private var isWanted: Bool {
        isRecording || lanes.values.contains { isWorthCleaning($0) }
    }

    private var isOff: Bool {
        if case .off = phase { return true }
        return false
    }

    /// Only with a microphone open for more than the name, and this Mac heard playing.
    private func updateCompared() {
        var now: Set<Microphone> = []
        if case .on = phase {
            if windowIsOpen { now.insert(.wake) }
            if lanes.values.contains(where: { $0.microphone == .request }) { now.insert(.request) }
        }
        let changed = now.symmetricDifference(compared)
        compared = now
        for microphone in changed { environment.compares(microphone, now.contains(microphone)) }
    }

    /// A microphone or the window changed: looks at the sound only while somebody may need it.
    private func reconsider() {
        defer { updateCompared() }
        if isWanted {
            unwantedSince = nil
            guard stopWatching == nil else { return }
            failures = 0
            retryAfter = -.infinity
            saidWhyNot = nil
            reference.prepare()
            stopWatching = environment.watchOutput(control) { [weak self] in self?.readEverything() }
            look()
        } else if stopWatching != nil {
            let now = environment.now()
            if unwantedSince == nil { unwantedSince = now }
            if isOff || now - (unwantedSince ?? now) >= Self.handoverLimit {
                turnOff("microphone closed")
                rest()
            }
        }
    }

    private func rest() {
        stopWatching?()
        stopWatching = nil
        unwantedSince = nil
        lastSound = nil
        soundBegan = nil
        wasSilent = false
        requestEvidence.clear()
        windowEvidence.clear()
        reference.silence.leftUnwatched(at: onWordsClock(environment.now()))
        updateTimer()
    }

    /// The timer runs only while the next look could change something: with the capture on, or with the output playing
    /// something that could be worth capturing. Everything else is announced by the system.
    private func updateTimer() {
        let couldStart = output.map { $0.isRunning && !$0.isHeadphones && $0.gain != 0 } == true
            && saidWhyNot == nil && failures < Self.failuresAllowed
        looksAgain = stopWatching != nil && (!isOff || couldStart)
        var wanted: Double?
        if looksAgain, let interval = environment.interval {
            // On, only the end of the sound is left to find.
            if case .on = phase { wanted = interval * 5 } else { wanted = interval }
        }
        guard wanted != timerInterval else { return }
        timerInterval = wanted
        timer?.cancel()
        timer = nil
        guard let interval = wanted else { return }
        let timer = DispatchSource.makeTimerSource(queue: control)
        timer.schedule(deadline: .now() + interval, repeating: interval, leeway: .milliseconds(20))
        timer.setEventHandler { [weak self] in self?.lookNow() }
        timer.resume()
        self.timer = timer
    }

    /// Reads the output and the sound now, without holding the caller.
    func look() {
        control.async { self.readEverything() }
    }

    /// Control queue only.
    private func readEverything() {
        let output = environment.output()
        let now = environment.now()
        queue.async { [self] in outputRead(output, at: now) }
        // One read of the device spares the list of processes.
        if output?.isRunning == false {
            queue.async { [self] in soundRead(false, at: now, isWatched: true) }
        } else {
            lookNow()
        }
    }

    /// Control queue only.
    private func lookNow() {
        let now = environment.now(), playing = environment.soundPlaying()
        queue.async { [self] in soundRead(playing, at: now) }
    }

    private func outputRead(_ new: SystemOutput?, at now: Double) {
        guard stopWatching != nil else { return }
        let old = output
        output = new
        reference.silence.comesOutInside(new?.isInside == true)
        if let old, let new, old.device == new.device, old.gain != new.gain, let gain = new.gain {
            gainChanges.append((now, gain))
            tally.volumeChanges += 1
        }
        if let old, let new, old.device != new.device || old.input != new.input, !isOff {
            // The capture goes on: it is of the Mac's sound, wherever it comes out.
            environment.log("music filter: another device, learning again", .info)
        }
        if new?.isHeadphones == true { turnOff("headphones") }
    }

    /// `playing`: nil when the system cannot say. `isWatched`: it says when that changes.
    private func soundRead(_ playing: Bool?, at look: Double, isWatched: Bool = false) {
        guard stopWatching != nil else { return }
        defer { updateTimer() }
        if playing == false {
            reference.silence.allClosed(at: onWordsClock(look), isWatched: isWatched)
        } else {
            reference.silence.opened(at: onWordsClock(look))
        }
        let now = environment.now()
        guard isWanted else { return reconsider() }
        // Muted sounds like nothing.
        let sounds = playing == true && output != nil && output?.gain != 0
        if sounds, wasSilent { soundBegan = now }
        wasSilent = !sounds
        if sounds {
            lastSound = now
        } else if isOff {
            // At rest the same listening may last all day: each stretch of sound has its own tries.
            failures = 0
            saidWhyNot = nil
        }
        switch phase {
        case .off:
            guard sounds, output?.isHeadphones == false, now >= retryAfter, failures < Self.failuresAllowed else { return }
            guard reference.mayCapture else { return sayWhyNot(reference.whyNot) }
            turnOn(now)
        case .starting(let since):
            if now - since >= Self.startLimit { failed("took too long") }
        case .on:
            if now - (lastSound ?? now) >= Self.silenceLimit { return turnOff("silence") }
            guard sounds, reference.maybeRefused else { return zerosSince = nil }
            if zerosSince == nil { zerosSince = now }
            guard now - (zerosSince ?? now) >= Self.zerosLimit else { return }
            reference.refused()
            turnOff("only zeros")
            sayWhyNot(reference.whyNot)
        }
    }

    private func sayWhyNot(_ reason: String) {
        guard saidWhyNot != reason else { return }
        saidWhyNot = reason
        environment.log("music filter unavailable reason=\(reason)", .info)
    }

    private func turnOn(_ now: Double) {
        phase = .starting(since: now)
        zerosSince = nil
        reference.start { [weak self] event in
            guard let self else { return }
            queue.async { self.referenceSaid(event) }
        }
    }

    private func referenceSaid(_ event: SystemAudioReference.Event) {
        switch event {
        case .failed(let reason):
            guard !isOff else { return }
            failed(reason)
        case .audio:
            let now = environment.now()
            lastAudio = now
            if case .starting(let since) = phase {
                phase = .on(since: now)
                failures = 0
                tally = MusicFilterTally()
                environment.log("music filter on after \(Int((now - since) * 1000)) ms", .info)
                if let soundBegan, now - soundBegan < Self.shortestWord {
                    requestEvidence.nothingPlayedBefore()
                    windowEvidence.nothingPlayedBefore()
                }
                flagLock.withLock { filteringFlag = true }
                updateCompared()
            }
            owner?.pump()
        }
    }

    private func failed(_ reason: String) {
        failures += 1
        retryAfter = environment.now() + Self.retryDelay
        turnOff(reason, level: .warning)
    }

    private func turnOff(_ reason: String, level: LogLevel = .info) {
        guard !isOff else { return }
        let wasOn: Double?
        if case .on(let since) = phase { wasOn = since } else { wasOn = nil }
        flagLock.withLock { filteringFlag = false }
        phase = .off
        updateCompared()
        reference.stop()
        lastAudio = -.infinity
        // What was waiting for the reference goes on without it.
        for lane in lanes.values { lane.pump() }
        let numbers = wasOn.map { " for=\(String(format: "%.1f", environment.now() - $0)) s \(tally.summary)" } ?? ""
        environment.log("music filter off reason=\(reason)\(numbers)", level)
    }

    // MARK: - The canceller

    /// Whether the sound takes another way now than the one the canceller learned: the caller finishes what it has and
    /// calls ``enterRoom(voiceProcessing:)``. Nil with no output.
    func isAnotherRoom(voiceProcessing: Bool) -> Bool? {
        currentPath(voiceProcessing: voiceProcessing).map { $0 != path }
    }

    func enterRoom(voiceProcessing: Bool) {
        if path != nil { room.forget() }
        path = currentPath(voiceProcessing: voiceProcessing)
        room.mayBeLate = output?.mayBeLate == true
        gainChanges = []
        gain = output?.gain
    }

    private func currentPath(voiceProcessing: Bool) -> EchoPath? {
        output.map { EchoPath(output: $0.device, input: $0.input, voiceProcessing: voiceProcessing) }
    }

    /// The volume a block heard at `time` was under, asked in the order of the blocks.
    func volume(at time: Double) -> Float? {
        // Also what changed while nobody listened.
        if gainChanges.isEmpty { gain = output?.gain }
        while let next = gainChanges.first, next.time <= time { gain = gainChanges.removeFirst().gain }
        return gain
    }

    // MARK: - Tests

    /// Waits for what was asked so far.
    func settle() {
        for _ in 0..<2 {
            control.sync {}
            queue.sync {}
        }
    }
}

/// The numbers of one stretch with the filter on, for the log.
struct MusicFilterTally {
    var cleaned = 0
    /// Blocks whose reference did not come in time.
    var passed = 0
    var volumeChanges = 0
    var longestWait = 0.0
    /// Blocks heard twice, to clean from the start in a room not known yet.
    var rehearsed = 0
    /// Energy before and after, of the blocks without the person.
    var energyIn = 0.0
    var energyOut = 0.0
    var processing = 0.0
    var saidFirst = false

    /// Of music alone, in decibels; nil before there was any.
    var removed: Double? {
        energyIn > 0 ? 10 * log10(energyIn / max(energyOut, 1e-12)) : nil
    }

    var summary: String {
        let audio = Double(cleaned) * Double(EchoCanceller.blockSize) / EchoCanceller.sampleRate
        return "removed=\(removed.map { String(format: "%.1f dB", $0) } ?? "unknown") cleaned=\(cleaned) passed=\(passed) "
            + "rehearsed=\(rehearsed) "
            + "wait=\(Int(longestWait * 1000)) ms volume=\(volumeChanges) "
            + "cpu=\(audio > 0 ? String(format: "%.2f%%", processing / audio * 100) : "0%")"
    }
}
