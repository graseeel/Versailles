import CoreGraphics
import Foundation
import Testing
@testable import VersaillesMac
import VersaillesCore
import VersaillesPlatform

// MARK: - Startup failure and startup races, without TCC (session state / emitter fixtures)

@Test func streamStartupFailureSurfacesAsStreamErrorInsteadOfCleanEnd() async throws {
    let emitterBox = MacLockedState<ScreenStreamEmitter?>(nil)
    let stream = AsyncThrowingStream<ScreenFrame, Error> { continuation in
        emitterBox.withValue { $0 = ScreenStreamEmitter(continuation: continuation) }
    }
    guard let emitter = emitterBox.read({ $0 }) else {
        Issue.record("Emitter was not created synchronously")
        return
    }
    var iterator = stream.makeAsyncIterator()
    emitter.recordStartupFailure(.providerUnavailable("startup failed"))
    emitter.finishForStop()
    do {
        _ = try await iterator.next()
        Issue.record("Expected the startup failure to be thrown by the stream")
    } catch let error as VersaillesError {
        guard case .providerUnavailable = error else {
            Issue.record("Expected providerUnavailable, got \(error)")
            return
        }
    } catch {
        Issue.record("Expected VersaillesError, got \(error)")
    }
}

@Test func streamStopWithoutStartupFailureEndsCleanly() async throws {
    let emitterBox = MacLockedState<ScreenStreamEmitter?>(nil)
    let stream = AsyncThrowingStream<ScreenFrame, Error> { continuation in
        emitterBox.withValue { $0 = ScreenStreamEmitter(continuation: continuation) }
    }
    guard let emitter = emitterBox.read({ $0 }) else {
        Issue.record("Emitter was not created synchronously")
        return
    }
    var iterator = stream.makeAsyncIterator()
    emitter.finishForStop()
    // A late throwing finish stays a no-op after the clean finish (finish-once).
    emitter.finish(throwing: VersaillesError.providerUnavailable("too late"))
    let frame = try await iterator.next()
    #expect(frame == nil)
}

@Test func screenStartupDoesNotLoseActivityRequestedDuringStart() {
    var state = ScreenStreamSession.State()
    state.startInProgress = true
    state.requestedActivity = .active
    // updateActivity lands after start() read the desired activity but before completion.
    state.requestedActivity = .idle
    let result = state.completeStart(appliedActivity: .active)
    #expect(result.pendingActivity == .idle)
    #expect(state.started)
    #expect(state.requestedActivity == .idle)
    state.clearRequestedActivity(ifCurrent: .idle)
    #expect(state.requestedActivity == nil)

    var consumed = ScreenStreamSession.State()
    consumed.startInProgress = true
    consumed.requestedActivity = .active
    let consumedResult = consumed.completeStart(appliedActivity: .active)
    #expect(consumedResult.pendingActivity == nil)
    #expect(consumed.requestedActivity == nil)
    #expect(consumed.started)
}

@Test func screenStopDuringStartupWaitsForStartAndIsNotMarkedStarted() async throws {
    let box = MacLockedState(ScreenStreamSession.State())
    box.withValue { value in
        value.startInProgress = true
        value.requestedActivity = .active
    }
    let decision = box.withValue { value -> ScreenStreamSession.StopAction in value.requestStop() }
    guard case .waitForStart = decision else {
        Issue.record("Expected waitForStart, got \(String(describing: decision))")
        return
    }
    #expect(box.read { $0.stopRequested })

    let waiterRegistered = ScreenTestLatch()
    let waiter = Task {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            box.withValue { $0.startWaiters[UUID()] = continuation }
            waiterRegistered.open()
        }
    }
    await waiterRegistered.wait()
    #expect(!box.read { $0.startWaiters.isEmpty })

    let result = box.withValue { value -> (pendingActivity: CaptureActivity?, waiters: [CheckedContinuation<Void, Never>]) in
        value.completeStart(appliedActivity: .active)
    }
    #expect(result.waiters.count == 1)
    #expect(!box.read { $0.started })
    for resumer in result.waiters { resumer.resume() }
    await waiter.value
    // After the start completed, asking again must now stop immediately, not wait again.
    let secondDecision = box.withValue { value -> ScreenStreamSession.StopAction in value.requestStop() }
    guard case .stop = secondDecision else {
        Issue.record("Expected immediate stop after start completion")
        return
    }
}

