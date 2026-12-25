import Foundation
import VersaillesCore

/// The videos inside the items of a page, as the posts of a feed or the stories of a newspaper, and the controls of each: which one "o
/// vídeo de baixo", "o vídeo da Ana" and "esse vídeo" are about, and what to press on it.
///
/// A player alone in no item is what its page is about, and is closed as it always was (`ScreenIntentResolver`); of two, one has to be
/// chosen too. Nothing here knows a site.
struct VideosOnScreen {
    struct Video: Hashable {
        /// Where it is drawn.
        var surface: ScreenElement
        /// The post it is in, by whom and with what words.
        var item: ItemButtonFinder.Item?
        /// The buttons drawn on it, which most players show only with the pointer over them.
        var controls: [ScreenElement]
        /// Its bar says that some of it has been seen.
        var isUnderWay = false
        /// The time drawn on it is of its first seconds.
        var isAtItsStart = false

        /// It offers to stop. With no button to tell, one whose bar is past the start, for a stopped one shows the button to go on.
        var isPlaying: Bool { has(.pause) || !tells && isUnderWay }
        /// It shows whether it plays.
        var tells: Bool { has(.pause) || has(.play) }
        /// The page tells of no picture: where it is drawn is its row of controls, by one of them.
        var isOnlyItsControls: Bool { controls.contains { $0.id == surface.id } }

        func has(_ control: Control) -> Bool { controls.contains { VideosOnScreen.does($0, control) } }
    }

    enum Move: Hashable {
        case press(ScreenElement)
        /// On the picture itself.
        case click(Point)
        /// It plays already, or is stopped already.
        case alreadySo
        /// None of its controls that would tell is there: the pointer brings them.
        case hidden
    }

    /// What settled which one it is, or why it is none of them. For the log: no word of the screen goes there.
    enum Why: String {
        case playing, hiding, pointer, sight, place, name
        case noScreen, noVideo, lonePlayer, pagePlayer, noSuchPlace, noSuchName, noControl
    }

    /// Those in sight, from the top down.
    let videos: [Video]
    /// What the page itself is about, in none of its items: closed as it always was, and still what "esse vídeo" may mean.
    let pagePlayers: [Video]
    private let finder: ItemButtonFinder
    private let page: Rect?

    init(_ snapshot: AccessibilitySnapshot) {
        finder = ItemButtonFinder(snapshot)
        page = finder.area
        let page = page, finder = finder
        let inSight = Self.surfaces(among: snapshot.elements).compactMap { surface -> Video? in
            guard let frame = surface.frame, let seen = page.map({ frame.intersection($0) }) ?? frame,
                  seen.size.height >= min(Self.leastInSight, frame.size.height) else { return nil }
            let item = finder.item(holding: surface.id)
            let around = (item.map(finder.inside(of:)) ?? snapshot.elements).filter { PlayerControls.isOnThePlayer($0, frame) }
            return Video(surface: surface, item: item, controls: around.filter(Self.isAControl), isUnderWay: around.contains(where: Self.isPastTheStart),
                         isAtItsStart: Self.isAtTheStart(around))
        }
        let inItems = inSight.filter { $0.item != nil }
        // Beside the items, a picture that only has a button to stop it may be anything that moves.
        pagePlayers = inItems.isEmpty ? (inSight.count == 1 ? inSight : [])
            : inSight.filter { $0.item == nil && (PlayerOnScreen.isNamedLikeOne($0.surface) || $0.has(.fullScreen) || $0.has(.leavingFullScreen)) }
        videos = (inItems.isEmpty && inSight.count > 1 ? inSight : inItems).sorted { one, other in
            guard let first = one.surface.frame, let second = other.surface.frame, abs(first.minY - second.minY) > 12 else {
                return (one.surface.frame?.minX ?? 0) < (other.surface.frame?.minX ?? 0)
            }
            return first.minY < second.minY
        }
    }

    /// What `transcript` asks of one of them. "Coloca em tela cheia" names none, and is about what is in front.
    static func request(in transcript: Transcript) -> VideoRequest? {
        let grammar = FastPathEngine()
        if let request = grammar.videoRequest(in: transcript) { return request }
        let intent = grammar.evaluate(transcript: transcript, sessionOpen: true, snapshot: nil, lastActionLine: nil).intent
        return intent == .fullScreen(enter: true) ? VideoRequest(.fullScreen, isUnpointed: true) : nil
    }

