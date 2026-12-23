import AppKit
import CoreGraphics
import Foundation
import SwiftUI
import Testing
import VersaillesCore
@testable import VersaillesMac
import VersaillesPlatform
import VersaillesRuntime
import VersaillesTestSupport

@Suite
struct DobraTests {
    @Test func allStatesHaveDistinctLabelsAndRoomForControls() {
        #expect(Set(AgentState.allCases.map(\.dobraTitle)).count == 7)
        #expect(AgentState.allCases.map(\.pillWidth) == [162, 230, 190, 168, 360, 220, 232])
    }

    @Test func notchUsesTheGapBetweenAuxiliaryAreas() {
        let layout = DobraLayout(screen: CGRect(x: -1440, y: 80, width: 1440, height: 900),
                                 topInset: 32, menuHeight: 24,
                                 left: CGRect(x: -1440, y: 948, width: 600, height: 32),
                                 right: CGRect(x: -640, y: 948, width: 640, height: 32))
        #expect(layout.anchor == CGPoint(x: -740, y: 948))
        #expect(layout.panelFrame(width: 400, height: 148).maxY == 948)
        #expect(layout.panelFrame(width: 400, height: 148).midX == -740)
    }

    @Test func flatScreenUsesTheCenterBelowMenu() {
        let layout = DobraLayout(screen: CGRect(x: 60, y: 0, width: 1920, height: 1080),
                                 topInset: 0, menuHeight: 24, left: nil, right: nil)
        #expect(layout.anchor == CGPoint(x: 1020, y: 1056))
    }

    @Test func evenTheCornersOfTheInteractiveWindowStayInsideTheCapsule() {
        let layout = DobraLayout(screen: CGRect(x: 0, y: 0, width: 1280, height: 800),
                                 topInset: 0, menuHeight: 24, left: nil, right: nil)
        for width in [168.0, 232, 360] {
            let controls = layout.controlsFrame(pillWidth: width, controlsWidth: width - 68, centerY: 64)
            let center = CGPoint(x: layout.anchor.x + width / 2 - 28, y: layout.anchor.y - 64)
            #expect(hypot(controls.maxX - center.x, controls.maxY - center.y) < 28)
            #expect(controls.minX > layout.anchor.x - width / 2 + 28)
            #expect(controls.midY == center.y)
        }
    }

    @Test func globalPointsFlipAroundThePrimaryDisplay() {
        let global = Rect(x: -412.5, y: -220, width: 80, height: 40)
        #expect(DobraLayout.convert(global, primaryTop: 900) == CGRect(x: -412.5, y: 1080, width: 80, height: 40))
        #expect(DobraLayout.convert(Rect(x: 0, y: 50, width: 40, height: 0), primaryTop: 900) == nil)
        #expect(DobraLayout.convert(Rect(x: .infinity, y: 0, width: 3, height: 2), primaryTop: 900) == nil)
    }

    @Test func dropStretchesThenSeparatesFromTheEdge() {
        let neck = GlassDrop.outline(center: CGPoint(x: 90, y: 30), radius: 28, neck: 35)
        let free = GlassDrop.outline(center: CGPoint(x: 90, y: 64), radius: 28, neck: 0)
        #expect(neck.boundingRect.minY == 0)
        #expect(free.boundingRect.minY >= 36)
        #expect(abs(free.boundingRect.width - 56) < 0.1)
        #expect(abs(free.boundingRect.midX - 90) < 0.1)
    }

    @Test func openingAndRetractionMeetAtTheSameDrop() {
        let open = DobraMotion(start: 0, fromWidth: 56, toWidth: 230, opening: true, closing: false, reduced: false)
        let close = DobraMotion(start: 0, fromWidth: 230, toWidth: 56, opening: false, closing: true, reduced: false)
        #expect(open.frame(at: 0.30).opacity == 0)
        #expect(open.frame(at: 0.42).width == 56)
        #expect(abs(open.frame(at: 0.60).width - 191.13) < 0.01)
        #expect(open.frame(at: 1).width == 230)
        #expect(open.frame(at: 1).dropTime == nil)
        #expect(close.frame(at: 0.4).dropTime != nil)
        #expect(close.frame(at: 0.66).opacity == 0)
    }

    @Test func interruptionDuringPullKeepsTheNeckContinuous() throws {
        let opening = DobraMotion.transition(from: nil, at: 0, width: 230, closing: false, reduced: false)
        let updated = DobraMotion.transition(from: opening, at: 0.15, width: 190, closing: false, reduced: false)
        let closing = DobraMotion.transition(from: updated, at: 0.22, width: 190, closing: true, reduced: false)
        let before = try #require(updated.frame(at: 0.22).dropTime)
        let after = try #require(closing.frame(at: 0.22).dropTime)
        #expect(abs(before - 0.22) < 0.001)
        #expect(abs(before - after) < 0.001)
        #expect(closing.frame(at: 0.4).dropTime == 0)
        #expect(closing.frame(at: 0.4).opacity == 0)
    }

