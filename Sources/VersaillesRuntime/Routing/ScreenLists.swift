import Foundation
import VersaillesCore

/// The lists of one reading of the screen, each worked out once: a request asks for the same ones many times, from the way it is routed to
/// the check of its click.
final class ScreenLists: @unchecked Sendable {
    enum Kind: Hashable { case titleLinks, media, cards, titles, playable, shown, isTheList, doubtful, timedRows }

    private let snapshot: AccessibilitySnapshot
    private let lock = NSRecursiveLock()
    private var found: [Kind: Any] = [:]

    private init(_ snapshot: AccessibilitySnapshot) { self.snapshot = snapshot }

    private func isOf(_ other: AccessibilitySnapshot) -> Bool {
        snapshot.focusedElement == other.focusedElement && snapshot.truncated == other.truncated && snapshot.offscreenLeftOut == other.offscreenLeftOut
            && snapshot.elements == other.elements
    }

    /// What `work` finds, or found before.
    func once<T>(_ kind: Kind, _ work: () -> T) -> T {
        lock.withLock {
            if let known = found[kind] as? T { return known }
            let list = work()
            found[kind] = list
            return list
        }
    }

    // MARK: - The last readings

    final class Last: @unchecked Sendable {
        let lock = NSLock()
        var lists: [ScreenLists] = []
    }
    /// The app's. A test passes one of its own: tests that run beside it push its readings out of this one.
    static let shared = Last()

    /// Those of `snapshot`. The screen before and the one after a step are both asked about, and no other.
    static func of(_ snapshot: AccessibilitySnapshot, in last: Last = shared) -> ScreenLists {
        last.lock.withLock {
            if let known = last.lists.firstIndex(where: { $0.isOf(snapshot) }) {
                let lists = last.lists.remove(at: known)
                last.lists.append(lists)
                return lists
            }
            let lists = ScreenLists(snapshot)
            last.lists = last.lists.suffix(1) + [lists]
            return lists
        }
    }
}

/// Frames by their top edge, to look only at those near a height and not at all of them.
struct FramesByHeight {
    private let sorted: [(top: Double, index: Int)]
    private let tallest: Double

    init(_ frames: [Rect]) {
        sorted = frames.enumerated().map { ($0.element.minY, $0.offset) }.sorted { $0.0 < $1.0 }
        tallest = frames.map(\.size.height).max() ?? 0
    }

    /// The indexes of those that may reach into `top...bottom`, in their own order.
    func near(_ top: Double, _ bottom: Double) -> [Int] {
        var low = 0, high = sorted.count
        while low < high {
            let middle = (low + high) / 2
            if sorted[middle].top < top - tallest { low = middle + 1 } else { high = middle }
        }
        return sorted[low...].prefix { $0.top <= bottom }.map(\.index).sorted()
    }
}

// MARK: - The page's own list

extension OrdinalTargeting {
    /// Whether the videos are what the page lists, for a request that says no thing ("o primeiro") or one that may be anything ("o primeiro
    /// resultado"). A row of them among results or headlines is not, nor are they behind a menu, a notice or suggestions that are open.
    static func videosAreTheList(in snapshot: AccessibilitySnapshot) -> Bool {
        ScreenLists.of(snapshot).once(.isTheList) {
            guard playable(in: snapshot).count > 1 else { return false }
            // With those below the fold, which are of the same list.
            let titles = readTitles(in: snapshot), own = Set(titles.map(\.element.id))
            let videos = titles + videoCards(in: snapshot).filter { !own.contains($0.element.id) }
            return !isSomethingOpen(over: videos, in: snapshot) && !isAmongOthers(videos, in: snapshot) && !hasTimedRows(in: snapshot)
        }
    }

