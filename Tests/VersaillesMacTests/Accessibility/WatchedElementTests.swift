import ApplicationServices
import Foundation
import Testing
import VersaillesPlatform
@testable import VersaillesMac

/// What one element says of itself in one round trip, to tell whether a click changed it.
@Suite("Signs of an element")
struct WatchedElementTests {
    private func signs(_ values: [String: CFTypeRef], error: AXError = .success) -> ElementSigns? {
        nonisolated(unsafe) let values = values
        var requests = AccessibilityRequests.live
        requests.attributes = { _, names in
            (error == .success ? names.map { values[$0] ?? kCFNull as CFTypeRef } : nil, error)
        }
        // Any process but this one: nothing is really asked of it.
        return WatchedElement(handle: AXUIElementCreateApplication(1)).signs(requests: requests, messagingTimeout: 0.1)
    }

    @Test func aPageThatGoesElsewhereOrLoadsHasChanged() throws {
        let first = try #require(signs(["AXURL": URL(string: "https://example.com/a")! as CFURL, "AXLoaded": kCFBooleanTrue]))
        let second = try #require(signs(["AXURL": URL(string: "https://example.com/b")! as CFURL, "AXLoaded": kCFBooleanTrue]))
        let loading = try #require(signs(["AXURL": URL(string: "https://example.com/a")! as CFURL, "AXLoaded": kCFBooleanFalse]))
        #expect(first.changed(to: second) && first.changed(to: loading) && !first.changed(to: first))
        #expect(first.state == nil && first.name == nil)
    }

    @Test func aSwitchARowAndANameAreTold() throws {
        let off = try #require(signs(["AXValue": 0 as CFNumber, "AXSelected": kCFBooleanFalse, "AXTitle": "Tocar" as CFString]))
        #expect(off.changed(to: try #require(signs(["AXValue": 1 as CFNumber]))))
        #expect(off.changed(to: try #require(signs(["AXSelected": kCFBooleanTrue]))))
        #expect(off.changed(to: try #require(signs(["AXTitle": "Pausar" as CFString]))))
    }

    @Test func whatIsTypedIsNeverLookedAt() throws {
        #expect(try #require(signs(["AXValue": "segredo" as CFString])) == ElementSigns())
    }

    @Test func anElementGoneIsAChangeAndOneThatDoesNotAnswerIsNot() throws {
        let before = try #require(signs(["AXTitle": "Tocar" as CFString]))
        #expect(before.changed(to: try #require(signs([:], error: .invalidUIElement))))
        #expect(signs([:], error: .cannotComplete) == nil)
    }
}
