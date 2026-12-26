import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
import WinSDK
@testable import VersaillesWindows

/// What is asked of a page in a real browser, that no window of a test is like. It opens nothing: whoever runs it opens
/// `Tests/Fixtures/windows-page.html` in a browser and says which process has the window.
private let browser = ProcessInfo.processInfo.environment["VERSAILLES_PAGE_TEST"].flatMap { Int32($0) }

@Suite(.enabled(if: browser != nil), .serialized) struct WindowsPageOnScreenTests {
    private let reader = WindowsAccessibilityReader()
    private var app: AppRef { processAppRef(pid: browser!) }

    private func page(_ change: (inout AccessibilityQuery) -> Void = { _ in }) async throws -> AccessibilitySnapshot {
        var query = AccessibilityQuery(app: app, maxElements: 1_500, maxDepth: 60, interactiveOnly: false, includeOffscreen: false)
        change(&query)
        return try await reader.snapshot(query)
    }

    private static func name(_ element: ScreenElement) -> String { [element.title, element.label, element.value].compactMap { $0 }.joined(separator: " ") }

    /// A browser makes the tree of a page only once somebody asks for it.
    private func element(_ words: String, _ roles: ElementRole...) async throws -> ScreenElement {
        if let window = applicationWindows().first(where: { $0.pid == browser! }) { _ = await WindowsApplicationController.bringForward(window.handle) }
        for _ in 0..<40 {
            if let found = try await page().elements.first(where: { Self.name($0).contains(words) && (roles.isEmpty || roles.contains($0.role)) }) { return found }
            try await Task.sleep(for: .milliseconds(250))
        }
        return try #require(nil as ScreenElement?, "\(words) is not on the page")
    }

    @Test func aLinkSaysWhereItGoesAndAButtonDoesNot() async throws {
        #expect(await reader.address(of: try await element("Ver o anúncio", .link)) == URL(string: "https://exemplo.invalid/anuncio?numero=7"))
        #expect(await reader.address(of: try await element("Responder", .button)) == nil)
    }

    @Test func whatIsAroundAButtonHasTheWordsBesideIt() async throws {
        let button = try await element("Responder", .button), around = try #require(await reader.surroundings(of: button))
        #expect(around.elements.contains { Self.name($0).contains("bicicleta azul") })
        #expect(around.elements.contains { $0.id == button.id })
        #expect(!around.elements.contains { Self.name($0).contains("nada-de-ler") })
    }

    @Test func theFieldsOfThePageAndNoPassword() async throws {
        let button = try await element("Responder", .button), fields = try #require(await reader.textFields(around: button))
        for (words, value) in [("Recado", "uma linha\noutra linha"), ("Mensagem", "Bom dia, praça"), ("Rascunho", "um rascunho solto")] {
            let field = fields.first { [$0.title, $0.label, $0.help, $0.placeholder].contains { $0?.contains(words) == true } }
            #expect(field?.role == .textArea, "\(words): \(field?.rawRole ?? "none")")
            #expect(field?.value == value, "\(words)")
        }
        #expect(!fields.contains { $0.value?.contains("nada-de-ler") == true })
    }

    @Test func wordsAreSelectedWhereAsked() async throws {
        for (field, old) in [("Recado", "outra"), ("Mensagem", "dia")] {
            let field = try await element(field, .textArea), value = try #require(field.value)
            let start = try #require(value.utf16.indices.first { value.utf16[$0...].starts(with: old.utf16) })
            let from = value.utf16.distance(from: value.utf16.startIndex, to: start), range = from..<from + old.utf16.count
            try await reader.focus(field.id)
            let place = try #require(try await reader.place(.instead(of: value, only: range), in: field))
            #expect(place.foundText && place.range == range)
            #expect(await reader.selection(in: field) == .text(old))
            #expect(await reader.selectedRange(in: field, holding: value) == range)
        }
    }

    @Test func aLongPageIsReadToTheEndInParts() async throws {
        _ = try await element("Responder", .button)
        let sweep = Foundation.UUID()
        var read: Set<String> = [], parts = 0, isWhole = false
        while !isWhole, parts < 60 {
            let part = try await page { ($0.sweep, $0.includeOffscreen, $0.record) = (sweep, true, .nothing) }
            read.formUnion(part.elements.map(Self.name))
            (parts, isWhole) = (parts + 1, !part.truncated)
        }
        #expect(isWhole, "\(parts) parts")
        #expect((1...300).filter { number in !read.contains { $0.contains("Parágrafo \(number) da praça") } }.isEmpty)
        #expect(!read.contains { $0.contains("nada-de-ler") })
    }

    @Test func onlyTheControlsAndWhichPageItIs() async throws {
        _ = try await element("Responder", .button)
        let whole = try await page(), again = try await page(), controls = try await page { $0.controlsOnly = true }
        #expect(controls.elements.contains { $0.role == .button && Self.name($0).contains("Responder") })
        #expect(controls.elements.contains { $0.role == .link && Self.name($0).contains("Ver o anúncio") })
        #expect(!controls.elements.contains { Self.name($0).contains("Parágrafo") })
        #expect(whole.pageFingerprint != nil && whole.pageFingerprint == again.pageFingerprint)
        #expect(whole.windowIdentity != nil && whole.windowIdentity == controls.windowIdentity)
    }

    @Test func aReadingThatStopsAtThePageHasNothingOfIt() async throws {
        _ = try await element("Responder", .button)
        let read = try await page { $0.stopsAtPage = true }
        #expect(read.truncated && read.elements.contains { $0.rawRole == "AXWebArea" })
        // Not of a button, which may have the focus: that one is always told.
        #expect(!read.elements.contains { Self.name($0).contains("Parágrafo") })
    }

    @Test func thePageSaysWhetherItHasLoaded() async throws {
        _ = try await element("Responder", .button)
        let page = try #require(try await page().elements.first { $0.rawRole == "AXWebArea" })
        let signs = await reader.signs(of: [page.id])
        #expect(await signs?().first??.isLoaded == true)
    }

    @Test func whichControlIsAtAPlace() async throws {
        let link = try await element("Ver o anúncio", .link), button = try await element("Responder", .button)
        #expect(await reader.isAnotherControl(at: try #require(button.frame).center, inside: button) == false)
        #expect(await reader.isAnotherControl(at: try #require(link.frame).center, inside: button))
    }
}
