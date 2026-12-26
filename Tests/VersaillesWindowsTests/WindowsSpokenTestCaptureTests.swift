import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
import VersaillesProviders
import VersaillesRuntime
import VersaillesTestSupport
@testable import VersaillesWindows

@Suite struct WindowsSpokenTestCaptureTests {
    @Test func preparingDoesNotOpenAndCancelStopsTheOnlyCapture() async throws {
        let bench = try await CaptureBench()
        defer { bench.end() }
        await bench.assembly.prepareVoiceForListening()
        #expect(bench.input.recordedConfigurations().isEmpty)
        #expect(bench.input.stopCount() == 0)

        let problem = await bench.assembly.beginSpokenTestListening(onWords: { _ in })
        #expect(problem == nil)
        #expect(bench.input.recordedConfigurations().count == 1)
        #expect(bench.input.stopCount() == 0)
        await bench.assembly.cancelSpokenTestListening()
        #expect(bench.input.stopCount() == 1)
    }

    @Test func finishingAlsoStopsTheOnlyCapture() async throws {
        let bench = try await CaptureBench()
        defer { bench.end() }
        await bench.assembly.prepareVoiceForListening()
        let problem = await bench.assembly.beginSpokenTestListening(onWords: { _ in })
        #expect(problem == nil)
        _ = await bench.assembly.finishSpokenTestListening()
        #expect(bench.input.recordedConfigurations().count == 1)
        #expect(bench.input.stopCount() == 1)
    }

    @Test(.timeLimit(.minutes(1))) func leavingWhileTheCaptureIsOpeningAlsoStopsTheDevice() async throws {
        let bench = try await CaptureBench()
        defer { bench.end() }
        await bench.assembly.prepareVoiceForListening()

        let opening = Task { await bench.assembly.beginSpokenTestListening(onWords: { _ in }) }
        // The session is built on the way to the device, which takes as long as the computer takes: leaving before the device
        // was asked for is another case.
        while bench.input.recordedConfigurations().isEmpty { try await Task.sleep(for: .milliseconds(10)) }
        #expect(bench.input.recordedConfigurations().count == 1)
        await bench.assembly.cancelSpokenTestListening()
        _ = await opening.value
        #expect(bench.input.stopCount() == 1)
    }
}

private struct CaptureBench {
    let input = FakeAudioInput(staysOpen: true)
    let recognizer = FakeSpeechToText()
    let assembly: WindowsSessionAssembly
    private let folder: URL

    init() async throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("spoken-capture-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        assembly = WindowsSessionAssembly(
            secrets: InMemorySecretStore(),
            configurationStore: ConfigurationStore(fileURL: folder.appendingPathComponent("providers.json")),
            microphone: input, voicesFolder: folderWithNoVoices()
        )
        var hooks = WindowsSessionAssembly.TestHooks()
        hooks.recognizer = recognizer
        assembly.use(hooks)
    }

    func end() {
        Task { await assembly.stop() }
        try? FileManager.default.removeItem(at: folder)
    }
}
