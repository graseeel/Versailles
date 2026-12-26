import AppKit
import CoreGraphics
import Foundation
import Testing
@testable import VersaillesMac

@Suite(.serialized)
@MainActor
struct AzougueCursorTests {
    init() {
        _ = NSApplication.shared
    }

    @Test func roundedBodyHasOutlineGlowAndPreview() {
        let body = AzougueArt.body()
        #expect(body.path?.contains(CGPoint(x: 9, y: 16)) == true)
        #expect(body.lineWidth >= 2)
        #expect(body.shadowPath != nil)
        #expect(body.fillColor == AzougueArt.sapphire)
        #expect(body.sublayers?.first is CAGradientLayer)
        #expect(body.strokeColor == NSColor.white.cgColor)
        #expect(body.shadowColor == AzougueArt.glow)
        #expect((AzougueArt.images[.idle] ?? nil)?.tiffRepresentation != nil)
    }

    @Test func panelOriginAlignsHotSpotExactlyOnGlobalTarget() {
        let layout = AzougueArt.canvasLayout(for: 1.5)
        // Primary display 1440x900 (primaryTop = 900). Target at (320, 180) top-left y-down.
        let origin = AzougueCursor.panelOrigin(
            for: CGPoint(x: 320, y: 180),
            primaryTop: 900,
            canvasSize: layout.size,
            anchor: layout.anchor
        )
        #expect(origin.x + layout.anchor.x == 320)
        #expect(origin.y + layout.size.height - layout.anchor.y == 720)

        // Secondary display to the left with negative x and higher top.
        let secondary = AzougueCursor.panelOrigin(
            for: CGPoint(x: -500, y: -120),
            primaryTop: 900,
            canvasSize: layout.size,
            anchor: layout.anchor
        )
        #expect(secondary.x + layout.anchor.x == -500)
        #expect(secondary.y + layout.size.height - layout.anchor.y == 1020)
    }

    @Test(arguments: [CGFloat(900), CGFloat(1260)])
    func cursorViewPlacesTipAtTargetOnScreen(primaryTop: CGFloat) {
        let screen = NSView(frame: CGRect(x: 0, y: 0, width: 1440, height: primaryTop))
        let layout = AzougueArt.canvasLayout(for: 1.5)
        let origin = AzougueCursor.panelOrigin(
            for: CGPoint(x: 320, y: 180), primaryTop: primaryTop,
            canvasSize: layout.size, anchor: layout.anchor
        )
        let host = AzougueCursor.CursorView(frame: CGRect(origin: origin, size: layout.size))
        screen.addSubview(host)
        #expect(host.convert(layout.anchor, to: screen) == CGPoint(x: 320, y: primaryTop - 180))
    }

    /// Shows the real cursor panel.
    @Test(.enabled(if: TestEnvironment.realDesktop, TestEnvironment.realDesktopOnly))
    func idleAndHiddenHaveZeroActiveLoopsWhileActionsAnimateAndSettle() async throws {
        let cursor = AzougueCursor(scale: 1.5, reduceMotion: { false })
        defer { cursor.hide() }

        #expect(!cursor.isVisible)
        #expect(!cursor.isAnimating)

        cursor.show(at: CGPoint(x: 200, y: 200))
        #expect(cursor.isVisible)
        #expect(cursor.currentState == .idle)
        #expect(!cursor.isAnimating)

        cursor.move(to: CGPoint(x: 340, y: 260), milliseconds: 60)
        #expect(cursor.isAnimating)
        try await waitUntil { !cursor.isAnimating }
        #expect(cursor.currentState == .idle)

        cursor.click()
        #expect(cursor.isAnimating)
        try await waitUntil { !cursor.isAnimating }
        #expect(cursor.currentState == .idle)

        cursor.typing()
        #expect(cursor.currentState == .typing)
        #expect(cursor.isAnimating)

        cursor.hide()
        #expect(!cursor.isVisible)
        #expect(!cursor.isAnimating)
    }

    /// Shows the real cursor panel.
    @Test(.enabled(if: TestEnvironment.realDesktop, TestEnvironment.realDesktopOnly))
    func reduceMotionKeepsMoveAndTypingStatic() {
        let cursor = AzougueCursor(scale: 1.4, reduceMotion: { true })
        defer { cursor.hide() }

        cursor.show(at: CGPoint(x: 100, y: 100))
        cursor.move(to: CGPoint(x: 300, y: 200), milliseconds: 200)
        #expect(!cursor.isAnimating)
        #expect(cursor.currentState == .idle)

        cursor.typing()
        #expect(cursor.currentState == .typing)
        #expect(!cursor.isAnimating)
    }

    private func waitUntil(_ condition: () -> Bool) async throws {
        var turns = 0
        while !condition(), turns < 80 {
            try await Task.sleep(for: .milliseconds(15))
            turns += 1
        }
        try #require(condition())
    }

}
