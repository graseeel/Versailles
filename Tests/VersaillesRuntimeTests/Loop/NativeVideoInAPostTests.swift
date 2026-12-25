import Foundation
import Testing
import VersaillesCore
@testable import VersaillesRuntime

/// Posts with a video each, drawn wider and lower than most, with the controls the browser itself gives a `<video controls>`: they are
/// always there, the sound of a silent one cannot be pressed, and the bar says its time in words.
@Suite("The videos of a page by their controls")
struct NativeVideoInAPostTests {
    typealias Node = PostScreens.Node

    /// How a player tells what it is doing.
    enum State: Sendable { case stopped, plays, isPast(Int), silent, away }

    /// The row of controls of one player at the foot of `frame`, as Chromium has it.
    static func controls(_ index: Int, _ frame: Rect, _ state: State = .stopped, bar: Bool = true, english: Bool = false) -> [Node] {
        if case .away = state { return [PostScreens.group("empty.\(index)", frame, subrole: "AXEmptyGroup", [])] }
        let y = frame.maxY - 72
        var row: [Node] = []
        switch state {
        case .stopped: row.append(PostScreens.button("play.\(index)", english ? "play" : "reproduzir", at: frame.minX, y))
        case .plays: row.append(PostScreens.button("play.\(index)", english ? "pause" : "pausar", at: frame.minX, y))
        case .isPast, .silent, .away: break
        }
        row += [
            PostScreens.button("sound.\(index)", english ? "unmute" : "ativar som", at: frame.maxX - 180, y, enabled: false),
            PostScreens.button("full.\(index)", english ? "enter full screen" : "entrar no modo tela cheia", at: frame.maxX - 120, y),
            PostScreens.button("more.\(index)", english ? "show more media controls" : "mostrar mais controles de mídia", at: frame.maxX - 60, y, opensMenu: true),
        ]
        guard bar else { return row }
        let seconds = if case let .isPast(seconds) = state { seconds } else { 0 }
        return row + [Node(
            id: "bar.\(index)", role: .slider, raw: "AXSlider", label: english ? "video time scrubber" : "barra de progressão de vídeo",
            value: "\(english ? "elapsed time" : "tempo decorrido"): 0:\(seconds < 10 ? "0" : "")\(seconds)", frame: Rect(x: frame.minX, y: frame.maxY - 24, width: frame.size.width, height: 24))]
    }

    static func frame(_ index: Int, width: Double = 491, height: Double = 170) -> Rect { Rect(x: 353, y: 181 + Double(index) * 290, width: width, height: height) }

    /// Whether the page tells of the video itself, only of its controls, or of it under no name.
    enum Picture: CaseIterable, Sendable { case named, unnamed, none }

    static func post(_ index: Int, _ state: State = .stopped, picture: Picture = .named, english: Bool = false) -> Node {
        let post = PostScreens.posts[index], frame = frame(index), top = frame.minY - 64
        let controls = controls(index, frame, state, english: english)
        let video = picture == .none ? controls : [PostScreens.group("video.\(index)", frame, label: picture == .named ? "\(english ? "Video by" : "Vídeo de") \(post.author)" : nil, controls)]
        return PostScreens.group("item.\(index)", Rect(x: 338, y: top, width: 521, height: 290), label: post.author, subrole: "AXDocumentArticle", [
            PostScreens.link("author.\(index)", post.author, at: 353, top + 12), PostScreens.text("words.\(index)", post.words, at: 353, top + 39),
        ] + video + [
            PostScreens.button("reply.\(index)", english ? "Reply" : "Responder", at: 353, frame.maxY + 14),
            PostScreens.button("like.\(index)", english ? "Like" : "Curtir", at: 534, frame.maxY + 14, pressed: false),
        ])
    }

    static let page = Rect(x: 0, y: 117, width: 1_512, height: 857)

    static func feed(_ states: [State] = [.stopped, .stopped, .stopped], picture: Picture = .named, english: Bool = false) -> AccessibilitySnapshot {
        PostScreens.screen("Posts", states.enumerated().map { post($0, $1, picture: picture, english: english) }, page: page)
    }

