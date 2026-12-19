import Foundation
import VersaillesCore

/// Static screen fixture shared by the latency turns (Mail compose window).
enum BenchFixtures {
    static let app = AppRef(bundleID: "com.apple.mail", name: "Mail", pid: 1)

    static func element(_ id: String, _ title: String, label: String? = nil, placeholder: String? = nil,
                        focused: Bool = false) -> ScreenElement {
        ScreenElement(
            id: ElementID(rawValue: id),
            role: .button,
            rawRole: "AXButton",
            title: title,
            label: label ?? title,
            placeholder: placeholder,
            frame: Rect(x: 10, y: 10, width: 80, height: 24),
            isEnabled: true,
            isFocused: focused,
            isSelected: false,
            actions: ["AXPress"],
            depth: 1,
            app: app
        )
    }

    static var snapshot: AccessibilitySnapshot {
        AccessibilitySnapshot(
            app: app,
            windowTitle: "Nova Mensagem",
            elements: [
                element("e2", "Fechar"),
                element("e3", "Cancelar"),
                element("e5", "Voltar"),
                element("e7", "Salvar"),
                element("e12", "Enviar"),
                element("e8", "Salvar rascunho"),
                element("e9", "Campo de notas", label: nil, placeholder: "Notas", focused: true),
            ],
            capturedAt: Date(),
            focusedElement: ElementID(rawValue: "e9")
        )
    }

    static func transcript(_ text: String, final: Bool = true, locale: String = "pt-BR") -> Transcript {
        let now = Date()
        return Transcript(
            id: UUID(),
            text: text,
            isFinal: final,
            locale: locale,
            confidence: 0.98,
            startedAt: now,
            updatedAt: now,
            providerID: "loop-latency-bench"
        )
    }
}

/// One benchmark turn: a final utterance plus the partial prefix fed to
/// speculation in the "with speculation" arm.
struct BenchCase: Decodable {
    var id: String
    var text: String
    var locale: String
    var route: String
    var expected: [String]?
    var partials: [String]?

    var finalTranscript: Transcript { BenchFixtures.transcript(text, final: true, locale: locale) }
    var partialTranscripts: [Transcript] {
        (partials ?? []).map { BenchFixtures.transcript($0, final: false, locale: locale) }
    }
}

/// Loads the curated turn corpus for this bench (bench/LoopLatency/turns.jsonl,
/// searched upward from the executable / cwd like the FastPath corpus tests).
func loadBenchCases() -> [BenchCase] {
    let fm = FileManager.default
    var starts: [URL] = []
    var dir = URL(fileURLWithPath: fm.currentDirectoryPath)
    for _ in 0..<6 {
        starts.append(dir)
        dir.deleteLastPathComponent()
    }
    if let exe = Bundle.main.executableURL {
        var d = exe.deletingLastPathComponent()
        for _ in 0..<8 {
            starts.append(d)
            d.deleteLastPathComponent()
        }
    }
    for start in starts {
        for candidate in [
            start.appendingPathComponent("bench/LoopLatency/turns.jsonl"),
            start.appendingPathComponent("turns.jsonl"),
        ] where fm.fileExists(atPath: candidate.path) {
            guard let data = try? Data(contentsOf: candidate) else { continue }
            let lines = data.split(separator: 10, omittingEmptySubsequences: true)
            let cases = lines.compactMap { try? JSONDecoder().decode(BenchCase.self, from: Data($0)) }
            if !cases.isEmpty { return cases }
        }
    }
    FileHandle.standardError.write("turns.jsonl not found (looked upward from cwd/executable)\n".data(using: .utf8)!)
    return []
}
