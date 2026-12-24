import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
import VersaillesTestSupport
@testable import VersaillesRuntime

/// A box and what it holds, answering one short question at a time.
private final class BoxReader: AccessibilityReader, @unchecked Sendable {
    struct Box: Sendable {
        var value: String? = "Já chego"
        var signs: [ElementSigns?] = [ElementSigns(name: 1), ElementSigns(name: 2)]
        var selection: ElementSelection? = .text("")
        var answers = true
    }
    private let box = PortableLock(initialState: Box())
    private let asked = PortableLock(initialState: 0)
    /// How many times the value was asked for.
    var questions: Int { asked.withLock { $0 } }
    func change(_ body: @Sendable (inout Box) -> Void) { box.withLock { body(&$0) } }

    func signs(of elements: [ElementID]) async -> (@Sendable () async -> [ElementSigns?])? {
        { [self] in box.withLock { box in elements.indices.map { box.answers && $0 < box.signs.count ? box.signs[$0] : nil } } }
    }
    func pin(_ approved: ScreenElement) async throws -> ScreenElement {
        guard box.withLock({ $0.answers }) else { throw VersaillesError.unsupported("no answer") }
        return approved
    }
    func readWrittenField(_ element: ScreenElement) async throws -> WrittenFieldReading {
        asked.withLock { $0 += 1 }
        return box.withLock { $0.answers ? .read(value: $0.value, isFocused: true) : .notRead }
    }
    func selection(in approved: ScreenElement) async -> ElementSelection? { box.withLock { $0.answers ? $0.selection : nil } }

    func frontmostApplication() async throws -> AppRef? { nil }
    func snapshot(_ query: AccessibilityQuery) async throws -> AccessibilitySnapshot { throw VersaillesError.unsupported("not read") }
    func element(at point: Point) async throws -> ScreenElement? { nil }
    func perform(_ actionName: String, on element: ElementID) async throws {}
    func setValue(_ value: String, on element: ElementID) async throws {}
    func focus(_ element: ElementID) async throws {}
    func changes(for app: AppRef?) -> AsyncStream<AccessibilityChange> { AsyncStream { $0.finish() } }
}

/// What a question shows is asked again of its own fields after the yes, never of the whole screen, and what does not answer says
/// nothing: the step then goes on, as it did before anybody asked.
@Suite("The fields a question showed", .timeLimit(.minutes(5)))
struct WatchedFieldsTests {
    private static let fields = ["box", "to"].map { ElementID(rawValue: $0) }.map {
        ScreenElement(id: $0, role: .textArea, rawRole: "AXTextArea", label: "Mensagem", value: "Já chego", frame: Rect(x: 0, y: 0, width: 300, height: 40))
    }
    private static func observer(_ reader: BoxReader) -> ScreenObserver {
        ScreenObserver(accessibilityReader: reader, screenSource: FakeScreenSource(), configuration: .init(ownProcessID: -1))
    }

    /// Whether `body` counts as a change.
    private func isNoticed(_ body: @Sendable (inout BoxReader.Box) -> Void) async throws -> Bool {
        let reader = BoxReader(), observer = Self.observer(reader)
        let hasChanged = try #require(await observer.watchFields(Self.fields, title: false))
        #expect(await hasChanged() == false, "nothing changed yet")
        reader.change(body)
        return await hasChanged()
    }

    @Test("another text, another name, another selection or a field put away")
    func changed() async throws {
        #expect(try await isNoticed { $0.value = "Já chego, e levo o bolo" })
        #expect(try await isNoticed { $0.value = nil })
        #expect(try await isNoticed { $0.signs[0] = ElementSigns(name: 9) })
        #expect(try await isNoticed { $0.signs[1] = ElementSigns(isGone: true) })
        #expect(try await isNoticed { $0.selection = .text("Já") })
    }

    @Test("what does not answer says nothing")
    func silent() async throws {
        #expect(try await !isNoticed { $0.answers = false })
        #expect(try await !isNoticed { $0.signs = [nil, nil] })
        #expect(try await !isNoticed { $0.selection = nil })
        // Nor what never answered: nobody can say later that it changed.
        let reader = BoxReader()
        reader.change { $0.answers = false; $0.signs = [] }
        let hasChanged = await Self.observer(reader).watchFields(Self.fields, title: false)
        reader.change { $0.answers = true; $0.value = "Outra coisa" }
        #expect(await hasChanged?() != true)
        #expect(await Self.observer(BoxReader()).watchFields([], title: true) == nil)
    }

    /// Each question may take its whole time, and they come between the yes and the step.
    @Test("the first field that does not answer is the last one asked")
    func stops() async throws {
        let reader = BoxReader(), hasChanged = try #require(await Self.observer(reader).watchFields(Self.fields, title: false))
        reader.change { $0.answers = false }
        let before = reader.questions
        #expect(await hasChanged() == false)
        #expect(reader.questions == before + 1)
    }
}
