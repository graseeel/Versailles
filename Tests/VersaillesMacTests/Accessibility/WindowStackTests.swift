import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
@testable import VersaillesMac

// N5: before a real click, the window list says which window takes the mouse at the point.
// With the drawn cursor over the point, the AX hit test is addressed to the target app alone and cannot see a
// floating panel or a notification of another app there.

private typealias Window = OwnProcessAccessibility.WindowInfo

private let ownPID: pid_t = 900
private let target: pid_t = 42
private let screen = Rect(x: 0, y: 0, width: 1_440, height: 900)
private let point = Point(x: 300, y: 300)
private let targetWindow = Window(ownerPID: target, frame: Rect(x: 100, y: 100, width: 800, height: 600), alpha: 1, ownerName: "Mail")

private func covering(
    _ windows: [Window], approved: pid_t = target, at clickPoint: Point = point, mouseTarget: Int? = nil
) -> Window? {
    OwnProcessAccessibility.foreignWindowTakingTheMouse(
        at: clickPoint, approvedPID: approved, in: windows, screens: [screen], mouseTarget: mouseTarget,
        ownPID: ownPID
    )
}

@Test func aFloatingPanelOfAnotherAppOverThePointTakesTheClick() {
    let panel = Window(ownerPID: 77, frame: Rect(x: 250, y: 250, width: 200, height: 120), alpha: 1, layer: 3, ownerName: "Atualizador")
    #expect(covering([panel, targetWindow]) == panel)
}

@Test func aNotificationOverThePointTakesTheClick() {
    let banner = Window(ownerPID: 500, frame: Rect(x: 200, y: 280, width: 360, height: 80), alpha: 1, layer: 23, ownerName: "NotificationCenter")
    #expect(covering([banner, targetWindow]) == banner)
}

@Test func ourOwnCursorAndPillAreNotCounted() {
    let cursor = Window(ownerPID: ownPID, frame: Rect(x: 280, y: 280, width: 40, height: 40), alpha: 1, layer: 1000)
    let pill = Window(ownerPID: ownPID, frame: Rect(x: 0, y: 0, width: 1_440, height: 900), alpha: 1, layer: 25)
    #expect(covering([cursor, pill, targetWindow]) == nil)
}

@Test func theDockFullScreenClickThroughWindowIsNotCountedButTheDockItselfIs() {
    let dockLayer = Window(ownerPID: 1_210, frame: screen, alpha: 1, layer: 20, ownerName: "Dock")
    #expect(covering([dockLayer, targetWindow]) == nil)

    let dockStrip = Window(ownerPID: 1_210, frame: Rect(x: 200, y: 260, width: 900, height: 80), alpha: 1, layer: 20, ownerName: "Dock")
    #expect(covering([dockLayer, dockStrip, targetWindow]) == dockStrip)
    // A click on the Dock itself, approved on the Dock, is fine.
    #expect(covering([dockLayer, dockStrip, targetWindow], approved: 1_210) == nil)
}

@Test func theMenuBarOfTheWindowServerPassesTheClickToTheApp() {
    let menuBar = Window(ownerPID: 300, frame: Rect(x: 0, y: 0, width: 1_440, height: 900), alpha: 1, layer: 24, ownerName: "Window Server")
    #expect(covering([menuBar, targetWindow]) == nil)
}

@Test func onlyWindowsAtThePointCountAndTheFirstOneDecides() {
    let elsewhere = Window(ownerPID: 77, frame: Rect(x: 1_000, y: 700, width: 100, height: 100), alpha: 1)
    let below = Window(ownerPID: 77, frame: screen, alpha: 1)
    #expect(covering([elsewhere, targetWindow, below]) == nil)
    // Nothing of anyone at the point (the desktop is left out of the list): the AX hit test decides.
    #expect(covering([elsewhere]) == nil)
}

@Test func aTransparentWindowOfAnotherAppStillCountsBecauseTheListCannotTellItLetsTheMouseThrough() {
    let invisible = Window(ownerPID: 77, frame: screen, alpha: 0, ownerName: "Helper")
    #expect(covering([invisible, targetWindow]) == invisible)
}

