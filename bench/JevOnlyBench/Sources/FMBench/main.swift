// fm-bench: on-device Apple model latency on this Mac (no network, no keys).
//
//   swift build --package-path bench/JevOnlyBench --scratch-path ~/.versailles-build/jev-only-bench -c release --product fm-bench
//   ~/.versailles-build/jev-only-bench/release/fm-bench > ~/versailles-data/jev-only-bench/fm-bench.jsonl
//
// Measures: availability, first token (cold process / prewarmed), a 10-item list (pt-BR), a one-sentence
// summary, and guided choice among N options (constrained decoding through a dynamic schema), which is what
// would replace the Jev `choice` question without a network round trip.
import Foundation
import FoundationModels

struct Row: Codable {
    var experiment: String
    var rep: Int
    var ttftMs: Double?
    var totalMs: Double
    var lineMs: [Double]?
    var inputTokens: Int?
    var outputTokens: Int?
    var detail: String
}

@available(macOS 26.0, *)
enum Bench {
    static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return encoder
    }()

    static func emit(_ row: Row) {
        if let data = try? encoder.encode(row), let line = String(data: data, encoding: .utf8) {
            print(line)
            fflush(stdout)
        }
    }

    static func ms(_ start: ContinuousClock.Instant) -> Double {
        let d = start.duration(to: ContinuousClock.now)
        return Double(d.components.seconds) * 1000 + Double(d.components.attoseconds) / 1e15
    }

    /// Streams one reply and records the first non-empty snapshot, when line k first appears, and the end.
    static func streamed(
        experiment: String, rep: Int, prompt: String, instructions: String?,
        options: GenerationOptions, prewarm: Bool, trackLines: Int
    ) async {
        let start = ContinuousClock.now
        let session = LanguageModelSession(model: .default, tools: [], instructions: instructions)
        if prewarm { session.prewarm() }
        var ttft: Double?
        var lineTimes: [Double] = []
        var text = ""
        var usageIn: Int?
        var usageOut: Int?
        do {
            for try await snapshot in session.streamResponse(to: prompt, options: options) {
                text = snapshot.content
                if ttft == nil, !text.isEmpty { ttft = ms(start) }
                let lines = text.split(separator: "\n", omittingEmptySubsequences: true).count
                while lineTimes.count < min(lines, trackLines) { lineTimes.append(ms(start)) }
                if #available(macOS 27.0, *) {
                    usageIn = snapshot.usage.input.totalTokenCount
                    usageOut = snapshot.usage.output.totalTokenCount
                }
            }
            let total = ms(start)
            emit(Row(
                experiment: experiment, rep: rep, ttftMs: ttft, totalMs: total,
                lineMs: trackLines > 0 ? lineTimes : nil, inputTokens: usageIn, outputTokens: usageOut,
                detail: "chars=\(text.count) lines=\(text.split(separator: "\n").count)"
            ))
        } catch {
            emit(Row(experiment: experiment, rep: rep, ttftMs: ttft, totalMs: ms(start), lineMs: nil,
                     inputTokens: nil, outputTokens: nil, detail: "error: \(error)"))
        }
    }

    /// Guided choice: constrained decoding over the option keys (the on-device stand-in for Jev `choice`).
    static func guidedChoice(
        experiment: String, rep: Int, goal: String, options: [(key: String, label: String)],
        expected: String, prewarm: Bool
    ) async {
        let start = ContinuousClock.now
        let instructions = "You pick the single next UI option that moves the user's goal forward. Answer with the option key only."
        let session = LanguageModelSession(model: .default, tools: [], instructions: instructions)
        if prewarm { session.prewarm() }
        let list = options.map { "\($0.key): \($0.label)" }.joined(separator: "\n")
        let prompt = "Goal: \(goal)\nOptions:\n\(list)\nWhich option key is the next step?"
        do {
            let schema = try GenerationSchema(
                root: DynamicGenerationSchema(name: "NextStep", description: "The key of the chosen option", anyOf: options.map(\.key)),
                dependencies: []
            )
            let response = try await session.respond(to: prompt, schema: schema, options: GenerationOptions(temperature: 0))
            let picked = try response.content.value(String.self)
            emit(Row(
                experiment: experiment, rep: rep, ttftMs: nil, totalMs: ms(start), lineMs: nil,
                inputTokens: nil, outputTokens: nil,
                detail: "n=\(options.count) picked=\(picked) expected=\(expected) correct=\(picked == expected)"
            ))
        } catch {
            emit(Row(experiment: experiment, rep: rep, ttftMs: nil, totalMs: ms(start), lineMs: nil,
                     inputTokens: nil, outputTokens: nil, detail: "error: \(error)"))
        }
    }

    /// Synthetic AX-like options: a search field, toolbar buttons, then `videos` video links, then chrome.
    static func youtubeOptions(count: Int) -> (options: [(key: String, label: String)], expectedFirstVideo: String) {
        var result: [(String, String)] = [
            ("e1", "textField \"Pesquisar\" focused"),
            ("e2", "button \"Pesquisar\""),
            ("e3", "button \"Filtros\""),
        ]
        let titles = [
            "lofi hip hop radio - beats to relax/study to", "Lofi Girl - jazzy lofi beats", "Lo-fi para estudar 3 horas",
            "Chill lo-fi mix 2026", "Lo-fi hip hop para dormir", "Beats suaves para trabalhar", "Lo-fi cafe jazz",
            "Rain and lo-fi", "Synthwave lo-fi", "Lo-fi piano", "Deep focus lo-fi", "Sunday morning lo-fi",
            "Lo-fi anime mix", "Late night lo-fi", "Lo-fi guitar", "Study with me lo-fi", "Lo-fi brasil", "Lo-fi jazz hop",
            "Lo-fi sleep", "Lo-fi city pop", "Lo-fi forest", "Lo-fi cozy", "Lo-fi winter", "Lo-fi summer",
            "Lo-fi coding", "Lo-fi gaming", "Lo-fi ocean", "Lo-fi train", "Lo-fi library", "Lo-fi night drive",
            "Lo-fi sunrise", "Lo-fi memories", "Lo-fi coffee", "Lo-fi sunset", "Lo-fi dreams",
        ]
        var index = 4
        var firstVideo = "e4"
        for title in titles where result.count < count - 3 {
            result.append(("e\(index)", "link \"\(title)\""))
            index += 1
        }
        result.append(("e\(index)", "button \"Entrar\""))
        index += 1
        result.append(("e\(index)", "button \"Menu\""))
        if result.count > count { result = Array(result.prefix(count)) }
        firstVideo = "e4"
        return (result, firstVideo)
    }

    struct CaseOption: Decodable { var key: String; var label: String }
    struct ChoiceCase: Decodable {
        var name: String
        var clause: String
        var app: String
        var options: [CaseOption]
        var gold: String
    }

    /// The same cases the Jev saw (`jev-only-bench --export-cases`), same options text, one fresh session each.
    /// `none` is one more allowed answer, like the Jev's `allowNone`.
    static func choiceCases(path: String, reps: Int) async {
        guard let data = FileManager.default.contents(atPath: path),
              let cases = try? JSONDecoder().decode([ChoiceCase].self, from: data) else {
            print("cannot read cases at \(path)")
            return
        }
        var correct = 0
        var total = 0
        var times: [Double] = []
        var noneCorrect = 0, noneTotal = 0
        for c in cases {
            for rep in 1...reps {
                let start = ContinuousClock.now
                let instructions = "You choose which listed UI option performs the requested action. If no listed option does it, answer none. Answer with the option key only."
                let session = LanguageModelSession(model: .default, tools: [], instructions: instructions)
                session.prewarm()
                let list = c.options.map { "\($0.key): \($0.label)" }.joined(separator: "\n")
                let prompt = "App: \(c.app)\nRequested action: \(c.clause)\nOptions:\n\(list)"
                var picked = "error"
                do {
                    let schema = try GenerationSchema(
                        root: DynamicGenerationSchema(name: "Choice", description: "The key of the chosen option, or none", anyOf: c.options.map(\.key) + ["none"]),
                        dependencies: []
                    )
                    let response = try await session.respond(to: prompt, schema: schema, options: GenerationOptions(temperature: 0))
                    picked = try response.content.value(String.self)
                } catch {
                    picked = "error"
                }
                let elapsed = ms(start)
                let ok = picked == c.gold
                if rep == 1 {
                    total += 1
                    if ok { correct += 1 }
                    if c.gold == "none" { noneTotal += 1; if ok { noneCorrect += 1 } }
                }
                times.append(elapsed)
                emit(Row(experiment: "choice-case", rep: rep, ttftMs: nil, totalMs: elapsed, lineMs: nil, inputTokens: nil, outputTokens: nil,
                         detail: "case=\(c.name) n=\(c.options.count) picked=\(picked) gold=\(c.gold) correct=\(ok)"))
            }
        }
        let sorted = times.sorted()
        let p50 = sorted[sorted.count / 2]
        let p95 = sorted[min(sorted.count - 1, Int(Double(sorted.count - 1) * 0.95))]
        FileHandle.standardError.write(Data("choice cases: \(correct) of \(total) correct (none cases \(noneCorrect) of \(noneTotal)); per call p50 \(Int(p50)) ms, p95 \(Int(p95)) ms\n".utf8))
    }

    static func run() async {
        let model = SystemLanguageModel.default
        emit(Row(experiment: "availability", rep: 0, ttftMs: nil, totalMs: 0, lineMs: nil, inputTokens: nil, outputTokens: nil,
                 detail: "\(model.availability) pt_BR=\(model.supportsLocale(Locale(identifier: "pt_BR")))"))
        guard model.isAvailable else { return }

        let reps = Int(ProcessInfo.processInfo.environment["FM_REPS"] ?? "") ?? 5
        let plain = GenerationOptions(temperature: 0)

        // 1. First call in this process, no prewarm (worst case after an app launch).
        await streamed(experiment: "first-call-cold", rep: 0, prompt: "Diga oi em uma palavra.", instructions: nil,
                       options: plain, prewarm: false, trackLines: 0)
        // 2. Prewarm then ask: how long does prewarm itself take, and what is the first token after it.
        for rep in 1...3 {
            let session = LanguageModelSession(model: .default, tools: [], instructions: nil)
            let start = ContinuousClock.now
            session.prewarm()
            emit(Row(experiment: "prewarm-call", rep: rep, ttftMs: nil, totalMs: ms(start), lineMs: nil,
                     inputTokens: nil, outputTokens: nil, detail: "prewarm() returns immediately?"))
        }
        // 3. Short answer (first-token floor).
        for rep in 1...reps {
            await streamed(experiment: "short-answer", rep: rep, prompt: "Responda com uma palavra: qual é a capital da França?",
                           instructions: nil, options: plain, prewarm: true, trackLines: 0)
        }
        // 4. A 10-item shopping list in pt-BR (the "escreva uma lista de compras" case).
        for rep in 1...reps {
            await streamed(
                experiment: "list-10", rep: rep,
                prompt: "Escreva uma lista de compras com 10 itens de supermercado. Um item por linha, sem numeração e sem texto extra.",
                instructions: "Você escreve em português do Brasil. Responda só com o texto pedido.",
                options: GenerationOptions(temperature: 0), prewarm: true, trackLines: 10
            )
        }
        // 5. One-sentence summary (the "resuma" case).
        let paragraph = "A reunião de planejamento começou com a revisão das metas do trimestre. A equipe de vendas apresentou um crescimento de 12 por cento, enquanto o suporte reduziu o tempo médio de resposta de 9 para 6 horas. Ficou decidido contratar duas pessoas para o suporte, adiar o lançamento do plano anual para março e revisar o orçamento de marketing na próxima semana. Marta ficou responsável pela proposta de contratação e Paulo pela revisão do orçamento."
        for rep in 1...reps {
            await streamed(experiment: "summary-1-sentence", rep: rep,
                           prompt: "Resuma em uma frase curta: \(paragraph)",
                           instructions: "Você escreve em português do Brasil. Responda só com o resumo.",
                           options: plain, prewarm: true, trackLines: 1)
        }
        // 6. Guided choice among N options (constrained decoding), fresh session each time.
        for count in [8, 20, 40] {
            let (options, expected) = youtubeOptions(count: count)
            for rep in 1...reps {
                await guidedChoice(experiment: "guided-choice-\(count)", rep: rep, goal: "clicar no primeiro vídeo dos resultados",
                                   options: options, expected: expected, prewarm: true)
            }
        }
    }
}

if #available(macOS 26.0, *) {
    if let index = CommandLine.arguments.firstIndex(of: "--cases"), index + 1 < CommandLine.arguments.count {
        await Bench.choiceCases(path: CommandLine.arguments[index + 1], reps: 2)
    } else {
        await Bench.run()
    }
} else {
    print("{\"experiment\":\"availability\",\"detail\":\"macOS < 26\"}")
}
