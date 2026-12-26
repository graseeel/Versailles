import Foundation
import Testing
@testable import VersaillesCore

/// "Aperta control v" pastes on Windows, and is judged as a paste only if the step has the key by the name the gate knows.
@Suite("The keys a person says are the ones of their keyboard")
struct SaidKeysBySystemTests {
    private func step(_ said: String, on system: HostSystem) -> Action? {
        guard case let .local(actions) = CommandGrammar(system: system).parse(normalized: said, originalRemainder: nil, snapshot: nil, lastActionLine: nil) else { return nil }
        return actions.count == 1 ? actions.first : nil
    }

    @Test(arguments: [
        ("aperta control v", "cmd+v", "ctrl+v"), ("press control v", "cmd+v", "ctrl+v"), ("aperta alt f4", "cmd+q", "option+f4"), ("press alt f4", "cmd+q", "option+f4"),
        ("aperta control w", "cmd+w", "ctrl+w"), ("aperta control d", "cmd+d", "ctrl+d"), ("aperta command v", "cmd+v", "cmd+v"),
        ("aperta f2", "f2", "f2"), ("aperta tab", "tab", "tab"), ("aperta escape", "escape", "escape"),
        // The key called so on each keyboard.
        ("aperta delete", "forward-delete", "delete"), ("press delete", "forward-delete", "delete"), ("aperta shift delete", "cmd+option+delete", "shift+delete"),
        ("aperta control backspace", "ctrl+delete", "ctrl+delete"), ("press control delete", "cmd+forward-delete", "ctrl+delete"),
    ])
    func keys(said: String, onWindows: String, onTheMac: String) {
        #expect(step(said, on: .windows) == Action(line: "press \(onWindows)"), "\(said)")
        #expect(step(said, on: .mac) == Action(line: "press \(onTheMac)"), "\(said)")
    }

    @Test func backspaceIsAKeyThere() {
        #expect(step("aperta backspace", on: .windows) == Action(line: "press delete"))
        #expect(step("press del", on: .windows) == Action(line: "press forward-delete"))
    }

    /// Typed again, it is the key that was said.
    @Test(arguments: ["ctrl+v", "option+f4", "ctrl+f4", "ctrl+shift+t", "shift+forward-delete", "ctrl+tab", "ctrl+up", "option+left", "f5", "delete", "ctrl+delete",
                      "forward-delete", "ctrl+forward-delete"])
    func comesBack(line: String) {
        guard case let .press(combo)? = Action(line: "press \(line)") else { Issue.record("\(line)"); return }
        let typed = combo.fromWindows.typedOnWindows
        let same = Set(typed.modifiers.map { $0 == .command ? Modifier.control : $0 }) == combo.modifiers && typed.key == combo.key
        // Ctrl+F4 and Ctrl+W close the same thing.
        #expect(same || line == "ctrl+f4" && typed.key == "w", "\(line)")
    }

    // MARK: What deletes or closes

    private final class Clock: @unchecked Sendable { var instant = ContinuousClock.now }
    private static let now = Date(timeIntervalSince1970: 1_700_000_000)
    private func transcript(_ text: String, final: Bool = false) -> Transcript {
        Transcript(id: UUID(), text: text, isFinal: final, locale: "pt-BR", startedAt: Self.now, updatedAt: Self.now, providerID: "parakeet-local", endsSegment: !final)
    }

    /// "Aperta control d… não": what it deletes does not come back with the words that take it back.
    @Test("a key that may delete or close waits for the end of what is said", arguments: [
        ("Aperta control d", true, false), ("Aperta delete", true, true), ("Aperta alt f4", true, false), ("Press control d", true, false),
        // The grammar no longer reads this one, and it is still the key that was asked for.
        ("Aperta control d não", true, false), ("Aperta control t", false, false),
    ])
    func waitsForTheEnd(said: String, onWindows: Bool, onTheMac: Bool) {
        for (system, waits) in [(HostSystem.windows, onWindows), (.mac, onTheMac)] {
            let clock = Clock()
            var live = LiveSpeechCoordinator(fastPath: FastPathEngine(system: system), now: { clock.instant })
            var requests = live.ingest(transcript(said + ", abre as notas.")) + live.poll()
            clock.instant += .milliseconds(1_300)
            requests += live.poll()
            let runs = requests.contains { if case .deferred = $0.kind { false } else { true } }
            #expect(runs != waits, "\(system) \(said): \(requests.map(\.kind))")
        }
    }

    @Test("other words are not taken for them")
    func inThePlaceOfOthers() {
        for (said, onWindows, onTheMac) in [("aperta control d", true, false), ("aperta delete", true, true), ("aperta control b", false, false)] {
            for (system, deletes) in [(HostSystem.windows, onWindows), (.mac, onTheMac)] {
                let decision = FastPathEngine(system: system).evaluate(transcript: transcript(said, final: true), sessionOpen: true, snapshot: nil, lastActionLine: nil)
                #expect(decision.consequences(saying: said, on: system).contains(.deleteRecoverably) == deletes, "\(system) \(said)")
            }
        }
    }
}
