import ApplicationServices
import Foundation
import Testing
@testable import VersaillesMac
import VersaillesCore
import VersaillesPlatform

/// Where the cursor of an editor goes before some text is typed, and what is selected then. The editor is made up: it keeps
/// its text and its selection, and answers as the application would.
@Suite("Putting the cursor in a field, on the Mac")
struct TextPlacementReadingTests {
    private static let notes = AppRef(bundleID: "com.example.notes", name: "Notas", pid: 900_101)

    private final class Editor: @unchecked Sendable {
        let handle = AXUIElementCreateApplication(900_102)
        private let lock = NSLock()
        private var text: String, selection: Range<Int>, made = 0
        /// Some count what is on the page and not in the text: the range is the one asked for, and the words are others.
        private let countsFrom: Int
        /// What it selects when it is asked for a range; nil when it does not take it.
        let selects: @Sendable (Range<Int>) -> Range<Int>?

        init(_ text: String, selection: Range<Int> = 0..<0, countsFrom: Int = 0, selects: @escaping @Sendable (Range<Int>) -> Range<Int>? = { $0 }) {
            (self.text, self.selection, self.countsFrom, self.selects) = (text, selection, countsFrom, selects)
        }
        var selected: String { lock.withLock { String(decoding: Array(text.utf16)[selection], as: UTF16.self) } }
        var place: Range<Int> { lock.withLock { selection } }
        var requestsMade: Int { lock.withLock { made } }

        private func attribute(_ name: String) -> (value: CFTypeRef?, error: AXError) {
            lock.withLock {
                made += 1
                switch name {
                case "AXValue": return (text as CFString, .success)
                case "AXSelectedText":
                    let shown = (selection.lowerBound - countsFrom)..<(selection.upperBound - countsFrom)
                    return (String(decoding: Array(text.utf16)[shown], as: UTF16.self) as CFString, .success)
                case "AXSelectedTextRange":
                    var range = CFRange(location: selection.lowerBound, length: selection.count)
                    return (AXValueCreate(.cfRange, &range), .success)
                default: return (nil, .attributeUnsupported)
                }
            }
        }

        private func select(_ value: CFTypeRef) -> AXError {
            var range = CFRange()
            AXValueGetValue(value as! AXValue, .cfRange, &range)
            guard let taken = selects(range.location..<(range.location + range.length)) else { return .attributeUnsupported }
            lock.withLock { (made, selection) = (made + 1, taken) }
            return .success
        }

        func reader(_ field: ScreenElement) -> AXAccessibilityReader {
            let reader = AXAccessibilityReader(
                nowNanoseconds: { 1 },
                environment: AccessibilityProcessEnvironment(
                    isProcessTrusted: { true }, frontmostApplication: { nil }, isOwnProcessActive: { false }, windows: { [] }),
                requests: AccessibilityRequests(
                    attribute: { self.attribute($1) }, attributes: { _, _ in (nil, .cannotComplete) }, actionNames: { _ in [] },
                    search: { _, _ in (nil, .attributeUnsupported) }, setAttribute: { $1 == "AXSelectedTextRange" ? self.select($2) : .attributeUnsupported }))
            reader.testingRecord(AccessibilitySnapshot(app: notes, elements: [field], capturedAt: Date(timeIntervalSince1970: 0), focusedElement: field.id),
                                 handles: [field.id: handle])
            return reader
        }
    }

    private static func field(_ rawRole: String = "AXTextArea", subrole: String? = nil) -> ScreenElement {
        ScreenElement(id: ElementID(rawValue: "e2"), role: .textArea, rawRole: rawRole, subrole: subrole, label: "Corpo",
                      frame: Rect(x: 0, y: 0, width: 600, height: 400), isFocused: true, app: notes)
    }

    @Test func onlyItsOwnTextIsSelected() async throws {
        let editor = Editor("Lista\n\nO mar\ne a lua\n\nComprar pão", selection: 0..<5), field = Self.field()
        let place = try await editor.reader(field).place(.replacing("O mar\ne a lua"), in: field)
        #expect(place?.foundText == true && place?.before == "" && editor.selected == "O mar\ne a lua")
    }

    @Test func theCursorGoesWhereTheNewTextBelongsAndNothingStaysSelected() async throws {
        let field = Self.field(), value = "Um dois\ntrês"
        for (placement, before, at) in [(TextPlacement.ownLine, "\n", 7), (.after("três"), "\n", 12), (.replacing("quatro"), "\n\n", 12),
                                        (.replacing("três"), "\n\n", 12), (.unlessThere("Um dois"), "", 7)] {
            let editor = Editor(value, selection: 0..<2)
            let place = try await editor.reader(field).place(placement, in: field)
            #expect(place?.before == before && editor.place == at..<at, "\(placement)")
        }
    }

    /// The cursor does not move for a dictated line, and what the person selected stays selected.
    @Test func aDictatedLineLeavesTheCursorWhereItIs() async throws {
        let field = Self.field(), value = "Um dois\ntrês"
        for (selection, before) in [(7..<7, "\n"), (2..<2, ""), (3..<7, "")] {
            let editor = Editor(value, selection: selection)
            let place = try await editor.reader(field).place(.beside("Um dois"), in: field)
            #expect(place?.before == before && editor.place == selection)
        }
    }

    /// Whatever it is that is selected then, nobody is told that it may be typed over.
    @Test func anEditorThatSelectsSomethingElseIsNotTrusted() async throws {
        let field = Self.field(), text = "O mar\ne a lua", value = "Lista\n\n" + text
        let others: [@Sendable (Range<Int>) -> Range<Int>?] = [{ _ in nil }, { _ in 0..<20 }, { _ in 0..<0 }, { $0.lowerBound - 1..<$0.upperBound }]
        for selects in others {
            let editor = Editor(value, selects: selects)
            #expect(try await editor.reader(field).place(.replacing(text), in: field) == nil)
            #expect(try await editor.reader(field).place(.after(text), in: field) == nil)
        }
        #expect(try await Editor(value, countsFrom: 2).reader(field).place(.replacing(text), in: field) == nil)
    }

    @Test func aSecretIsNeverReadNorSelected() async throws {
        for field in [Self.field("AXSecureTextField"), Self.field("AXTextField", subrole: "AXSecureTextField")] {
            let editor = Editor("abc")
            #expect(try await editor.reader(field).place(.ownLine, in: field) == nil)
            #expect(editor.requestsMade == 0)
        }
        let masked = Editor("••••", selection: 0..<4), field = Self.field()
        #expect(try await masked.reader(field).place(.replacing("••••"), in: field) == nil && masked.place == 0..<4)
    }

    @Test func aFieldItDoesNotKnowIsLeftAlone() async throws {
        let editor = Editor("O mar"), other = ScreenElement(id: ElementID(rawValue: "pin-9"), role: .textArea, rawRole: "AXTextArea", app: Self.notes)
        #expect(try await editor.reader(Self.field()).place(.ownLine, in: other) == nil && editor.requestsMade == 0)
    }
}
