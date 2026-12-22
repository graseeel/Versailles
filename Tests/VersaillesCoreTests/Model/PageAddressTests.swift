import Foundation
import Testing
import VersaillesCore

@Suite("Which web page a reading is of")
struct PageAddressTests {
    @Test(arguments: [
        ("https://a.example/pedidos/1001", "https://a.example/pedidos/1002", false),
        ("https://a.example/pedidos?id=1", "https://a.example/pedidos?id=2", false),
        ("https://a.example/#/pedidos/1001", "https://a.example/#/pedidos/1002", false),
        ("https://a.example/ajuda#topo", "https://a.example/ajuda#fim", true),
        ("https://a.example/ajuda", "https://a.example/ajuda", true),
    ])
    func addresses(one: String, other: String, same: Bool) throws {
        let first = PageAddress.fingerprint(of: try #require(URL(string: one)))
        #expect((first == PageAddress.fingerprint(of: try #require(URL(string: other)))) == same)
    }

    @Test func anAddressThatCouldNotBeReadSaysNothing() {
        func snapshot(_ page: UInt64?) -> AccessibilitySnapshot {
            AccessibilitySnapshot(app: AppRef(bundleID: nil, name: "Browser", pid: 1), elements: [], capturedAt: Date(), pageFingerprint: page)
        }
        #expect(snapshot(1).isAnotherPage(than: snapshot(2)))
        #expect(!snapshot(1).isAnotherPage(than: snapshot(1)))
        #expect(!snapshot(nil).isAnotherPage(than: snapshot(1)))
        #expect(!snapshot(1).isAnotherPage(than: snapshot(nil)))
    }

    /// Nothing of the address is kept, and what models are shown does not carry even the number.
    @Test func theAddressIsNotKept() throws {
        let url = try #require(URL(string: "https://a.example/?token=segredo"))
        let snapshot = AccessibilitySnapshot(app: AppRef(bundleID: nil, name: "Browser", pid: 1), elements: [], capturedAt: Date(),
                                             pageFingerprint: PageAddress.fingerprint(of: url))
        #expect(!String(decoding: try JSONEncoder().encode(snapshot), as: UTF8.self).contains("segredo"))
        #expect(PrivacyRedactor().redactAccessibilitySnapshot(snapshot).snapshot.pageFingerprint == nil)
    }
}
