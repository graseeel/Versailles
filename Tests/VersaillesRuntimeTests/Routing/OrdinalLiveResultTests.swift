import Foundation
import Testing
import VersaillesCore
@testable import VersaillesRuntime

@Suite("The list of titles with a length takes the ones built like them")
struct OrdinalLiveResultTests {
    private static let app = AppRef(bundleID: "dev.test.browser", name: "Browser", pid: 3)

    /// Headed links in one column, one every 260 points.
    private static func page(
        _ titles: [String], beside: [Int: String] = [:], truncated: Bool = false
    ) -> AccessibilitySnapshot {
        var elements: [ScreenElement] = []
        for (index, title) in titles.enumerated() {
            let y = 217 + Double(index) * 260
            let frame = Rect(x: 690, y: y, width: 480, height: 24)
            elements.append(ScreenElement(id: ElementID(rawValue: "h\(index)"), role: .other, rawRole: "AXHeading",
                                          frame: frame))
            var link = ScreenElement(id: ElementID(rawValue: "t\(index)"), role: .link, rawRole: "AXLink",
                                     label: title, frame: frame, actions: ["AXPress"])
            link.parent = ElementID(rawValue: "h\(index)")
            elements.append(link)
            if let text = beside[index] {
                elements.append(ScreenElement(id: ElementID(rawValue: "s\(index)"), role: .staticText,
                                              rawRole: "AXStaticText", value: text,
                                              frame: Rect(x: 690, y: y + 40, width: 200, height: 16)))
            }
        }
        var snapshot = AccessibilitySnapshot(app: app, elements: elements, capturedAt: Date())
        snapshot.truncated = truncated
        return snapshot
    }

    private func pick(_ said: String, on page: AccessibilitySnapshot) throws -> OrdinalTargetResolution {
        OrdinalTargeting().resolve(try #require(OrdinalReference.parse(said)), on: page)
    }

    private static let videos = ["Gatos dormindo 3 minutos", "Gatos pulando 4 minutos", "Gatos comendo 5 minutos"]

    @Test func aLiveStreamAboveTheFirstLengthIsTheFirst() throws {
        let page = Self.page(["Gatos agora na sala"] + Self.videos)
        #expect(try pick("clica no primeiro vídeo", on: page) == .target(ElementID(rawValue: "t0")))
    }

    @Test(arguments: [("Canal dos Gatos", "12 mil inscritos"), ("Gatos sem parar", "Playlist"),
                      ("Mix de gatos engraçados", "50 vídeos")])
    func aChannelOrAListStaysOut(_ title: String, _ line: String) throws {
        let page = Self.page([title] + Self.videos, beside: [0: line])
        #expect(try pick("clica no primeiro vídeo", on: page) == .target(ElementID(rawValue: "t1")))
    }

    @Test func aCutTreeStillGivesAnItemWithAnotherReadAfterIt() throws {
        let page = Self.page(Self.videos, truncated: true)
        #expect(try pick("clica no primeiro vídeo", on: page) == .target(ElementID(rawValue: "t0")))
        for said in ["clica no terceiro vídeo", "clica no último vídeo"] {
            guard case .ambiguous = try pick(said, on: page) else {
                Issue.record("\(said): the cut may hide what follows")
                continue
            }
        }
    }
}
