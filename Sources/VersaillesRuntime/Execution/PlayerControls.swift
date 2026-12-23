import Foundation
import VersaillesCore
import VersaillesPlatform

/// Players hide their controls while the pointer is still: the progress bar leaves the accessibility tree, and
/// whatever is asked about it would be decided on a screen without it. This finds the player and says where the
/// pointer goes to bring the controls back. Moving presses nothing; a click on the video would pause it.
enum PlayerControls {
    /// What the request wants from the player's controls.
    enum Need: Equatable {
        /// A position of the media: it needs the progress bar, and is never a guessed click without it.
        case position
        /// A position said in time ("volta 10 segundos"). Only with a player on screen: elsewhere the same
        /// words are about something else, and are routed as before.
        case relativePosition
        /// The full-screen button.
        case fullScreen(enter: Bool)
        /// The captions button.
        case captions(on: Bool)

        var isPosition: Bool { self == .position || self == .relativePosition }
    }

    /// Nil for everything else. Play and pause need no reveal: the media key reaches a hidden player.
    static func need(of transcript: Transcript) -> Need? {
        let fast = FastPathEngine().evaluate(transcript: transcript, sessionOpen: true, snapshot: nil,
                                             lastActionLine: nil)
        guard fast.addressed, !fast.stop else { return nil }
        switch fast.intent {
        case .seek: return .position
        case .skip, .seekTo: return .relativePosition
        case let .fullScreen(enter): return .fullScreen(enter: enter)
        case let .captions(on): return .captions(on: on)
        case .some: return nil
        case nil: break
        }
        return FastPathEngine().asksForRelativeMediaPosition(transcript) ? .relativePosition : nil
    }

    /// A play or a pause: the request for which the system is asked whether something is playing.
    static func playsOrPauses(_ transcript: Transcript) -> Bool {
        if case .media = FastPathEngine().evaluate(transcript: transcript, sessionOpen: true, snapshot: nil,
                                                   lastActionLine: nil).intent { return true }
        return FastPathEngine().saysPlayOrPause(transcript)
    }

    /// Whether the snapshot lacks what `need` acts on.
    static func isMissing(_ need: Need, in snapshot: AccessibilitySnapshot) -> Bool {
        switch need {
        case .position, .relativePosition:
            // No slider that could be the progress bar; two alike are there to be chosen from.
            guard case let .needsDecision(candidates) = ScreenIntentResolver().resolve(.seek(fraction: 0.5), on: snapshot)
            else { return false }
            return candidates.isEmpty
        case let .fullScreen(enter):
            if case .menu = ScreenIntentResolver().resolve(.fullScreen(enter: enter), on: snapshot) { return true }
            return false
        case let .captions(on):
            return ScreenIntentResolver().resolve(.captions(on: on), on: snapshot) == .notScreenResolvable
        }
    }

    private static let playerNames = [
        "video player", "player de video", "reprodutor de video", "media player", "reprodutor de midia", "player",
        "reprodutor", "video",
    ]
    private static let minimumWidth: Double = 320
    private static let minimumHeight: Double = 180

    /// How sure the screen makes it that a player is there.
    enum Presence: Equatable {
        case none
        /// Only a surface with the shape of a video, which may be a picture: its controls have to show up first.
        case shapeOfOne
        case player
    }

    static func presence(in snapshot: AccessibilitySnapshot) -> Presence {
        if ScreenIntentResolver.showsAPlayer(snapshot.elements) { return .player }
        guard let surface = player(in: snapshot) else { return .none }
        return isNamedLikeOne(surface) ? .player : .shapeOfOne
    }

    /// Whether the player is all there is to see: in full screen, "vai pro final" has no page to be about. Its button says
    /// so, or, with the controls hidden, it covers the whole window.
    static func fillsTheWindow(_ snapshot: AccessibilitySnapshot) -> Bool {
        if !ScreenIntentResolver.buttons(in: snapshot.elements, named: ScreenControlVocabulary.exitFullScreen).isEmpty { return true }
        guard presence(in: snapshot) == .player, let player = player(in: snapshot)?.frame,
              let window = snapshot.elements.first(where: { $0.role == .window || $0.rawRole == "AXWindow" })?.frame,
              let seen = player.intersection(window) else { return false }
        return seen.size.width >= window.size.width * 0.97 && seen.size.height >= window.size.height * 0.97
    }

    /// A page with the browser's bars over it, or a window that touches no edge of a screen: nothing is in full screen there.
    static func isAPageInAWindow(_ snapshot: AccessibilitySnapshot) -> Bool {
        guard let window = snapshot.elements.first(where: { $0.role == .window || $0.rawRole == "AXWindow" })?.frame else { return false }
        if let page = snapshot.elements.first(where: { $0.rawRole == "AXWebArea" })?.frame {
            return page.size.height < window.size.height * 0.97
        }
        let shape = window.size.height > 0 ? window.size.width / window.size.height : 0
        let hasTheShapeOfAScreen = [16.0 / 9, 16.0 / 10].contains { abs(shape - $0) < 0.02 }
        return window.minX != 0 && window.minY > 0 && !hasTheShapeOfAScreen
    }