    // MARK: - Which one

    /// The one `request` is about. Nil when no post in sight has such a video, and the words mean what they always did. A name is of who
    /// posted it or of what it shows: it chooses, and is never opened.
    func find(_ request: VideoRequest, pointer: Point? = nil) -> Video? { choose(request, pointer: pointer).video }

    /// The same, with what settled it, or why it is none. `looks`: the pointer can still be brought to one, to see whether it plays.
    /// `heard`: the Mac is sending sound out.
    func choose(_ request: VideoRequest, pointer: Point? = nil, looks: Bool = false, heard: Bool = false) -> (video: Video?, why: Why) {
        guard !videos.isEmpty else { return (nil, pagePlayers.isEmpty ? .noVideo : .lonePlayer) }
        func placed(_ video: Video?) -> (video: Video?, why: Why) { (video, video == nil ? .noSuchPlace : .place) }
        switch request.which {
        case .this:
            guard let one = inFront(among: videos + pagePlayers, for: request, pointer: pointer, looks: looks, heard: heard) else { return (nil, .noVideo) }
            return pagePlayers.contains(one.video) ? (nil, .pagePlayer) : (one.video, one.why)
        case .of, .about:
            let items = finder.fitting(request.which, among: videos.compactMap(\.item))
            let named = mostInSight(videos.filter { video in items.contains { $0 == video.item } })
            return (named, named == nil ? .noSuchName : .name)
        case .position(ItemRequest.last), .place(.bottom): return placed(counted(request) { $0.last ?? nil })
        case let .position(position): return placed(counted(request) { $0.indices.contains(position - 1) ? $0[position - 1] : nil })
        case .place(.top): return placed(counted(request) { $0.first ?? nil })
        case .place(.middle): return placed(counted(request) { $0.count % 2 == 1 ? $0[$0.count / 2] : nil } ?? nearestTheMiddle())
        case .place(.other):
            let own = inFront(among: videos, for: VideoRequest(.pause), pointer: pointer, looks: true)?.video
            return placed(mostInSight(videos.filter { $0.surface.id != own?.surface.id }))
        }
    }

    /// The one "esse vídeo" is about: what plays is what is looked at, wherever the mouse was left, and never one that is stopped beside it.
    /// With none, the one pointed at, or the most in sight. To start one, or to click on it, the pointer says more.
    private func inFront(among all: [Video], for request: VideoRequest, pointer: Point?, looks: Bool, heard: Bool = false) -> (video: Video, why: Why)? {
        let largest = all.map(Self.longestSide).max() ?? 0
        let own = all.filter { video in
            // A page plays a small one by itself while the pointer is over it, with no way to stop it nor to fill the screen: it is not the
            // one that was opened.
            guard let pointer, Self.longestSide(video) < Self.ofAPreview * largest, isUnder(pointer, video, wholePost: true) else { return true }
            return video.has(.pause) && (video.has(.fullScreen) || video.has(.leavingFullScreen))
        }
        let under = request.isUnpointed ? nil : pointer.flatMap { pointer in own.first { isUnder(pointer, $0, wholePost: request.isOfThePost) } }
        if let under, [.play, .click].contains(request.act) { return (under, .pointer) }
        // The one pointed at has put its buttons away, as one that plays does: it is looked at before any that tells, which may be a picture that
        // moves and always offers to stop.
        if looks, let under, !under.tells { return (under, .hiding) }
        // One that began when the pointer was brought to it, to see whether it played, did not play: the person did not put it there.
        var playing = request.act == .play ? [] : own.filter { $0.isPlaying && (looks || !$0.isAtItsStart || $0 == under) }
        // What is heard is what is to stop, and a picture that moves in silence is not it: the one that offers to be silenced is, or one that
        // has put its buttons away. Pointed at, the silent one is meant.
        if heard, request.act == .pause, !playing.contains(where: { $0 == under }) {
            let loud = playing.filter { $0.has(.mute) }
            if loud.isEmpty, looks, let one = mostInSight(own.filter { !$0.tells }) { return (one, .hiding) }
            if !loud.isEmpty { playing = loud }
        }
        if let one = playing.first(where: { $0 == under }) ?? mostInSight(playing) { return (one, .playing) }
        // Players put their buttons away only while they play: beside one that shows Play, one that shows neither is looked at first.
        if looks, request.act != .play, request.act != .click, own.contains(where: { $0.has(.play) }) {
            let hiding = own.filter { !$0.tells }
            if let one = hiding.first(where: { $0 == under }) ?? mostInSight(hiding) { return (one, .hiding) }
        }
        return under.map { ($0, .pointer) } ?? mostInSight(own).map { ($0, .sight) }
    }

