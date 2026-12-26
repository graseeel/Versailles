import AVFoundation
import CoreAudio
import Foundation
import Testing
import VersaillesCore
@testable import VersaillesMac

/// A Core Audio that writes down what it was asked, and fails where the test says. No tap is made.
private final class FakeAudioSystem: Sendable {
    enum Step: String, CaseIterable { case tap, rate, aggregate, start }

    let calls = Locked<[String]>([])
    let failing = Locked<Step?>(nil)
    let device = Locked<AudioObjectID?>(1)
    let rate = Locked(48_000.0)
    let inboxes = Locked<[TapInbox]>([])
    private let made = Locked<AudioObjectID>(100)
    private let changed = Locked<(@Sendable () -> Void)?>(nil)

    var isWatched: Bool { changed.value != nil }
    /// What was made and not undone.
    var leftBehind: [String] {
        calls.value.reduce(into: []) { left, call in
            let parts = call.split(separator: " ").map(String.init)
            if parts[0] == "undo" { left.removeAll { $0 == parts[1] } } else { left.append(parts[0]) }
        }
    }

    private func reach(_ step: Step) throws {
        if failing.value == step { throw SystemAudioTap.Failure(step: step.rawValue, status: -66) }
    }

    var system: SystemAudioTap.System {
        .init(
            makeTap: {
                try self.reach(.tap)
                self.calls.update { $0.append("tap") }
                return (self.made.update { $0 += 1; return $0 }, "uid")
            },
            destroyTap: { _ in self.calls.update { $0.append("undo tap") } },
            sampleRate: { _ in try self.reach(.rate); return self.rate.value },
            makeAggregate: { _ in
                try self.reach(.aggregate)
                self.calls.update { $0.append("aggregate") }
                return self.made.update { $0 += 1; return $0 }
            },
            destroyAggregate: { _ in self.calls.update { $0.append("undo aggregate") } },
            start: { _, inbox in
                try self.reach(.start)
                self.calls.update { $0.append("audio") }
                self.inboxes.update { $0.append(inbox) }
                return { self.calls.update { $0.append("undo audio") } }
            },
            outputDevice: { self.device.value },
            watchOutput: { queue, changed in
                self.changed.value = { queue.async(execute: changed) }
                return { self.changed.value = nil }
            },
            interval: nil)
    }

    func outputChanges() {
        changed.value?()
        SystemAudioTap.queue.sync {}
    }
}

/// Gives the audio callback one block, as Core Audio does.
private func deliver(_ channels: [[Float]], interleaved: Bool = true, at seconds: Double, valid: Bool = true,
                     to inbox: TapInbox) {
    let frames = channels[0].count
    var buffers: [[Float]] = channels
    if interleaved { buffers = [(0..<frames).flatMap { frame in channels.map { $0[frame] } }] }
    let list = AudioBufferList.allocate(maximumBuffers: buffers.count)
    defer { free(list.unsafeMutablePointer) }
    let storage = buffers.map { samples in
        let copy = UnsafeMutableBufferPointer<Float>.allocate(capacity: samples.count)
        _ = copy.initialize(from: samples)
        return copy
    }
    defer { for each in storage { each.deallocate() } }
    for (index, each) in storage.enumerated() {
        list[index] = AudioBuffer(mNumberChannels: UInt32(interleaved ? channels.count : 1),
                                  mDataByteSize: UInt32(each.count * 4), mData: each.baseAddress)
    }
    var time = AudioTimeStamp()
    time.mHostTime = AVAudioTime.hostTime(forSeconds: seconds)
    time.mFlags = valid ? .hostTimeValid : []
    var out = AudioBufferList()
    _ = TapInbox.receive(0, &time, list.unsafePointer, &time, &out, &time, inbox.client)
}

private func samples(_ audio: AVAudioPCMBuffer, _ channel: Int) -> [Float] {
    Array(UnsafeBufferPointer(start: audio.floatChannelData![channel], count: Int(audio.frameLength)))
}

@Suite("Audio: the tap of the Mac's sound", .timeLimit(.minutes(5)))
struct SystemAudioTapTests {
    private let mac = FakeAudioSystem()
    private let stops = Locked<[String]>([])
    private let blocks = Locked<[(frames: Int, time: Double, rate: Double)]>([])

