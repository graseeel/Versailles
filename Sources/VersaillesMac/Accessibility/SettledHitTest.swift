import VersaillesCore

/// Whether a point reaches an element, asked of an application whose first answer may be old or a guess.
///
/// A browser built on Chromium answers a hit test at once with what it already knows: what the last question found,
/// while the point is inside that, else a guess by the boxes of the page. What is really drawn there is looked up
/// meanwhile and only serves the next question; for a part of a slider it is thrown away. So after one question that
/// found the page itself, every point of a progress bar answers "the page" for good, and a bar with something over it
/// answers "the bar" at first.
enum SettledHitTest {
    /// How long the application gets to find what is really at a point: 3 to 10 ms, and up to 40 on a busy page.
    static let lookup = Duration.milliseconds(25)
    /// How many controls elsewhere are asked about before the element counts as covered.
    static let tries = 3
    /// How many answers in a row have to name the element after the first one.
    static let confirmations = 2

    /// After an answer that is not the element: a question about a small control elsewhere takes the old answer away, and
    /// the point is asked about again. Asking presses and moves nothing.
    static func reaches(
        clearing places: [Point], ask: (Point) throws -> Void, isReached: () throws -> Bool,
        sleep: (Duration) async throws -> Void
    ) async throws -> Bool {
        for place in places.prefix(tries) {
            try ask(place)
            try await sleep(lookup)
            if try isReached() { return try await holds(isReached: isReached, sleep: sleep) }
        }
        return false
    }

    /// After an answer that is the element: what is drawn over it is only named by the answers that follow.
    static func holds(isReached: () throws -> Bool, sleep: (Duration) async throws -> Void) async throws -> Bool {
        for _ in 0..<confirmations {
            try await sleep(lookup)
            guard try isReached() else { return false }
        }
        return true
    }

    /// Whether the application answers `holder`, which holds the bar, for its other controls too: its hit test stops at the player
    /// and says nothing of what is drawn in it, as with the browser's own `<video controls>`. With something over the bar alone,
    /// the other controls still answer for themselves. The first answers may be old ones or guesses: only what stays counts.
    static func isBlind(
        inside places: [Point], ask: (Point) async throws -> Void, answersTheHolder: (Point) async throws -> Bool,
        sleep: (Duration) async throws -> Void
    ) async throws -> Bool {
        guard !places.isEmpty else { return false }
        for place in places.prefix(blindPlaces) {
            try await ask(place)
            var inARow = 0
            for _ in 0..<blindReadings where inARow < confirmations {
                try await sleep(lookup)
                inARow = try await answersTheHolder(place) ? inARow + 1 : 0
            }
            guard inARow == confirmations else { return false }
        }
        return true
    }

    /// Whether what answers for `bar` can be the player it is of. A layer that the application does not name (the shade behind a notice,
    /// an advertisement) answers as what is under it: the page, or whatever box holds the player with other things. So the answer counts
    /// only from a box as wide as a player with that bar, and with the bar at its foot. In doubt the bar is covered.
    static func isAPlayer(role: String?, frame: Rect?, of bar: Rect?) -> Bool {
        guard let role, !pages.contains(role), let frame, let bar, bar.size.width > 0 else { return false }
        return frame.size.width <= bar.size.width * widest + 2 * margin && frame.size.height <= max(frame.size.width * tallest, bar.size.width)
            && bar.center.y <= frame.maxY && frame.maxY - bar.center.y <= footOfAPlayer
    }

    private static let pages: Set<String> = ["AXWebArea", "AXWindow", "AXScrollArea", "AXSheet", "AXApplication"]
    /// Of the width of the bar: beside it there may be a time and a button or two.
    private static let widest = 1.3
    private static let margin: Double = 24
    /// A video made with a phone standing up.
    private static let tallest = 1.9
    private static let footOfAPlayer: Double = 90

    private static let blindPlaces = 2
    /// How many answers about one place are waited for, on a page that is busy.
    private static let blindReadings = 5

    /// The middle of the small controls nearest to `point`, outside `target`: what is found there is not found again at the
    /// point. Another slider would leave the old answer where it is.
    static func places(on screen: [ScreenElement], awayFrom target: Rect?, point: Point) -> [Point] {
        let window = screen.first { $0.role == .window || $0.rawRole == "AXWindow" }?.frame
        return screen.compactMap { element -> Point? in
            guard small.contains(element.role), let frame = element.frame, !frame.contains(point),
                  (4...largest).contains(frame.size.width), (4...largest).contains(frame.size.height),
                  target?.contains(frame.center) != true, window?.contains(frame.center) != false else { return nil }
            return frame.center
        }
        .sorted { distance($0, point) < distance($1, point) }
        .prefix(tries).map { $0 }
    }

    private static let small: Set<ElementRole> = [.button, .checkbox, .link]
    private static let largest: Double = 160

    private static func distance(_ a: Point, _ b: Point) -> Double {
        (a.x - b.x) * (a.x - b.x) + (a.y - b.y) * (a.y - b.y)
    }
}