    /// Whether what is heard may be of another than `video`, which plays in silence and is not pointed at: one that shows no button, also with
    /// the pointer over it.
    func leavesOneUntold(beside video: Video, for request: VideoRequest, pointer: Point?) -> Bool {
        guard request.act == .pause, request.which == .this, !video.has(.mute),
              request.isUnpointed || pointer.map({ isUnder($0, video, wholePost: request.isOfThePost) }) != true else { return false }
        return (videos + pagePlayers).contains { !$0.tells && $0 != video }
    }

    /// Of `buttons` that do the same on more than one player, the one of the player in front. Nil when they are on none, and when the one in
    /// front hides its own: those of the others are not it.
    func inFront(of buttons: [ScreenElement]) -> ScreenElement? {
        func its(_ video: Video) -> ScreenElement? { buttons.first { PlayerControls.isOnThePlayer($0, video.surface.frame) } }
        return inFront(among: videos + pagePlayers, for: VideoRequest(.fullScreen, isUnpointed: true), pointer: nil, looks: true).flatMap { its($0.video) }
    }

    private static func longestSide(_ video: Video) -> Double { video.surface.frame.map { max($0.size.width, $0.size.height) } ?? 0 }
    private static let ofAPreview = 0.6

    /// The one that `pick` takes among the videos. "O vídeo do post de baixo" counts the posts in sight; when the one there has none, the
    /// videos are counted all the same.
    private func counted(_ request: VideoRequest, _ pick: ([Video?]) -> Video?) -> Video? {
        let ofEach = request.isOfThePost ? finder.inSight(for: .like).map { post in videos.first { $0.item?.holder == post.holder } } : []
        return pick(ofEach) ?? pick(videos)
    }

    private func isUnder(_ pointer: Point, _ video: Video, wholePost: Bool) -> Bool {
        video.surface.frame?.contains(pointer) == true || wholePost && video.item?.frame?.contains(pointer) == true
    }

    private func mostInSight(_ videos: [Video]) -> Video? {
        videos.max { finder.weight(of: $0.surface) < finder.weight(of: $1.surface) }
    }

    private func nearestTheMiddle() -> Video? {
        guard let page else { return videos.first }
        func away(_ video: Video) -> Double { video.surface.frame.map { abs($0.center.y - page.center.y) } ?? .greatestFiniteMagnitude }
        return videos.min { away($0) < away($1) }
    }

    // MARK: - What to do on it

    /// What does `act` on `video`, as it is on this reading.
    func move(_ act: VideoRequest.Act, on video: Video) -> Move {
        func control(_ kind: Control) -> ScreenElement? { video.controls.first { Self.does($0, kind) } }
        func either(_ wanted: Control, or done: Control) -> Move { control(wanted).map(Move.press) ?? (video.has(done) ? .alreadySo : .hidden) }
        switch act {
        case .play: return either(.play, or: .pause)
        case .pause: return either(.pause, or: .play)
        case .fullScreen: return either(.fullScreen, or: .leavingFullScreen)
        case .mute: return either(.mute, or: .unmute)
        case .unmute: return either(.unmute, or: .mute)
        // Its own button does what a click on the picture would.
        case .click where video.isOnlyItsControls: return (control(.play) ?? control(.pause)).map(Move.press) ?? .hidden
        case .click: return middle(of: video).map(Move.click) ?? .hidden
        }
    }

    /// The middle of what shows of it.
    func middle(of video: Video) -> Point? {
        guard let frame = video.surface.frame else { return nil }
        return (page.flatMap { frame.intersection($0) } ?? frame).center
    }