    @Test func reducedMotionOnlyFades() {
        let open = DobraMotion(start: 0, fromWidth: 56, toWidth: 190, opening: true, closing: false, reduced: true)
        #expect(open.frame(at: 0.08).dropTime == nil)
        #expect(open.frame(at: 0.08).opacity == 0.5)
        #expect(open.frame(at: 0).width == open.frame(at: 0.16).width)
        #expect(VoiceMeter.height(bar: 2, level: 0.1, time: 0, reduced: true)
                == VoiceMeter.height(bar: 2, level: 1, time: 1, reduced: true))
    }

    @Test func rmsFromFakeAudioDrivesTheSevenBars() async throws {
        let format = AudioFormat(sampleRate: 16000, channelCount: 1, encoding: .pcmInt16)
        let input = FakeAudioInput(chunks: [AudioChunk(format: format, data: Data([0, 64]), hostTimeNanos: 0)])
        var samples = input.level.makeAsyncIterator()
        let chunks = try await input.start(AudioInputConfiguration(voiceProcessing: false))
        for try await _ in chunks {}
        let sample = await samples.next()
        let level = VoiceMeter.normalized(try #require(sample))
        #expect(level == 0.5)
        for index in 0..<7 {
            let silent = VoiceMeter.height(bar: index, level: 0, time: 1, reduced: false)
            let active = VoiceMeter.height(bar: index, level: level, time: 1, reduced: false)
            #expect(silent < active && active <= 28)
        }
        #expect(VoiceMeter.normalized(.nan) == 0)
        #expect(VoiceMeter.normalized(-1) == 0)
        #expect(VoiceMeter.normalized(2) == 1)
    }
}

@Suite @MainActor
struct DobraConfirmationTests {
    /// `expiresAt` runs on the real clock, and a stalled machine can take longer than a few seconds to present.
    private static let neverDuringATest: Double = 86_400

    private func request(after seconds: Double = 10) -> ConfirmationRequest {
        ConfirmationRequest(id: UUID(), summary: "Simular envio?", risk: .medium,
                            step: ActionStep(id: UUID(), action: .wait(milliseconds: 1), origin: .user),
                            expiresAt: Date().addingTimeInterval(seconds))
    }

    @Test func acceptsOnlyOnce() async {
        let gate = ConfirmationGate()
        let approved = await gate.ask(request(after: Self.neverDuringATest)) { token in
            gate.answer(true, token: token)
            gate.answer(false, token: token)
        }
        #expect(approved)
        #expect(gate.token == nil)
    }

    @Test func rejectsExpiredEmptyAndBlockedRequestsWithoutPresenting() async {
        let gate = ConfirmationGate()
        var blocked = request()
        blocked.risk = .blocked
        var empty = request()
        empty.summary = "  "
        for invalid in [request(after: -1), blocked, empty] {
            let accepted = await gate.ask(invalid) { _ in Issue.record("Unexpected presentation") }
            #expect(!accepted)
        }
    }

    @Test func expiresWithoutAnAnswer() async {
        let gate = ConfirmationGate()
        let accepted = await gate.ask(request(after: 0.05)) { _ in }
        #expect(!accepted)
        #expect(gate.token == nil)
    }

    @Test func cancellationAndDismissalBothDeny() async {
        for cancelTask in [true, false] {
            let gate = ConfirmationGate()
            let (ready, signal) = AsyncStream<Void>.makeStream()
            let prompt = request(after: Self.neverDuringATest)
            let task = Task {
                let approved = await gate.ask(prompt) { _ in signal.yield(()) }
                signal.finish()  // a request that was never presented fails the test instead of hanging it
                return approved
            }
            for await _ in ready { break }
            if cancelTask { task.cancel() } else { gate.cancel() }
            #expect(await task.value == false)
            #expect(gate.token == nil)
        }
    }

    @Test func staleAnswerDoesNotApproveAReusedRequest() async throws {
        let gate = ConfirmationGate()
        let prompt = request(after: Self.neverDuringATest)
        let (ready, signal) = AsyncStream<UUID>.makeStream()
        let first = Task {
            let approved = await gate.ask(prompt) { signal.yield($0) }
            signal.finish()  // a request that was never presented fails the test instead of hanging it
            return approved
        }
        var tokens = ready.makeAsyncIterator()
        let stale = try #require(await tokens.next())
        let second = await gate.ask(prompt) { token in
            gate.answer(true, token: stale)
            gate.answer(false, token: token)
        }
        #expect(await first.value == false)
        #expect(!second)
    }
}

@Suite struct DobraInputTests {
    private let app: Int64 = 100
    private let hardware = Int64(CGEventSourceStateID.hidSystemState.rawValue)
    private let agentTag: Int64 = 0x5645_5253_0000_0001

