import Foundation
import Testing
import VersaillesCore
@testable import VersaillesRuntime

@Suite("A video with no sound is seen to play")
struct SeenToPlayTests {
    private static let app = AppRef(bundleID: "com.example.browser", name: "Navegador", pid: 7)
    private static let start = Date(timeIntervalSince1970: 1_750_000_000)

    private func element(_ id: String, _ role: ElementRole, _ label: String?, value: String? = nil, x: Double = 100, subrole: String? = nil) -> ScreenElement {
        ScreenElement(id: ElementID(rawValue: id), role: role, rawRole: "AX" + role.rawValue, subrole: subrole, label: label, value: value,
                      frame: Rect(x: x, y: 100, width: role == .slider ? 400 : 40, height: 20), isEnabled: true, app: Self.app)
    }

    private func screen(_ elements: [ScreenElement], title: String = "Página", at second: Double = 0) -> AccessibilitySnapshot {
        AccessibilitySnapshot(app: Self.app, windowTitle: title, elements: elements, capturedAt: Self.start.addingTimeInterval(second))
    }

    private func isSeen(_ now: AccessibilitySnapshot, since before: AccessibilitySnapshot?, pressed: Rect? = nil, earlier: AccessibilitySnapshot? = nil) -> Bool {
        PlaybackRequest.isPlaying(soundBefore: false, soundNow: false, acted: true, screenBefore: before, screen: now, pressed: pressed, earlier: earlier)
    }

    @Test("a button that pauses, where there was none or where it was pressed")
    func pauseButton() {
        let play = element("a", .button, "Reproduzir"), pause = element("a", .button, "Pausar"), other = element("b", .button, "Pausar", x: 600)
        #expect(isSeen(screen([pause]), since: screen([play])))
        #expect(isSeen(screen([pause, other]), since: screen([play, other]), pressed: play.frame))
        #expect(!isSeen(screen([play, other]), since: screen([play, other]), pressed: play.frame), "the one that played already is another video")
        #expect(!isSeen(screen([pause]), since: screen([pause]), pressed: pause.frame))
        #expect(!isSeen(screen([element("f", .button, "Pausar", subrole: ScreenElement.floatingPlayerSubrole)]), since: screen([])), "a floating video is of another tab")
    }

    @Test("on a page that opened, the button of its own video, and not of another beside it")
    func mainVideo() {
        func box(_ id: String, _ role: ElementRole, _ label: String, _ frame: Rect) -> ScreenElement {
            ScreenElement(id: ElementID(rawValue: id), role: role, rawRole: "AXGroup", label: label, frame: frame, isEnabled: true, app: Self.app)
        }
        let video = box("v", .group, "Player de vídeo", Rect(x: 100, y: 100, width: 800, height: 450)), before = screen([], title: "Lista")
        let play = box("p", .button, "Reproduzir", Rect(x: 120, y: 510, width: 30, height: 26)), pause = box("p", .button, "Pausar", Rect(x: 120, y: 510, width: 30, height: 26))
        let other = box("o", .button, "Pausar", Rect(x: 1_000, y: 200, width: 30, height: 26))
        #expect(isSeen(screen([video, pause]), since: before))
        #expect(!isSeen(screen([video, other]), since: before))
        #expect(!isSeen(screen([video, play, other]), since: before))
        #expect(PlaybackRequest.isSeenStopped(on: screen([video, play, other])))
        // What moves beside a video that waits for its press is of the other.
        let one = [video, play, other, element("t", .staticText, "0:03 / 0:30")], next = [video, play, other, element("t", .staticText, "0:04 / 0:30")]
        #expect(!isSeen(screen(next, at: 1), since: before, earlier: screen(one)))
    }

    @Test("a time or a bar that goes on between two readings", arguments: [
        ("0:27 / 2:00", "0:28 / 2:00"), ("0:27", "0:28"), ("3 de 120 s", "4 de 120 s"), ("-1:53", "-1:52"), ("1:02:03", "1:02:04"),
        ("Faltam 1:53", "Faltam 1:52"), ("Tempo decorrido 0:07", "Tempo decorrido 0:08"),
    ])
    func timeGoesOn(_ first: String, _ second: String) {
        let one = screen([element("t", .staticText, first)]), next = screen([element("t", .staticText, second)], at: 1)
        #expect(isSeen(next, since: one, earlier: one))
        #expect(!isSeen(screen([element("t", .staticText, first)], at: 1), since: one, earlier: one), "stopped")
    }

