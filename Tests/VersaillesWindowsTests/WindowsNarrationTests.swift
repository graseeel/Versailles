import Foundation
import Testing
import VersaillesCore
import WinSDK
@testable import VersaillesWindows

@Suite("Windows narration")
struct WindowsNarrationTests {
    private struct Message: Equatable {
        let surface: WindowsNarration.Surface
        let text: String

        init(_ surface: WindowsNarration.Surface, _ text: String) {
            self.surface = surface
            self.text = text
        }
    }

    private final class Recorder: @unchecked Sendable {
        private let lock = NSLock()
        private var messages: [Message] = []

        func record(_ surface: WindowsNarration.Surface, _ text: String) {
            lock.withLock { messages.append(Message(surface, text)) }
        }

        func take() -> [Message] {
            lock.withLock { defer { messages = [] }; return messages }
        }
    }

    @Test func emptyAndRepeatedMessagesAreNotAnnounced() {
        let recorder = Recorder()
        let narration = WindowsNarration(announce: recorder.record)

        narration.show(nil, on: .pill)
        narration.show("   ", on: .pill)
        narration.show("Pensando", on: .pill)
        narration.show("Pensando", on: .pill)
        narration.show("Pensando", on: .pill)

        #expect(recorder.take() == [Message(.pill, "Pensando")])
    }

    @Test func aRealChangeIsAnnouncedOnceAndSurfacesAreIndependent() {
        let recorder = Recorder()
        let narration = WindowsNarration(announce: recorder.record)

        narration.show("Pensando", on: .pill)
        narration.show("Abrindo a Calculadora", on: .pill)
        narration.show("Pensando", on: .invocationBar)
        narration.show("Abrindo a Calculadora", on: .pill)

        #expect(recorder.take() == [
            Message(.pill, "Pensando"),
            Message(.pill, "Abrindo a Calculadora"),
            Message(.invocationBar, "Pensando"),
        ])
    }

    @Test func hidingTheSurfaceAllowsTheNextAppearanceToBeReadAgain() {
        let recorder = Recorder()
        let narration = WindowsNarration(announce: recorder.record)

        narration.show("Pronto", on: .pill)
        narration.hide(.pill)
        narration.show("Pronto", on: .pill)

        #expect(recorder.take() == [Message(.pill, "Pronto"), Message(.pill, "Pronto")])
    }

    @Test func theScreenReaderNeverRevealsWhatThePillHides() {
        let recorder = Recorder()
        let narration = WindowsNarration(announce: recorder.record)
        let secret = "Seg" + "redo99"

        narration.show("minha senha é \(secret)", on: .pill)
        let messages = recorder.take()

        #expect(messages.count == 1)
        #expect(!messages[0].text.contains(secret))
        #expect(messages[0].text.contains(PlainPassword.mask))
    }

    @Test func alreadyRedactedTextIsNotChangedAgain() {
        let recorder = Recorder()
        let narration = WindowsNarration(announce: recorder.record)
        let safe = "A senha é \(PlainPassword.mask)"

        narration.show(safe, on: .pill)

        #expect(recorder.take() == [Message(.pill, safe)])
    }
}

/// With the others that use the windows of the app, one at a time: there is only one of each.
extension WindowsPillTests {
    @Suite("Windows overlay narration") struct WindowsOverlayNarrationTests {
        private struct Message: Equatable {
            let surface: WindowsNarration.Surface
            let text: String
        }

        private final class Recorder: @unchecked Sendable {
            private let lock = NSLock()
            private var messages: [Message] = []

            func record(_ surface: WindowsNarration.Surface, _ text: String) {
                lock.withLock { messages.append(Message(surface: surface, text: text)) }
            }

            func take() -> [Message] {
                lock.withLock { defer { messages = [] }; return messages }
            }
        }

        private func host(_ recorder: Recorder) -> WindowsUIHost {
            WindowsUIHost(narration: WindowsNarration(announce: recorder.record))
        }

        @Test func stateDetailAndRepeatedStateAreAnnouncedOnce() {
            let recorder = Recorder(), host = host(recorder)
            defer { host.stop() }

            host.overlayShow(stateCode: 2, detail: "Analisando a tela")
            host.overlayShow(stateCode: 2, detail: "Analisando a tela")
            host.overlayShow(stateCode: 3, detail: nil)

            #expect(recorder.take() == [
                Message(surface: .pill, text: "Analisando a tela"),
                Message(surface: .pill, text: AgentState.acting.dobraTitle),
            ])
        }

        @Test func confirmationAndOnlyCompleteAnswersAreAnnounced() {
            let recorder = Recorder(), host = host(recorder)
            defer { host.stop() }

            host.overlayConfirm(requestID: "one", summary: "Apagar o arquivo", risk: "high", timeoutSeconds: 30)
            host.overlayConfirmHint("Confirme com o mouse ou pela voz")
            host.overlayAnswer("parte", isComplete: false)
            host.overlayAnswer("resposta completa", isComplete: true)
            host.overlayAnswer("mesma resposta", isComplete: true)
            host.overlayAnswer("mesma resposta", isComplete: true)

            #expect(recorder.take() == [
                Message(surface: .pill, text: "Apagar o arquivo"),
                Message(surface: .pill, text: "Confirme com o mouse ou pela voz"),
                Message(surface: .pill, text: "resposta completa"),
                Message(surface: .pill, text: "mesma resposta"),
            ])
        }

        @Test func notificationAndLiveWordsNeverLeakSecrets() {
            let recorder = Recorder(), host = host(recorder)
            defer { host.stop() }
            let secret = "Seg" + "redo99"

            host.overlayShow(stateCode: 7, detail: "minha senha é \(secret)")
            host.overlayLiveWords("outra senha \(secret)")
            host.overlayAnswer("minha senha é \(secret)", isComplete: true)

            let messages = recorder.take()
            #expect(!messages.isEmpty)
            #expect(!messages.map(\.text).joined().contains(secret))
            #expect(messages.allSatisfy { $0.text.contains(PlainPassword.mask) })
        }

        @Test func invocationStatusHasItsOwnSurfaceAndReset() {
            let recorder = Recorder(), host = host(recorder)
            defer { host.stop() }

            host.showInvocation(focusVoice: true)
            host.invocationSetStatus("Ouvindo")
            host.invocationSetStatus("Ouvindo")
            host.hideInvocation()
            host.showInvocation(focusVoice: true)
            host.invocationSetStatus("Ouvindo")

            #expect(recorder.take() == [
                Message(surface: .invocationBar, text: "Ouvindo"),
                Message(surface: .invocationBar, text: "Ouvindo"),
            ])
        }

        @Test func noticesAreAnnouncedOnlyWhenShownAndNeverTakeFocus() {
            let recorder = Recorder(), host = host(recorder)
            defer { host.stop() }
            let before = GetForegroundWindow()

            #expect(host.overlayNotice(title: "Versão nova", text: "Pronta para instalar"))
            #expect(GetForegroundWindow() == before)
            #expect(!host.overlayNotice(title: "Outro aviso", text: "Não aparece com a pílula ocupada"))
            host.overlayShow(stateCode: 0, detail: nil)
            host.overlayHide()

            #expect(recorder.take() == [
                Message(surface: .pill, text: "Versão nova. Pronta para instalar"),
            ])
        }
    }
}
