import AppKit
import SwiftUI
import Testing
import VersaillesCore
import VersaillesPlatform
import VersaillesProviders
import VersaillesRuntime
import VersaillesTestSupport
@testable import VersaillesMac

@Suite("ProviderReorder")
@MainActor
struct ProviderReorderTests {
    @MainActor
    private struct Harness {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("provider-reorder-\(UUID().uuidString)")
        let suite = "Versailles.ProviderReorderTests." + UUID().uuidString
        let store: ConfigurationStore
        let progress: OnboardingStateStore
        let shortcut = GlobalShortcut {}
        let model: ShellModel

        init() throws {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            store = ConfigurationStore(fileURL: directory.appendingPathComponent("providers.json"))
            progress = OnboardingStateStore(fileURL: directory.appendingPathComponent("onboarding.json"))
            let permissions = FakePermissionsProvider(
                statuses: Dictionary(uniqueKeysWithValues: OnboardingFlow.minimumRequiredPermissions.map { ($0, .granted) })
            )
            let hardware = FakeHardwareProfile(
                hardwareInfo: HardwareInfo(
                    chip: "Test", architecture: "arm64", physicalMemoryBytes: 8 << 30,
                    hasNeuralEngine: true, osName: "macOS",
                    osVersion: OSVersion(major: 27, minor: 2, patch: 0)
                )
            )
            let defaults = try #require(UserDefaults(suiteName: suite))
            model = ShellModel(
                permissions: permissions,
                hardware: hardware,
                secrets: InMemorySecretStore(),
                transport: MockHTTPTransport(),
                factories: PlatformProviderFactories(
                    makeJev: { entry, _, _ in FakeDecisionProvider(id: entry.id) },
                    makeAppleSpeech: { entry in FakeSpeechToText(id: entry.id) }
                ),
                shortcut: shortcut,
                store: store,
                progress: progress,
                defaults: defaults,
                runDemo: { _ in .succeeded },
                onMute: { _ in }
            )
        }

        func reachProvidersWithQuebraGalho() async throws -> ProviderID {
            await model.load()
            try await model.next()
            try await model.next()
            try await model.choose(.appleSpeech)
            try await model.next()
            let qg = try model.newProvider(.quebraGalho, title: "QuebraGalho", address: "", name: "mistral-5-nano")
            try await model.save(qg, key: Secret(UUID().uuidString))
            try await model.moveProvider(qg.id, to: 3)
            return qg.id
        }

        func clean() {
            shortcut.unregister()
            try? FileManager.default.removeItem(at: directory)
            UserDefaults.standard.removePersistentDomain(forName: suite)
        }
    }

    @Test func clampedTranslationTracksOneToOneInsideBoundsAndRubberBandsAtEdges() {
        let pitch = ProviderReorderMath.rowPitch
        // Source index 3 in a 5-row list: exact range [-3*pitch, +1*pitch]
        #expect(ProviderReorderMath.clampedTranslation(0, sourceIndex: 3, count: 5) == 0)
        #expect(ProviderReorderMath.clampedTranslation(-120, sourceIndex: 3, count: 5) == -120)
        #expect(ProviderReorderMath.clampedTranslation(-3 * pitch, sourceIndex: 3, count: 5) == -3 * pitch)
        #expect(ProviderReorderMath.clampedTranslation(pitch, sourceIndex: 3, count: 5) == pitch)

        // Past top edge: soft asymptotic rubber-band strictly within maxOvershoot
        let topOver = ProviderReorderMath.clampedTranslation(-3 * pitch - 150, sourceIndex: 3, count: 5)
        #expect(topOver < -3 * pitch)
        #expect(topOver > -3 * pitch - ProviderReorderMath.maxOvershoot)

        // Past bottom edge: soft asymptotic rubber-band strictly within maxOvershoot
        let bottomOver = ProviderReorderMath.clampedTranslation(pitch + 200, sourceIndex: 3, count: 5)
        #expect(bottomOver > pitch)
        #expect(bottomOver < pitch + ProviderReorderMath.maxOvershoot)
    }