// Round 6 (21/12/2026): the window server's own hit test says which window takes the mouse at the point. A
// full-screen window of screencaptureui (layer 24, alpha 1) stayed in front of every app for 28 hours and let
// every click through, while the list alone made it cover every click by coordinates.

private let captureOverlay = Window(
    ownerPID: 59_530, frame: screen, alpha: 1, layer: 24, ownerName: "screencaptureui", windowNumber: 10_908
)
private let numberedTarget = Window(
    ownerPID: target, frame: Rect(x: 100, y: 100, width: 800, height: 600), alpha: 1, ownerName: "Mail",
    windowNumber: 31_613
)

@Test func aFullScreenWindowTheMousePassesThroughDoesNotCoverTheApp() {
    #expect(covering([captureOverlay, numberedTarget], mouseTarget: 31_613) == nil)
    // Without the window server's answer it still counts: a refused click is the safe mistake.
    #expect(covering([captureOverlay, numberedTarget]) == captureOverlay)
}

@Test func theSameWindowCoversWhenTheWindowServerSaysItTakesTheClick() {
    #expect(covering([captureOverlay, numberedTarget], mouseTarget: 10_908) == captureOverlay)
}

@Test func aWindowBehindAPassThroughOverlayThatTakesTheClickStillCovers() {
    let panel = Window(
        ownerPID: 77, frame: Rect(x: 250, y: 250, width: 200, height: 120), alpha: 1, layer: 3,
        ownerName: "Atualizador", windowNumber: 500
    )
    #expect(covering([captureOverlay, panel, numberedTarget], mouseTarget: 500) == panel)
}

@Test func aMouseTargetTheListDoesNotHaveLeavesEveryWindowCounting() {
    // The desktop, say, which the list leaves out: nothing tells whether the overlay lets the mouse through.
    #expect(covering([captureOverlay, numberedTarget], mouseTarget: 4_242) == captureOverlay)
}

@Test func theMenuBarAsTheMouseTargetStillHandsTheClickToTheApp() {
    let menuBar = Window(
        ownerPID: 410, frame: Rect(x: 0, y: 0, width: 1_440, height: 33), alpha: 1, layer: 24,
        ownerName: "Window Server", windowNumber: 6
    )
    let inTheMenuBar = Point(x: 700, y: 15)
    #expect(covering([captureOverlay, menuBar, numberedTarget], at: inTheMenuBar, mouseTarget: 6) == nil)
}

@Test func anOwnWindowTheWindowServerSaysTakesTheClickCovers() {
    let pill = Window(
        ownerPID: ownPID, frame: Rect(x: 250, y: 250, width: 400, height: 150), alpha: 1, layer: 1_000,
        windowNumber: 35_459
    )
    #expect(covering([pill, numberedTarget], mouseTarget: 35_459) == pill)
    // Our own windows the mouse passes through (the drawn cursor, the highlight) stay out.
    #expect(covering([pill, numberedTarget], mouseTarget: 31_613) == nil)
}

@Test func theHitTestPointIsFlippedIntoAppKitScreenCoordinates() {
    let flipped = OwnProcessAccessibility.appKitScreenPoint(for: Point(x: 100, y: 33), primaryScreenHeight: 982)
    #expect(flipped.x == 100)
    #expect(flipped.y == 949)
}

/// Where the wheel may go when the application itself does not answer: only the system's list is asked.
@Test func theWindowInFrontIsKnownWithoutAskingTheApplication() async {
    let app = AppRef(bundleID: "dev.test.app", name: "App", pid: target)
    let menuBar = Window(ownerPID: 300, frame: Rect(x: 0, y: 0, width: 1_440, height: 24), alpha: 1, layer: 24, ownerName: "Window Server")
    let panel = Window(ownerPID: 77, frame: Rect(x: 250, y: 250, width: 200, height: 120), alpha: 1, layer: 3, ownerName: "Atualizador")
    let other = Window(ownerPID: 77, frame: screen, alpha: 1)
    func place(_ windows: [Window]?, at point: Point?) async -> Rect? {
        await AXAccessibilityReader(nowNanoseconds: { 0 }, environment: AccessibilityProcessEnvironment(
            isProcessTrusted: { Issue.record("asked of the application"); return false }, frontmostApplication: { app },
            isOwnProcessActive: { false }, windows: { [] }, windowsFrontToBack: { windows }, displayFrames: { [screen] }
        )).windowInFront(of: app, at: point)
    }
    #expect(await place([menuBar, targetWindow, other], at: point) == targetWindow.frame)
    #expect(await place([other, targetWindow], at: nil) == nil)
    #expect(await place([panel, targetWindow], at: nil) == targetWindow.frame)
    #expect(await place([panel, targetWindow], at: point) == nil)
    #expect(await place([targetWindow], at: Point(x: 5, y: 5)) == nil)
    #expect(await place(nil, at: nil) == nil)
}