@Test(
    .tags(.requiresTCC),
    .enabled(if: CGPreflightScreenCaptureAccess(), "Screen Recording permission is required"),
    .enabled(if: TestEnvironment.realDesktop, TestEnvironment.realDesktopOnly)
)
func screenCaptureKitListsDisplaysInGlobalPoints() async throws {
    let source = ScreenCaptureKitSource()
    let displays = try await source.displays()

    #expect(!displays.isEmpty)
    #expect(displays.contains { $0.isMain })
    #expect(displays.allSatisfy { display in
        display.frame.size.width > 0 &&
        display.frame.size.height > 0 &&
        display.scale > 0 &&
        display.frame.origin.x.isFinite &&
        display.frame.origin.y.isFinite
    })
}

@Test(
    .tags(.requiresTCC),
    .enabled(if: CGPreflightScreenCaptureAccess(), "Screen Recording permission is required"),
    .enabled(if: TestEnvironment.realDesktop, TestEnvironment.realDesktopOnly)
)
func screenCaptureKitCapturesOneJPEGFrameWithinPixelBudget() async throws {
    let source = ScreenCaptureKitSource()
    let frame = try await source.capture(captureConfiguration(maxDimension: 640, format: .jpeg(quality: 0.75)))

    #expect(frame.image.mimeType == "image/jpeg")
    #expect(frame.image.pixelWidth <= 640)
    #expect(frame.image.pixelHeight <= 640)
    #expect(frame.image.pixelWidth > 0)
    #expect(frame.image.pixelHeight > 0)
    #expect(frame.frameInPoints.size.width > 0)
    #expect(frame.scale > 0)
    #expect(!frame.image.data.isEmpty)
}

@Test(
    .tags(.requiresTCC),
    .enabled(if: CGPreflightScreenCaptureAccess(), "Screen Recording permission is required"),
    .enabled(if: TestEnvironment.realDesktop, TestEnvironment.realDesktopOnly)
)
func screenCaptureKitStreamsFirstFrameThenHonorsCancellation() async throws {
    let source = ScreenCaptureKitSource()
    let stream = source.frames(captureConfiguration(
        maxDimension: 640,
        format: .jpeg(quality: 0.7),
        activeFPS: 0.2
    ))
    let firstFrameBox = MacLockedState<ScreenFrame?>(nil)
    let consumerFinished = MacLockedState(false)
    let consumerRaisedUnexpectedError = MacLockedState(false)
    let consumer = Task {
        var iterator = stream.makeAsyncIterator()
        do {
            if let frame = try await iterator.next() {
                firstFrameBox.withValue { $0 = frame }
                _ = try await iterator.next()
            }
        } catch is CancellationError {
        } catch {
            consumerRaisedUnexpectedError.withValue { $0 = true }
        }
        consumerFinished.withValue { $0 = true }
    }

    let frame = try await waitForFirstFrame(in: firstFrameBox, timeoutSeconds: 5)
    #expect(frame.image.mimeType == "image/jpeg")
    #expect(frame.image.pixelWidth <= 640)
    #expect(frame.frameInPoints.size.width > 0)

    consumer.cancel()
    #expect(await waitForCondition(timeoutSeconds: 2) {
        consumerFinished.read { $0 }
    })
    #expect(await waitForCondition(timeoutSeconds: 2) {
        source.testingActiveSessionCount == 0
    })
    #expect(!consumerRaisedUnexpectedError.read { $0 })
}

private func captureConfiguration(
    maxDimension: Int,
    format: CaptureFormat,
    activeFPS: Double = 4
) -> CaptureConfiguration {
    CaptureConfiguration(
        maxDimension: maxDimension,
        format: format,
        idleFPS: 1,
        activeFPS: activeFPS,
        changeThreshold: 0,
        excludeOwnWindows: true,
        showsCursor: false
    )
}

private func waitForFirstFrame(
    in box: MacLockedState<ScreenFrame?>,
    timeoutSeconds: UInt64
) async throws -> ScreenFrame {
    let attempts = timeoutSeconds * 20
    for _ in 0..<attempts {
        if let frame = box.read({ $0 }) {
            return frame
        }
        try await Task.sleep(nanoseconds: 50_000_000)
    }
    throw VersaillesError.timeout
}

private func waitForCondition(
    timeoutSeconds: UInt64,
    _ condition: @Sendable () -> Bool
) async -> Bool {
    let attempts = timeoutSeconds * 20
    for _ in 0..<attempts {
        if condition() { return true }
        try? await Task.sleep(nanoseconds: 50_000_000)
    }
    return condition()
}

private final class ScreenTestLatch: @unchecked Sendable {
    private let lock = NSLock()
    private var isOpen = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func wait() async {
        await withCheckedContinuation { continuation in
            lock.lock()
            if isOpen {
                lock.unlock()
                continuation.resume()
                return
            }
            waiters.append(continuation)
            lock.unlock()
        }
    }

    func open() {
        lock.lock()
        isOpen = true
        let pending = waiters
        waiters.removeAll()
        lock.unlock()
        for continuation in pending {
            continuation.resume()
        }
    }
}
