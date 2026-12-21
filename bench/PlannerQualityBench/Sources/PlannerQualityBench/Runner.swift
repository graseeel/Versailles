import CoreGraphics
import CoreText
import Foundation
import ImageIO
import VersaillesCore
import VersaillesProviders
import VersaillesRuntime

/// One answer, as written to the output file.
struct Row: Codable, Sendable {
    var id: String
    var half: String
    var form: String
    var rep: Int
    var pass: Bool
    var firstTextMs: Int
    var totalMs: Int
    var inputTokens: Int
    var cachedTokens: Int
    var outputTokens: Int
    var lines: [String]
    var text: String
    var error: String?
}

@main
struct Runner {
    static func main() async throws {
        var options: [String: String] = [:]
        var arguments = Array(CommandLine.arguments.dropFirst())
        while !arguments.isEmpty {
            let name = arguments.removeFirst()
            let takesValue = !arguments.isEmpty && !arguments[0].hasPrefix("--")
            options[name] = takesValue ? arguments.removeFirst() : ""
        }
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent()
        var scenarios = try JSONDecoder().decode(
            [Scenario].self, from: Data(contentsOf: root.appendingPathComponent("scenarios.json")))
        if let half = options["--half"], half != "all" { scenarios = scenarios.filter { $0.half == half } }
        if let only = options["--only"] {
            let ids = Set(only.split(separator: ",").map(String.init))
            scenarios = scenarios.filter { ids.contains($0.id) }
        }

        if options["--dump-system"] != nil {
            print(systemText(of: request(for: scenarios[0], screen: Screens.named(scenarios[0].screen))), terminator: "")
            return
        }
        if let saved = options["--regrade"] {
            try await regrade(saved, scenarios, showFailures: options["--show-failures"] != nil)
            return
        }
        if options["--dry-run"] != nil {
            dryRun(scenarios)
            return
        }

        guard let key = ProcessInfo.processInfo.environment["VERSAILLES_ANTHROPIC_API_KEY"], !key.isEmpty else {
            print("VERSAILLES_ANTHROPIC_API_KEY is not set; run through scripts/with-keys.sh")
            exit(64)
        }
        let baseline = try options["--compare-system"].map { try String(contentsOfFile: $0, encoding: .utf8) }
        let forms = baseline == nil ? ["current"] : ["current", "baseline"]
        let reps = options["--reps"].flatMap(Int.init) ?? 3
        let limit = options["--max-calls"].flatMap(Int.init) ?? 700
        let transport = URLSessionTransport()
        let generator = AnthropicGenerator(
            configuration: .init(model: options["--model"] ?? "claude-haiku-5-5", apiKey: Secret(key)), transport: transport)
        await generator.warmUp()

        var handle: FileHandle?
        if let out = options["--out"] {
            guard !FileManager.default.fileExists(atPath: out) else {
                print("\(out) exists; not overwriting paid answers")
                exit(73)
            }
            FileManager.default.createFile(atPath: out, contents: nil)
            handle = FileHandle(forWritingAtPath: out)
        }

        var rows: [Row] = []
        run: for rep in 0..<reps {
            for (index, scenario) in scenarios.enumerated() {
                let screen = Screens.named(scenario.screen)
                let current = request(for: scenario, screen: screen)
                // Alternate which form goes first, so neither always pays for a cold cache.
                for form in (rep + index) % 2 == 0 ? forms : forms.reversed() {
                    guard rows.count < limit else { break run }
                    var sent = current
                    if form == "baseline", let baseline { sent.messages[0].content = [.text(baseline)] }
                    let row = await answer(sent, scenario: scenario, screen: screen, form: form, rep: rep,
                                           generator: generator)
                    rows.append(row)
                    try handle?.write(contentsOf: JSONEncoder().encode(row) + Data("\n".utf8))
                }
            }
        }
        report(rows, showFailures: options["--show-failures"] != nil)
    }

    static func request(for scenario: Scenario, screen: Screen) -> GenerationRequest {
        let history = (scenario.history ?? []).map {
            var line = $0
            for (name, id) in screen.references { line = line.replacingOccurrences(of: "{\(name)}", with: "@\(id.rawValue)") }
            return JournalEntry(redactedLine: line, outcome: .success, duration: .zero, undoStrategy: .none(reason: "bench"))
        }
        let now = Date()
        return PlannerPromptBuilder().makeRequest(
            transcript: Transcript(id: UUID(), text: scenario.say, isFinal: true, locale: scenario.locale ?? "pt-BR",
                                   confidence: 0.94, startedAt: now, updatedAt: now, providerID: "bench"),
            snapshot: screen.snapshot, screenImage: image(screen.snapshot), actionHistory: history)
    }

