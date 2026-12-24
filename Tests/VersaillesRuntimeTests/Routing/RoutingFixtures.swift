import Foundation
import Testing
@testable import VersaillesRuntime
import VersaillesCore
import VersaillesProviders
import VersaillesTestSupport

/// Shared fixtures for routing tests: snapshot, corpus loader, transcripts.
enum RoutingFixtures {
    static func snapshot(named name: String?) -> AccessibilitySnapshot? {
        guard let name else { return nil }
        func el(_ id: String, _ title: String, _ label: String? = nil, _ ph: String? = nil, enabled: Bool = true) -> ScreenElement {
            ScreenElement(id: ElementID(rawValue: id), role: ph == nil ? .button : .textField, rawRole: ph == nil ? "AXButton" : "AXTextField", title: title, label: label ?? title, value: nil, placeholder: ph, frame: Rect(x: 0, y: 0, width: 10, height: 10), isEnabled: enabled, isFocused: false, actions: ["AXPress"])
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
            return AccessibilitySnapshot(app: AppRef(bundleID: "com.apple.mail", name: "Mail", pid: 1), elements: [], capturedAt: Date())
        }
    }

    static func transcript(_ text: String, final: Bool = true, locale: String = "pt-BR") -> Transcript {
        Transcript(
            id: UUID(),
            text: text,
            isFinal: final,
            locale: locale,
            confidence: 0.98,
            startedAt: Date(),
            updatedAt: Date(),
            providerID: "routing-test"
        )
    }

    struct CorpusCase: Decodable {
        var text: String
        var locale: String
        var addressed: Bool
        var stop: Bool
        var route: String
        var expected: [String]?
        var context: Context?
        struct Context: Decodable {
            var sessionOpen: Bool?
            var lastAction: String?
            var snapshot: String?
        }
    }

    static func loadCorpus() throws -> [CorpusCase] {
        let here = URL(fileURLWithPath: #filePath)
        var dir = here.deletingLastPathComponent()
        for _ in 0..<10 {
            let candidate = dir.appendingPathComponent("docs/arquitetura/fastpath-corpus.jsonl")
            if FileManager.default.fileExists(atPath: candidate.path) {
                let data = try Data(contentsOf: candidate)
                let lines = data.split(separator: 10, omittingEmptySubsequences: true)
                return try lines.map { try JSONDecoder().decode(CorpusCase.self, from: Data($0)) }
            }
            dir = dir.deletingLastPathComponent()
        }
        Issue.record("fastpath-corpus.jsonl não encontrado a partir de \(#filePath)")
        return []
    }
}