    enum Control: CaseIterable { case play, pause, fullScreen, leavingFullScreen, mute, unmute }

    static func isAControl(_ element: ScreenElement) -> Bool { Control.allCases.contains { does(element, $0) } }

    /// By its name, which may go on with what it is of: "Reproduzir este vídeo", "Play this video". `evenOff`: only its name counts, as the
    /// sound button of a video that has none.
    static func does(_ element: ScreenElement, _ control: Control, evenOff: Bool = false) -> Bool {
        guard element.role == .button || element.role == .checkbox, element.isEnabled || evenOff,
              !PlayerOnScreen.windowButtonSubroles.contains(element.subrole ?? "") else { return false }
        let names = switch control {
        case .play: PlayerOnScreen.play
        case .pause: PlayerOnScreen.pause
        case .fullScreen: ScreenControlVocabulary.enterFullScreen
        case .leavingFullScreen: ScreenControlVocabulary.exitFullScreen
        case .mute: mutes
        case .unmute: ScreenControlVocabulary.unmute
        }
        return ControlName.all(of: element).contains { name in
            names.contains { name == $0 || name.hasPrefix($0 + " ") && name.dropFirst($0.count).split(separator: " ").allSatisfy { ofTheVideo.contains(String($0)) } }
        }
    }

    private static let ofTheVideo: Set<String> = ["o", "este", "esse", "video", "the", "this", "clip", "clipe"]
    private static let mutes: Set<String> = [
        "desativar som", "desativar o som", "desativar audio", "desativar o audio", "silenciar", "tirar o som", "mute", "turn off sound", "turn sound off",
    ]

    // MARK: - Where they are

    /// What has the shape of a video and says it is one, or holds a play or a pause button; and whatever holds the controls of a player,
    /// which are a video even with nothing around them. The picture and the box around it are one.
    static func surfaces(among elements: [ScreenElement]) -> [ScreenElement] {
        let panels = panels(among: elements), boxes = elements.filter(hasTheSizeOfOne)
        /// Those with something in them: browsers put an empty group in a video.
        let filled = Set(elements.filter { $0.subrole != "AXEmptyGroup" }.compactMap(\.parent))
        /// A part of the page about videos holds the controls of several, and is none of them.
        func isOfOne(_ box: ScreenElement) -> Bool { panels.count { box.frame?.contains($0.frame.center) == true } <= 1 }
        // What says it is a video and holds nothing is the picture itself, whatever its shape.
        var found = boxes.filter { PlayerOnScreen.isNamedLikeOne($0) && (isShaped($0) || !filled.contains($0.id)) && isOfOne($0) }
        func isTaken(_ button: ScreenElement) -> Bool { found.contains { PlayerControls.isOnThePlayer(button, $0.frame) } }
        for panel in panels where !isTaken(panel.button) {
            let around = boxes.filter { box in
                guard let frame = box.frame, panel.centers.allSatisfy(frame.contains), isOfOne(box) else { return false }
                // A column with one video in it is taller, and the post itself is no picture.
                return frame.size.width >= frame.size.height / 2 && panel.post.map { size(box) < $0.size.width * $0.size.height } != false
            }
            found.append(around.min { size($0) < size($1) } ?? panel.alone)
        }
        for button in elements where (does(button, .play) || does(button, .pause)) && !isTaken(button) {
            guard let center = button.frame?.center else { continue }
            if let around = boxes.filter({ isShaped($0) && isOfOne($0) && $0.frame?.contains(center) == true }).min(by: { size($0) < size($1) }) { found.append(around) }
        }
        // One with no name that put its controls away is an empty box, of the very size of the others of its page.
        let alike = boxes.filter { box in
            guard let frame = box.frame, box.role != .image, !filled.contains(box.id), ControlName.all(of: box).isEmpty else { return false }
            return !found.contains { $0.frame?.contains(frame.center) == true || $0.frame.map { frame.contains($0.center) } == true }
                && found.contains { $0.frame.map { abs($0.size.width - frame.size.width) < 3 && abs($0.size.height - frame.size.height) < 3 } == true }
        }
        found += alike.filter { one in !alike.contains { $0.id == one.parent } }
        var own: [ScreenElement] = []
        for surface in found.sorted(by: { size($0) < size($1) }) {
            // One around another already there is its box, or the whole post.
            if !own.contains(where: { inner in inner.frame.map { surface.frame?.contains($0.center) == true } == true }) { own.append(surface) }
        }
        return own
    }