    /// What the router does with it: the button pressed, by its name, and the lines of the log. "left" is for what it leaves to somebody else.
    func done(_ said: String, _ screen: AccessibilitySnapshot, pointer: Point? = nil) async throws -> (pressed: String, lines: [String]) {
        final class Lines: @unchecked Sendable { var all: [String] = [] }
        let lines = Lines()
        var router = TurnRouterEngine()
        router.onScreenIntent = { lines.all.append($0.logLine) }
        var context = RouterSessionContext(sessionOpen: true)
        context.pointer = pointer
        let decision = try await router.route(transcript: LoopTestFixtures.asked(said), snapshot: screen, context: context)
        guard case let .steps(steps, _, _) = decision, steps.count == 1 else { return ("left", lines.all) }
        switch steps[0].action {
        case let .performElementAction(id, _): return (PostScreens.name(id), lines.all)
        case .click: return ("click", lines.all)
        default: return ("other", lines.all)
        }
    }

    // MARK: - Which one

    @Test(arguments: [
        ("Dá play no vídeo de baixo", "play.2"), ("Toca o vídeo do Caio", "play.2"), ("Dá play no vídeo de cima", "play.0"), ("Toca o segundo vídeo", "play.1"),
        ("Coloca o vídeo do Davi em tela cheia", "full.1"), ("Bota o vídeo da Débora", "play.0"), ("Põe o vídeo do meio na tela toda", "full.1"),
        ("Solta aí o vídeo do telescópio", "play.2"), ("Play the bottom video", "play.2"), ("Make the video by Davi full screen", "full.1"),
    ])
    func theVideoThatWasSaid(_ said: String, _ button: String) async throws {
        #expect(try await done(said, Self.feed()).pressed == button, "\(said)")
    }

    /// The page tells of the video without its name, or of nothing but the controls: together they are a video, of the post they are in.
    @Test(arguments: [Picture.unnamed, .none], [false, true])
    func byItsControlsAlone(_ picture: Picture, _ english: Bool) async throws {
        let screen = Self.feed(picture: picture, english: english)
        #expect(VideosOnScreen(screen).videos.count == 3)
        for (said, button) in [
            ("Dá play no vídeo de baixo", "play.2"), ("Toca o vídeo do Davi", "play.1"), ("Coloca o vídeo de cima em tela cheia", "full.0"),
            ("Put the video by Davi in full screen", "full.1"), ("Clica no vídeo do Caio", picture == .none ? "play.2" : "click"),
        ] {
            #expect(try await done(said, screen).pressed == button, "\(said)")
        }
    }

    /// Whatever its shape is, and with the row of controls lower than a finger.
    @Test(arguments: [(491.0, 170.0), (480, 270), (300, 480), (1_000, 260), (260, 146)])
    func ofAnyShape(_ width: Double, _ height: Double) {
        func post(_ index: Int) -> Node {
            let frame = Rect(x: 60, y: 130 + Double(index) * (height + 60), width: width, height: height)
            return PostScreens.group("item.\(index)", Rect(x: 40, y: frame.minY - 50, width: width + 40, height: height + 56), label: "Post \(index)", subrole: "AXDocumentArticle", [
                PostScreens.text("words.\(index)", "Um passeio de barco", at: 60, frame.minY - 40), PostScreens.group("video.\(index)", frame, Self.controls(index, frame)),
            ])
        }
        let videos = VideosOnScreen(PostScreens.screen("Posts", [post(0), post(1)], page: Self.page)).videos
        #expect(videos.map { PostScreens.name($0.surface.id) } == ["video.0", "video.1"])
    }

    /// Nothing tells of the controls yet, and the picture says it is a video.
    @Test func aPictureWithNoControlsOfAnyShape() {
        let nodes = (0..<2).map { index in
            PostScreens.group("item.\(index)", Rect(x: 338, y: 117 + Double(index) * 290, width: 521, height: 290), label: "Post \(index)", subrole: "AXDocumentArticle", [
                PostScreens.text("words.\(index)", "Um passeio de barco", at: 353, 150 + Double(index) * 290), PostScreens.group("video.\(index)", Self.frame(index), label: "Vídeo", []),
            ])
        }
        #expect(VideosOnScreen(PostScreens.screen("Posts", nodes, page: Self.page)).videos.count == 2)
    }

    /// The one that plays puts its controls away, and browsers leave an empty group in it. One with no name is of the size of the others.
    @Test(arguments: [Picture.named, .unnamed])
    func withItsControlsAway(_ picture: Picture) {
        let videos = VideosOnScreen(Self.feed([.stopped, .away, .stopped], picture: picture))
        #expect(videos.videos.map { PostScreens.name($0.surface.id) } == ["video.0", "video.1", "video.2"])
        let (first, second) = (videos.choose(VideoRequest(.fullScreen), looks: true), videos.choose(VideoRequest(.fullScreen), pointer: Self.frame(0).center, looks: true))
        #expect(first.video == videos.videos[1] && first.why == .hiding && second.video == videos.videos[1] && second.why == .hiding)
        // Nothing to look for when one tells that it plays, nor to start one.
        #expect(videos.choose(VideoRequest(.play), pointer: Self.frame(0).center, looks: true).video == videos.videos[0])
        #expect(VideosOnScreen(Self.feed([.plays, .away, .stopped], picture: picture)).choose(VideoRequest(.fullScreen), looks: true).why == .playing)
    }

