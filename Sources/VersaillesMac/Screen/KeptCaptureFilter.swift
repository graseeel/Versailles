import AppKit
import CoreGraphics
import Foundation
import VersaillesCore
import VersaillesPlatform

/// What a filter was made for, and what has to be as it was for the filter to be used again.
struct CaptureFilterRequest: Hashable, Sendable {
    var display: DisplayID?
    var excludeOwnWindows: Bool
}

/// The screen as it is at a moment, asked for without ScreenCaptureKit and without a permission: a few milliseconds.
struct CaptureSurroundings: Equatable, Sendable {
    /// The displays connected, with their place, size and pixels, and which one is the main one.
    var displays: [String]
    /// The windows on screen that must never be in a picture (`CaptureExclusion`), by number, with their process.
    var leftOut: [CGWindowID: pid_t]
}

/// The filter of the last picture, kept for the next one. Listing the windows for a new filter takes 70 to 190 ms, as long
/// as the picture itself.
///
/// The picture is always of a whole display, without Versailles and without password managers, so whatever comes to the
/// front is in it, and there is no other window a kept filter could show by mistake. What can go wrong is one that must
/// be left out and that the filter does not know. Each time, before the picture and after it, every such window on screen
/// has to be one the filter was made with, on the same displays; otherwise the windows are listed again.
final class KeptCaptureFilter<Filter>: @unchecked Sendable {
    /// Made once and only read after.
    struct Made: @unchecked Sendable {
        var filter: Filter
        /// The windows of the processes the filter leaves out, on screen or not.
        var windows: Set<CGWindowID>
        var processes: Set<pid_t>
    }

    private struct Kept {
        var request: CaptureFilterRequest
        var made: Made
        var displays: [String]
    }

    private let make: @Sendable (CaptureFilterRequest) async throws -> Made
    private let surroundings: @Sendable (CaptureFilterRequest) -> CaptureSurroundings?
    private let kept = MacLockedState<Kept?>(nil)
    private let making = MacLockedState<(request: CaptureFilterRequest, task: Task<Made, any Error>)?>(nil)

    init(
        surroundings: @escaping @Sendable (CaptureFilterRequest) -> CaptureSurroundings?,
        make: @escaping @Sendable (CaptureFilterRequest) async throws -> Made
    ) {
        self.surroundings = surroundings
        self.make = make
    }

    /// Runs `capture` with a filter that is good before and after it.
    func capture<Image>(_ request: CaptureFilterRequest, _ capture: (Filter) async throws -> Image) async throws -> Image {
        // With no list of the windows, nobody can tell what would be in the picture.
        guard let now = surroundings(request) else { throw Self.unseen }
        // One being made is waited for only when the one kept is no longer good.
        var good = usable(for: request, in: now)
        if good == nil {
            _ = try await renewed(for: request)
            good = usable(for: request, in: surroundings(request))
        }
        if let good {
            do {
                let image = try await capture(good.made.filter)
                // Checked against the filter that took it, which may not be the one kept by now.
                if isGood(good, for: request, in: surroundings(request)) { return image }
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                // A display that slept or an application that quit: a new filter may still work.
            }
            try Task.checkCancellation()
        }
        // A window came while the picture was taken, or the filter failed: listed again, once.
        kept.withValue { $0 = nil }
        let made = try await renewed(for: request)
        let image = try await capture(made.filter)
        // The same can happen during this one, and nobody looks at it again: better no picture than a password in it. A
        // new window of a process the filter leaves out is not in the picture.
        guard let now = surroundings(request), now.leftOut.values.allSatisfy(made.processes.contains) else { throw Self.unseen }
        return image
    }

    private static var unseen: VersaillesError { .unsupported("A window that must stay out of the picture may be in it") }

    /// Makes the filter again, behind, when the one kept is no longer good.
    func renewIfNeeded(for request: CaptureFilterRequest) async {
        if usable(for: request, in: surroundings(request)) == nil { _ = try? await renewed(for: request) }
    }

    /// Lists the windows; whoever asks while they are being listed gets the same answer.
    private func renewed(for request: CaptureFilterRequest) async throws -> Made {
        let task = making.withValue { current -> Task<Made, any Error> in
            if let current, current.request == request { return current.task }
            let task = Task {
                // The displays as they were before the windows were listed: a change in between shows as a difference.
                let before = surroundings(request)
                let result: Result<Made, any Error>
                do { result = .success(try await make(request)) } catch { result = .failure(error) }
                let made = try? result.get()
                kept.withValue { $0 = before.flatMap { before in made.map { Kept(request: request, made: $0, displays: before.displays) } } }
                making.withValue { $0 = nil }
                return try result.get()
            }
            current = (request, task)
            return task
        }
        return try await task.value
    }

    private func usable(for request: CaptureFilterRequest, in now: CaptureSurroundings?) -> Kept? {
        kept.read { $0 }.flatMap { isGood($0, for: request, in: now) ? $0 : nil }
    }

    private func isGood(_ kept: Kept, for request: CaptureFilterRequest, in now: CaptureSurroundings?) -> Bool {
        guard kept.request == request, let now else { return false }
        return now.displays == kept.displays
            && now.leftOut.allSatisfy { kept.made.windows.contains($0.key) && kept.made.processes.contains($0.value) }
    }
}

extension CaptureSurroundings {
    /// Nil when the windows cannot be listed: no kept filter is good then.
    static func now(_ request: CaptureFilterRequest) -> CaptureSurroundings? {
        var count: UInt32 = 0
        guard CGGetActiveDisplayList(0, nil, &count) == .success, count > 0 else { return nil }
        var ids = [CGDirectDisplayID](repeating: 0, count: Int(count))
        guard CGGetActiveDisplayList(count, &ids, &count) == .success else { return nil }
        let displays = ids.prefix(Int(count)).map { id in
            "\(id) \(CGDisplayBounds(id)) \(CGDisplayCopyDisplayMode(id)?.pixelWidth ?? 0) \(CGDisplayIsMain(id))"
        }
        let options: CGWindowListOption = [.optionOnScreenOnly, .excludeDesktopElements]
        guard let windows = CGWindowListCopyWindowInfo(options, kCGNullWindowID) as? [[String: Any]] else { return nil }
        let ownPID = ProcessInfo.processInfo.processIdentifier
        let ownBundleID = Bundle.main.bundleIdentifier
        var isLeftOut: [pid_t: Bool] = [:]
        var leftOut: [CGWindowID: pid_t] = [:]
        for window in windows {
            guard let owner = (window[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value,
                  let number = (window[kCGWindowNumber as String] as? NSNumber)?.uint32Value else { return nil }
            let known = isLeftOut[owner] ?? CaptureExclusion.leavesOut(
                processID: owner, bundleIdentifier: NSRunningApplication(processIdentifier: owner)?.bundleIdentifier,
                name: window[kCGWindowOwnerName as String] as? String, ownProcessID: ownPID,
                ownBundleIdentifier: ownBundleID, excludeOwnWindows: request.excludeOwnWindows)
            isLeftOut[owner] = known
            if known { leftOut[number] = owner }
        }
        return CaptureSurroundings(displays: displays, leftOut: leftOut)
    }
}