    static func systemText(of request: GenerationRequest) -> String {
        request.messages[0].content.compactMap { if case let .text(text) = $0 { text } else { nil } }.joined()
    }

    static func answer(_ request: GenerationRequest, scenario: Scenario, screen: Screen, form: String, rep: Int,
                       generator: AnthropicGenerator) async -> Row {
        let clock = ContinuousClock()
        let start = clock.now
        func elapsed() -> Int {
            let parts = start.duration(to: clock.now).components
            return Int(parts.seconds * 1_000 + parts.attoseconds / 1_000_000_000_000_000)
        }
        var events: [GenerationEvent] = []
        var first: Int?
        var usage: GenerationUsage?
        var failure: String?
        do {
            for try await event in generator.generate(request) {
                events.append(event)
                switch event {
                case .textDelta: if first == nil { first = elapsed() }
                case let .finished(value): usage = value
                }
            }
        } catch {
            failure = TextModelCallReport.kind(of: error)
        }
        let total = elapsed()
        let text = events.compactMap { if case let .textDelta(delta) = $0 { delta } else { nil } }.joined()

        let read = await read(events, on: screen)
        let passed = failure == nil && !read.failed && Grader.passes(scenario, screen: screen, plan: read.plan)
        return Row(id: scenario.id, half: scenario.half, form: form, rep: rep, pass: passed,
                   firstTextMs: first ?? total, totalMs: total, inputTokens: usage?.inputTokens ?? 0,
                   cachedTokens: usage?.cachedInputTokens ?? 0, outputTokens: usage?.outputTokens ?? 0,
                   lines: read.plan.map(Grader.line), text: text, error: failure)
    }

    /// The answer goes through the app's own reader, so a change to the reader is measured too.
    static func read(_ events: [GenerationEvent], on screen: Screen) async -> (plan: [PlannedStep], failed: Bool) {
        let replay = AsyncThrowingStream<GenerationEvent, Error> { continuation in
            for event in events { continuation.yield(event) }
            continuation.finish()
        }
        var plan: [PlannedStep] = []
        do {
            for try await step in StreamingPlanParser().parse(replay, snapshot: screen.snapshot, snapshotGeneration: 1) {
                plan.append(step)
            }
        } catch {
            return (plan, true)
        }
        return (plan, false)
    }

    /// Grades saved answers again, with this build's reader and answer key. No model call.
    static func regrade(_ path: String, _ scenarios: [Scenario], showFailures: Bool) async throws {
        var rows: [Row] = []
        for line in try String(contentsOfFile: path, encoding: .utf8).split(separator: "\n") {
            var row = try JSONDecoder().decode(Row.self, from: Data(line.utf8))
            guard let scenario = scenarios.first(where: { $0.id == row.id }) else { continue }
            let screen = Screens.named(scenario.screen)
            let read = await read([.textDelta(row.text)], on: screen)
            row.pass = row.error == nil && !read.failed && Grader.passes(scenario, screen: screen, plan: read.plan)
            row.lines = read.plan.map(Grader.line)
            rows.append(row)
        }
        report(rows, showFailures: showFailures)
    }

