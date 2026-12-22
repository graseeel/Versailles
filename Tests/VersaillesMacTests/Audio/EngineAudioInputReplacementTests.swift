import Testing
@testable import VersaillesMac

/// The decisions around an engine that a start gave up on, without any engine: a real `AVAudioEngine` asks for the
/// microphone, which the test process does not have.
@Suite struct EngineAudioInputReplacementTests {
    /// The replacement of an engine dropped by a start with voice processing (`park`): the start that dropped it
    /// may still hold its slot, and nothing else is known.
    private func replacement(
        authorized: Bool = true, capturing: Bool = false, starting: Bool = true,
        kept: Bool? = nil, draining: Bool? = nil, wanted: Bool? = true
    ) -> String? {
        EngineAudioInput.reasonNotToBuild(
            voiceProcessing: true, waitsForStarts: false, authorized: authorized, capturing: capturing,
            starting: starting, kept: kept, draining: draining, wanted: wanted)
    }

    @Test func aDroppedEngineIsReplacedForTheNextStart() {
        #expect(replacement() == nil)
        #expect(replacement(starting: false) == nil)
        #expect(replacement(wanted: nil) == nil)
    }

    @Test func noReplacementWhileAReplyPlaysOnAMatchingEngine() {
        #expect(replacement(draining: true) == "the engine playing a reply will be kept")
        #expect(replacement(draining: false) == nil)
    }

    @Test func noReplacementWhenTheLatestStartAskedForTheOtherKind() {
        #expect(replacement(wanted: false) == "the latest start asked for voiceProcessing=false")
    }

    @Test func noReplacementWithoutThePermission() {
        #expect(replacement(authorized: false) == "no microphone permission")
    }

    @Test func noReplacementWhenOneIsKeptOrACaptureRuns() {
        #expect(replacement(kept: true) == "a matching engine is kept")
        #expect(replacement(kept: false) == nil)
        #expect(replacement(capturing: true) == "a capture is running")
    }

    @Test func prepareStillWaitsForAStartInFlight() {
        let reason = EngineAudioInput.reasonNotToBuild(
            voiceProcessing: true, waitsForStarts: true, authorized: true, capturing: false, starting: true,
            kept: nil, draining: nil, wanted: true)
        #expect(reason == "a start is in flight")
    }

    @Test func theErrorOfTwoFailedStartsCarriesBothStatuses() {
        #expect(EngineAudioInput.startFailureMessage("failed", status: -50, earlier: -10875)
            == "Audio engine failed to start: failed (OSStatus -10875, then -50)")
        #expect(EngineAudioInput.startFailureMessage("failed", status: -10875, earlier: nil)
            == "Audio engine failed to start: failed (OSStatus -10875)")
        #expect(EngineAudioInput.noInputFormatMessage(earlier: -10875)
            == "No audio input device available (after OSStatus -10875)")
        #expect(EngineAudioInput.noInputFormatMessage(earlier: nil) == "No audio input device available")
    }
}