    private func open() async throws -> SystemAudioTap {
        try await SystemAudioTap.open(
            system: mac.system,
            onAudio: { audio, time in
                self.blocks.update { $0.append((Int(audio.frameLength), time, audio.format.sampleRate)) }
            },
            onStop: { reason in self.stops.update { $0.append(reason) } })
    }

    private func settle() { SystemAudioTap.queue.sync {} }

    // MARK: Opening and closing

    @Test func closingUndoesEverythingInTheReverseOrderAndOnce() async throws {
        let tap = try await open()
        #expect(mac.calls.value == ["tap", "aggregate", "audio"])
        #expect(mac.isWatched)
        tap.close()
        tap.close()
        settle()
        #expect(mac.calls.value == ["tap", "aggregate", "audio", "undo audio", "undo aggregate", "undo tap"])
        #expect(!mac.isWatched)
    }

    @Test(arguments: FakeAudioSystem.Step.allCases)
    private func anOpeningThatFailsHalfwayLeavesNothing(_ step: FakeAudioSystem.Step) async {
        mac.failing.value = step
        await #expect(throws: SystemAudioTap.Failure.self) { _ = try await open() }
        #expect(mac.leftBehind.isEmpty && !mac.isWatched)
    }

    @Test func givenUpWhileItOpensItIsClosedWhenItComes() async {
        let mayGoOn = Locked(false)
        let closed = Locked(0)
        let entered = Locked(false)
        let reference = SystemAudioReference(driver: .init(
            mayCapture: { true }, prepare: {},
            open: { onAudio, onStop in
                entered.value = true
                while !mayGoOn.value { try? await Task.sleep(for: .milliseconds(1)) }
                let tap = try await SystemAudioTap.open(system: self.mac.system, onAudio: SystemAudioReference.resampling(onAudio), onStop: onStop)
                return .init(givesZerosWhenRefused: true, close: { tap.close(); closed.update { $0 += 1 } })
            }))
        reference.start { _ in }
        await waitWhile { !entered.value }
        reference.stop()
        reference.stop()
        mayGoOn.value = true
        await waitWhile { closed.value == 0 }
        settle()
        #expect(mac.calls.value.contains("audio") && mac.leftBehind.isEmpty && closed.value == 1)
    }

    // MARK: Another output