    @Test func targetIndexHysteresisPreventsBoundaryJitterAndHandlesFastJumps() {
        let pitch = ProviderReorderMath.rowPitch
        // Dragging up from index 3: crossing 0.50 alone does not flip until past 0.50 + hysteresis
        var target = 3
        target = ProviderReorderMath.targetIndex(from: target, sourceIndex: 3, translationY: -0.52 * pitch, count: 5)
        #expect(target == 3)

        // Crossing 0.60 flips cleanly to 2
        target = ProviderReorderMath.targetIndex(from: target, sourceIndex: 3, translationY: -0.60 * pitch, count: 5)
        #expect(target == 2)

        // Trembling back slightly to -0.50 stays at 2 (zero flicker!)
        target = ProviderReorderMath.targetIndex(from: target, sourceIndex: 3, translationY: -0.50 * pitch, count: 5)
        #expect(target == 2)

        // Fast jump straight to top in one frame crosses 2 -> 1 -> 0 immediately
        target = ProviderReorderMath.targetIndex(from: target, sourceIndex: 3, translationY: -2.80 * pitch, count: 5)
        #expect(target == 0)

        // Fast jump all the way to bottom crosses 0 -> 4
        target = ProviderReorderMath.targetIndex(from: target, sourceIndex: 3, translationY: 1.0 * pitch, count: 5)
        #expect(target == 4)
    }

