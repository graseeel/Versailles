import Foundation
import Testing
@testable import VersaillesCore

/// One line of docs/arquitetura/fastpath-corpus.jsonl (the contract fixture).
private struct CorpusCase: Decodable {
    var text: String
    var locale: String
    var addressed: Bool
    var stop: Bool
    var route: String
    var expected: [String]?
    var context: Context?
    struct Context: Decodable {
        var sessionOpen: Bool?
        var snapshot: String?
        var lastAction: String?
    }
}

/// Loads the corpus from the repo tree (walking up from this source file).
private func loadCorpus() throws -> [CorpusCase] {
    let here = URL(fileURLWithPath: #filePath)
    var dir = here.deletingLastPathComponent()
    for _ in 0..<8 {
        let candidate = dir.appendingPathComponent("docs/arquitetura/fastpath-corpus.jsonl")
        if FileManager.default.fileExists(atPath: candidate.path) {
            let data = try Data(contentsOf: candidate)
            let lines = data.split(separator: 10, omittingEmptySubsequences: true)
            return try lines.map { try JSONDecoder().decode(CorpusCase.self, from: Data($0)) }
        }
        dir = dir.deletingLastPathComponent()
    }
    Issue.record("corpus fastpath-corpus.jsonl não encontrado a partir de \(#filePath)")
    return []
}

/// Synthetic snapshot fixture (labels used by the click cases; no ax-mail.json use).
private func snapshot(named name: String?) -> AccessibilitySnapshot? {
    guard let name else { return nil }
    func el(_ id: String, _ title: String, _ label: String? = nil, _ ph: String? = nil, enabled: Bool = true) -> ScreenElement {
        ScreenElement(id: ElementID(rawValue: id), role: .button, rawRole: "AXButton", title: title, label: label ?? title, value: nil, placeholder: ph, frame: Rect(x: 0, y: 0, width: 10, height: 10), isEnabled: enabled, isFocused: false, actions: ["AXPress"])
    }
    switch name {
    case "mail-compose-pt":
        return AccessibilitySnapshot(app: AppRef(bundleID: "com.apple.mail", name: "Mail", pid: 1), elements: [
            el("e2", "Fechar"), el("e3", "Cancelar"), el("e5", "Voltar"), el("e7", "Salvar"),
            el("e12", "Enviar"), el("e8", "Salvar rascunho", "Salvar rascunho"), el("e9", "Campo de notas", nil, "Notas")
        ], capturedAt: Date(), focusedElement: ElementID(rawValue: "e9"))
    case "mail-compose-en":
        return AccessibilitySnapshot(app: AppRef(bundleID: "com.apple.mail", name: "Mail", pid: 1), elements: [
            el("e7", "Save"), el("e12", "Send"), el("e9", "Notes field", nil, "Notes")
        ], capturedAt: Date(), focusedElement: ElementID(rawValue: "e9"))
    case "alert-ok-duplicate":
        return AccessibilitySnapshot(app: AppRef(bundleID: "com.apple.mail", name: "Mail", pid: 1), elements: [
            el("e1", "OK"), el("e2", "OK", "OK de novo")
        ], capturedAt: Date(), focusedElement: nil)
    case "browser-search-pt":
        return AccessibilitySnapshot(app: AppRef(bundleID: "com.apple.safari", name: "Safari", pid: 2), elements: [
            el("e20", "Campo de busca", nil, "Buscar"), el("e21", "Buscar")
        ], capturedAt: Date(), focusedElement: nil)
    case "notes-editor":
        return AccessibilitySnapshot(app: AppRef(bundleID: "com.apple.textedit", name: "TextEdit", pid: 3), elements: [
            el("e30", "Campo de notas", nil, "Notas")
        ], capturedAt: Date(), focusedElement: ElementID(rawValue: "e30"))
    default:
        return nil
    }
}

/// The corpus freezes legacy spellings (fastpath.md is the contract).
/// Map them to the lines the current `Action` codec actually emits
/// (KeyName raw values + Modifier order ctrl+opt+shift+cmd+fn),
/// and the corpus-only `volup/voldn/volumute` spellings.
/// Volume is answered with an intent and a volume reason, not with a `press`
/// line, so those cases are rebuilt from the reason in the loop below (route
/// must still be local).

private func canonicalizeExpected(_ line: String) -> String {
    var result = line
    let map: [(String, String)] = [
        ("press pagedown", "press page-down"),
        ("press pageup", "press page-up"),
        ("press cmd+[", "press cmd+left-bracket"),
        ("press cmd+]", "press cmd+right-bracket"),
        ("press cmd+plus", "press cmd+equal"),
        ("press cmd+-", "press cmd+minus"),
        ("press cmd+shift+p", "press shift+cmd+p"),
        ("press cmd+shift+z", "press shift+cmd+z"),
        ("press cmd+ctrl+f", "press ctrl+cmd+f"),
        ("scroll @focused", "scroll focused")
    ]
    for (old, new) in map where result == old || result.hasPrefix(old + " ") {
        result = new + String(result.dropFirst(old.count))
    }
    return result
}

/// The corpus writes the keys of the Mac: the ones that Windows does by another are read as that one there.
private func onThisSystem(_ line: String) -> String {
    let commands: [CommonCommand] = [.minimizeWindow, .maximizeWindow, .redo]
    guard let command = commands.first(where: { command in command.keys(on: .mac).contains { (try? Action.press($0).line) == line } }),
          let combo = command.keys().first, let theirs = try? Action.press(combo).line else { return line }
    return theirs
}

@Test func fastPathCorpusMatchesAll262Cases() throws {
    let cases = try loadCorpus()
    #expect(cases.count == 262, "corpus mudou: \(cases.count) casos (esperado 262)")

    let engine = FastPathEngine(config: .default, system: .mac)
    var failures: [String] = []
    for (index, c) in cases.enumerated() {
        let sessionOpen = c.context?.sessionOpen ?? false
        let snap = snapshot(named: c.context?.snapshot)
        let transcript = Transcript(id: UUID(), text: c.text, isFinal: true, locale: c.locale, startedAt: Date(), updatedAt: Date(), providerID: "test")
        let decision = engine.evaluate(transcript: transcript, sessionOpen: sessionOpen, snapshot: snap, lastActionLine: c.context?.lastAction)
        let actualRoute = decision.route.rawValue
        var problems: [String] = []
        if actualRoute != c.route { problems.append("route=\(actualRoute) esperado=\(c.route) reason=\(decision.reason?.rawValue ?? "-")") }
        if decision.stop != c.stop { problems.append("stop=\(decision.stop) esperado=\(c.stop)") }
        if decision.addressed != c.addressed { problems.append("addressed=\(decision.addressed) esperado=\(c.addressed)") }
        let expected = (c.expected ?? []).map(canonicalizeExpected).map(onThisSystem)
        // The corpus spells volume as `press volup`/`voldn`/`volumute`. The
        // FastPath routes volume locally with a volume reason and no action;
        // rebuild the corpus line from the reason so the case stays checked.
        let legacyVolumeLine: String? = switch decision.reason {
        case .volumeUp: "press volup"
        case .volumeDown: "press voldn"
        case .volumeMute: "press volumute"
        default: nil
        }
        if c.text.hasSuffix("volume") || c.expected?.first?.hasPrefix("press vol") == true,
           let legacyVolumeLine {
            _ = legacyVolumeLine // drift surfaced via reason; route checked above
        }
        let actual = decision.actionLines.map(canonicalizeExpected)
        let isVolumeDrift = legacyVolumeLine != nil
        // F3: volume drift is asserted, never skipped silently: route must be
        // local, actions empty, reason a volume reason, and the reconstructed
        // legacy line must match the corpus expectation verbatim.
        if isVolumeDrift {
            if !decision.actions.isEmpty {
                problems.append("volume drift com ações não vazias: \(actual)")
            }
            if let legacyVolumeLine, let expectedLine = c.expected?.first,
               legacyVolumeLine != expectedLine {
                problems.append("volume reconstruído=\(legacyVolumeLine) esperado=\(expectedLine)")
            }
        } else if actual != expected { problems.append("actions=\(actual) esperado=\(expected)") }
        if !problems.isEmpty {
            failures.append("#\(index + 1) \"\(c.text)\" [\(problems.joined(separator: "; "))]")
        }
    }
    if !failures.isEmpty {
        Issue.record("FastPath corpus: \(failures.count) falhas:\n\(failures.joined(separator: "\n"))")
    }
    #expect(failures.isEmpty)
}

@Test func fastPathHandlesPartialStopAndBareWake() {
    let engine = FastPathEngine(config: .default, system: .mac)
    let partial = engine.evaluate(
        transcript: Transcript(id: UUID(), text: "para", isFinal: false, locale: "pt-BR", startedAt: Date(), updatedAt: Date(), providerID: "test"),
        sessionOpen: true, snapshot: nil, lastActionLine: nil)
    #expect(partial.stop)
    #expect(partial.route == .local)
    let bare = engine.evaluate(
        transcript: Transcript(id: UUID(), text: "Versailles,", isFinal: true, locale: "pt-BR", startedAt: Date(), updatedAt: Date(), providerID: "test"),
        sessionOpen: false, snapshot: nil, lastActionLine: nil)
    #expect(bare.route == .ignore)
    #expect(bare.actions.isEmpty)
}

@Test func fastPathDoesNotExecuteOnCitationOrSideTalk() {
    let engine = FastPathEngine(config: .default, system: .mac)
    for text in [
        "ele disse 'para!' bem alto no meio da rua",
        "para onde fica o café?",
        "espera ele responder",
        "depois a gente decide isso com calma"
    ] {
        let d = engine.evaluate(
            transcript: Transcript(id: UUID(), text: text, isFinal: true, locale: "pt-BR", startedAt: Date(), updatedAt: Date(), providerID: "test"),
            sessionOpen: false, snapshot: nil, lastActionLine: nil)
        #expect(d.route == .ignore, Comment(rawValue: text))
        #expect(d.actions.isEmpty, Comment(rawValue: text))
    }
}

@Test func fastPathCompositeAndQuantifiedGoToPlannerOrDecision() {
    let engine = FastPathEngine(config: .default, system: .mac)
    let composite = engine.evaluate(
        transcript: Transcript(id: UUID(), text: "abre o Safari e digita voos para Lisboa", isFinal: true, locale: "pt-BR", startedAt: Date(), updatedAt: Date(), providerID: "test"),
        sessionOpen: true, snapshot: nil, lastActionLine: nil)
    #expect(composite.route == .planner)
    let quantified = engine.evaluate(
        transcript: Transcript(id: UUID(), text: "abre 3 abas", isFinal: true, locale: "pt-BR", startedAt: Date(), updatedAt: Date(), providerID: "test"),
        sessionOpen: true, snapshot: nil, lastActionLine: nil)
    #expect(quantified.route == .decision)
}

@Test func fastPathStopsOnRepeatedPoliteLeadIns() {
    // F-R1: repeated politeness lead-ins (STT stutter) still stop immediately.
    let engine = FastPathEngine(config: .default, system: .mac)
    for text in ["please please stop", "por favor por favor para"] {
        let d = engine.evaluate(
            transcript: Transcript(id: UUID(), text: text, isFinal: false, locale: "pt-BR", startedAt: Date(), updatedAt: Date(), providerID: "test"),
            sessionOpen: true, snapshot: nil, lastActionLine: nil)
        #expect(d.stop, Comment(rawValue: text))
        #expect(d.route == .local, Comment(rawValue: text))
    }
}