    @Test func anotherDeviceMakesTheTapAgainAndTheAudioGoesOn() async throws {
        let tap = try await open()
        mac.outputChanges()
        #expect(mac.calls.value.count == 3, "the volume changed, not the device")
        mac.device.value = 2
        mac.rate.value = 44_100
        mac.outputChanges()
        #expect(Array(mac.calls.value.dropFirst(3))
            == ["undo audio", "undo aggregate", "undo tap", "tap", "aggregate", "audio"])
        deliver([[0.1, 0.2], [0.3, 0.4]], at: 7, to: mac.inboxes.value[1])
        SystemAudioTap.queue.sync { tap.read() }
        #expect(blocks.value.map(\.rate) == [44_100])
        tap.close()
        settle()
        #expect(mac.leftBehind.isEmpty && stops.value.isEmpty)
    }

    @Test func anotherRateOfTheSameDeviceIsFoundWithoutAnybodySaying() async throws {
        let tap = try await open()
        mac.rate.value = 96_000
        SystemAudioTap.queue.sync { for _ in 0..<100 { tap.read() } }
        #expect(mac.inboxes.value.map(\.sampleRate) == [48_000, 96_000])
        tap.close()
        settle()
        #expect(mac.leftBehind.isEmpty)
    }

    @Test func withNoOutputItWaitsForTheNextOne() async throws {
        let tap = try await open()
        mac.device.value = nil
        mac.outputChanges()
        #expect(mac.calls.value.count == 3 && stops.value.isEmpty)
        tap.close()
        settle()
        #expect(mac.leftBehind.isEmpty)
    }

    @Test func anotherDeviceThatDoesNotOpenEndsTheCaptureAndSaysSoOnce() async throws {
        let tap = try await open()
        mac.device.value = 2
        mac.failing.value = .aggregate
        mac.outputChanges()
        mac.outputChanges()
        #expect(stops.value == ["another output: aggregate -66"])
        #expect(mac.leftBehind.isEmpty && !mac.isWatched)
        tap.close()
        settle()
        #expect(mac.leftBehind.isEmpty)
    }

    // MARK: Out of the audio thread

    @Test func eachBlockKeepsItsSamplesAndItsMoment() throws {
        let inbox = try TapInbox(sampleRate: 48_000)
        #expect(inbox.next() == nil)
        deliver([[1, 2, 3], [4, 5, 6]], at: 10, to: inbox)
        deliver([[7, 8], [9, 10]], interleaved: false, at: 11, to: inbox)
        deliver([[11, 12]], at: 12, to: inbox)
        deliver([[13], [14]], at: 13, valid: false, to: inbox)
        let first = try #require(inbox.next())
        #expect(samples(first.audio, 0) == [1, 2, 3] && samples(first.audio, 1) == [4, 5, 6])
        #expect(abs(first.time - 10) < 1e-6)
        let second = try #require(inbox.next())
        #expect(samples(second.audio, 0) == [7, 8] && samples(second.audio, 1) == [9, 10])
        let third = try #require(inbox.next())
        #expect(samples(third.audio, 0) == [11, 12] && samples(third.audio, 1) == [11, 12], "one channel goes to both")
        #expect(abs(third.time - 12) < 1e-6)
        #expect(inbox.next() == nil, "a block with no moment is of no use")
    }

    @Test func withNobodyReadingItLosesTheNewAndGoesOnAfter() throws {
        let inbox = try TapInbox(sampleRate: 48_000)
        let block = [Float](repeating: 0.5, count: 1_024)
        for index in 0..<100 { deliver([block, block], at: Double(index), to: inbox) }
        var times: [Double] = []
        while let next = inbox.next() { times.append(next.time.rounded()) }
        #expect(times == (0..<64).map(Double.init), "what fits, whole")
        // The first one only learns that there is room.
        for index in 200..<203 { deliver([block, block], at: Double(index), to: inbox) }
        times = []
        while let next = inbox.next() { times.append(next.time.rounded()) }
        #expect(times == [201, 202])
    }

    @Test func twoThreadsLoseAndMixNothing() async throws {
        let inbox = try TapInbox(sampleRate: 48_000)
        let count = 20_000
        let taken = Locked(0)
        let writer = Thread {
            for index in 0..<count {
                // Never so far ahead that the inbox is full: this is about mixing, not about losing.
                while index - taken.value > 400 { usleep(100) }
                let value = Float(index)
                deliver([[Float](repeating: value, count: 64), [Float](repeating: -value, count: 64)],
                        at: Double(index + 1), to: inbox)
            }
            // A block written while the reader held the lock is only told of by the next one: the audio goes on.
            while taken.value < count {
                deliver([[]], at: 0, to: inbox)
                usleep(100)
            }
        }
        writer.start()
        var expected = 0
        while expected < count {
            guard let next = inbox.next() else { try await Task.sleep(for: .microseconds(100)); continue }
            let value = Float(expected)
            guard samples(next.audio, 0).allSatisfy({ $0 == value }), samples(next.audio, 1).allSatisfy({ $0 == -value }),
                  abs(next.time - Double(expected + 1)) < 1e-6 else {
                Issue.record("block \(expected): \(samples(next.audio, 0)[0]) at \(next.time)")
                return
            }
            expected += 1
            taken.value = expected
        }
    }
}

@Suite("Audio: which capture of the Mac's sound", .timeLimit(.minutes(5)))
struct SystemAudioChoiceTests {
    private let suite = "Versailles.SystemAudioChoiceTests." + UUID().uuidString
    private let opened = Locked<[String]>([])
    private let clock = Locked(1_000.0)

    private func permission(asked: Bool = false, isSupported: Bool = true) throws -> SystemAudioTapPermission {
        let defaults = try #require(UserDefaults(suiteName: suite))
        if asked { defaults.set(true, forKey: SystemAudioTapPermission.askedKey) }
        return SystemAudioTapPermission(defaults: defaults, isSupported: isSupported, now: { self.clock.value })
    }

    private func clean() { UserDefaults.standard.removePersistentDomain(forName: suite) }

