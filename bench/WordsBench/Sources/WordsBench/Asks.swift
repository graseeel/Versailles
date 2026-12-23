import Foundation
import VersaillesCore

/// One row of `pedidos.tsv`: a request as people say it, and where it should end: `agora` (done at once, on this Mac) or
/// `modelo`.
struct Ask {
    let language: String
    let wanted: String
    let text: String

    static func read(_ url: URL) throws -> [Ask] {
        try String(contentsOf: url, encoding: .utf8).split(separator: "\n").compactMap { line in
            let row = line.split(separator: "\t").map(String.init)
            return row.count == 3 ? Ask(language: row[0], wanted: row[1], text: row[2]) : nil
        }
    }

    /// Slow, normal, fast, and somebody else in a room with noise. Each its own rate: two at once would make the same file.
    static func speakers(_ language: String) -> [Speaker] {
        language == "pt" ? [
            Speaker(name: "luciana-slow", voice: "Luciana", rate: 140), Speaker(name: "luciana", voice: "Luciana"),
            Speaker(name: "luciana-fast", voice: "Luciana", rate: 235), Speaker(name: "luciana-deep-noise", voice: "Luciana", rate: 215, size: 0.88, noise: 10),
            Speaker(name: "joana", voice: "Joana"),
        ] : [
            Speaker(name: "samantha", voice: "Samantha"), Speaker(name: "samantha-fast", voice: "Samantha", rate: 235),
            Speaker(name: "daniel", voice: "Daniel"), Speaker(name: "karen-noise", voice: "Karen", rate: 200, noise: 10),
        ]
    }
}

/// A few apps every Mac has, for the names the requests say.
private struct Apps: FastPathApplicationResolving {
    static let names = [
        "safari": "Safari", "notas": "Notas", "calendario": "Calendário", "calendar": "Calendar", "fotos": "Fotos",
    ]
    func resolveApplication(named name: String) -> FastPathApplication? { resolveExactApplication(named: name) }
    func resolveExactApplication(named name: String) -> FastPathApplication? {
        Self.names[plainWords(name).joined(separator: " ")].map { FastPathApplication(displayName: $0, bundleID: "com.example.\($0)") }
    }
}

/// What the app does with words: `agora`, `modelo` or `ignorado`.
enum Outcome {
    /// Called by its name, or with the shortcut.
    static func called(_ text: String) -> String {
        end(transcript(SpokenImperatives.canonical(text), origin: .wakePhrase))
    }

    /// In the open window, with no name, in silence: the rule of the window first.
    static func inTheWindow(_ text: String) -> String {
        let route = evaluate(transcript(text, origin: .openMicrophone, sound: false)).route
        guard OpenMicrophoneFilter.isForTheAssistant(text, route: route) else { return "ignorado" }
        return end(transcript(SpokenImperatives.canonical(text), origin: .openMicrophone, sound: false, judged: true))
    }

    private static func end(_ said: Transcript) -> String {
        let decision = evaluate(said)
        if decision.route == .ignore { return "ignorado" }
        return decision.route == .local && decision.clarification == nil && decision.remainder == nil ? "agora" : "modelo"
    }

    private static func evaluate(_ said: Transcript) -> FastPathDecision {
        FastPathEngine(appResolver: Apps()).evaluate(transcript: said, sessionOpen: true, snapshot: nil, lastActionLine: nil)
    }

    private static func transcript(_ text: String, origin: RequestOrigin, sound: Bool? = nil, judged: Bool = false) -> Transcript {
        Transcript(id: UUID(), text: text, isFinal: true, locale: "pt-BR", startedAt: .now, updatedAt: .now, providerID: "parakeet-local",
                   origin: origin, soundWhileSaid: sound, isJudgedRequest: judged)
    }
}

/// `hear`: every request in every voice of its language, through the recognizer, into `heard.tsv`.
@MainActor func hear() async throws {
    let data = path("--data", "~/versailles-data/words-bench/asks")
    try FileManager.default.createDirectory(at: data, withIntermediateDirectories: true)
    let jobs = try Ask.read(path("--asks", "bench/WordsBench/pedidos.tsv")).flatMap { ask in Ask.speakers(ask.language).map { (ask, $0) } }
    try await withThrowingTaskGroup(of: Void.self) { group in
        var left = jobs.map { ($0.0.text, $0.1) }[...]
        for _ in 0..<4 { if let job = left.popFirst() { group.addTask { _ = try record(job.0, job.1, folder: data) } } }
        while try await group.next() != nil {
            if let job = left.popFirst() { group.addTask { _ = try record(job.0, job.1, folder: data) } }
        }
    }
    let inference = ParakeetCoreMLInference(directory: path("--model", "~/versailles-data/modelos-voz/parakeet-ultra-coreml"), idleTimeout: .seconds(600))
    try await inference.warmUp()
    var lines: [String] = []
    for (ask, speaker) in jobs {
        let heard = try await inference.read(try record(ask.text, speaker, folder: data)).text
        lines.append([ask.language, ask.wanted, speaker.name, ask.text, heard].joined(separator: "\t"))
    }
    try (lines.joined(separator: "\n") + "\n").write(to: path("--out", "~/versailles-data/words-bench/heard.tsv"), atomically: true, encoding: .utf8)
    print("\(lines.count) recordings of \(Set(jobs.map(\.0.text)).count) requests")
}

/// `route`: what the app does with each line of `heard.tsv`, called and in the window. No audio.
@MainActor func route() throws {
    var totals: [String: [String: Int]] = [:]
    for line in try String(contentsOf: path("--heard", "~/versailles-data/words-bench/heard.tsv"), encoding: .utf8).split(separator: "\n") {
        let row = line.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
        guard row.count == 5 else { continue }
        let called = Outcome.called(row[4]), window = Outcome.inTheWindow(row[4])
        totals["\(row[0]) \(row[1]) nome", default: [:]][called, default: 0] += 1
        totals["\(row[0]) \(row[1]) janela", default: [:]][window, default: 0] += 1
        if arguments.contains("--detail") { print((row + [called, window]).joined(separator: "\t")) }
    }
    try timeTheReading()
    for (key, count) in totals.sorted(by: { $0.key < $1.key }) {
        print("\(pad(key, 20)) agora \(count["agora"] ?? 0), modelo \(count["modelo"] ?? 0), ignorado \(count["ignorado"] ?? 0)")
    }
}

/// With `--time`: how long the grammar takes with each heard sentence, called and overheard, the best of many passes.
@MainActor func timeTheReading() throws {
    guard arguments.contains("--time") else { return }
    let texts = try String(contentsOf: path("--heard", "~/versailles-data/words-bench/heard.tsv"), encoding: .utf8).split(separator: "\n")
        .compactMap { $0.split(separator: "\t", omittingEmptySubsequences: false).last.map(String.init) }
    let clock = ContinuousClock()
    var best = Duration.seconds(60)
    for _ in 0..<15 {
        let began = clock.now
        for text in texts { _ = (Outcome.called(text), Outcome.inTheWindow(text)) }
        best = min(best, clock.now - began)
    }
    print("one sentence, both ways: \(best / texts.count)")
}