    /// The controls of one player, drawn together.
    private struct Panel {
        /// Play or pause, or, when neither is there, the one for full screen.
        var button: ScreenElement
        var frame: Rect
        /// Of each control.
        var centers: [Point]
        /// Where the post they are in is.
        var post: Rect?

        /// A video of which the page tells nothing else.
        var alone: ScreenElement { ScreenElement(id: button.id, role: .group, rawRole: "AXGroup", frame: frame, app: button.app) }
    }

    /// Full screen, and two more of play or pause, the time and the sound, in the same row. A gallery has neither time nor sound, and what
    /// only plays sound has nothing to fill the screen with.
    private static func panels(among elements: [ScreenElement]) -> [Panel] {
        let last = elements.filter { does($0, .fullScreen, evenOff: true) || does($0, .leavingFullScreen, evenOff: true) }
        guard !last.isEmpty else { return [] }
        let others = [elements.filter { does($0, .play) || does($0, .pause) }, elements.filter(PlayerOnScreen.isProgressBar), elements.filter(isItsSound)]
        let posts = elements.filter { $0.subrole == "AXDocumentArticle" }.compactMap(\.frame)
        return last.compactMap { button -> Panel? in
            guard let end = button.frame else { return nil }
            let post = posts.filter { $0.contains(end.center) }.min { $0.size.height < $1.size.height }
            /// How far it is, what is on the same line first. On the right of the button begins the player beside this one.
            func away(_ element: ScreenElement) -> Double? {
                guard let frame = element.frame, abs(frame.center.y - end.center.y) <= inOneRow, frame.minX <= end.minX, post?.contains(frame.center) != false else { return nil }
                return abs(frame.center.y - end.center.y) * 4 + end.minX - frame.minX
            }
            let its = others.map { kind in kind.compactMap { one in away(one).map { (one: one, away: $0) } }.min { $0.away < $1.away }?.one }
            let row = (its + [button]).compactMap { $0?.frame }
            guard row.count > 2, let left = row.map(\.minX).min(), let top = row.map(\.minY).min(), let right = row.map(\.maxX).max(), let foot = row.map(\.maxY).max()
            else { return nil }
            return Panel(button: its[0] ?? button, frame: Rect(x: left, y: top, width: right - left, height: foot - top), centers: row.map(\.center), post: post)
        }
    }

    private static func isItsSound(_ element: ScreenElement) -> Bool {
        does(element, .mute, evenOff: true) || does(element, .unmute, evenOff: true)
            || element.role == .slider && ControlName.mentions(PlayerOnScreen.volumeWords, in: ControlName.all(of: element))
    }

    /// "0:07", "12%", "0.35", "7 segundos de 4 minutos": past the start.
    private static func isPastTheStart(_ element: ScreenElement) -> Bool {
        guard PlayerOnScreen.isProgressBar(element) else { return false }
        for text in [element.valueDescription, element.value].compactMap({ $0 }) {
            if let time = ScreenIntentResolver.timePair(text) { return time.current > 0 }
        }
        guard let value = element.value else { return false }
        return Double(value).map { $0 > element.minValue ?? 0 } ?? value.contains { ("1"..."9").contains($0) }
    }

    /// "0:01 / 0:30", said in words. A bar's bare number may be of when it was last moved, as in the browser's own player: it tells nothing.
    private static func isAtTheStart(_ around: [ScreenElement]) -> Bool {
        guard var bar = around.first(where: PlayerOnScreen.isProgressBar) else {
            return around.lazy.compactMap { ($0.value ?? $0.label).flatMap(ScreenIntentResolver.timePair) }.first.map { $0.current <= firstSeconds } == true
        }
        if bar.value.flatMap(ScreenIntentResolver.timePair) == nil { bar.value = nil }
        return ScreenIntentResolver.timeShown(by: bar, in: around).map { $0.current <= firstSeconds } == true
    }

    /// The pointer goes there, the controls are drawn and the page is read.
    private static let firstSeconds = 2