    /// The real choice and the real rule of the tap, over captures that only say their name.
    private func driver(screen: Locked<Bool>, permission: SystemAudioTapPermission) -> SystemAudioReference.Driver {
        func named(_ name: String, _ driver: SystemAudioReference.Driver) -> SystemAudioReference.Driver {
            var driver = driver
            driver.open = { _, _ in self.opened.update { $0.append(name) }; return .init(close: {}) }
            return driver
        }
        return .choosing(
            screen: named("screen", .init(mayCapture: { screen.value }, prepare: { self.opened.update { $0.append("prepared") } },
                                          open: { _, _ in .init(close: {}) })),
            tap: named("tap", .tap(permission: permission)))
    }

    @Test(arguments: [
        (screen: true, asked: false, supported: true, opens: "screen"),
        (screen: true, asked: true, supported: true, opens: "screen"),
        (screen: false, asked: true, supported: true, opens: "tap"),
        (screen: false, asked: false, supported: true, opens: nil),
        (screen: false, asked: true, supported: false, opens: nil),
        (screen: true, asked: true, supported: false, opens: "screen"),
    ] as [(screen: Bool, asked: Bool, supported: Bool, opens: String?)])
    func screenRecordingFirstThenTheTapThatWasAskedFor(
        _ given: (screen: Bool, asked: Bool, supported: Bool, opens: String?)) async throws {
        defer { clean() }
        let permission = try permission(asked: given.asked, isSupported: given.supported)
        let driver = driver(screen: Locked(given.screen), permission: permission)
        #expect(driver.mayCapture() == (given.opens != nil))
        if driver.mayCapture() { _ = try await driver.open({ _, _ in }, { _ in }) }
        #expect(opened.value == (given.opens.map { [$0] } ?? []))
    }

    @Test func theChoiceIsMadeAgainAtEveryStart() async throws {
        defer { clean() }
        let screen = Locked(false)
        let driver = try driver(screen: screen, permission: permission(asked: true))
        _ = try await driver.open({ _, _ in }, { _ in })
        screen.value = true
        _ = try await driver.open({ _, _ in }, { _ in })
        #expect(opened.value == ["tap", "screen"])
    }

    @Test func withoutTheClickNothingOpensATap() async throws {
        defer { clean() }
        let permission = try permission()
        let reference = SystemAudioReference(driver: driver(screen: Locked(false), permission: permission))
        let events = Locked<[SystemAudioReference.Event]>([])
        reference.prepare()
        reference.start { event in events.update { $0.append(event) } }
        #expect(events.value == [.failed("no permission")])
        #expect(opened.value.isEmpty && !permission.wasAsked)
        // Not even called directly.
        await #expect(throws: VersaillesError.self) {
            _ = try await SystemAudioReference.Driver.tap(permission: permission).open({ _, _ in }, { _ in })
        }
    }

    @Test func theQuestionEndsWithTheFirstSoundOrWithTheTime() async throws {
        defer { clean() }
        let defaults = try #require(UserDefaults(suiteName: suite))
        let closed = Locked(0)
        for sample in [Float(0.1), 0] {
            let permission = SystemAudioTapPermission(defaults: defaults, isSupported: true, open: { onAudio, _ in
                onAudio(Self.audio(sample), 1)
                return .init(close: { closed.update { $0 += 1 } })
            })
            permission.refused()
            // With sound it does not wait at all: these checks would take longer than the test may.
            #expect(await permission.ask(checks: sample == 0 ? 3 : 1_000_000, every: .milliseconds(1)))
            #expect(permission.mayCapture, "a new question ends the rest")
        }
        #expect(closed.value == 2)
    }

    private static func audio(_ sample: Float) -> AVAudioPCMBuffer {
        let audio = AVAudioPCMBuffer(pcmFormat: AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 2)!, frameCapacity: 1)!
        audio.frameLength = 1
        audio.floatChannelData![0][0] = 0
        audio.floatChannelData![1][0] = sample
        return audio
    }

    /// Zeros may be a refusal until the tap gives sound. That it did is known for good while the app runs, and kept for the
    /// next time only as a reason not to give up on it: the person may have taken it back meanwhile.
    @Test func thatItGaveSoundIsKeptUntilThePersonIsAskedAgain() async throws {
        defer { clean() }
        let defaults = try #require(UserDefaults(suiteName: suite)), sample = Locked<Float>(0)
        defaults.set(true, forKey: SystemAudioTapPermission.askedKey)
        func theAppOpens() -> SystemAudioTapPermission {
            SystemAudioTapPermission(defaults: defaults, isSupported: true, open: { onAudio, _ in
                onAudio(Self.audio(sample.value), 1)
                return .init(givesZerosWhenRefused: true, close: {})
            })
        }
        func opens(_ permission: SystemAudioTapPermission) async throws -> [Bool] {
            let capture = try await permission.capture(onAudio: { _, _ in }, onStop: { _ in })
            return [capture.givesZerosWhenRefused, capture.gaveSoundBefore]
        }
        let first = theAppOpens()
        #expect(try await opens(first) == [true, false], "only zeros so far")
        #expect(try await opens(first) == [true, false])
        sample.value = 0.1
        _ = try await opens(first)
        sample.value = 0
        #expect(try await opens(first) == [false, true])
        let second = theAppOpens()
        #expect(try await opens(second) == [true, true])

        _ = await second.ask(checks: 1, every: .milliseconds(1))
        #expect(try await opens(second) == [true, false], "the answer may be another one")
        sample.value = 0.1
        _ = await second.ask(checks: 1, every: .milliseconds(1))
        sample.value = 0
        #expect(try await opens(second) == [false, true], "it was heard while the question was on the screen")
        #expect(try await opens(theAppOpens()) == [true, true])
    }

    @Test func refusedItRestsAndIsTriedAgainLater() throws {
        defer { clean() }
        let permission = try permission(asked: true)
        #expect(permission.mayCapture)
        permission.refused()
        #expect(!permission.mayCapture && permission.whyNot == "system audio not allowed")
        clock.value += SystemAudioTapPermission.rest + 1
        #expect(permission.mayCapture)
        #expect(try self.permission().wasAsked, "only the question is remembered, not the answer")
    }
}

