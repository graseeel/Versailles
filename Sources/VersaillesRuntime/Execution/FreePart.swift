import VersaillesCore

/// Where a target with other windows over it can still be reached. Pure: frames in, a point out; whoever uses the point
/// checks it as any other.
enum FreePart {
    /// Smaller than this, a free part is a line nobody would aim at.
    static let leastSide = 2.0

    /// The centre of `target` when no window is over it, else the centre of its largest free part. Nil: all covered.
    static func point(of target: Rect, under windows: [Rect]) -> Point? {
        if !windows.contains(where: { $0.contains(target.center) }) { return target.center }
        return largest(of: target, under: windows)?.center
    }

    /// The largest rectangle of `target` that no window touches.
    static func largest(of target: Rect, under windows: [Rect]) -> Rect? {
        let over = windows.compactMap { $0.intersection(target) }.filter { $0.size.width > 0 && $0.size.height > 0 }
        // The sides of a largest free rectangle lie on the sides of the target or of a window.
        let xs = Set([target.minX, target.maxX] + over.flatMap { [$0.minX, $0.maxX] }).sorted()
        let ys = Set([target.minY, target.maxY] + over.flatMap { [$0.minY, $0.maxY] }).sorted()
        var best: Rect?
        for (i, left) in xs.enumerated() {
            for right in xs[(i + 1)...] where right - left >= leastSide {
                for (j, top) in ys.enumerated() {
                    for bottom in ys[(j + 1)...] where bottom - top >= leastSide {
                        let size = (right - left) * (bottom - top)
                        guard size > (best.map { $0.size.width * $0.size.height } ?? 0),
                              !over.contains(where: {
                                  $0.minX < right && $0.maxX > left && $0.minY < bottom && $0.maxY > top
                              }) else { continue }
                        best = Rect(x: left, y: top, width: right - left, height: bottom - top)
                    }
                }
            }
        }
        return best
    }

    /// Free places of a page to turn the wheel over, nearest to `point` first and spread over all of it.
    static func places(in page: Rect, under windows: [Rect], near point: Point, limit: Int = 8) -> [Point] {
        let shares = [0.1, 0.3, 0.5, 0.7, 0.9]
        func distance(_ other: Point) -> Double {
            (other.x - point.x) * (other.x - point.x) + (other.y - point.y) * (other.y - point.y)
        }
        let spread = shares.flatMap { x in
            shares.map { Point(x: page.minX + x * page.size.width, y: page.minY + $0 * page.size.height) }
        }
        let free = spread.filter { place in !windows.contains { $0.contains(place) } }.sorted { distance($0) < distance($1) }
        // The middle of the largest free part too: with little of the page left, the grid may miss it.
        let middle = largest(of: page, under: windows).map { [$0.center] } ?? []
        return Array((free.prefix(max(0, limit - 1)) + middle).prefix(limit))
    }

    /// The free place of a horizontal bar nearest to `x`, on its centre line, a little away from the window beside it.
    static func along(_ bar: Rect, nearest x: Double, under windows: [Rect]) -> Point? {
        let y = bar.center.y, margin = 4.0
        let low = bar.minX + 1, high = bar.maxX - 1
        guard high > low else { return nil }
        let over = windows.filter { $0.minY - 1 <= y && $0.maxY + 1 >= y && $0.maxX > low && $0.minX < high }
        let wanted = min(max(x, low), high)
        let ends = [wanted] + over.flatMap { [$0.minX - margin, $0.maxX + margin] }
        return ends.filter { end in
            end >= low && end <= high && !over.contains { end > $0.minX - margin && end < $0.maxX + margin }
        }.min { abs($0 - wanted) < abs($1 - wanted) }.map { Point(x: $0, y: y) }
    }

    /// How far the page has to move, down positive, for all of `target` to leave the windows over it and stay inside
    /// `page`: the shorter way. Nil when no way does.
    static func shift(of target: Rect, under windows: [Rect], within page: Rect) -> Double? {
        let margin = 12.0
        let beside = windows.filter { $0.minX < target.maxX && $0.maxX > target.minX }
        let ways = beside.flatMap { [$0.minY - margin - target.maxY, $0.maxY + margin - target.minY] }
        return ways.filter { way in
            let (top, bottom) = (target.minY + way, target.maxY + way)
            return top >= page.minY && bottom <= page.maxY && !beside.contains { $0.minY < bottom && $0.maxY > top }
        }.min { abs($0) < abs($1) }
    }
}
