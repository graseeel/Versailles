/// The waits inside one click: short enough not to be felt, long enough for controls that react to the press
/// and the release separately.
///
/// A press and its release posted in the same instant are missed by some controls (sliders, custom buttons in
/// web views); a double click whose two clicks arrive together can read as one. The values are those a quick
/// finger produces: ~28 ms held, ~80 ms between the clicks of a double click, well inside the system's
/// double-click interval (`NSEvent.doubleClickInterval`, 500 ms by default).
public enum ClickPacing {
    /// Between a button going down and coming back up.
    public static let pressHold: Duration = .milliseconds(28)
    /// Between the release of one click and the press of the next, in a double or triple click.
    public static let betweenClicks: Duration = .milliseconds(80)
    /// How late a wait may end. Without it the system may coalesce the timer and a 28 ms hold became ~55 ms
    /// (measured, 21/12/2026); `Clock.sleep(for:tolerance:)` asks for a tight one.
    public static let tolerance: Duration = .milliseconds(2)

    /// How long a click with `count` presses spends waiting, in all.
    public static func total(count: Int) -> Duration {
        guard count >= 1 else { return .zero }
        return pressHold * count + betweenClicks * (count - 1)
    }
}