@Suite("Audio: a tap that was not allowed", .timeLimit(.minutes(5)))
struct RefusedTapTests {
    private let mac = FakeMusicMac()
    private let suite = "Versailles.RefusedTapTests." + UUID().uuidString

    /// The filter over a tap that gives zeros, turned on, and its microphone.
    private func start() async throws -> (MusicFilter, MicrophoneLane) {
        let defaults = try #require(UserDefaults(suiteName: suite))
        defaults.set(true, forKey: SystemAudioTapPermission.askedKey)
        let permission = SystemAudioTapPermission(defaults: defaults, isSupported: true, now: { self.mac.time.value })
        mac.givesZeros.value = true
        var environment = mac.environment()
        environment.reference.mayCapture = { permission.mayCapture }
        environment.reference.whyNot = { permission.whyNot }
        environment.reference.refused = { permission.refused() }
        let filter = MusicFilter(environment: environment)
        let lane = filter.lane(for: .request, emit: { _, _ in })
        speak(lane, filter)
        await mac.startCapture(filter, at: mac.time.value - 0.02)
        #expect(filter.isFiltering)
        return (filter, lane)
    }

    private func speak(_ lane: MicrophoneLane, _ filter: MusicFilter) {
        lane.take(FakeMusicMac.heard(from: mac.time.value, frames: 1_360), level: 0.1, at: mac.time.value)
        filter.settle()
    }

    /// The capture goes on and the filter looks, once a second.
    private func pass(_ seconds: Int, _ filter: MusicFilter) {
        for _ in 0..<seconds {
            let begin = mac.time.value
            mac.advance(1, filter)
            mac.play(from: begin, seconds: 1, filter)
            filter.look()
            filter.settle()
        }
    }

    private func clean() { UserDefaults.standard.removePersistentDomain(forName: suite) }

    @Test func zerosWithSoundPlayingTurnItOffAndItIsNotTriedAtTheNextPhrase() async throws {
        defer { clean() }
        let (filter, lane) = try await start()
        pass(3, filter)
        #expect(filter.isFiltering, "a few seconds first")
        pass(3, filter)
        #expect(!filter.isFiltering && mac.closed.value == 1)
        #expect(mac.log.value.last == "music filter unavailable reason=system audio not allowed")

        lane.close()
        filter.settle()
        for _ in 0..<3 {
            let next = filter.lane(for: .request, emit: { _, _ in })
            speak(next, filter)
            pass(2, filter)
            next.close()
            pass(3, filter)
        }
        #expect(mac.opened.value == 1)

        mac.advance(SystemAudioTapPermission.rest, filter)
        mac.givesZeros.value = false
        speak(filter.lane(for: .request, emit: { _, _ in }), filter)
        await waitWhile { mac.opened.value == 1 }
    }

