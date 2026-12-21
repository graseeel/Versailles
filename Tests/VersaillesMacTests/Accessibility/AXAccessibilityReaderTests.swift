import ApplicationServices
import Foundation
import Testing
@testable import VersaillesMac
import VersaillesCore
import VersaillesPlatform

private let axReaderInAqua: Bool = {
    let manager = Process()
    let output = Pipe()
    manager.executableURL = URL(fileURLWithPath: "/bin/launchctl")
    manager.arguments = ["managername"]
    manager.standardOutput = output
    do { try manager.run() } catch { return false }
    manager.waitUntilExit()
    let name = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
    return manager.terminationStatus == 0 && name.trimmingCharacters(in: .whitespacesAndNewlines) == "Aqua"
}()

@Test(
    .tags(.requiresTCC),
    .enabled(if: AXIsProcessTrusted(), "Accessibility control permission is required")
)
func accessibilityReaderSnapshotsFrontmostApplicationWithStructuralInvariants() async throws {
    let reader = AXAccessibilityReader()
    guard let app = try await reader.frontmostApplication() else {
        Issue.record("No frontmost application was available")
        return
    }

    let snapshot = try await reader.snapshot(AccessibilityQuery(
        app: app,
        maxElements: 80,
        maxDepth: 32,
        interactiveOnly: false,
        includeOffscreen: false
    ))

    #expect(snapshot.app.pid == app.pid)
    #expect(snapshot.elements.count <= 80)
    #expect(snapshot.elements.allSatisfy { $0.frame != nil })
    let ids = Set(snapshot.elements.map(\.id))
    #expect(ids.count == snapshot.elements.count)
    #expect(snapshot.elements.allSatisfy { element in
        element.parent == nil || ids.contains(element.parent ?? element.id)
    })
    #expect(reader.snapshotPerformance().sampleCount == 1)
    #expect(reader.snapshotPerformance().lastMilliseconds != nil)
}

@Test(
    .tags(.requiresTCC),
    .enabled(if: AXIsProcessTrusted(), "Accessibility control permission is required")
)
func accessibilityReaderRecordsSnapshotLatencyMeasurements() async throws {
    let reader = AXAccessibilityReader()
    guard let app = try await reader.frontmostApplication() else {
        Issue.record("No frontmost application was available")
        return
    }
    let query = AccessibilityQuery(
        app: app,
        maxElements: 50,
        maxDepth: 32,
        interactiveOnly: true,
        includeOffscreen: false
    )

    for _ in 0..<10 {
        _ = try await reader.snapshot(query)
    }
    let performance = reader.snapshotPerformance()
    #expect(performance.sampleCount == 10)
    let p50 = try #require(performance.p50Milliseconds)
    #expect(performance.p95Milliseconds != nil)
    #expect(p50 <= 225)

    let payload: [String: Any] = [
        "sampleCount": performance.sampleCount,
        "p50Milliseconds": performance.p50Milliseconds ?? -1,
        "p95Milliseconds": performance.p95Milliseconds ?? -1,
        "lastMilliseconds": performance.lastMilliseconds ?? -1,
        "lastScannedNodeCount": performance.lastScannedNodeCount,
        "lastEmittedElementCount": performance.lastEmittedElementCount,
        "lastTruncated": performance.lastTruncated,
        "configuredSnapshotTimeBudgetMilliseconds": 150,
        "configuredAXMessagingTimeoutSeconds": 0.08,
        "assertedP50UpperBoundMilliseconds": 225,
    ]
    let directory = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("versailles-data/lenotre", isDirectory: true)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let data = try JSONSerialization.data(withJSONObject: payload, options: [.prettyPrinted, .sortedKeys])
    try data.write(to: directory.appendingPathComponent("ax-snapshot-performance.json"))
}

@Test(
    .tags(.requiresTCC),
    .enabled(if: AXIsProcessTrusted(), "Accessibility control permission is required")
)
func accessibilityReaderHitTestsTopLeftGlobalPoints() async throws {
    let reader = AXAccessibilityReader()
    guard let app = try await reader.frontmostApplication() else {
        Issue.record("No frontmost application was available")
        return
    }
    let snapshot = try await reader.snapshot(AccessibilityQuery(
        app: app,
        maxElements: 20,
        maxDepth: 32,
        interactiveOnly: false,
        includeOffscreen: false
    ))
    guard let frame = snapshot.elements.compactMap(\.frame).first else {
        return
    }

    let point = Point(
        x: frame.origin.x + frame.size.width / 2,
        y: frame.origin.y + frame.size.height / 2
    )
    let element = try await reader.element(at: point)

    #expect(element != nil)
    if let element, let hitFrame = element.frame {
        #expect(hitFrame.contains(point))
    }
}