/// What is over a window, by the system's list: the ones the mouse goes through cover nothing.
@Test func theWindowsOverAnotherAreThoseThatTakeTheMouse() async {
    let home = Window(ownerPID: target, frame: Rect(x: 100, y: 100, width: 800, height: 600), alpha: 1, windowNumber: 1)
    let video = Window(ownerPID: target, frame: Rect(x: 100, y: 500, width: 300, height: 200), alpha: 1, layer: 3, windowNumber: 2)
    let elsewhere = Window(ownerPID: 77, frame: Rect(x: 1_000, y: 100, width: 300, height: 200), alpha: 1, layer: 3, windowNumber: 3)
    let glass = Window(ownerPID: 78, frame: screen, alpha: 1, layer: 24, windowNumber: 4)
    let cursor = Window(ownerPID: ownPID, frame: Rect(x: 200, y: 550, width: 30, height: 30), alpha: 1, layer: 1_000, windowNumber: 5)
    let menuBar = Window(ownerPID: 300, frame: Rect(x: 0, y: 0, width: 1_440, height: 133), alpha: 1, layer: 24, ownerName: "Window Server")
    let front = [cursor, menuBar, glass, elsewhere, video]
    func over(_ answer: @escaping @Sendable (Point) async -> Int?) async -> [Window] {
        await WindowStack.takingTheMouse(over: home.frame, in: front, below: [home], screens: [], ownPID: ownPID, mouseTarget: answer)
    }
    #expect(await over { video.frame.contains($0) ? 2 : 1 } == [video])
    #expect(await over { _ in nil } == [glass, video], "without an answer it counts")
}

@Test func theCoverOfTheFrontWindowNamesWhoIsOverIt() async {
    let app = AppRef(bundleID: "dev.test.app", name: "App", pid: target)
    let home = Window(ownerPID: target, frame: targetWindow.frame, alpha: 1, ownerName: "App", windowNumber: 1)
    let video = Window(ownerPID: 77, frame: Rect(x: 100, y: 500, width: 300, height: 200), alpha: 1, layer: 3, ownerName: "Flutuante", windowNumber: 2)
    let dialog = Window(ownerPID: 78, frame: Rect(x: 400, y: 300, width: 200, height: 100), alpha: 1, layer: 8, ownerName: "Aviso", windowNumber: 3)
    let pill = Window(ownerPID: ownPID, frame: Rect(x: 300, y: 120, width: 200, height: 40), alpha: 1)
    func cover(_ windows: [Window]?) async -> WindowCover? {
        await AXAccessibilityReader(nowNanoseconds: { 0 }, environment: AccessibilityProcessEnvironment(
            isProcessTrusted: { true }, frontmostApplication: { app }, isOwnProcessActive: { false }, windows: { [] },
            clickableOwnWindows: { [pill] }, windowsFrontToBack: { windows }, displayFrames: { [screen] }
        )).windowCover(overFrontWindowOf: app)
    }
    let found = await cover([dialog, video, home])
    #expect(found?.home == home.frame)
    #expect(found?.windows.map(\.frame) == [dialog.frame, video.frame, pill.frame])
    #expect(found?.windows.map(\.asksForAnAnswer) == [true, false, false])
    #expect(found?.windows[1].app?.name == "Flutuante")
    #expect(await cover(nil) == nil)
    #expect(await cover([video]) == nil)
}
