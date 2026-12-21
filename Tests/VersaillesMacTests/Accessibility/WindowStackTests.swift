import Foundation
import Testing
import VersaillesCore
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

private func covering(_ windows: [Window], approved: pid_t = target) -> Window? {
    OwnProcessAccessibility.foreignWindowTakingTheMouse(
        at: point, approvedPID: approved, in: windows, screens: [screen], ownPID: ownPID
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