    /// Whether the page also lists things that last, in rows that are none of its cards: the songs of an artist, over a row of clips. A player
    /// has its two times in one row.
    static func hasTimedRows(in snapshot: AccessibilitySnapshot) -> Bool {
        ScreenLists.of(snapshot).once(.timedRows) {
            let titles = readTitles(in: snapshot), own = Set(titles.map(\.element.id)), cards = (titles + videoCards(in: snapshot)).map(\.extent)
            let lengths = snapshot.elements.compactMap { element -> Rect? in
                guard let frame = element.frame, frame.size.width > 0, frame.size.height > 0, frame.size.height < 80, !own.contains(element.id),
                      let text = LocalTargetWords.visibleText(element) ?? (element.role == .staticText ? element.value : nil),
                      isALength(text) || element.role != .staticText && (PageText.of(text).endsWithLength || PageText.of(text).length != nil),
                      !cards.contains(where: { $0.contains(frame.center) }) else { return nil }
                return frame
            }
            return lengths.contains { one in lengths.contains { abs($0.maxX - one.maxX) <= 12 && $0.minY >= one.maxY } }
        }
    }

    // MARK: What may be one of them

    /// Whether the one at `position` is another if something that says too little counts, or does not.
    static func isInDoubt(_ position: Int, on snapshot: AccessibilitySnapshot) -> Bool {
        let doubtful = doubtful(in: snapshot), own = Set(doubtful.map(\.element.id))
        guard !doubtful.isEmpty else { return false }
        let all = readingOrder(playable(in: snapshot).filter { !own.contains($0.element.id) } + doubtful).map { own.contains($0.element.id) }
        return position == OrdinalReference.last ? all.last == true : all.prefix(position).contains(true)
    }

    /// Among the videos, or over them: a card with the mark of an ad in the middle of its words, and something bigger that opens and has no
    /// length on it, as a live one, a premiere or one that plays by itself.
    private static func doubtful(in snapshot: AccessibilitySnapshot) -> [Candidate] {
        ScreenLists.of(snapshot).once(.doubtful) {
            let videos = videoCards(in: snapshot), cards = videos.isEmpty ? mediaItems(in: snapshot) : videos
            return cards.filter(mayBeAnAd) + bigger(than: cards, in: snapshot)
        }
    }

