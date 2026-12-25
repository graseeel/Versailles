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

    /// "Avança 30 segundos", "volta um pouco": so much from where the media is, and not a place it has ("vai pro minuto dois").
    static func countsFromWhereItIs(_ transcript: Transcript) -> Bool {
        guard need(of: transcript) == .relativePosition else { return false }
        if case .seekTo = FastPathEngine().evaluate(transcript: transcript, sessionOpen: true, snapshot: nil, lastActionLine: nil).intent { return false }
        return true
    }

    /// A play or a pause: the request for which the system is asked whether something is playing.
    static func playsOrPauses(_ transcript: Transcript) -> Bool {
        if case .media = FastPathEngine().evaluate(transcript: transcript, sessionOpen: true, snapshot: nil,
                                                   lastActionLine: nil).intent { return true }
        return FastPathEngine().saysPlayOrPause(transcript)
    }

    /// A play or a pause of what is seen ("pausa o vídeo", "continua o filme").
    static func playOrPauseOfTheVideo(_ transcript: Transcript) -> ScreenIntent.MediaCommand? {
        let grammar = FastPathEngine()
        guard grammar.namesWhatIsSeen(transcript), case let .media(command)? = grammar.evaluate(
            transcript: transcript, sessionOpen: true, snapshot: nil, lastActionLine: nil).intent, [.play, .pause].contains(command) else { return nil }
        return command
    }

    /// The player of the page in front, when nothing tells whether it plays: its buttons are away.
    static func playerThatSaysNothing(in snapshot: AccessibilitySnapshot) -> ScreenElement? {
        let own = snapshot.elements.filter { $0.subrole != ScreenElement.floatingPlayerSubrole }
        guard ScreenIntentResolver.buttons(in: own, named: ScreenControlVocabulary.pause.union(ScreenControlVocabulary.play)).isEmpty else { return nil }
        return player(in: snapshot)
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

    static func presence(in snapshot: AccessibilitySnapshot) -> PlayerOnScreen.Presence {
        PlayerOnScreen.presence(among: snapshot.elements)
    }

    /// Whether the player is all there is to see: in full screen, "vai pro final" has no page to be about. Its button says
    /// so, or, with the controls hidden, it covers the whole window.
    static func fillsTheWindow(_ snapshot: AccessibilitySnapshot) -> Bool {
        if !ScreenIntentResolver.buttons(in: snapshot.elements, named: ScreenControlVocabulary.exitFullScreen).isEmpty { return true }
        // Nothing else is there to be asked about; whether it is a player, its controls say when they come.
        if PlayerOnScreen.alone(among: snapshot.elements) != nil { return true }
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

    static func player(in snapshot: AccessibilitySnapshot) -> ScreenElement? { player(among: snapshot.elements) }

    /// Whether `element` is one of the controls drawn on the player at `frame`, or right under it. With no player found, any is.
    static func isOnThePlayer(_ element: ScreenElement, _ frame: Rect?) -> Bool {
        guard let frame, let center = element.frame?.center else { return true }
        return center.x >= frame.minX && center.x <= frame.maxX && center.y >= frame.minY && center.y <= frame.maxY + barUnderThePlayer
    }

    private static let barUnderThePlayer: Double = 48

    static func player(among elements: [ScreenElement]) -> ScreenElement? { PlayerOnScreen.surface(among: elements) }

    /// For words that name the media ("o meio do vídeo") where nothing looks like a player: the largest box of the page with nothing
    /// to read in it nor to press but the controls of a player. A video of any shape, without a name, is one; the pointer over it presses
    /// nothing.
    static func likelyPlayer(in snapshot: AccessibilitySnapshot) -> ScreenElement? {
        if let player = player(in: snapshot) { return player }
        let elements = snapshot.elements
        guard let start = elements.firstIndex(where: { $0.rawRole == "AXWebArea" }), let page = elements[start].frame else { return nil }
        func shown(_ index: Int) -> Double { elements[index].frame?.intersection(page).map { $0.size.width * $0.size.height } ?? 0 }
        let boxes = elements.indices.dropFirst(start + 1).filter { index in
            guard let size = elements[index].frame?.size, size.width >= 200, size.height >= 110 else { return false }
            return PlayerOnScreen.saysNothing(elements[index])
                && elements[(index + 1)...].prefix { $0.depth > elements[index].depth }.allSatisfy { PlayerOnScreen.saysNothing($0) || isAPlayersControl($0) }
        }
        return boxes.max { shown($0) < shown($1) }.map { elements[$0] }
    }

    private static func isAPlayersControl(_ element: ScreenElement) -> Bool {
        if PlayerOnScreen.isProgressBar(element) { return true }
        let names = ControlName.all(of: element)
        return [.button, .checkbox].contains(element.role) && !names.isEmpty && names.allSatisfy(ScreenControlVocabulary.isOnlyAPlayersControl)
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
    /// How long a player that was just started is given to draw its controls, each time it is looked at.
    static let startMilliseconds = 500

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

    /// Other places of the bar for a click whose own is taken by something of the player: another height at the same second
    /// (a bar is some points tall) and, when no exact time was asked for, the nearest one beside it, up to a hundredth of the
    /// bar away. None under what holds the whole bar.
    static func places(beside point: Point, on bar: Rect, under cover: Rect?, mayMove: Bool) -> [Point] {
        let heights = [bar.maxY - 1, bar.minY + 1].filter { $0 > bar.minY && $0 < bar.maxY && abs($0 - point.y) >= 1 }
        var places = heights.map { Point(x: point.x, y: $0) }
        if mayMove {
            let reach = bar.size.width / 100
            let sides = cover.map { [$0.minX - 2, $0.maxX + 2] } ?? [point.x + reach, point.x - reach]
            places += sides.filter { abs($0 - point.x) <= reach && $0 > bar.minX && $0 < bar.maxX }
                .sorted { abs($0 - point.x) < abs($1 - point.x) }.map { Point(x: $0, y: point.y) }
        }
        return Array(places.filter { cover?.contains($0) != true }.prefix(3))
    }

    static let underWindowNote = "Another window is drawn over the player's control, so it cannot be clicked, and the control "
        + "did not move by itself. Nothing was changed. " + whereAPlaceIs + "Find another way, or say it cannot be done."

    /// For the model that takes the request over.
    static let coveredNote = "The click on the player's control was refused twice because something else is drawn over it, also "
        + "after moving the pointer over the player. Nothing was changed. " + whereAPlaceIs
        + "Find another way, or say it cannot be done."

    /// The bar never showed up.
    static let missingBarNote = "The player's progress bar is not on screen, also after moving the pointer over what looks like the "
        + "player. Nothing was changed. " + whereAPlaceIs + "Bring the bar up and act on it, or say it cannot be done."

    /// Neither the bar nor a pause button: what was never started has none, and its play button may be only drawn on the picture. Whether it is
    /// there is said in so many words: told only that the media may be waiting, a model clicks on one that plays.
    static let notStartedNote = "The player's progress bar is not on screen, also after moving the pointer over what looks like the "
        + "player, and neither is a pause button: the media may not have been started. Nothing was changed. " + barOfAPlace
        + "Look at the picture of the media in the screenshot. With a play button (a triangle) drawn on it, it waits to be played: click on that "
        + "button once, and nothing else: the bar comes up then, and the media is taken to the place asked for by itself. With none drawn on "
        + "it, it is playing, and a click there would pause it: never click on the picture then, bring the bar up and act on it, or say it cannot be done."

    static let pictureNote = "Your click was on the picture of the player and was not run. " + whereAPlaceIs
        + "If no such slider is on screen, say it cannot be done."

    /// Whether a click by `action` falls on the picture of the player: on no control, and not at its foot, where the bar is drawn
    /// even when the tree does not have it.
    static func isOnThePicture(_ action: Action, in snapshot: AccessibilitySnapshot?) -> Bool {
        guard let snapshot, case let .click(target, _, _) = action, let picture = likelyPlayer(in: snapshot)?.frame else { return false }
        let point: Point
        switch target {
        case let .point(place): point = place
        case let .element(id):
            guard let element = snapshot.elements.first(where: { $0.id == id }), !element.role.isControl,
                  let center = element.frame?.center else { return false }
            point = center
        case .focused: return false
        }
        return picture.contains(point) && point.y < picture.minY + picture.size.height * 0.8
            && !snapshot.elements.contains { $0.role.isControl && $0.frame?.contains(point) == true }
    }

    /// Whether a click on the picture may be what starts the media: nothing on screen says that it was started already. One that fills the
    /// screen was, and only hides its controls.
    static func mayNotHaveStarted(in snapshot: AccessibilitySnapshot) -> Bool {
        isMissing(.position, in: snapshot) && ScreenIntentResolver.buttons(in: snapshot.elements, named: ScreenControlVocabulary.pause).isEmpty
            && !fillsTheWindow(snapshot)
    }

    /// Whether `action` cannot have moved the media.
    static func leavesTheMediaThere(_ action: Action) -> Bool {
        switch action {
        case .moveMouse, .scroll, .wait: true
        default: false
        }
    }

    /// Whether the bar on `snapshot` settles the place `transcript` asks for, with no model asked.
    static func isSettledByTheBar(_ transcript: Transcript, on snapshot: AccessibilitySnapshot) -> Bool {
        let intent = FastPathEngine().evaluate(transcript: transcript, sessionOpen: true, snapshot: nil, lastActionLine: nil).intent
        switch intent {
        case .seek, .skip, .seekTo:
            guard let intent, case .actions = ScreenIntentResolver().resolve(intent, on: snapshot) else { return false }
            return true
        default: return false
        }
    }

    /// "The middle of the video" is a time, and the middle of its picture is a button.
    private static let whereAPlaceIs = barOfAPlace + "Never click on the picture for it, that only plays or pauses. "
    private static let barOfAPlace = "A place of the media (its middle, a minute) is a place of its progress bar, the time slider. "
}

/// The bar's own value, and the keys a slider has to take (Home, End, Page Up, Page Down, arrows), for a place far from where
/// the media is. How far a page and an arrow go is not known before the first ones: it is read from the bar.
enum ProgressBarKeys {
    /// The most keys one request sends together.
    static let most = 60

    /// The value of the bar at `goal` seconds, in the unit of the bar: seconds, or a share between its ends.
    static func value(for goal: Int, of total: Int, on bar: ScreenElement) -> String? {
        guard let low = bar.minValue, let high = bar.maxValue, high > low, total > 0, bar.value.flatMap(Double.init) != nil else { return nil }
        let value = low + (high - low) * min(max(Double(goal) / Double(total), 0), 1)
        return high - low >= 100 && value == value.rounded() ? String(Int(value)) : String(value)
    }

    enum First: Equatable { case home, end, page }

    /// What the way to `goal` begins with. The end is only for who asked for it: passing by it ends the media, and some
    /// players then start it over.
    static func first(from now: Int, to goal: Int, total: Int) -> First {
        if goal >= total - 1 { return .end }
        return goal <= 1 || goal < abs(goal - now) ? .home : .page
    }

    /// The media goes on playing between two readings: a page a second off a number of steps is that number of them.
    static func whole(_ page: Int, of step: Int?) -> Int {
        guard let step, step > 2 else { return page }
        let whole = Int((Double(page) / Double(step)).rounded()) * step
        return whole > 0 && abs(whole - page) <= 1 ? whole : page
    }

    /// The pages and arrows that end nearest to `goal`, never by the end; negative for back. Nil: too many of them.
    static func plan(from now: Int, to goal: Int, page: Int, step: Int?, total: Int) -> (pages: Int, steps: Int)? {
        guard page > 0 else { return nil }
        var pages = Int((Double(goal - now) / Double(page)).rounded())
        if pages > 0, now + pages * page >= total - 1 { pages -= 1 }
        let rest = goal - now - pages * page
        let steps = step.map { Int((Double(rest) / Double(max($0, 1))).rounded()) } ?? 0
        return abs(pages) + abs(steps) <= most ? (pages, steps) : nil
    }
}
