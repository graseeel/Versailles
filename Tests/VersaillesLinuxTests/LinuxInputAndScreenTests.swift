import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
@testable import VersaillesLinux

@Suite("Keys on Linux")
struct LinuxKeysTests {
    @Test("The shell listens while there is work and somebody to tell, and the end of one stream silences no other")
    func watching() {
        var watching = LinuxInputDriver.Watching()
        #expect(watching.change { $0.isWorking = false } == nil)
        #expect(watching.change { $0.streams += 1 } == nil, "the session is open, and idle")
        #expect(watching.change { $0.isWorking = true } == true)
        #expect(watching.change { $0.streams += 1 } == nil)
        #expect(watching.change { $0.streams -= 1 } == nil, "a step ended, not the request")
        #expect(watching.change { $0.isWorking = false } == false)
        #expect(watching.change { $0.isWorking = false } == nil)
    }

    @Test("The end of a sum is a key in a calculator, and a letter everywhere else", arguments: [
        ("12*12=", "org.gnome.Calculator", "12*12", true), ("=", "org.kde.kcalc", "", true), ("12*12", "org.gnome.Calculator", "12*12", false),
        ("a=", "org.gnome.TextEditor", "a=", false), ("=", "libreoffice-calc", "=", false), ("1+1=", nil, "1+1=", false),
    ] as [(String, String?, String, Bool)])
    func sums(_ text: String, _ application: String?, _ words: String, _ solves: Bool) {
        #expect(LinuxInputDriver.sum(text, in: application) == (words, solves))
    }

    @Test("The wheel goes about as far as was asked, the way of the Mac", arguments: [
        (-400, 40), (400, -40), (-50, 5), (0, 0), (-100_000, 10_000), (100_000, -10_000), (-1e9, 10_000), (.nan, 0), (.infinity, 0),
    ] as [(Double, Double)])
    func wheel(_ points: Double, _ told: Double) { #expect(LinuxInputDriver.wheel(points) == told) }

    @Test("The Mac's chords are the ones of here", arguments: [
        ("c", [.command], [0xFFE3, 0x63]), ("t", [.command, .shift], [0xFFE3, 0xFFE1, 0x74]), ("tab", [.option], [0xFFE9, 0xFF09]),
        ("q", [.command], [0xFFE9, 0xFFC1]), ("f", [.command, .control], [0xFFC8]), ("up", [.command], [0xFFE3, 0xFF50]),
        ("left-bracket", [.command], [0xFFE9, 0xFF51]), ("delete", [.command, .option], [0xFFE1, 0xFFFF]),
        ("m", [.command], [0xFFEB, 0x68]), ("h", [.command], [0xFFEB, 0x68]), ("m", [.control], [0xFFE3, 0x6D]), ("h", [.control], [0xFFE3, 0x68]),
        ("show-desktop", [], [0xFFEB, 0x64]), ("return", [], [0xFF0D]), ("f5", [], [0xFFC2]), ("7", [], [0x37]),
    ] as [(String, Set<Modifier>, [UInt32])])
    func chords(key: String, modifiers: Set<Modifier>, expected: [UInt32]) throws {
        #expect(try LinuxInputDriver.symbols(for: KeyCombo(key: key, modifiers: modifiers)) == expected)
    }

    @Test("A key that does not exist is refused, never another one in its place", arguments: ["f25", "f0", "hyper", "", "ç"])
    func unknown(key: String) {
        #expect(throws: VersaillesError.self) { try LinuxInputDriver.symbol(for: key) }
    }

    @Test("Text goes key by key only when every letter has a key")
    func typing() {
        #expect(LinuxInputDriver.symbols(typing: "ls\n") == [0x6C, 0x73, 0xFF0D])
        #expect(LinuxInputDriver.symbols(typing: "ação") == nil)
    }
}

@Suite("Pictures on Linux")
struct LinuxPicturesTests {
    typealias Pixels = LinuxScreenSource.Pixels

    /// Each pixel says where it was.
    private func ramp(_ width: Int, _ height: Int) -> Pixels {
        Pixels(bytes: (0..<height).flatMap { y in (0..<width).flatMap { x in [UInt8(x), UInt8(y), 7, 255] } }, width: width, height: height)
    }

    @Test("A picture goes out as PNG and comes back the same")
    func png() throws {
        let picture = ramp(20, 9)
        let (data, type) = try #require(LinuxScreenSource.encode(picture, .png))
        #expect(type == "image/png")
        #expect(LinuxScreenSource.decode(data) == picture)
        #expect(LinuxScreenSource.decode(Data("not a picture".utf8)) == nil)
    }

    @Test("As JPEG it is one")
    func jpeg() throws {
        let (data, type) = try #require(LinuxScreenSource.encode(ramp(32, 32), .jpeg(quality: 0.8)))
        #expect(type == "image/jpeg")
        #expect(data.prefix(2) == Data([0xFF, 0xD8]))
        #expect(data.suffix(2) == Data([0xFF, 0xD9]))
    }

    @Test("What is secret is painted over whole, also where it only touches a pixel, and nothing around it")
    func cover() {
        var picture = ramp(10, 10)
        LinuxScreenSource.cover([Rect(x: 2.4, y: 3.9, width: 3, height: 1.2), Rect(x: 9, y: 9, width: 50, height: 50), Rect(x: -20, y: 0, width: 5, height: 5)], in: &picture)
        let covered = (0..<100).filter { picture.bytes[$0 * 4] == 0x18 && picture.bytes[$0 * 4 + 2] == 0x1C }
        #expect(covered == [32, 33, 34, 35, 42, 43, 44, 45, 52, 53, 54, 55, 99])
    }

    @Test("A screen is cut out of the picture of all of them")
    func crop() {
        let cut = LinuxScreenSource.cropped(ramp(10, 4), to: Rect(x: 6, y: 1, width: 4, height: 2))
        #expect((cut.width, cut.height) == (4, 2))
        #expect(Array(cut.bytes.prefix(4)) == [6, 1, 7, 255])
        #expect(LinuxScreenSource.cropped(ramp(4, 4), to: Rect(x: 2, y: 2, width: 9, height: 9)).width == 2)
    }

    @Test("Made smaller, each pixel is the average of the ones it stands for")
    func scale() {
        let small = LinuxScreenSource.scaled(ramp(8, 4), maxDimension: 4)
        #expect((small.width, small.height) == (4, 2))
        #expect(Array(small.bytes.prefix(8)) == [0, 0, 7, 255, 2, 0, 7, 255])
        #expect(LinuxScreenSource.scaled(ramp(8, 4), maxDimension: 100) == ramp(8, 4))
    }

    @Test("How much changed")
    func change() {
        #expect(LinuxScreenSource.changeRatio(ramp(64, 64), ramp(64, 64)) == 0)
        #expect(LinuxScreenSource.changeRatio(ramp(64, 64), ramp(32, 64)) == 1)
        #expect(LinuxScreenSource.changeRatio(ramp(64, 64), Pixels(bytes: [UInt8](repeating: 99, count: 64 * 64 * 4), width: 64, height: 64)) > 0.9)
    }
}