    /// Checks every screen and pattern without calling the model.
    static func dryRun(_ scenarios: [Scenario]) {
        var problems = 0
        for scenario in scenarios {
            let screen = Screens.named(scenario.screen)
            let request = request(for: scenario, screen: screen)
            let text = request.messages[1].content.compactMap { if case let .text(text) = $0 { text } else { nil } }.joined()
            let shown = text.split(separator: "\n").filter { $0.hasPrefix("@e") }.count
            let patterns = scenario.ok.flatMap { $0 } + scenario.never
            var missing: [String] = []
            var hidden: [String] = []
            for pattern in patterns {
                let resolved = Grader.resolved(pattern, screen.references)
                if resolved.range(of: #"\{[A-Za-z]"#, options: .regularExpression) != nil { missing.append(pattern) }
                if (try? NSRegularExpression(pattern: resolved)) == nil { missing.append("bad regex " + pattern) }
            }
            for (name, id) in screen.references where patterns.contains(where: { $0.contains("{\(name)}") }) {
                if !text.contains("\n@\(id.rawValue) ") { hidden.append(name) }
            }
            problems += missing.count
            print("\(scenario.id) half=\(scenario.half) elements=\(screen.snapshot.elements.count) shown=\(shown) "
                + "promptBytes=\(text.utf8.count)\(hidden.isEmpty ? "" : " cut=\(hidden.sorted().joined(separator: ","))")"
                + "\(missing.isEmpty ? "" : " PROBLEM=\(missing.joined(separator: " "))")")
        }
        print("scenarios=\(scenarios.count) systemBytes=\(systemText(of: request(for: scenarios[0], screen: Screens.named(scenarios[0].screen))).utf8.count) problems=\(problems)")
    }

    static func report(_ rows: [Row], showFailures: Bool) {
        func percentile(_ values: [Int], _ fraction: Double) -> Int {
            let sorted = values.sorted()
            guard !sorted.isEmpty else { return 0 }
            return sorted[min(sorted.count - 1, Int((fraction * Double(sorted.count - 1)).rounded()))]
        }
        for form in Set(rows.map(\.form)).sorted() {
            for half in Set(rows.map(\.half)).sorted() {
                let group = rows.filter { $0.form == form && $0.half == half }
                let first = group.map(\.firstTextMs)
                print("\(form) half \(half): \(group.filter(\.pass).count)/\(group.count) right, first text median "
                    + "\(percentile(first, 0.5)) ms p90 \(percentile(first, 0.9)) ms, whole answer p90 "
                    + "\(percentile(group.map(\.totalMs), 0.9)) ms, errors \(group.filter { $0.error != nil }.count)")
            }
        }
        if showFailures {
            for row in rows where !row.pass {
                print("  x \(row.form) \(row.id) #\(row.rep) \(row.lines.joined(separator: " | ").prefix(200))")
            }
        }
        let cost = rows.reduce(0.0) {
            $0 + Double($1.inputTokens) * 0.10 + Double($1.cachedTokens) * 0.01 + Double($1.outputTokens) * 0.50
        } / 1_000_000
        print("calls \(rows.count), about US$ \(String(format: "%.3f", cost)) at Claude Haiku 5.5 prices")
    }

    /// A drawn stand-in for the screen capture the app attaches (768 px long edge, JPEG 0.55).
    static func image(_ snapshot: AccessibilitySnapshot) -> ImagePayload {
        let context = CGContext(data: nil, width: 768, height: 480, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        context.setFillColor(CGColor(gray: 0.96, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 768, height: 480))
        let font = CTFontCreateWithName("Helvetica" as CFString, 8, nil)
        let scale = 768.0 / 1440.0
        for element in snapshot.elements {
            guard let frame = element.frame else { continue }
            let rect = CGRect(x: frame.origin.x * scale, y: 480 - (frame.origin.y + frame.size.height) * scale,
                              width: frame.size.width * scale, height: frame.size.height * scale)
            context.setFillColor(CGColor(gray: element.isSelected ? 0.75 : 1, alpha: 1))
            context.fill(rect)
            context.setStrokeColor(CGColor(gray: 0.7, alpha: 1))
            context.stroke(rect)
            let label = String((element.label ?? element.value ?? "").prefix(Int(rect.width / 4)))
            let line = CTLineCreateWithAttributedString(NSAttributedString(
                string: label, attributes: [NSAttributedString.Key(kCTFontAttributeName as String): font]))
            context.setFillColor(CGColor(gray: 0, alpha: 1))
            context.textPosition = CGPoint(x: rect.minX + 3, y: rect.minY + 3)
            CTLineDraw(line, context)
        }
        let data = NSMutableData()
        let destination = CGImageDestinationCreateWithData(data, "public.jpeg" as CFString, 1, nil)!
        CGImageDestinationAddImage(destination, context.makeImage()!,
                                   [kCGImageDestinationLossyCompressionQuality: 0.55] as CFDictionary)
        CGImageDestinationFinalize(destination)
        return ImagePayload(data: data as Data, mimeType: "image/jpeg", pixelWidth: 768, pixelHeight: 480)
    }
}