    private static func isNamedLikeOne(_ element: ScreenElement) -> Bool {
        ScreenControlVocabulary.mentions(playerNames, in: ScreenIntentResolver.names(of: element))
    }

    /// The player on screen: the largest passive surface named like one and wide like one, or else the largest
    /// with the shape of a 16:9 video.
    static func player(in snapshot: AccessibilitySnapshot) -> ScreenElement? { player(among: snapshot.elements) }

    /// Whether `element` is one of the controls drawn on the player at `frame`, or right under it. With no player found, any is.
    static func isOnThePlayer(_ element: ScreenElement, _ frame: Rect?) -> Bool {
        guard let frame, let center = element.frame?.center else { return true }
        return center.x >= frame.minX && center.x <= frame.maxX && center.y >= frame.minY && center.y <= frame.maxY + barUnderThePlayer
    }

    private static let barUnderThePlayer: Double = 48

    static func player(among elements: [ScreenElement]) -> ScreenElement? {
        func shape(_ element: ScreenElement) -> Double {
            guard let size = element.frame?.size, size.height > 0 else { return 0 }
            return size.width / size.height
        }
        func area(_ element: ScreenElement) -> Double {
            (element.frame?.size.width ?? 0) * (element.frame?.size.height ?? 0)
        }
        let surfaces = elements.filter { element in
            guard [.group, .image, .other].contains(element.role), element.rawRole != "AXWebArea",
                  let size = element.frame?.size else { return false }
            return size.width >= minimumWidth && size.height >= minimumHeight
        }
        // A column or a whole page may carry "video" in its name too: a player is wider than it is tall.
        let named = surfaces.filter {
            (1.2...2.6).contains(shape($0)) && isNamedLikeOne($0)
        }
        if let player = named.max(by: { area($0) < area($1) }) { return player }
        return surfaces.filter { (1.70...1.85).contains(shape($0)) }.max { area($0) < area($1) }
    }

    /// The pointer goes into the player and then down to where the control bar is drawn: two moves, so there is
    /// motion even when it was already resting there, and it ends where the controls stay up. A player scrolled
    /// partly out of the page is aimed at where it shows.
    static func reveal(over player: ScreenElement, in snapshot: AccessibilitySnapshot) -> [Action] {
        guard let frame = player.frame else { return [] }
        let page = snapshot.elements.first { $0.rawRole == "AXWebArea" }?.frame
            ?? snapshot.elements.first { $0.role == .window }?.frame
        let top = max(frame.minY, page?.minY ?? frame.minY)
        let bottom = min(frame.maxY, page?.maxY ?? frame.maxY)
        let left = max(frame.minX, page?.minX ?? frame.minX)
        let right = min(frame.maxX, page?.maxX ?? frame.maxX)
        guard bottom - top >= 40, right - left >= 40 else { return [] }
        let x = left + (right - left) / 2
        let inside = top + (bottom - top) * 0.7
        let bar = bottom - min(30, (bottom - top) * 0.1)
        return [.moveMouse(to: Point(x: x, y: inside)), .moveMouse(to: Point(x: x, y: bar)),
                .wait(milliseconds: revealMilliseconds)]
    }

    static let revealMilliseconds = 300

    /// What a click on the bar found drawn over it: the player around the bar, or, when nothing on screen looks like one,
    /// the picture a bar that wide goes under.
    static func player(around snapshot: AccessibilitySnapshot) -> ScreenElement? {
        if let player = player(in: snapshot) { return player }
        guard case let .actions(actions) = ScreenIntentResolver().resolve(.seek(fraction: 0.5), on: snapshot),
              case let .click(.point(point), _, _)? = actions.first,
              let bar = snapshot.elements.first(where: { $0.role == .slider && $0.frame?.contains(point) == true })?.frame
        else { return nil }
        let height = bar.size.width * 9 / 16
        return ScreenElement(id: ElementID(rawValue: "player"), role: .group, rawRole: "AXGroup",
                             frame: Rect(x: bar.minX, y: bar.maxY - height, width: bar.size.width, height: height),
                             app: snapshot.app)
    }

    static let underWindowNote = "Another window is drawn over the player's control, so it cannot be clicked, and the control "
        + "did not move by itself. Nothing was changed. Find another way, or say it cannot be done."

    /// For the model that takes the request over.
    static let coveredNote = "The click on the player's control was refused twice because something else is drawn over it, also "
        + "after moving the pointer over the player. Nothing was changed. Find another way, or say it cannot be done."
}
