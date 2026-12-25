import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
import VersaillesProviders
import VersaillesRuntime
import VersaillesTestSupport
@testable import VersaillesWindows

private final class WakeTestState: @unchecked Sendable {
    let lock = NSLock()
    var snapshot = WindowsWakeTestSnapshot(canTest: true)
    var testing = false
    var accepted: String?
    var retried = 0

    func retry() { lock.withLock { retried += 1 } }
    var retries: Int { lock.withLock { retried } }
    func read() -> WindowsWakeTestSnapshot { lock.withLock { snapshot } }
    func setTesting(_ value: Bool) {
        lock.withLock {
            testing = value
            snapshot.isTesting = value
        }
    }
    func setSnapshot(_ value: WindowsWakeTestSnapshot) { lock.withLock { snapshot = value } }
    func accept(_ form: String) { lock.withLock { accepted = form } }
    var acceptedForm: String? { lock.withLock { accepted } }
    var isTesting: Bool { lock.withLock { testing } }
}

@Suite struct WindowsWakeTestTests {
    private func makePage(_ bench: Bench, _ state: WakeTestState) -> WindowsSettings {
        WindowsSettings(store: bench.store, secrets: bench.secrets, voice: bench.voice, outside: {
            var outside = WindowsSettings.Outside(test: {
                ProviderConnectionReport(providerID: $0.id, isSuccess: true, messagePtBR: "Funciona")
            })
            outside.wakeTest = { state.read() }
            outside.setWakeTesting = { state.setTesting($0) }
            outside.acceptWakeTestForm = { state.accept($0) }
            outside.retryWake = { state.retry() }
            return outside
        }(), settings: bench.suite, languages: ["pt-BR"])
    }

    @Test func voiceTestButtonStartsAndStopsWithoutExecutingARequest() async throws {
        let bench = try Bench(saved: [.quebraGalho()])
        defer { bench.end() }
        let state = WakeTestState(), page = makePage(bench, state)
        await page.show(welcome: false)
        await page.take("wake.test\t")
        #expect(state.isTesting)
        #expect(await page.lines.contains(.button("wake.test", "Encerrar")))
        await page.take("wake.test\t")
        #expect(!state.isTesting)
        #expect(await page.lines.contains(.button("wake.test", "Testar")))
    }

    @Test func recognizedWordsAndLowVoiceAdviceComeFromTheCommonRule() async throws {
        let bench = try Bench(saved: [.quebraGalho()])
        defer { bench.end() }
        let state = WakeTestState(), page = makePage(bench, state)
        let settings = WakeSettings(isEnabled: true, phrases: ["Versailles"], preferredLanguages: ["pt-BR"])
        var test = WakeVoiceTest()
        test.hear(.words("Versailles, que horas são?"), minimum: 0.1, settings: settings, isCommonWord: { _ in false })
        #expect(test.name == .recognized)
        state.setSnapshot(WindowsWakeTestSnapshot(isTesting: true, canTest: true, test: test))
        await page.show(welcome: false)
        #expect(await page.lines.contains(.row("Nome", "Reconheci a chamada")))
        #expect(await page.lines.contains(.row("Palavras", "Versailles, que horas são?")))

        var faint = WakeVoiceTest()
        faint.hear(.voice(level: 0.01), minimum: 0.2, settings: settings, isCommonWord: { _ in false })
        faint.patienceEnded()
        #expect(faint.isTooLow)
        state.setSnapshot(WindowsWakeTestSnapshot(isTesting: true, canTest: true, test: faint))
        await page.show(welcome: false)
        #expect(await page.lines.contains(.status(.bad, WakeSettingsText.voiceTooLow(preferredLanguages: ["pt-BR"], on: .windows))))
        #expect(await page.lines.contains(.button("wake.test.sound", "Abrir Som", .link)))
    }

    @Test func aMissedNameCanBeAcceptedAsAnotherPhrase() async throws {
        let bench = try Bench(saved: [.quebraGalho()])
        defer { bench.end() }
        let state = WakeTestState(), page = makePage(bench, state)
        let settings = WakeSettings(isEnabled: true, phrases: ["Versailles"], preferredLanguages: ["pt-BR"])
        var test = WakeVoiceTest()
        test.hear(.words("Versurras"), minimum: nil, settings: settings, isCommonWord: { _ in false })
        test.hear(.quiet, minimum: nil, settings: settings, isCommonWord: { _ in false })
        test.hear(.words("Versurras"), minimum: nil, settings: settings, isCommonWord: { _ in false })
        test.hear(.quiet, minimum: nil, settings: settings, isCommonWord: { _ in false })
        #expect(test.formToAccept == "Versurras")
        state.setSnapshot(WindowsWakeTestSnapshot(isTesting: true, canTest: true, test: test))
        await page.show(welcome: false)
        #expect(await page.lines.contains(.button("wake.test.accept:Versurras", "Contar como Versurras")))
        await page.take("wake.test.accept:Versurras\t")
        #expect(state.acceptedForm == "Versurras")
    }

    /// As on the Mac, the page says what keeps the name from being heard, also when it changes by itself, and a model that did
    /// not come can be asked for again.
    @Test(.timeLimit(.minutes(1))) func whatKeepsTheNameFromBeingHeardIsSaidAndTriedAgain() async throws {
        let bench = try Bench(saved: [.quebraGalho()])
        defer { bench.end() }
        let state = WakeTestState(), page = makePage(bench, state)
        await page.show(welcome: false)
        await page.take("wake.enabled\t1")
        state.setSnapshot(WindowsWakeTestSnapshot(downloadProblem: .offline))
        let problem = WakeSettingsText.downloadProblem(.offline, preferredLanguages: ["pt-BR"], on: .windows)
        while await !page.lines.contains(.status(.bad, problem)), !Task.isCancelled { try await Task.sleep(for: .milliseconds(20)) }
        #expect(await page.lines.contains(.button("wake.retry", "Tentar de novo")))
        await page.take("wake.retry\t")
        #expect(state.retries == 1)

        state.setSnapshot(WindowsWakeTestSnapshot(downloadProgress: 0.5))
        while await !page.lines.contains(.progress(50)), !Task.isCancelled { try await Task.sleep(for: .milliseconds(20)) }
        // The window draws a bar only right under the words of its row.
        let downloading = WakeSettingsText.downloading(0.5, preferredLanguages: ["pt-BR"], on: .windows)
        let lines = await page.lines
        let bar = try #require(lines.firstIndex(of: .progress(50)))
        #expect(lines[bar - 1] == .row(downloading))
        #expect(await !page.lines.contains(.button("wake.retry", "Tentar de novo")))

        state.setSnapshot(WindowsWakeTestSnapshot(unavailability: .microphonePermission))
        let why = WakeSettingsText.unavailable(.microphonePermission, preferredLanguages: ["pt-BR"], on: .windows)
        while await !page.lines.contains(.status(.bad, why)), !Task.isCancelled { try await Task.sleep(for: .milliseconds(20)) }
        await page.take("wake.enabled\t0")
        #expect(await !page.lines.contains(.status(.bad, why)))
        await page.take("window.closed\t")
    }
}
