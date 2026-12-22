import ApplicationServices
import Foundation
import Testing
@testable import VersaillesMac
import VersaillesCore
import VersaillesPlatform

// N3 (21/12/2026): the Mac reader reads a field once more right after Versailles wrote into it, by the
// handle `pin` gave it. Fake trees and recorded handles only, no TCC: a secure field is decided from what was
// recorded, before any accessibility request, and a masked value is never given back.

private let browser = AppRef(bundleID: "com.example.browser", name: "Ardia", pid: 1)

private func draft(
    _ rawRole: String, subrole: String? = nil, value: String?, focused: Bool
) -> AccessibilityDraftElement {
    AccessibilityDraftElement(
        id: ElementID(rawValue: "e4"), parent: ElementID(rawValue: "e1"), depth: 3, rawRole: rawRole,
        subrole: subrole, label: "Apelido", value: value, frame: Rect(x: 40, y: 80, width: 240, height: 24),
        isFocused: focused
    )
}

private func reader(trusted: Bool = true) -> AXAccessibilityReader {
    AXAccessibilityReader(
        nowNanoseconds: { DispatchTime.now().uptimeNanoseconds },
        environment: AccessibilityProcessEnvironment(
            isProcessTrusted: { trusted },
            frontmostApplication: { nil },
            isOwnProcessActive: { false },
            windows: { [] }
        )
    )
}

@Suite("Reading a field again after writing, on the Mac (N3)")
struct WrittenFieldReadbackTests {
    @Test("The page's field read again: its value, and the focus by its own word or by the application's")
    func aTextFieldGivesItsValueAndFocus() {
        #expect(AXAccessibilityReader.writtenFieldReading(
            draft: draft("AXTextField", value: "", focused: false), focusedInApplication: false
        ) == .read(value: "", isFocused: false))
        #expect(AXAccessibilityReader.writtenFieldReading(
            draft: draft("AXTextField", value: "Marina", focused: true), focusedInApplication: nil
        ) == .read(value: "Marina", isFocused: true))
        #expect(AXAccessibilityReader.writtenFieldReading(
            draft: draft("AXTextArea", value: "Teste", focused: false), focusedInApplication: true
        ) == .read(value: "Teste", isFocused: true))
        #expect(AXAccessibilityReader.writtenFieldReading(
            draft: draft("AXTextField", value: nil, focused: false), focusedInApplication: nil
        ) == .read(value: nil, isFocused: false))
    }

    @Test("A secure field, or a value shown masked, is never given back")
    func secureAndMaskedAreNotRead() {
        #expect(AXAccessibilityReader.writtenFieldReading(
            draft: draft("AXSecureTextField", value: "segredo", focused: true), focusedInApplication: nil
        ) == .notRead)
        #expect(AXAccessibilityReader.writtenFieldReading(
            draft: draft("AXTextField", subrole: "AXSecureTextField", value: "segredo", focused: true),
            focusedInApplication: nil
        ) == .notRead)
        #expect(AXAccessibilityReader.writtenFieldReading(
            draft: draft("AXTextField", value: "••••••", focused: true), focusedInApplication: nil
        ) == .notRead)
        #expect(AXAccessibilityReader.writtenFieldReading(
            draft: draft("AXTextField", value: "****", focused: true), focusedInApplication: nil
        ) == .notRead)
        // Text that only has a star in it is not masked.
        #expect(WrittenFieldReading.isMasked("5 * 3") == false)
    }

    @Test("A recorded secure field is not read, before any accessibility request")
    func aRecordedSecureFieldIsNotRead() async throws {
        let reader = reader()
        let id = ElementID(rawValue: "e7")
        let secure = ScreenElement(
            id: id, role: .textField, rawRole: "AXSecureTextField", subrole: "AXSecureTextField", label: "Senha",
            frame: Rect(x: 0, y: 0, width: 100, height: 20), app: browser
        )
        reader.testingRecord(
            AccessibilitySnapshot(app: browser, windowTitle: nil, elements: [secure], capturedAt: Date(), focusedElement: id),
            handles: [id: AXUIElementCreateApplication(1)]
        )
        #expect(try await reader.readWrittenField(secure) == .notRead)
    }

    @Test("An element the reader does not know is not read; without permission the reading fails")
    func unknownElementAndNoPermission() async throws {
        let field = ScreenElement(id: ElementID(rawValue: "pin-9"), role: .textField, rawRole: "AXTextField", app: browser)
        #expect(try await reader().readWrittenField(field) == .notRead)
        await #expect(throws: VersaillesError.permissionDenied(.accessibility)) {
            _ = try await reader(trusted: false).readWrittenField(field)
        }
    }

    @Test("The reading has a short budget of its own")
    func shortBudget() {
        #expect(AXAccessibilityReader.writtenFieldReadNanoseconds <= 100_000_000)
        #expect(reader().readsWrittenFields)
    }
}