    @Test func settledOffsetsMatchPostCommitRowCoordinatesWithZeroJump() {
        let pitch = ProviderReorderMath.rowPitch
        let count = 5
        for source in 0..<count {
            for target in 0..<count {
                // Visual Y of each row while settled (before snapshot swap)
                var beforeY: [Int: CGFloat] = [:]
                for row in 0..<count {
                    let offset = row == source
                        ? ProviderReorderMath.settledOffset(sourceIndex: source, targetIndex: target)
                        : ProviderReorderMath.siblingOffset(rowIndex: row, sourceIndex: source, targetIndex: target)
                    beforeY[row] = CGFloat(row) * pitch + offset
                }
                // Visual Y of each row after committing order (all offsets reset to 0)
                for row in 0..<count {
                    let committedSlot = ProviderReorderMath.visualIndex(
                        rowIndex: row,
                        sourceIndex: source,
                        targetIndex: target
                    )
                    let afterY = CGFloat(committedSlot) * pitch
                    #expect(beforeY[row] == afterY,
                            "Discontinuity moving \(source) -> \(target) for row \(row)")
                }
            }
        }
    }

    @Test func dragReorderTracksSmoothlySettlesWithoutJumpAndPersistsWithoutBusyFlicker() async throws {
        let harness = try Harness()
        defer { harness.clean() }
        let qgID = try await harness.reachProvidersWithQuebraGalho()

        let section = try #require(harness.model.providerSections.first { $0.group == .text })
        let initialIDs = section.entries.map(\.provider.id)
        #expect(initialIDs[3] == qgID)

        let coordinator = ProviderReorderCoordinator()
        let pitch = ProviderReorderMath.rowPitch

        // Monotonic upward drag from slot 3 to slot 0: offset must stay monotonic with zero reversals
        var lastOffset: CGFloat = 0
        for step in 1...12 {
            let dy = -CGFloat(step) * (3 * pitch / 12)
            coordinator.updateDrag(providerID: qgID, in: section, translationY: dy, reducedMotion: false)
            let applied = coordinator.offsetY(for: qgID, at: 3)
            #expect(abs(applied - dy) < 0.001)
            #expect(applied <= lastOffset)
            lastOffset = applied
        }

        // Verify sibling rows opened space downward by +pitch and QuebraGalho targets slot 0
        #expect(coordinator.session?.phase == .dragging)
        #expect(coordinator.session?.targetIndex == 0)
        #expect(coordinator.liftProgress(for: qgID) == 1)
        for row in 0..<3 {
            let siblingID = initialIDs[row]
            #expect(coordinator.offsetY(for: siblingID, at: row) == pitch)
            #expect(coordinator.visualIndex(for: siblingID, at: row) == row + 1)
        }
        #expect(coordinator.visualIndex(for: qgID, at: 3) == 0)
        // Displayed order stays stable on snapshotOrder during drag
        #expect(coordinator.displayedEntries(for: section).map(\.provider.id) == initialIDs)

        // End drag: enters settling smoothly without toggling model.busy
        coordinator.endDrag(providerID: qgID, model: harness.model, reducedMotion: true)
        #expect(harness.model.busy == false)

        // Wait for settle + persistence to complete
        for _ in 0..<100 where coordinator.session != nil {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(coordinator.session == nil)
        #expect(harness.model.busy == false)

        // Model and persisted ConfigurationStore both reflect QuebraGalho as Primary (index 0)
        let updatedSection = try #require(harness.model.providerSections.first { $0.group == .text })
        #expect(updatedSection.entries.first?.provider.id == qgID)
        let reloaded = try harness.store.load().groupedForUI().first { $0.group == .text }
        #expect(reloaded?.entries.first?.provider.id == qgID)
    }

    @Test func cancelledDragRestoresOriginalOrderAndIgnoresStaleGenerationAfterDrop() async throws {
        let harness = try Harness()
        defer { harness.clean() }
        let qgID = try await harness.reachProvidersWithQuebraGalho()

        let section = try #require(harness.model.providerSections.first { $0.group == .text })
        let initialIDs = section.entries.map(\.provider.id)
        let coordinator = ProviderReorderCoordinator()

        // Start drag and cancel before endDrag
        coordinator.updateDrag(providerID: qgID, in: section, translationY: -2 * ProviderReorderMath.rowPitch, reducedMotion: true)
        let gen = coordinator.generation
        #expect(coordinator.session?.targetIndex == 1)

        coordinator.cancelIfStillDragging(generation: gen, reducedMotion: true)
        for _ in 0..<50 where coordinator.session != nil {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(coordinator.session == nil)
        #expect(harness.model.providerSections.first { $0.group == .text }?.entries.map(\.provider.id) == initialIDs)

        // Start a second drag, drop it cleanly, and confirm a stale cancellation from @GestureState is a no-op
        coordinator.updateDrag(providerID: qgID, in: section, translationY: -3 * ProviderReorderMath.rowPitch, reducedMotion: true)
        let staleGen = coordinator.generation
        coordinator.endDrag(providerID: qgID, model: harness.model, reducedMotion: true)
        coordinator.cancelIfStillDragging(generation: staleGen, reducedMotion: true)

        for _ in 0..<100 where coordinator.session != nil {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(harness.model.providerSections.first { $0.group == .text }?.entries.first?.provider.id == qgID)
    }

    @Test func accessibleMoveReordersUpDownAndClampsAtBounds() async throws {
        let harness = try Harness()
        defer { harness.clean() }
        let qgID = try await harness.reachProvidersWithQuebraGalho()

        let section = try #require(harness.model.providerSections.first { $0.group == .text })
        let count = section.entries.count
        let coordinator = ProviderReorderCoordinator()

        // Move QuebraGalho up one slot (3 -> 2)
        coordinator.moveAccessible(
            providerID: qgID,
            name: "QuebraGalho",
            from: 3,
            distance: -1,
            count: count,
            model: harness.model,
            reducedMotion: true
        )
        for _ in 0..<100 {
            let current = harness.model.providerSections.first { $0.group == .text }?.entries
            if current?[2].provider.id == qgID { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(harness.model.providerSections.first { $0.group == .text }?.entries[2].provider.id == qgID)
        #expect(harness.model.busy == false)

        // Move QuebraGalho down one slot (2 -> 3)
        coordinator.moveAccessible(
            providerID: qgID,
            name: "QuebraGalho",
            from: 2,
            distance: 1,
            count: count,
            model: harness.model,
            reducedMotion: true
        )
        for _ in 0..<100 {
            let current = harness.model.providerSections.first { $0.group == .text }?.entries
            if current?[3].provider.id == qgID { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(harness.model.providerSections.first { $0.group == .text }?.entries[3].provider.id == qgID)

        // Clamping past top boundary is a safe no-op
        let firstID = try #require(harness.model.providerSections.first { $0.group == .text }?.entries.first?.provider.id)
        coordinator.moveAccessible(
            providerID: firstID,
            name: "Anthropic",
            from: 0,
            distance: -1,
            count: count,
            model: harness.model,
            reducedMotion: true
        )
        try await Task.sleep(for: .milliseconds(25))
        #expect(harness.model.providerSections.first { $0.group == .text }?.entries.first?.provider.id == firstID)
    }

    @Test func providerListRendersOffscreenInIdleAndMidDragAcrossLightAndDarkSchemes() async throws {
        let harness = try Harness()
        defer { harness.clean() }
        let qgID = try await harness.reachProvidersWithQuebraGalho()

        let section = try #require(harness.model.providerSections.first { $0.group == .text })
        let selection = ProviderSelection()
        selection.group = .text

        for scheme in [ColorScheme.light, .dark] {
            let coordinator = ProviderReorderCoordinator()
            coordinator.updateDrag(
                providerID: qgID,
                in: section,
                translationY: -2 * ProviderReorderMath.rowPitch,
                reducedMotion: false
            )
            let view = VStack(alignment: .leading, spacing: 10) {
                ProviderList(model: harness.model, selection: selection, onboarding: true, reorder: coordinator)
            }
            .frame(width: 480)
            .padding(16)
            .environment(\.colorScheme, scheme)

            let renderer = ImageRenderer(content: view)
            renderer.scale = 1
            let image = try #require(renderer.cgImage)
            #expect(image.width >= 480)
            #expect(image.height > 300)
        }
    }
}