    private static func hasTheSizeOfOne(_ element: ScreenElement) -> Bool {
        guard [.group, .image, .other].contains(element.role), element.rawRole != "AXWebArea", element.subrole != "AXDocumentArticle",
              element.subrole?.hasPrefix("AXLandmark") != true, let size = element.frame?.size else { return false }
        return size.width >= 200 && size.height >= 110
    }

    /// One made with the telephone upright is taller than it is wide.
    private static func isShaped(_ element: ScreenElement) -> Bool { element.frame.map { (0.5...2.6).contains($0.size.width / $0.size.height) } == true }

    private static func size(_ element: ScreenElement) -> Double { element.frame.map { $0.size.width * $0.size.height } ?? 0 }

    /// Less than this and the pointer has nowhere to go on it.
    private static let leastInSight: Double = 40
    /// How far above or below the full-screen button the others of the same player are.
    private static let inOneRow: Double = 100
}

extension TurnRouterEngine {
    /// Presses the control of the video that was meant, or clicks on it. Nil when no post in sight has one, and when its controls did not
    /// show up: the request goes the way it always went. The pointer was already over it (`SessionCoordinator`). However it ends, the log
    /// says how many there were, which was chosen by what, or why none was.
    func videoDecision(
        _ transcript: Transcript, snapshot: AccessibilitySnapshot?, context: RouterSessionContext, metrics initial: RoutingMetrics, started: ContinuousClock.Instant
    ) -> RouteDecision? {
        guard let request = VideosOnScreen.request(in: transcript) else { return nil }
        var metrics = initial
        func report(_ outcome: ScreenIntentReport.Outcome, _ candidates: Int, _ detail: String) {
            metrics.totalDuration = started.duration(to: ContinuousClock().now)
            onScreenIntent?(ScreenIntentReport(
                kind: "video.\(request.act.rawValue)", outcome: outcome, candidates: candidates, duration: metrics.totalDuration, detail: detail))
        }
        guard let snapshot else {
            report(.left, 0, "why=\(VideosOnScreen.Why.noScreen)")
            return nil
        }
        let screen = VideosOnScreen(snapshot), all = screen.videos.count + screen.pagePlayers.count, heard = context.audioPlaying == true
        let (chosen, why) = screen.choose(request, pointer: context.pointer, heard: heard)
        guard let video = chosen else {
            report(.left, all, "why=\(why)")
            return nil
        }
        let which = "chosen=\((screen.videos.firstIndex(of: video) ?? 0) + 1) by=\(why)"
        func step(_ action: Action) -> RouteDecision {
            var step = ActionStep(
                id: UUID(), action: action, origin: .fastPath,
                provenance: Self.provenance(for: action, snapshot: snapshot, snapshotGeneration: context.snapshotGeneration))
            step.movesThePlayer = ScreenIntentResolver.movesThePlayer(action, for: .fullScreen(enter: true), on: snapshot)
            return .steps([step], metrics: metrics, route: .local)
        }
        switch screen.move(request.act, on: video) {
        // The key reaches what sounds, unless that is a tab behind.
        case .press where heard && screen.leavesOneUntold(beside: video, for: request, pointer: context.pointer)
            && !ScreenIntentResolver.anotherMayTakeTheKey(on: snapshot):
            report(.key, all, which)
            return step(ScreenIntentResolver.mediaKey)
        case let .press(button):
            report(.button, all, which)
            return step(ItemFlow.press(button))
        case let .click(point):
            report(.button, all, which)
            return step(.click(target: .point(point), button: .left, count: 1))
        case .alreadySo:
            report(.alreadyDone, all, which)
            let said = PlannerAnswer(text: request.act == .play ? SpokenMessages.alreadyPlaying() : SpokenMessages.alreadySo(), readsScreen: false)
            return .planned(Self.stream(of: [.control(.answer(said))]), metrics: metrics)
        case .hidden:
            // It shows no controls even so: a click plays what is stopped, and only what says it is a video is clicked.
            guard request.act == .play, PlayerOnScreen.isNamedLikeOne(video.surface), let point = screen.middle(of: video) else {
                report(.left, all, "\(which) why=\(VideosOnScreen.Why.noControl)")
                return nil
            }
            report(.button, all, which)
            return step(.click(target: .point(point), button: .left, count: 1))
        }
    }
}