@Test(
    .tags(.requiresTCC),
    .enabled(if: AXIsProcessTrusted(), "Accessibility control permission is required")
)
func accessibilityReaderValidatesActionsAndMissingElementsBeforePerformingEffects() async throws {
    let reader = AXAccessibilityReader()
    let missing = ElementID(rawValue: "e-missing")

    do {
        try await reader.perform("", on: missing)
        Issue.record("An empty action name should have been rejected")
    } catch VersaillesError.invalidInput {
    } catch {
        Issue.record("Unexpected error for empty action: \(error)")
    }

    do {
        try await reader.perform("AXPress", on: missing)
        Issue.record("A missing element should have been rejected")
    } catch VersaillesError.elementNotFound(let id) {
        #expect(id == missing)
    } catch {
        Issue.record("Unexpected error for missing element: \(error)")
    }

    do {
        try await reader.setValue("text", on: missing)
        Issue.record("Setting a value on a missing element should have been rejected")
    } catch VersaillesError.elementNotFound(let id) {
        #expect(id == missing)
    } catch {
        Issue.record("Unexpected error for setValue on missing element: \(error)")
    }
}

@Test func pinningAnElementTheReaderNeverRecordedFailsClosed() async {
    let reader = AXAccessibilityReader(
        nowNanoseconds: { DispatchTime.now().uptimeNanoseconds },
        environment: AccessibilityProcessEnvironment(
            isProcessTrusted: { true },
            frontmostApplication: { nil },
            isOwnProcessActive: { false },
            windows: { [] }
        )
    )
    let id = ElementID(rawValue: "e1")
    await #expect(throws: ApprovedElementError.vanished(id)) {
        _ = try await reader.pin(ScreenElement(id: id, role: .button, rawRole: "AXButton"))
    }
}

@Test(
    .tags(.requiresTCC, .requiresAqua),
    .enabled(if: AXIsProcessTrusted(), "Accessibility control permission is required"),
    .enabled(if: axReaderInAqua, "Run via VersaillesTestHost in Aqua: without a session the frontmost app has no elements.")
)
func pinReturnsALivePrivateHandleAndRefusesAnotherIdentity() async throws {
    let reader = AXAccessibilityReader()
    let app = try #require(try await reader.frontmostApplication())
    let snapshot = try await reader.snapshot(AccessibilityQuery(
        app: app,
        maxElements: 20,
        maxDepth: 32,
        interactiveOnly: false,
        includeOffscreen: false
    ))
    let root = try #require(snapshot.elements.first)

    let pinned = try await reader.pin(root)
    #expect(pinned.id != root.id)
    #expect(ElementIdentity.mismatch(approved: root, live: pinned) == nil)

    var other = root
    other.title = "another control"
    await #expect(throws: ApprovedElementError.changed(root.id, attribute: "title")) {
        _ = try await reader.pin(other)
    }
}

/// Finding V2: the approved text and the one now recorded under its id differ only in their value, as the
/// latest snapshot may have been replaced since the approval. Decided before any accessibility request.
@Test func pinRefusesUntitledTextWhoseValueChangedSinceTheApproval() async {
    let reader = AXAccessibilityReader(
        nowNanoseconds: { DispatchTime.now().uptimeNanoseconds },
        environment: AccessibilityProcessEnvironment(
            isProcessTrusted: { true },
            frontmostApplication: { nil },
            isOwnProcessActive: { false },
            windows: { [] }
        )
    )
    let id = ElementID(rawValue: "e5")
    let app = AppRef(bundleID: "com.example", name: "Example", pid: 1)
    let approved = ScreenElement(
        id: id, role: .staticText, rawRole: "AXStaticText", value: "Confirmar envio",
        frame: Rect(x: 0, y: 0, width: 100, height: 20), app: app
    )
    var recorded = approved
    recorded.value = "Apagar tudo"
    reader.testingRecord(
        AccessibilitySnapshot(app: app, windowTitle: nil, elements: [recorded], capturedAt: Date(), focusedElement: nil),
        handles: [id: AXUIElementCreateApplication(1)]
    )

    await #expect(throws: ApprovedElementError.changed(id, attribute: "value")) {
        _ = try await reader.pin(approved)
    }
}

@Test func ancestryIsStrictAndEndsOnACycle() {
    let parents = [4: 3, 3: 2, 2: 1, 9: 8, 8: 9]
    func contains(_ element: Int, _ descendant: Int) -> Bool {
        AccessibilityAncestry.contains(element, descendant: descendant, parent: { parents[$0] }, isSame: ==)
    }
    #expect(contains(1, 4))
    #expect(contains(3, 4))
    // Something that contains the approved element, or sits beside it, is in front of it.
    #expect(!contains(4, 1))
    #expect(!contains(4, 4))
    #expect(!contains(1, 9))
}

@Test(
    .tags(.requiresTCC, .requiresAqua),
    .enabled(if: AXIsProcessTrusted(), "Accessibility control permission is required"),
    .enabled(if: axReaderInAqua, "Run via VersaillesTestHost in Aqua: without a session the frontmost app has no elements.")
)
func pinningAgainKeepsTheHandleAfterANewSnapshot() async throws {
    let reader = AXAccessibilityReader()
    let app = try #require(try await reader.frontmostApplication())
    let query = AccessibilityQuery(
        app: app, maxElements: 20, maxDepth: 32, interactiveOnly: false, includeOffscreen: false
    )
    let root = try #require(try await reader.snapshot(query).elements.first)
    let pinned = try await reader.pin(root)
    _ = try await reader.snapshot(query)
    #expect(try await reader.pin(pinned).id == pinned.id)
}
