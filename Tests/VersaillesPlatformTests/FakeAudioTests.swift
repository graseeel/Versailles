import Foundation
import Testing
@testable import VersaillesPlatform
import VersaillesCore
import VersaillesTestSupport

@Test func fakeAudioInputReadsPCMWAVFixtureAndStreamsChunks() async throws {
    let input = try FakeAudioInput(wavFileAt: fixtureURL("silence-16k-pcm16.wav"))
    let config = AudioInputConfiguration(format: nil, voiceProcessing: true)
    let stream = try await input.start(config)

    var chunks: [AudioChunk] = []
    for try await chunk in stream {
        chunks.append(chunk)
    }

    #expect(chunks.count == 1)
    #expect(chunks.first?.format == AudioFormat(sampleRate: 16_000, channelCount: 1, encoding: .pcmInt16))
    #expect(chunks.first?.data.count == 640)
    #expect(input.recordedConfigurations() == [config])
    await input.stop()
    #expect(input.stopCount() == 1)
}


@Test func fakeAudioInputPublishesRMSLevelsWhileStreaming() async throws {
    let input = try FakeAudioInput(wavFileAt: fixtureURL("silence-16k-pcm16.wav"))
    var levels = input.level.makeAsyncIterator()
    let stream = try await input.start(AudioInputConfiguration(format: nil, voiceProcessing: false))

    for try await _ in stream {}

    #expect(await levels.next() == 0)
}

@Test func fakeAudioOutputConsumesAndRecordsPlayback() async throws {
    let format = AudioFormat(sampleRate: 16_000, channelCount: 1, encoding: .pcmInt16)
    let chunk = AudioChunk(format: format, data: Data([1, 0]), hostTimeNanos: 1)
    let stream = AsyncThrowingStream<AudioChunk, Error> { continuation in
        continuation.yield(chunk)
        continuation.finish()
    }
    let output = FakeAudioOutput()

    try await output.play(stream)

    #expect(output.playedChunks() == [chunk])
    #expect(output.playCount() == 1)
    #expect(await output.isPlaying == false)
    await output.stop()
    #expect(output.stopCount() == 1)
}



private actor PlaybackCompletion {
    private(set) var finished = false
    func markFinished() { finished = true }
}

@Test(.timeLimit(.minutes(5)))
func fakeAudioOutputStopCancelsPlaybackWaitingOnUpstream() async throws {
    let output = FakeAudioOutput()
    let (stream, continuation) = AsyncThrowingStream<AudioChunk, Error>.makeStream()
    _ = continuation
    let completion = PlaybackCompletion()
    let playback = Task {
        do {
            try await output.play(stream)
        } catch {
            // The important contract is that playback returns after stop; cancellation is expected.
        }
        await completion.markFinished()
    }

    // Waits for the events themselves, not for a guessed time: playback has begun, and after `stop` it has
    // ended. A playback that never ends is cut by the time limit and fails there.
    while !(await output.isPlaying) { await Task.yield() }
    #expect(await output.isPlaying)
    await output.stop()
    while !(await completion.finished) { await Task.yield() }

    let finished = await completion.finished
    playback.cancel()
    #expect(finished)
    #expect(output.stopCount() == 1)
    #expect(await output.isPlaying == false)
}

private func fixtureURL(_ name: String) -> URL {
    var url = URL(fileURLWithPath: String(describing: #filePath))
    while url.lastPathComponent != "Tests" && url.pathComponents.count > 1 {
        url.deleteLastPathComponent()
    }
    return url.appendingPathComponent("Fixtures").appendingPathComponent(name)
}

@Test func fakeAudioOutputStopWhileIdleDoesNotCancelNextPlayback() async throws {
    let format = AudioFormat(sampleRate: 16_000, channelCount: 1, encoding: .pcmInt16)
    let chunk = AudioChunk(format: format, data: Data([1, 0]), hostTimeNanos: 1)
    let (stream, continuation) = AsyncThrowingStream<AudioChunk, Error>.makeStream()
    continuation.yield(chunk)
    continuation.finish()
    let output = FakeAudioOutput()

    await output.stop()
    try await output.play(stream)

    #expect(output.playedChunks() == [chunk])
}
