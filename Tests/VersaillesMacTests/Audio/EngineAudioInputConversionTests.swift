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

    @Test func theDefaultChannelMapTurnsNineChannelsIntoSilence() throws {
        let converter = try #require(AVAudioConverter(from: Self.voiceProcessingInput, to: Self.recognizer))
        #expect(converter.channelMap == [-1])
        #expect(Self.peak(Self.convert(with: converter)) == 0, "the cause: the voice never reached the recognizer")
    }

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
    private static func sine() -> AVAudioPCMBuffer {
        let input = AVAudioPCMBuffer(pcmFormat: voiceProcessingInput, frameCapacity: 1024)!
        input.frameLength = 1024
        let channels = input.floatChannelData!
        for frame in 0..<1024 {
            channels[0][frame] = 0.5 * sin(Float(frame) * 0.1)
            for channel in 1..<9 { channels[channel][frame] = 0 }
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