    /// The browser writes the number of its own bar when the media is moved, and not while it plays: a nought there does not say that the
    /// one looked at has only begun. A time in words does.
    @Test func theNumberOfAnOldBarSaysNothing() throws {
        func chosen(_ change: (inout ScreenElement) -> Void) -> String? {
            var screen = Self.feed([.stopped, .stopped, .plays])
            for index in screen.elements.indices where screen.elements[index].role == .slider { change(&screen.elements[index]) }
            return VideosOnScreen(screen).choose(VideoRequest(.fullScreen), pointer: Self.frame(0).center).video.map { PostScreens.name($0.surface.id) }
        }
        #expect(chosen { ($0.value, $0.minValue, $0.maxValue) = ("0", 0, 120) } == "video.2")
        #expect(chosen { ($0.value, $0.valueDescription) = ("0", "0:01 / 2:00") } == "video.0")
        #expect(chosen { ($0.value, $0.valueDescription) = ("9", "0:09 / 2:00") } == "video.2")
    }

    /// The empty group of a stopped one is drawn out of its place, and does not take that of the video.
    @Test func theEmptyGroupOutOfItsPlace() async throws {
        var posts = (0..<2).map { Self.post($0) }
        for index in posts.indices {
            let video = try #require(posts[index].kids.firstIndex { $0.id == "video.\(index)" }), frame = Self.frame(index)
            posts[index].kids[video].kids.insert(PostScreens.group("empty.\(index)", Rect(x: frame.minX + 212, y: frame.minY, width: 490, height: 170), subrole: "AXEmptyGroup", []), at: 0)
        }
        let screen = PostScreens.screen("Posts", posts, page: Self.page)
        #expect(try await done("Dá play no vídeo de baixo", screen).pressed == "play.1")
        #expect(try await done("Toca o vídeo da Débora", screen).pressed == "play.0")
    }

    // MARK: - "Esse vídeo"

    /// What plays is what is looked at, and never one that is stopped beside it: not the one in the middle, nor the one the mouse was left on.
    @Test(arguments: [
        "Coloque esse vídeo em tela cheia.", "Coloca em tela cheia", "Põe esse vídeo na tela toda", "Bota o vídeo em tela cheia aí", "Deixa esse vídeo em tela cheia, por favor",
        "Make this video full screen", "Put that video in full screen",
    ], [State.plays, .isPast(7)])
    func theOneThatPlays(_ said: String, _ state: State) async throws {
        for index in 0..<3 {
            var states = [State.stopped, .stopped, .stopped]
            states[index] = state
            let screen = Self.feed(states), other = Self.frame((index + 1) % 3).center
            #expect(try await done(said, screen).pressed == "full.\(index)", "\(said) \(index)")
            #expect(try await done(said, screen, pointer: other).pressed == "full.\(index)", "\(said) \(index)")
        }
    }

    /// With none playing, the one under the mouse, or the most in sight.
    @Test func withNonePlaying() async throws {
        let screen = Self.feed()
        #expect(try await done("Coloca esse vídeo em tela cheia", screen).pressed == "full.1")
        #expect(try await done("Coloca esse vídeo em tela cheia", screen, pointer: Self.frame(2).center).pressed == "full.2")
        #expect(try await done("Coloca o vídeo em tela cheia", screen, pointer: Self.frame(2).center).pressed == "full.1")
        // A bar at the start says nothing, whoever has no button.
        #expect(try await done("Coloca esse vídeo em tela cheia", Self.feed([.stopped, .stopped, .silent])).pressed == "full.1")
    }

    @Test func otherThingsToDoWithTheOneThatPlays() async throws {
        let screen = Self.feed([.stopped, .stopped, .plays]), mouse = Self.frame(0).center
        #expect(try await done("Pausa esse vídeo", screen, pointer: mouse).pressed == "play.2")
        // To start one, or to click on it, is about one that does not play.
        #expect(try await done("Dá play nesse vídeo", screen, pointer: mouse).pressed == "play.0")
        #expect(try await done("Coloca o outro vídeo em tela cheia", Self.feed([.plays, .stopped]), pointer: Self.frame(1).center).pressed == "full.1")
        // Of two that play, the one under the mouse, or the most in sight of them.
        let both = Self.feed([.plays, .stopped, .plays])
        #expect(try await done("Coloca esse vídeo em tela cheia", both, pointer: Self.frame(2).center).pressed == "full.2")
        #expect(try await done("Coloca esse vídeo em tela cheia", both, pointer: Self.frame(1).center).pressed == "full.0")
    }

