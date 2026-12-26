import AVFoundation
import Testing
@testable import VersaillesMac
import VersaillesCore
import VersaillesPlatform

/// 20/12/2026, Mac of the person: with "Reduzir ruído" on, the input node delivered 48 kHz with 9 channels.
/// Converting that to the recognizer's 16 kHz mono with the default channel map gives silence, so the
/// recognizer and the speech detector heard nothing while the level meter (raw input) moved.
@Suite("EngineAudioInput · conversion")
struct EngineAudioInputConversionTests {
    private static let voiceProcessingInput = AVAudioFormat(
        standardFormatWithSampleRate: 48_000,
        channelLayout: AVAudioChannelLayout(layoutTag: kAudioChannelLayoutTag_DiscreteInOrder | 9)!)
    private static let recognizer = PCMDataEncoder.avFormat(
        for: AudioFormat(sampleRate: 16_000, channelCount: 1, encoding: .pcmInt16))!

    @Test func theInputConverterTakesTheProcessedVoiceOnChannelZero() throws {
        let converter = try #require(EngineAudioInput.makeConverter(from: Self.voiceProcessingInput, to: Self.recognizer))
        #expect(converter.channelMap == [0])
        let out = Self.convert(with: converter)
        #expect(out.frameLength > 300)
        #expect(Self.peak(out) > 10_000)
    }

    /// 20/12/2026, second test on the Mac: the first buffer converted and every later one came out with 0 frames,
    /// because the input block ended the stream after each buffer. The converter lives for the whole stream.
    @Test func everyBufferOfTheStreamKeepsConverting() throws {
        let converter = try #require(EngineAudioInput.makeConverter(from: Self.voiceProcessingInput, to: Self.recognizer))
        var total: AVAudioFrameCount = 0
        for index in 0..<10 {
            var error: NSError?
            let out = try #require(EngineAudioInput.convert(Self.sine(), with: converter, error: &error))
            #expect(error == nil)
            if index > 0 {
                #expect(out.frameLength > 300, "buffer \(index)")
                #expect(Self.peak(out) > 10_000, "buffer \(index)")
            }
            total += out.frameLength
        }
        // 10 × 1024 frames at 48 kHz is 3413 at 16 kHz; the converter may keep a few back.
        #expect(total > 3_200)
    }

    /// The microphone that waits for the name converts all day: one buffer for all of it, and the same samples as from a new one.
    /// So does what the Mac plays, in two channels of floats.
    @Test(arguments: [recognizer, AVAudioFormat(standardFormatWithSampleRate: 16_000, channels: 2)!])
    func whatIsConvertedGoesIntoTheSameBufferEveryTime(target: AVAudioFormat) throws {
        let source = target.channelCount == 1 ? Self.voiceProcessingInput : AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 2)!
        let one = try #require(EngineAudioInput.makeConverter(from: source, to: target))
        let other = try #require(EngineAudioInput.makeConverter(from: source, to: target))
        let kept = ConverterOutput()
        var first: AVAudioPCMBuffer?
        for (index, frames) in [1024, 1024, 512, 1024, 256].enumerated() {
            let input = Self.sine(source)
            input.frameLength = AVAudioFrameCount(frames)
            var error: NSError?, otherError: NSError?
            let out = try #require(EngineAudioInput.convert(input, with: one, into: kept, error: &error))
            let new = try #require(EngineAudioInput.convert(input, with: other, error: &otherError))
            #expect(error == nil && otherError == nil && new.frameLength > 0, "buffer \(index)")
            #expect(Self.bytes(out) == Self.bytes(new), "buffer \(index)")
            #expect(first == nil || out === first, "buffer \(index)")
            first = out
        }
        // More than fits, or another format, takes another one.
        let larger = try #require(kept.buffer(of: target, for: 5_000))
        #expect(larger !== first && larger.frameCapacity >= 5_000)
        #expect(kept.buffer(of: source, for: 16)?.format == source)
    }

    private static func bytes(_ buffer: AVAudioPCMBuffer) -> [Data] {
        UnsafeMutableAudioBufferListPointer(buffer.mutableAudioBufferList).map { Data(bytes: $0.mData!, count: Int($0.mDataByteSize)) }
    }

    @Test func monoAndStereoInputsKeepTheirDefaultMapping() throws {
        let mono = try #require(AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 1))
        let stereo = try #require(AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 2))
        let fromMono = try #require(EngineAudioInput.makeConverter(from: mono, to: Self.recognizer))
        let fromStereo = try #require(EngineAudioInput.makeConverter(from: stereo, to: Self.recognizer))
        #expect(fromMono.channelMap.count == 1)
        #expect(fromStereo.channelMap == AVAudioConverter(from: stereo, to: Self.recognizer)?.channelMap)
        #expect(EngineAudioInput.makeConverter(from: Self.recognizer, to: Self.recognizer) == nil)
    }

    /// 1024 frames: a 0.5 sine on channel 0 (where voice processing puts the voice), zeros elsewhere.
    private static func sine(_ format: AVAudioFormat = voiceProcessingInput) -> AVAudioPCMBuffer {
        let input = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 1024)!
        input.frameLength = 1024
        let channels = input.floatChannelData!
        for frame in 0..<1024 {
            channels[0][frame] = 0.5 * sin(Float(frame) * 0.1)
            for channel in 1..<Int(format.channelCount) { channels[channel][frame] = 0 }
        }
        return input
    }

    private static func convert(with converter: AVAudioConverter) -> AVAudioPCMBuffer {
        let input = sine()
        let output = AVAudioPCMBuffer(pcmFormat: recognizer, frameCapacity: 400)!
        let box = ConverterInputBox(input)
        var error: NSError?
        converter.convert(to: output, error: &error) { _, status in
            if let buffer = box.take() {
                status.pointee = .haveData
                return buffer
            }
            status.pointee = .noDataNow
            return nil
        }
        return output
    }

    private static func peak(_ buffer: AVAudioPCMBuffer) -> Int16 {
        guard let samples = buffer.int16ChannelData else { return 0 }
        return (0..<Int(buffer.frameLength)).map { abs(samples[0][$0]) }.max() ?? 0
    }
}