    @Test("numbers that are of something else", arguments: [
        ("120 pessoas assistindo", "121 pessoas assistindo"), ("0:07", "1:07"), ("4:12", "9:05"), ("Há 3 dias", "Há 4 dias"), ("1.204 curtidas", "1.205 curtidas"),
        ("A oferta termina em 0:59", "A oferta termina em 0:58"), ("0:59", "0:58"), ("há 12 s", "há 13 s"),
    ])
    func otherNumbers(_ first: String, _ second: String) {
        let one = screen([element("t", .staticText, first)]), next = screen([element("t", .staticText, second)], at: 0.4)
        #expect(!isSeen(next, since: one, earlier: one))
    }

    @Test("the clock of the page goes on too, and plays nothing")
    func clock() {
        func time(_ second: Double) -> String {
            let parts = Calendar(identifier: .gregorian).dateComponents([.hour, .minute, .second], from: Self.start.addingTimeInterval(second))
            return String(format: "%02d:%02d:%02d", parts.hour ?? 0, parts.minute ?? 0, parts.second ?? 0)
        }
        let one = screen([element("t", .staticText, time(0))]), next = screen([element("t", .staticText, time(1))], at: 1)
        #expect(!isSeen(next, since: one, earlier: one))
    }

    @Test("a bar of time, and not the one of the volume")
    func bar() {
        func bar(_ name: String, _ at: String, _ second: Double) -> AccessibilitySnapshot { screen([element("s", .slider, name, value: at)], at: second) }
        #expect(isSeen(bar("Barra de tempo do vídeo", "3.4", 1), since: bar("Barra de tempo do vídeo", "3.1", 0), earlier: bar("Barra de tempo do vídeo", "3.1", 0)))
        #expect(!isSeen(bar("Volume", "60", 1), since: bar("Volume", "50", 0), earlier: bar("Volume", "50", 0)))
    }

    @Test("the player says so in its own words", arguments: [
        ("Tocando em 3 de 120 s", true), ("Playing 0:03 / 2:00", true), ("Reproduzindo agora 0:03", true),
        ("Pausado em 3 de 120 s", false), ("Tocando em Frente", false), ("Tocando em Frente 4:12", false), ("Playing for Keeps 3:20", false),
    ])
    func ownWords(_ text: String, _ plays: Bool) {
        #expect(isSeen(screen([element("t", .staticText, text)]), since: screen([])) == plays)
        #expect(!isSeen(screen([element("t", .staticText, text)]), since: screen([element("t", .staticText, text)])), "it was there before")
    }

    @Test("with a sound there before, nothing of this is enough")
    func overSound() {
        let one = screen([element("t", .staticText, "0:07 / 2:00")]), next = screen([element("t", .staticText, "0:08 / 2:00")], at: 1)
        #expect(!PlaybackRequest.isPlaying(soundBefore: true, soundNow: true, acted: true, screenBefore: one, screen: next, earlier: one))
    }

    @Test("a button named so, or in the middle of the video, asks for one more press")
    func stopped() {
        let play = element("a", .button, "Reproduzir")
        #expect(PlaybackRequest.isSeenStopped(on: screen([play])))
        #expect(!PlaybackRequest.isSeenStopped(on: screen([element("a", .button, "Pausar")])))
        #expect(!PlaybackRequest.isSeenStopped(on: screen([element("t", .staticText, "Um vídeo")])))
        // The big one on the picture has no name on many pages, and the buttons of other videos are beside it.
        func box(_ id: String, _ role: ElementRole, _ label: String?, _ frame: Rect) -> ScreenElement {
            ScreenElement(id: ElementID(rawValue: id), role: role, rawRole: "AXGroup", label: label, frame: frame, isEnabled: true, app: Self.app)
        }
        let video = box("v", .group, "Player de vídeo", Rect(x: 100, y: 100, width: 800, height: 450))
        #expect(PlaybackRequest.isSeenStopped(on: screen([video, box("b", .button, nil, Rect(x: 460, y: 290, width: 80, height: 70))])))
        #expect(!PlaybackRequest.isSeenStopped(on: screen([video, box("b", .button, "Reproduzir", Rect(x: 1000, y: 290, width: 80, height: 30))])))
    }
}