    /// The rule alone: no event is made, so it runs where the window server does not answer.
    @Test @MainActor func requiresUntaggedHIDFromOutsideTheApp() {
        for state in [CGEventSourceStateID.hidSystemState, .combinedSessionState, .privateState] {
            let state = Int64(state.rawValue)
            func accepts(from process: Int64, tag: Int64 = 0) -> Bool {
                ConfirmationClick.isUserInput(sourceState: state, sourceProcess: process, userData: tag, appProcess: app)
            }
            #expect(!accepts(from: app))
            #expect(accepts(from: 0) == (state == hardware))
            #expect(!accepts(from: 0, tag: agentTag))
        }
    }

    /// That what is read from an event is what the rule gets. Makes real events, which asks the window server: CI
    /// skips it by name. Never posts one.
    @Test @MainActor func confirmationClickReadsARealEvent() throws {
        func click(_ state: CGEventSourceStateID) throws -> CGEvent {
            let source = try #require(CGEventSource(stateID: state))
            let event = try #require(CGEvent(mouseEventSource: source, mouseType: .leftMouseUp,
                                             mouseCursorPosition: .zero, mouseButton: .left))
            event.setIntegerValueField(.eventSourceUnixProcessID, value: 0)
            return event
        }
        #expect(!ConfirmationClick.isUserInput(try click(.combinedSessionState)))
        let event = try click(.hidSystemState)
        #expect(ConfirmationClick.isUserInput(event))
        event.setIntegerValueField(.eventSourceUnixProcessID, value: Int64(getpid()))
        #expect(!ConfirmationClick.isUserInput(event))
        event.setIntegerValueField(.eventSourceUnixProcessID, value: 0)
        event.setIntegerValueField(.eventSourceUserData, value: agentTag)
        #expect(!ConfirmationClick.isUserInput(event))
    }
}

@Suite("Dobra confirmation prompt visibility")
@MainActor
struct DobraConfirmationPromptVisibilityTests {
    private func renderPill(
        theme: PillTheme,
        controlsInstalled: Bool,
        summary: String = "Permissão"
    ) throws -> NSBitmapImageRep {
        let signals = PillSignals()
        signals.settled = true
        signals.confirmationControlsInstalled = controlsInstalled
        let motion = DobraMotion(start: 0, fromWidth: 363, toWidth: 363,
                                 opening: false, closing: false, reduced: true)
        let view = DobraPill(state: .awaitingConfirmation, detail: nil,
                             controls: .confirmation(summary), motion: motion, signals: signals)
            .environment(\.pillThemeOverride, theme)
            .environment(\.pillReduceTransparencyOverride, true)
            .environment(\.colorScheme, theme == .light ? .light : .dark)
            .frame(width: 460, height: 148)
        let host = NSHostingView(rootView: view)
        host.frame = CGRect(x: 0, y: 0, width: 460, height: 148)
        host.appearance = NSAppearance(named: theme == .light ? .aqua : .darkAqua)
        host.layoutSubtreeIfNeeded()
        let rep = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: rep)
        return rep
    }

    /// Compares the prompt text band (`x = 58 ..< width - 220`) between the pre-handoff pill
    /// (`confirmationControlsInstalled == false`) and the post-handoff pill (`true`).
    @Test(arguments: PillTheme.allCases)
    func confirmationPillDrawsPromptBeforeControlsInstallAndHandsOffCleanly(theme: PillTheme) throws {
        let withFallbackText = try renderPill(theme: theme, controlsInstalled: false)
        let afterHandoff = try renderPill(theme: theme, controlsInstalled: true)

        // Pill is horizontally centered in 460 pt with width 363 pt -> left edge at x = 48.5.
        // Summary text begins at pillLeft + 58 (~107) and spans width - 278 (~85 pt -> x = 107...190).
        // Pill top is at y = 36 (in top-down coordinates), height 56 -> text band y = 46...82.
        var differingPixels = 0
        let scale = withFallbackText.pixelsWide / 460
        let minX = 108 * scale
        let maxX = 185 * scale
        let minY = 48 * scale
        let maxY = 80 * scale
        for y in minY..<maxY {
            for x in minX..<maxX {
                let c1 = withFallbackText.colorAt(x: x, y: y)?.usingColorSpace(.sRGB)
                let c2 = afterHandoff.colorAt(x: x, y: y)?.usingColorSpace(.sRGB)
                if let c1, let c2 {
                    let delta = abs(c1.redComponent - c2.redComponent)
                        + abs(c1.greenComponent - c2.greenComponent)
                        + abs(c1.blueComponent - c2.blueComponent)
                    if delta > 0.15 { differingPixels += 1 }
                }
            }
        }
        // Before handoff, the prompt glyphs produce clear contrast pixels against the empty band.
        #expect(differingPixels > 40 * scale * scale,
                "Expected visible prompt glyphs in \(theme), got \(differingPixels) differing pixels")
    }
}