    /// The buttons alike are of more than one player: of the one that plays, or the most in sight. On no player, nobody guesses.
    @Test func theTieOfFullScreenButtons() {
        func pressed(_ screen: AccessibilitySnapshot) -> String {
            switch ScreenIntentResolver().resolve(.fullScreen(enter: true), on: screen) {
            case let .actions(actions): if case let .performElementAction(id, _)? = actions.first { PostScreens.name(id) } else { "other" }
            case let .needsDecision(candidates): "decision \(candidates.count)"
            default: "other"
            }
        }
        #expect(pressed(Self.feed([.stopped, .stopped, .plays])) == "full.2")
        #expect(pressed(Self.feed([.plays, .stopped, .stopped])) == "full.0")
        #expect(pressed(Self.feed()) == "full.1")
        // The one that may be playing hides its own: those of the stopped ones are not it.
        #expect(pressed(Self.feed([.stopped, .stopped, .away])) == "decision 2")
        #expect(pressed(PostScreens.screen("Slides", [PostScreens.button("full.0", "Tela cheia", at: 100, 200), PostScreens.button("full.1", "Tela cheia", at: 100, 600)])) == "decision 2")
    }

    // MARK: - One that was opened

    /// The large player of a page, in no post, and beside it a card with a small one.
    private func opened(_ state: State, card: [Node]) -> AccessibilitySnapshot {
        let large = Rect(x: 20, y: 130, width: 960, height: 540), small = Rect(x: 1_010, y: 140, width: 300, height: 169)
        return PostScreens.screen("Aula", [
            PostScreens.group("player", large, label: "Player de vídeo", Self.controls(0, large, state)),
            PostScreens.group("card", Rect(x: 1_000, y: 130, width: 320, height: 230), label: "Aula 2", subrole: "AXDocumentArticle", [
                PostScreens.group("video.1", small, label: "Vídeo", card), PostScreens.link("title.1", "Aula 2: as velas do barco", at: 1_010, 320),
            ]),
        ], page: Self.page)
    }

    private static let small = Rect(x: 1_010, y: 140, width: 300, height: 169)

    /// A small one that the page plays by itself under the mouse is not the one that plays.
    @Test(arguments: ["Coloca esse vídeo em tela cheia", "Coloca em tela cheia", "Make this video full screen"])
    func whatPlaysUnderTheMouseIsNotTheOneThatWasOpened(_ said: String) async throws {
        let bar = Self.controls(1, Self.small, .isPast(3)).filter { $0.id == "bar.1" }
        for card in [bar, bar + [PostScreens.button("play.1", "Pausar", at: 1_020, 270)]] {
            for state in [State.stopped, .plays] {
                let end = try await done(said, opened(state, card: card), pointer: Self.small.center)
                #expect(end.pressed == "full.0", "\(said)")
                #expect(end.lines.first.map(Self.withoutTime) == "screen intent kind=video.fullScreen outcome=left candidates=2 why=pagePlayer", "\(said)")
            }
        }
    }

    /// One the person started there has the buttons of any other, and then it is the one that plays.
    @Test func aSmallOneThatWasStarted() async throws {
        let card = Self.controls(1, Self.small, .plays)
        let end = try await done("Coloca esse vídeo em tela cheia", opened(.stopped, card: card), pointer: Self.small.center)
        #expect(end.pressed == "full.1")
        #expect(end.lines.map(Self.withoutTime) == ["screen intent kind=video.fullScreen outcome=button candidates=2 chosen=1 by=playing"])
        #expect(try await done("Coloca esse vídeo em tela cheia", opened(.plays, card: Self.controls(1, Self.small)), pointer: Self.small.center).pressed == "full.0")
    }

    /// A page about one player is closed as it always was.
    @Test func onePlayerAlone() async throws {
        let frame = Rect(x: 20, y: 130, width: 640, height: 200)
        let screen = PostScreens.screen("Aula", [PostScreens.group("player", frame, label: "Vídeo", Self.controls(0, frame, .plays))], page: Self.page)
        #expect(VideosOnScreen(screen).videos.isEmpty)
        let end = try await done("Coloca esse vídeo em tela cheia", screen)
        #expect(end.pressed == "full.0")
        #expect(end.lines.map(Self.withoutTime) == ["screen intent kind=video.fullScreen outcome=left candidates=1 why=lonePlayer", "screen intent kind=fullScreen outcome=button candidates=0"])
    }