    /// By its shape: a banner and the cover of a page are wider, and whose page it is has a square or a round picture.
    private static func bigger(than cards: [Candidate], in snapshot: AccessibilitySnapshot) -> [Candidate] {
        let widths = cards.map(\.frame.size.width).sorted()
        guard !widths.isEmpty else { return [] }
        let usual = widths[widths.count / 2], byID = Dictionary(snapshot.elements.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let own = Set((cards + readTitles(in: snapshot)).flatMap { [$0.element.id, $0.picture?.id, $0.title?.id].compactMap { $0 } })
        let titles = titleLinks(in: snapshot).filter { !own.contains($0.element.id) }
        let found = snapshot.elements.enumerated().compactMap { index, element -> Candidate? in
            guard [.link, .button, .group, .image, .other].contains(element.role), element.rawRole != "AXWebArea", element.isEnabled, !own.contains(element.id),
                  let frame = element.frame, frame.size.width > usual * 1.15, frame.size.height >= 80, (1.25...2.4).contains(frame.size.width / frame.size.height),
                  // Over some of the cards, or a link beside them, and not what holds one or is drawn on one.
                  cards.contains(where: { card in
                      card.frame.minY >= frame.maxY - 8 ? card.frame.minX < frame.maxX && card.frame.maxX > frame.minX
                          : element.role == .link && card.frame.minY >= frame.minY - 8
                  }), !cards.contains(where: { $0.frame.contains(frame.center) || frame.contains($0.frame.center) }),
                  !isInPageLevelPart(element, byID: byID) else { return nil }
            let title = titles.first { isUnder($0.frame, frame) }
            let opens = [.link, .button].contains(element.role) || element.role == .group && element.actions.contains("AXPress")
            guard opens || title != nil || PlayerOnScreen.isNamedLikeOne(element) else { return nil }
            return Candidate(element: element, frame: frame, text: LocalTargetWords.visibleText(element) ?? "", index: index, picture: element, title: title?.element)
        }
        guard !found.isEmpty else { return [] }
        let ads = advertisementIndexes(in: found + cards, snapshot: snapshot)
        return found.indices.filter { !ads.contains($0) && ListInSight([found[$0].element], in: snapshot)?.places.first != .hidden }.map { found[$0] }
    }

    /// More titles of something else than videos, or a list of something else that starts above them.
    private static func isAmongOthers(_ videos: [Candidate], in snapshot: AccessibilitySnapshot) -> Bool {
        let own = Set(videos.flatMap { [$0.element.id, $0.picture?.id, $0.title?.id].compactMap { $0 } }), cards = extents(of: videos, snapshot: snapshot)
        let byHeight = FramesByHeight(cards), heights = videos.indices.map { (videos[$0].title?.frame ?? cards[$0]).size.height }
        let others = titleLinks(in: snapshot).filter { link in
            guard !own.contains(link.element.id) else { return false }
            // "Há 2 semanas", on a comment, is no title.
            let words = PageText.of(link.text).words
            if words.count <= 4, words.contains(where: { $0.contains(where: \.isNumber) }) { return false }
            return !byHeight.near(link.frame.minY - 60, link.frame.maxY).contains { index in
                // Whose it is, inside the card or in the line under its title.
                let card = cards[index]
                return card.contains(link.frame.center) || link.frame.minY >= card.maxY - 4 && link.frame.minY - card.maxY <= 60
                    && link.frame.minX >= card.minX - 60 && link.frame.minX < card.maxX && link.frame.size.height <= heights[index]
            }
        }
        guard others.count <= videos.count, let top = cards.map(\.minY).min() else { return true }
        // Right above a row is what the row is called.
        let listed = others.map(\.frame).filter { link in
            !cards.contains { $0.minY - link.maxY <= 80 && $0.minY >= link.maxY - 4 && link.minX < $0.maxX && link.maxX > $0.minX }
        }
        // With the rest of the page not read, one alone may start a list.
        let isPart = snapshot.truncated || snapshot.offscreenLeftOut == true
        return listed.contains { link in
            link.minY < top - 4 && (isPart || listed.contains { $0 != link && abs($0.minX - link.minX) <= 24 && isAlike($0.size.height, link.size.height) })
        }
    }

    /// A dialog, a menu, or a list drawn over the videos or hanging from the field being written in: what is said with no name is of it.
    private static func isSomethingOpen(over videos: [Candidate], in snapshot: AccessibilitySnapshot) -> Bool {
        let byID = Dictionary(snapshot.elements.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var around: Set<ElementID> = []
        for video in videos {
            var next = video.element.parent
            while let id = next, around.insert(id).inserted { next = byID[id]?.parent }
        }
        let page = snapshot.elements.first { $0.rawRole == "AXWebArea" }?.frame
        let field = snapshot.elements.first { ($0.isFocused || $0.id == snapshot.focusedElement) && [.textField, .comboBox].contains($0.role) }?.frame
        return snapshot.elements.contains { element in
            guard let frame = element.frame, frame.size.width > 0, frame.size.height > 0, !around.contains(element.id) else { return false }
            if ScreenTree.isDialog(element) { return true }
            guard element.role == .menu || element.role == .list, page.map({ $0.contains(frame.center) }) != false, !isInPageLevelPart(element, byID: byID) else { return false }
            if element.role == .menu { return true }
            if let field, abs(frame.minY - field.maxY) <= 24, frame.minX < field.maxX, frame.maxX > field.minX { return true }
            guard frame.size.width <= 0.6 * (page?.size.width ?? .infinity) else { return false }
            // Over the edge of a card: what is of the card is inside it.
            return videos.contains { video in
                let card = video.frame, isApart = frame.maxX <= card.minX + 4 || frame.minX >= card.maxX - 4 || frame.maxY <= card.minY + 4 || frame.minY >= card.maxY - 4
                let isInside = frame.minX >= card.minX - 4 && frame.maxX <= card.maxX + 4 && frame.minY >= card.minY - 4 && frame.maxY <= video.extent.maxY + 80
                return !isApart && !isInside
            }
        }
    }

    static func isAlike(_ lhs: Double, _ rhs: Double) -> Bool { min(lhs, rhs) >= 0.75 * max(lhs, rhs) }
}
