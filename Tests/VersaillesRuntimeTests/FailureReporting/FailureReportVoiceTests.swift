import Foundation
import Testing
@testable import VersaillesRuntime

@Suite("Failure report: the listening")
struct FailureReportVoiceTests {
    private func package(_ voice: FailureReportVoice?) -> FailureReportPackage {
        FailureReportPackage(
            createdAt: Date(timeIntervalSince1970: 0),
            environment: FailureReportEnvironment(appVersion: "1", systemName: "macOS", systemVersion: "27", localeIdentifier: "pt_BR",
                                                  macModel: nil),
            errors: [], comment: nil, logAttachment: nil, voice: voice)
    }

    @Test func thePreviewShowsNumbersAndKindsOnly() throws {
        let preview = try package(FailureReportVoice(
            appleModel: .ready, recognizerFailures: 3, noise: 0.00123, minimum: 0.0037, loudestVoice: .nan, microphone: .bluetooth,
            sampleRate: 24_000, channels: 1)).preview()
        for line in ["\"appleModel\" : \"ready\"", "\"recognizerFailures\" : 3", "\"noise\" : 0.0012", "\"minimum\" : 0.0037",
                     "\"microphone\" : \"bluetooth\"", "\"sampleRate\" : 24000", "\"channels\" : 1"] {
            #expect(preview.contains(line), "\(line)")
        }
        #expect(!preview.contains("loudestVoice"), "a level that is no number is left out")
    }

    @Test func withoutItTheReportIsAsItWas() throws {
        #expect(try !package(nil).preview().contains("voice"))
    }

    @Test func windowsOmitsAppleModelCleanly() throws {
        let preview = try package(FailureReportVoice(
            recognizerFailures: 1, noise: 0.002, microphone: .usb, sampleRate: 16_000, channels: 1
        )).preview()
        #expect(!preview.contains("appleModel"))
        #expect(preview.contains("\"recognizerFailures\" : 1"))
        #expect(preview.contains("\"microphone\" : \"usb\""))
    }
}