    // MARK: - What is no video

    /// What only plays sound, a gallery, a banner that moves and a panel about videos.
    @Test func whatIsNoVideo() {
        func post(_ index: Int, _ kids: [Node]) -> Node {
            PostScreens.group("item.\(index)", Rect(x: 338, y: 117 + Double(index) * 290, width: 521, height: 290), label: "Post \(index)", subrole: "AXDocumentArticle",
                              [PostScreens.text("words.\(index)", "Um passeio de barco", at: 353, 150 + Double(index) * 290)] + kids)
        }
        func none(_ kids: (Int, Rect) -> [Node]) -> Bool { VideosOnScreen(PostScreens.screen("Posts", (0..<2).map { post($0, kids($0, Self.frame($0))) }, page: Self.page)).videos.isEmpty }
        #expect(none { index, frame in Self.controls(index, frame).filter { !$0.id.hasPrefix("full") } })
        #expect(none { index, frame in Self.controls(index, frame, .plays, bar: false).filter { !$0.id.hasPrefix("sound") } })
        #expect(none { index, frame in [PostScreens.group("banner.\(index)", frame, [PostScreens.button("play.\(index)", "Pausar", at: 360, frame.minY + 20)])] })
        #expect(none { index, frame in [PostScreens.group("panel.\(index)", frame, label: "Configurações de vídeo", [PostScreens.button("quality.\(index)", "Alta", at: 360, frame.minY + 20)])] })
        #expect(!none { index, frame in Self.controls(index, frame) })
    }

    /// The controls of several are on a part of the page that says it is about videos, and side by side: each is its own.
    @Test func eachRowOfControlsIsItsOwn() async throws {
        let frames = [Rect(x: 60, y: 200, width: 400, height: 225), Rect(x: 480, y: 200, width: 400, height: 225), Rect(x: 60, y: 460, width: 400, height: 225)]
        let screen = PostScreens.screen("Vídeos", [
            PostScreens.group("section", Rect(x: 40, y: 150, width: 900, height: 600), label: "Vídeo", frames.enumerated().flatMap { Self.controls($0, $1, $0 == 2 ? .plays : .stopped) }),
        ], page: Self.page)
        #expect(VideosOnScreen(screen).videos.count == 3)
        #expect(try await done("Toca o segundo vídeo", screen).pressed == "play.1")
        #expect(try await done("Coloca o primeiro vídeo em tela cheia", screen).pressed == "full.0")
        #expect(try await done("Coloca esse vídeo em tela cheia", screen).pressed == "full.2")
    }

    // MARK: - The log

    static func withoutTime(_ line: String) -> String { line.split(separator: " ").filter { !$0.hasPrefix("ms=") }.joined(separator: " ") }

    /// However it ends: how many there were, which was chosen and by what, or why none was.
    @Test func everyEndIsInTheLog() async throws {
        let feed = Self.feed([.stopped, .stopped, .plays])
        for (said, screen, line) in [
            ("Coloque esse vídeo em tela cheia", feed, "fullScreen outcome=button candidates=3 chosen=3 by=playing"),
            ("Coloque esse vídeo em tela cheia", Self.feed(), "fullScreen outcome=button candidates=3 chosen=2 by=sight"),
            ("Dá play no vídeo de cima", feed, "play outcome=button candidates=3 chosen=1 by=place"),
            ("Toca o vídeo do Davi", feed, "play outcome=button candidates=3 chosen=2 by=name"),
            ("Toca o vídeo do Caio", feed, "play outcome=alreadyDone candidates=3 chosen=3 by=name"),
            ("Tira o som do vídeo do Caio", feed, "mute outcome=left candidates=3 chosen=3 by=name why=noControl"),
            ("Toca o vídeo da Marina", feed, "play outcome=left candidates=3 why=noSuchName"),
            ("Pausa o quinto vídeo", feed, "pause outcome=left candidates=3 why=noSuchPlace"),
            ("Dá play no vídeo de baixo", PostScreens.feed(), "play outcome=left candidates=0 why=noVideo"),
        ] {
            let lines = try await done(said, screen).lines
            #expect(lines.first.map(Self.withoutTime) == "screen intent kind=video.\(line)", "\(said)")
            #expect(!lines.joined().contains("Caio"))
        }
        #expect(try await done("Curte o post do Caio", feed).lines.allSatisfy { !$0.contains("video.") })
    }
}