    @Test func zerosWithNothingPlayingAreSilence() async throws {
        defer { clean() }
        let (filter, _) = try await start()
        mac.playing.value = false
        pass(6, filter)
        #expect(!filter.isFiltering)
        #expect(mac.log.value.contains { $0.contains("off reason=silence") })
        #expect(!mac.log.value.contains { $0.contains("unavailable") })
        mac.playing.value = true
        filter.look()
        filter.settle()
        await waitWhile { mac.opened.value == 1 }
    }

    @Test func soundThatStopsStartsTheCountAgain() async throws {
        defer { clean() }
        let (filter, _) = try await start()
        for _ in 0..<4 {
            mac.playing.value = true
            pass(3, filter)
            mac.playing.value = false
            pass(1, filter)
        }
        #expect(filter.isFiltering)
    }

    /// The filter over the rule of the tap itself, turned on, and its microphone.
    private func start(_ permission: SystemAudioTapPermission) async -> (MusicFilter, MicrophoneLane) {
        var environment = mac.environment()
        environment.reference = .tap(permission: permission)
        let filter = MusicFilter(environment: environment)
        let lane = filter.lane(for: .request, emit: { _, _ in })
        speak(lane, filter)
        await mac.startCapture(filter, at: mac.time.value - 0.02)
        return (filter, lane)
    }

    private func theAppOpens() throws -> SystemAudioTapPermission {
        let defaults = try #require(UserDefaults(suiteName: suite))
        defaults.set(true, forKey: SystemAudioTapPermission.askedKey)
        return SystemAudioTapPermission(
            defaults: defaults, isSupported: true, now: { self.mac.time.value },
            open: { onAudio, onStop in
                // The permission still speaks in the buffers of the tap; the fake Mac now gives the filter's own pieces.
                try await self.mac.environment().reference.open({ audio, time in
                    onAudio(Self.buffer(audio), time)
                }, onStop)
            })
    }

    private static func buffer(_ audio: PlayedAudio) -> AVAudioPCMBuffer {
        let format = AVAudioFormat(standardFormatWithSampleRate: ReferenceRing.sampleRate, channels: 2)!
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(max(audio.frames, 1)))!
        buffer.frameLength = AVAudioFrameCount(audio.frames)
        for index in 0..<audio.frames {
            buffer.floatChannelData![0][index] = audio.left[index]
            buffer.floatChannelData![1][index] = audio.right[index]
        }
        return buffer
    }

    /// The microphone closes, and later the capture.
    private func end(_ filter: MusicFilter, _ lane: MicrophoneLane) {
        lane.close()
        filter.settle()
        mac.advance(MusicFilter.handoverLimit + 0.1, filter)
        filter.look()
        filter.settle()
        #expect(!filter.isFiltering)
    }

    /// An app that plays silence gives the zeros of a refusal. After the tap gave sound they are not taken for one, and in the
    /// same run of the app they are silence.
    @Test func zerosAreNoRefusalAfterItGaveSound() async throws {
        defer { clean() }
        let first = try theAppOpens()
        var (filter, lane) = await start(first)
        pass(1, filter)
        end(filter, lane)

        mac.givesZeros.value = true
        (filter, lane) = await start(first)
        pass(10, filter)
        #expect(filter.isFiltering && filter.hearsNothing != nil)
        end(filter, lane)

        let second = try theAppOpens()
        (filter, lane) = await start(second)
        pass(10, filter)
        #expect(filter.isFiltering && second.mayCapture, "a rest would lose the next video")
        #expect(filter.hearsNothing == nil, "it may have been taken back while the app was closed")
        end(filter, lane)
        #expect(!mac.log.value.contains { $0.contains("unavailable") })

        _ = await second.ask(checks: 1, every: .milliseconds(1))
        (filter, lane) = await start(second)
        pass(6, filter)
        #expect(!filter.isFiltering && !second.mayCapture)
        #expect(mac.log.value.last == "music filter unavailable reason=system audio not allowed")
        lane.close()
    }

    @Test func aCaptureThatGaveSoundOnceWasAllowed() async throws {
        defer { clean() }
        let (filter, _) = try await start()
        mac.givesZeros.value = false
        pass(1, filter)
        mac.givesZeros.value = true
        pass(10, filter)
        #expect(filter.isFiltering)
    }
}
