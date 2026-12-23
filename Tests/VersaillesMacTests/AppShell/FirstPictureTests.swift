import AppKit
import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
import VersaillesTestSupport
@testable import VersaillesMac
@testable import VersaillesRuntime

/// The second question of macOS about the screen comes on the page of the permissions, not over the final test.
@Suite("First picture of the screen", .timeLimit(.minutes(1))) @MainActor
struct FirstPictureTests {
    private actor Pictures {
        private(set) var taken = 0
        private var waiting: [CheckedContinuation<Void, Never>] = []
        /// As macOS does: no answer until the person clicks.
        func take() async { taken += 1; await withCheckedContinuation { waiting.append($0) } }
        func answer() { waiting.forEach { $0.resume() }; waiting = [] }
    }

    private func setup(screen: PermissionStatus) async throws -> (SpokenTestTests.Setup, Pictures) {
        let setup = try SpokenTestTests.Setup(), pictures = Pictures()
        setup.permissions.set(screen, for: .screenRecording)
        setup.model.firstPicture = { await pictures.take() }
        await setup.model.load()
        return (setup, pictures)
    }

    private func settle() async { for _ in 0..<30 { try? await Task.sleep(for: .milliseconds(2)) } }

    @Test func onceOnThePageAndNobodyWaitsForTheAnswer() async throws {
        let (setup, pictures) = try await setup(screen: .granted), model = setup.model
        defer { setup.clean() }
        model.permissionsPageChanged(shown: false)
        try await model.next()
        #expect(model.state.currentStep == .permissions)
        await settle()
        #expect(await pictures.taken == 0, "not before the page is on screen")
        model.permissionsPageChanged(shown: true)
        await waitWhile(every: .milliseconds(2)) { await pictures.taken == 0 }
        // The question is still open: the page goes on, and coming back asks nothing.
        await model.refreshPermissions()
        #expect(!model.busy && model.canContinue)
        try await model.next()
        #expect(model.state.currentStep == .voice)
        model.permissionsPageChanged(shown: false)
        try await model.back()
        model.permissionsPageChanged(shown: true)
        await settle()
        #expect(await pictures.taken == 1)
        await pictures.answer()
    }

    @Test func withoutThePermissionNothingIsTakenUntilItIsGiven() async throws {
        let (setup, pictures) = try await setup(screen: .denied), model = setup.model
        defer { setup.clean() }
        try await model.next()
        model.permissionsPageChanged(shown: true)
        await settle()
        #expect(await pictures.taken == 0)
        setup.permissions.set(.granted, for: .screenRecording)
        await model.refreshPermissions()
        await waitWhile(every: .milliseconds(2)) { await pictures.taken == 0 }
        await pictures.answer()
    }

    /// Closed on that page, the window takes it down at once, and its `onChange` never says that it went.
    @Test func aClosedWindowShowsNoPage() async throws {
        let (setup, pictures) = try await setup(screen: .denied), model = setup.model
        defer { setup.clean() }
        try await model.next()
        let shell = ShellWindow(model: model, onboarding: true)
        model.permissionsPageChanged(shown: true)
        shell.windowWillClose(Notification(name: NSWindow.willCloseNotification))
        setup.permissions.set(.granted, for: .screenRecording)
        await model.refreshPermissions()
        #expect(model.state.permissionStatuses[.screenRecording] == .granted)
        await settle()
        #expect(await pictures.taken == 0)
        await pictures.answer()
    }

    @Test func onlyInTheSetup() async throws {
        let (setup, pictures) = try await setup(screen: .granted), model = setup.model
        defer { setup.clean() }
        try await setup.reachTest()
        model.permissionsPageChanged(shown: true)
        await settle()
        #expect(await pictures.taken == 0)
    }

    @Test func theLineIsBesideTheItemOnlyThen() throws {
        func item(_ permission: Permission, _ status: PermissionStatus) -> PermissionItemState {
            PermissionItemState(permission: permission, status: status, title: "", reason: "", panelName: "",
                                openSettingsLabel: "", isRequired: false)
        }
        let screen = item(.screenRecording, .granted)
        #expect(PermissionHelp.question(for: screen, onboarding: true, preferredLanguages: ["pt-BR"])
            == "Se o macOS perguntar mais uma vez sobre a tela, clique em Permitir.")
        #expect(PermissionHelp.question(for: screen, onboarding: true, preferredLanguages: ["en-US"])
            == "If macOS asks once more about the screen, click Allow.")
        #expect(PermissionHelp.question(for: screen, onboarding: false) == nil)
        #expect(PermissionHelp.question(for: item(.screenRecording, .denied), onboarding: true) == nil)
        #expect(PermissionHelp.question(for: item(.microphone, .granted), onboarding: true) == nil)
    }
}
