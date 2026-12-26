import AppKit
import Foundation
import VersaillesCore
import VersaillesPlatform

/// Shows the Azougue cursor going to the point where the real mouse is about to click.
///
/// It only calls the public API of ``AzougueCursor``. The cursor is a picture in click-through windows: the
/// input driver can move the real cursor while the guide is still travelling.
///
/// ``finish()`` closes those windows. The safety check treats any point covered by a window of ours as our own
/// interface, so the executor calls it at the end of every step, before the next check.
@MainActor
public final class AzougueCursorGuide: PointerGuide {
    private let cursor = AzougueCursor()
    private var position: CGPoint?
    private var reducedMotion: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }

    public init() {}

    public func travel(to point: Point) async {
        guard !Task.isCancelled else { return }
        let target = CGPoint(x: point.x, y: point.y)
        let start = position ?? Self.realCursorLocation()
        if position == nil { cursor.show(at: start) }

        let duration = PointerTravel.duration(distance: Double(hypot(target.x - start.x, target.y - start.y)))
        let stationary = start == target && cursor.travel == nil
        let milliseconds = reducedMotion || stationary ? 0 : Int(duration / .milliseconds(1))
        cursor.move(to: target, milliseconds: milliseconds)
        position = target
        // One frame past the animation, so the cursor has been drawn at the point when the click goes out.
        if milliseconds > 0 { try? await Task.sleep(for: duration + .milliseconds(16)) }
    }

    public func click() async {
        guard !Task.isCancelled, position != nil else { return }
        cursor.click()
    }

    public func beginTyping(near point: Point?) async {
        if position == nil {
            guard let point else { return }
            let target = CGPoint(x: point.x, y: point.y)
            cursor.show(at: target)
            position = target
        }
        cursor.typing()
    }

    public func waitForClickPulse() async {
        await cursor.waitForClickPulse()
    }

    public func finish() async {
        guard position != nil else { return }
        cursor.hide()
        position = nil
    }

    /// The real cursor in the top-left, y-down coordinates `AzougueCursor` uses.
    private static func realCursorLocation() -> CGPoint {
        let mouse = NSEvent.mouseLocation
        let top = NSScreen.screens.first?.frame.maxY ?? 0
        return CGPoint(x: mouse.x, y: top - mouse.y)
    }
}
