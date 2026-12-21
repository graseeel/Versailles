import AVFoundation
import Foundation
import Testing
@testable import VersaillesMac
import VersaillesCore
import VersaillesPlatform

// The reply through the microphone's engine (#29), as far as it can be checked without audio hardware:
// the route that joins the app's input and output, and the rule that a reply never shares an engine
// unless a capture with voice processing is running. Playing through a running voice-processing
// engine needs the real microphone.

private func deniedInput() -> EngineAudioInput {
    EngineAudioInput(permissionProbe: EngineAudioInput.PermissionProbe(
        authorizationStatus: { .denied },
        requestAccess: { handler in handler(false) }
    ))
}

@Suite("EngineAudio · reply through the capture engine (#29)")
struct EngineAudioSharedPlaybackTests {
    @Test func theRouteKeepsTheLatestInputWithoutRetainingIt() {
        let route = VoiceProcessingRoute()
        #expect(route.input == nil)
        let first = deniedInput()
        let second = deniedInput()
        route.register(first)
        route.register(second)
        #expect(route.input === second)
        var transient: EngineAudioInput? = deniedInput()
        route.register(transient!)
        #expect(route.input === transient)
        transient = nil
        #expect(route.input == nil, "the route must not keep an input alive")
        _ = first
    }

    @Test func noCaptureMeansNoSharedEngine() async {
        let input = deniedInput()
        #expect(await input.beginSharedPlayback() == nil, "with the microphone closed the reply keeps its own engine")
    }

    @Test func aFailedOrStoppedCaptureNeverLendsItsEngine() async {
        let input = deniedInput()
        await #expect(throws: VersaillesError.permissionDenied(.microphone)) {
            _ = try await input.start(AudioInputConfiguration(format: nil, voiceProcessing: true))
        }
        #expect(await input.beginSharedPlayback() == nil)
        await input.stop()
        #expect(await input.beginSharedPlayback() == nil)
    }

    @Test func anOutputWithoutACaptureStopsWithoutTouchingAnEngine() async {
        // Nothing is playing and no input is registered: stop is a no-op and reports not playing.
        let output = EngineAudioOutput(route: VoiceProcessingRoute())
        await output.stop()
        #expect(await output.isPlaying == false)
    }

    @Test func invalidationRunsTheHandlerOnceEvenWhenSetLate() throws {
        let format = try #require(AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 1))
        let engine = AVAudioEngine()
        let playback = EngineAudioInput.SharedPlayback(
            engine: engine, player: AVAudioPlayerNode(), format: format,
            prepared: EngineAudioInput.PreparedEngine(engine: engine, voiceProcessing: true))
        final class Counter: @unchecked Sendable {
            private let lock = NSLock()
            private var value = 0
            func increment() { lock.lock(); value += 1; lock.unlock() }
            var count: Int { lock.lock(); defer { lock.unlock() }; return value }
        }
        let early = Counter()
        playback.whenInvalidated { early.increment() }
        playback.invalidate()
        playback.invalidate()
        #expect(early.count == 1)
        #expect(playback.isInvalidated)
        let late = Counter()
        playback.whenInvalidated { late.increment() }
        #expect(late.count == 1, "a reply that attaches its handler after the engine went away still ends")
    }
}
