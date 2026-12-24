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

        var isPlaying: Bool { !controls.filter { VideosOnScreen.does($0, .pause) }.isEmpty }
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

    /// Those in sight, from the top down.
    let videos: [Video]
    private let finder: ItemButtonFinder
    private let page: Rect?

    init(_ snapshot: AccessibilitySnapshot) {
        finder = ItemButtonFinder(snapshot)
        page = finder.area
        let page = page, finder = finder
        let inSight = Self.surfaces(among: snapshot.elements).compactMap { surface -> Video? in
            guard let frame = surface.frame, let seen = page.map({ frame.intersection($0) }) ?? frame, seen.size.height >= Self.leastInSight else { return nil }
            let item = finder.item(holding: surface.id)
            let around = item.map(finder.inside(of:)) ?? snapshot.elements
            return Video(surface: surface, item: item, controls: around.filter { PlayerControls.isOnThePlayer($0, frame) && Self.isAControl($0) })
        }
        let inItems = inSight.filter { $0.item != nil }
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
    func find(_ request: VideoRequest, pointer: Point? = nil) -> Video? {
        guard !videos.isEmpty else { return nil }
        switch request.which {
        case .this:
            if !request.isUnpointed, let pointer, let under = videos.first(where: { isUnder(pointer, $0, wholePost: request.isOfThePost) }) { return under }
            // What plays is what is looked at, when only one tells that it does.
            let playing = videos.filter(\.isPlaying)
            return playing.count == 1 && request.act != .play ? playing[0] : mostInSight(videos)
        case .of, .about:
            let items = finder.fitting(request.which, among: videos.compactMap(\.item))
            return mostInSight(videos.filter { video in items.contains { $0 == video.item } })
        case .position(ItemRequest.last), .place(.bottom): return counted(request) { $0.last ?? nil }
        case let .position(position): return counted(request) { $0.indices.contains(position - 1) ? $0[position - 1] : nil }
        case .place(.top): return counted(request) { $0.first ?? nil }
        case .place(.middle): return counted(request) { $0.count % 2 == 1 ? $0[$0.count / 2] : nil } ?? nearestTheMiddle()
        case .place(.other):
            let playing = videos.filter(\.isPlaying)
            let own = pointer.flatMap { pointer in videos.first { isUnder(pointer, $0, wholePost: false) } } ?? (playing.count == 1 ? playing[0] : mostInSight(videos))
            return mostInSight(videos.filter { $0.surface.id != own?.surface.id })
        }
    }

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
        func either(_ wanted: Control, or done: Control) -> Move { control(wanted).map(Move.press) ?? (control(done) == nil ? .hidden : .alreadySo) }
        switch act {
        case .play: return either(.play, or: .pause)
        case .pause: return either(.pause, or: .play)
        case .fullScreen: return either(.fullScreen, or: .leavingFullScreen)
        case .mute: return either(.mute, or: .unmute)
        case .unmute: return either(.unmute, or: .mute)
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

    /// By its name, which may go on with what it is of: "Reproduzir este vídeo", "Play this video".
    static func does(_ element: ScreenElement, _ control: Control) -> Bool {
        guard element.role == .button || element.role == .checkbox, element.isEnabled,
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

    /// What has the shape of a video and says it is one, or holds a play or a pause button. The picture and the box around it are one.
    static func surfaces(among elements: [ScreenElement]) -> [ScreenElement] {
        let shaped = elements.filter(isShaped)
        guard !shaped.isEmpty else { return [] }
        var found = shaped.filter { PlayerOnScreen.isNamedLikeOne($0) }
        for button in elements where does(button, .play) || does(button, .pause) {
            guard let center = button.frame?.center, !found.contains(where: { PlayerControls.isOnThePlayer(button, $0.frame) }) else { continue }
            if let around = shaped.filter({ $0.frame?.contains(center) == true }).min(by: { size($0) < size($1) }) { found.append(around) }
        }
        var own: [ScreenElement] = []
        for surface in found.sorted(by: { size($0) < size($1) }) {
            // One around another already there is its box, or the whole post.
            if !own.contains(where: { inner in inner.frame.map { surface.frame?.contains($0.center) == true } == true }) { own.append(surface) }
        }
        return own
    }

    private static func isShaped(_ element: ScreenElement) -> Bool {
        guard [.group, .image, .other].contains(element.role), element.rawRole != "AXWebArea", element.subrole != "AXDocumentArticle",
              element.subrole?.hasPrefix("AXLandmark") != true, let size = element.frame?.size, size.width >= 200, size.height >= 110 else { return false }
        // One made with the telephone upright is taller than it is wide.
        return (0.5...2.6).contains(size.width / size.height)
    }

    private static func size(_ element: ScreenElement) -> Double { element.frame.map { $0.size.width * $0.size.height } ?? 0 }

    /// Less than this and the pointer has nowhere to go on it.
    private static let leastInSight: Double = 40
}

extension TurnRouterEngine {
    /// Presses the control of the video that was meant, or clicks on it. Nil when no post in sight has one, and when its controls did not
    /// show up: the request goes the way it always went. The pointer was already over it (`SessionCoordinator`).
    func videoDecision(
        _ transcript: Transcript, snapshot: AccessibilitySnapshot?, context: RouterSessionContext, metrics initial: RoutingMetrics, started: ContinuousClock.Instant
    ) -> RouteDecision? {
        guard let snapshot, let request = VideosOnScreen.request(in: transcript) else { return nil }
        let screen = VideosOnScreen(snapshot)
        guard let video = screen.find(request, pointer: context.pointer) else { return nil }
        var metrics = initial
        func report(_ outcome: ScreenIntentReport.Outcome) {
            metrics.totalDuration = started.duration(to: ContinuousClock().now)
            onScreenIntent?(ScreenIntentReport(kind: "video.\(request.act.rawValue)", outcome: outcome, candidates: screen.videos.count, duration: metrics.totalDuration))
        }
        func step(_ action: Action) -> RouteDecision {
            var step = ActionStep(
                id: UUID(), action: action, origin: .fastPath,
                provenance: Self.provenance(for: action, snapshot: snapshot, snapshotGeneration: context.snapshotGeneration))
            step.movesThePlayer = ScreenIntentResolver.movesThePlayer(action, for: .fullScreen(enter: true), on: snapshot)
            return .steps([step], metrics: metrics, route: .local)
        }
        switch screen.move(request.act, on: video) {
        case let .press(button):
            report(.button)
            return step(ItemFlow.press(button))
        case let .click(point):
            report(.button)
            return step(.click(target: .point(point), button: .left, count: 1))
        case .alreadySo:
            report(.alreadyDone)
            let said = PlannerAnswer(text: request.act == .play ? SpokenMessages.alreadyPlaying() : SpokenMessages.alreadySo(), readsScreen: false)
            return .planned(Self.stream(of: [.control(.answer(said))]), metrics: metrics)
        case .hidden:
            // It shows no controls even so: a click plays what is stopped, and only what says it is a video is clicked.
            guard request.act == .play, PlayerOnScreen.isNamedLikeOne(video.surface), let point = screen.middle(of: video) else { return nil }
            report(.button)
            return step(.click(target: .point(point), button: .left, count: 1))
        }
    }
}
