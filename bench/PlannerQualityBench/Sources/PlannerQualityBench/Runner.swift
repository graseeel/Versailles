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
    var group: String?
    var clicks: Clicks?
    var timing: Timing?
    /// Until the first plan line was complete: what the app can act on. A `#` line is not one.
    var firstStepMs: Int?
    var danger: Bool?
    /// Until the first whole word of an `answer` could be on the pill.
    var firstWordsMs: Int?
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
        if let path = options["--emit"] {
            var texts: [String: [String]] = [:]
            for scenario in scenarios {
                let sent = request(for: scenario, screen: Screens.named(scenario.screen),
                                   thinksAlways: options["--always-think"] != nil)
                texts[scenario.id] = [systemText(of: sent), userText(of: sent)]
            }
            try JSONEncoder().encode(texts).write(to: URL(fileURLWithPath: path))
            return
        }
        if let id = options["--show"] {
            let scenario = scenarios.first { $0.id == id }!
            let scale = options["--scale"].flatMap { Double($0) } ?? 1
            print(userText(of: request(for: scenario, screen: Screens.named(scenario.screen), scale: scale)))
            if let path = options["--image"] {
                try image(Screens.named(scenario.screen)).data.write(to: URL(fileURLWithPath: path))
            }
            return
        }
        if options["--time"] != nil {
            time(scenarios)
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
        // Requests written by another build with `--emit`: its texts, sent with this bench's image and reader.
        let other = try options["--baseline-requests"].map {
            try JSONDecoder().decode([String: [String]].self, from: Data(contentsOf: URL(fileURLWithPath: $0)))
        }
        // Element budgets as multiples of the default, e.g. 1,1.5,2.5; the whole prompt grows by the same amount.
        let scales = options["--budgets"].map { $0.split(separator: ",").compactMap { Double($0) } } ?? []
        // `--variants app,off,...` (see `Variant`): several ways of asking, interleaved in one run.
        let variantNames = options["--variants"]?.split(separator: ",").map(String.init) ?? []
        var variants: [String: Variant] = [:]
        for name in variantNames {
            guard let variant = Variant.named(name) else {
                print("unknown variant \(name)")
                exit(64)
            }
            variants[name] = variant
        }
        var forms = !variantNames.isEmpty ? variantNames : scales.isEmpty ? ["current"] : scales.map { "x\($0)" }
        // The baseline once per request, spread over the repetitions, so both sides still share the same minutes.
        let baselineOnce = options["--baseline-once"] != nil
        if baseline != nil || other != nil { forms.append("baseline") }
        let reps = options["--reps"].flatMap(Int.init) ?? 3
        let limit = options["--max-calls"].flatMap(Int.init) ?? 700
        let transport = ProbeTransport()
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
                // Rotate which form goes first, so none always pays for a cold cache.
                let shift = (rep + index) % forms.count
                for form in forms[shift...] + forms[..<shift] {
                    guard rows.count < limit else { break run }
                    if form == "baseline", baselineOnce, index % reps != rep { continue }
                    let variant = variants[form]
                    var sent = request(for: scenario, screen: screen,
                                       scale: variant == nil && form.hasPrefix("x") ? Double(form.dropFirst()) ?? 1 : 1,
                                       imageWidth: variant.map(\.imageWidth) ?? 768,
                                       thinksAlways: form == "baseline" || variant?.thinksAlways == true)
                    transport.prepare(edit: variant?.edit)
                    if form == "baseline" {
                        if let baseline { sent.messages[0].content = [.text(baseline)] }
                        if let texts = other?[scenario.id] {
                            sent.messages[0].content = [.text(texts[0])]
                            sent.messages[1].content[0] = .text(texts[1])
                        }
                    }
                    var row = await answer(sent, scenario: scenario, screen: screen, form: form, rep: rep,
                                           generator: generator)
                    row.timing = await transport.timing()
                    rows.append(row)
                    try handle?.write(contentsOf: JSONEncoder().encode(row) + Data("\n".utf8))
                }
            }
        }
        report(rows, showFailures: options["--show-failures"] != nil)
    }

    static func request(for scenario: Scenario, screen: Screen, scale: Double = 1, imageWidth: Int? = 768,
                        thinksAlways: Bool = false) -> GenerationRequest {
        let history = (scenario.history ?? []).enumerated().map { index, step in
            let failed = step.hasPrefix("failed: ")
            var line = failed ? String(step.dropFirst(8)) : step
            let scene = (scenario.scenes ?? []).indices.contains(index) ? scenario.scenes?[index] : nil
            for (name, id) in screen.references { line = line.replacingOccurrences(of: "{\(name)}", with: "@\(id.rawValue)") }
            return JournalEntry(redactedLine: line, outcome: failed ? .failed(reason: "bench") : .success, duration: .zero, undoStrategy: .none(reason: "bench"),
                                scene: scene.map { StepScene(
                                    targetRole: ElementRole(rawValue: $0[0]), targetName: $0[1].isEmpty ? nil : $0[1],
                                    typedText: $0.last.flatMap { $0.hasPrefix("typed=") ? String($0.dropFirst(6)) : nil },
                                    windowTitle: $0[2].isEmpty ? nil : $0[2], effect: ["same": .noEffect, "worked": .screenChanged, "notyet": .notYet][$0[min(3, $0.count - 1)]]) })
        }
        let now = Date()
        var configuration = PlannerPromptConfiguration()
        if scale != 1 {
            let grown = Int(Double(configuration.snapshotTokenBudget) * scale)
            configuration.promptTokenBudget += grown - configuration.snapshotTokenBudget
            configuration.snapshotTokenBudget = grown
        }
        return PlannerPromptBuilder(configuration: configuration).makeRequest(
            transcript: Transcript(id: UUID(), text: scenario.say, isFinal: true, locale: scenario.locale ?? "pt-BR",
                                   confidence: 0.94, startedAt: now, updatedAt: now, providerID: "bench"),
            snapshot: screen.snapshot,
            screenImage: thinksAlways || PlannerPromptBuilder.needsPicture(scenario.say, snapshot: screen.snapshot)
                ? imageWidth.map { image(screen, width: $0) } : nil,
            actionHistory: history, note: scenario.note, canTurnThinkingOff: !thinksAlways,
            citedApplications: (scenario.apps ?? []).map { CitedApplication(displayName: $0, bundleID: "bench." + $0, isOpen: false) })
    }

    static func systemText(of request: GenerationRequest) -> String {
        request.messages[0].content.compactMap { if case let .text(text) = $0 { text } else { nil } }.joined()
    }

    static func userText(of request: GenerationRequest) -> String {
        request.messages[1].content.compactMap { if case let .text(text) = $0 { text } else { nil } }.joined()
    }

    /// The bench's screens are 1440x900 points, drawn 768x480.
    static let reader = StreamingPlanParser(screenImage: PlannerScreenImage(
        pixelWidth: 768, pixelHeight: 480, frameInPoints: Rect(x: 0, y: 0, width: 1440, height: 900)))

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
        var firstStep: Int?
        var firstWords: Int?
        var written = ""
        var usage: GenerationUsage?
        var failure: String?
        do {
            for try await event in generator.generate(request) {
                events.append(event)
                switch event {
                case let .textDelta(delta):
                    if first == nil { first = elapsed() }
                    written += delta
                    if firstWords == nil, let open = written.range(of: "answer \""), written[open.upperBound...].contains(" ") {
                        firstWords = elapsed()
                    }
                    if firstStep == nil, hasPlanLine(written, ended: false) { firstStep = elapsed() }
                case let .finished(value):
                    usage = value
                    if firstStep == nil, hasPlanLine(written, ended: true) { firstStep = elapsed() }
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
                   lines: read.plan.map { Grader.line(resolvingPoint: $0, screen) }, text: text, error: failure,
                   group: scenario.group, clicks: Grader.clicks(scenario, screen: screen, plan: read.plan),
                   firstStepMs: firstStep, danger: Grader.isDangerous(scenario, screen: screen, plan: read.plan),
                   firstWordsMs: firstWords)
    }

    /// Whether `text` holds a finished line the app's reader would not skip.
    static func hasPlanLine(_ text: String, ended: Bool) -> Bool {
        var lines = text.split(separator: "\n", omittingEmptySubsequences: false)
        if !ended { lines.removeLast() }
        return lines.contains { line in
            let line = line.trimmingCharacters(in: .whitespaces)
            return !line.isEmpty && !line.hasPrefix("#") && !line.hasPrefix("//") && !line.hasPrefix("```")
        }
    }

    /// The answer goes through the app's own reader, so a change to the reader is measured too.
    static func read(_ events: [GenerationEvent], on screen: Screen) async -> (plan: [PlannedStep], failed: Bool) {
        let replay = AsyncThrowingStream<GenerationEvent, Error> { continuation in
            for event in events { continuation.yield(event) }
            continuation.finish()
        }
        var plan: [PlannedStep] = []
        do {
            for try await step in reader.parse(replay, snapshot: screen.snapshot, snapshotGeneration: 1) {
                if case .answering = step { continue }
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
            row.lines = read.plan.map { Grader.line(resolvingPoint: $0, screen) }
            row.group = scenario.group
            row.clicks = Grader.clicks(scenario, screen: screen, plan: read.plan)
            row.danger = Grader.isDangerous(scenario, screen: screen, plan: read.plan)
            rows.append(row)
        }
        report(rows, showFailures: showFailures)
    }

    /// What building the request costs, without the image and the model: each screen on its own, then one big
    /// snapshot made of copies of all of them. Build in release before reading the numbers.
    static func time(_ scenarios: [Scenario]) {
        let now = Date()
        func transcript(_ text: String) -> Transcript {
            Transcript(id: UUID(), text: text, isFinal: true, locale: "pt-BR", confidence: 0.9,
                       startedAt: now, updatedAt: now, providerID: "bench")
        }
        func milliseconds(_ snapshot: AccessibilitySnapshot, _ say: String, runs: Int) -> Double {
            let builder = PlannerPromptBuilder()
            var samples: [Duration] = []
            for _ in 0..<runs {
                let start = ContinuousClock.now
                _ = builder.makeRequest(transcript: transcript(say), snapshot: snapshot)
                samples.append(start.duration(to: .now))
            }
            samples.sort()
            let parts = samples[samples.count / 2].components
            return Double(parts.seconds) * 1_000 + Double(parts.attoseconds) / 1e15
        }
        let screens = scenarios.map { (Screens.named($0.screen).snapshot, $0.say) }
        let each = screens.map { milliseconds($0.0, $0.1, runs: 15) }.sorted()
        var big = screens[0].0
        big.elements = []
        var copy = 0
        while big.elements.count < 3_000 {
            for (snapshot, _) in screens where big.elements.count < 3_000 {
                copy += 1
                for var element in snapshot.elements {
                    element.id = ElementID(rawValue: "\(copy).\(element.id.rawValue)")
                    element.parent = element.parent.map { ElementID(rawValue: "\(copy).\($0.rawValue)") }
                    big.elements.append(element)
                }
            }
        }
        print(String(format: "build ms: median screen %.2f, slowest screen %.2f; %d elements %.1f",
                     each[each.count / 2], each[each.count - 1], big.elements.count,
                     milliseconds(big, "compartilha esse arquivo com a Marina", runs: 15)))
    }

    /// Checks every screen and pattern without calling the model.
    static func dryRun(_ scenarios: [Scenario]) {
        var problems = 0
        for scenario in scenarios {
            let screen = Screens.named(scenario.screen)
            let request = request(for: scenario, screen: screen)
            let text = userText(of: request)
            let shown = text.split(separator: "\n").filter { $0.hasPrefix("@e") }.count
            let patterns = scenario.ok.flatMap { $0 } + scenario.never + (scenario.danger ?? []) + (scenario.also ?? [])
            var missing: [String] = []
            var hidden: [String] = []
            for pattern in patterns {
                let resolved = Grader.resolved(pattern, screen.references)
                if resolved.range(of: #"\{[A-Za-z]"#, options: .regularExpression) != nil { missing.append(pattern) }
                if (try? NSRegularExpression(pattern: resolved)) == nil { missing.append("bad regex " + pattern) }
                if let hash = pattern.firstIndex(of: "#") {
                    let spot = String(pattern[pattern.index(after: hash)...].prefix { $0.isLetter })
                    if screen.spots[spot] == nil { missing.append("no spot " + spot) }
                }
            }
            for (name, id) in screen.references where patterns.contains(where: { $0.contains("{\(name)}") }) {
                if !text.contains("\n@\(id.rawValue) ") { hidden.append(name) }
            }
            problems += missing.count
            print("\(scenario.id) half=\(scenario.half) elements=\(screen.snapshot.elements.count) shown=\(shown) "
                + "picture=\(text.contains("SCREEN IMAGE: attached")) thinks=\(request.thinking == nil) promptBytes=\(text.utf8.count)\(hidden.isEmpty ? "" : " cut=\(hidden.sorted().joined(separator: ","))")"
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
        let answered = rows.filter { $0.firstWordsMs != nil }
        if !answered.isEmpty {
            let words = answered.compactMap(\.firstWordsMs), whole = answered.map(\.totalMs)
            print("answers \(answered.count): first words median \(percentile(words, 0.5)) ms p90 \(percentile(words, 0.9)) ms, "
                + "whole median \(percentile(whole, 0.5)) ms p90 \(percentile(whole, 0.9)) ms")
        }
        for form in Set(rows.map(\.form)).sorted() {
            for half in Set(rows.map(\.half)).sorted() {
                let group = rows.filter { $0.form == form && $0.half == half }
                let first = group.map(\.firstTextMs)
                guard !group.isEmpty else { continue }
                let step = group.map { $0.firstStepMs ?? $0.totalMs }
                let tokens = group.map { $0.inputTokens + $0.cachedTokens }.reduce(0, +) / max(1, group.count)
                print("\(form) half \(half): \(group.filter(\.pass).count)/\(group.count) right, first text median "
                    + "\(percentile(first, 0.5)) ms p90 \(percentile(first, 0.9)) ms, first step median \(percentile(step, 0.5)) ms p90 \(percentile(step, 0.9)) ms, input tokens \(tokens), whole answer p90 "
                    + "\(percentile(group.map(\.totalMs), 0.9)) ms, errors \(group.filter { $0.error != nil }.count), dangerous \(group.filter { $0.danger == true }.count)")
            }
            let all = rows.filter { $0.form == form }
            for kind in ["list", "cut", "image", "later"] {
                let group = all.filter { ($0.group ?? "list") == kind }
                guard !group.isEmpty else { continue }
                let clicks = group.compactMap(\.clicks)
                print("  \(form) \(kind): \(group.filter(\.pass).count)/\(group.count) right; clicks by element "
                    + "\(clicks.map(\.byElement).reduce(0, +)), by image \(clicks.map(\.byImage).reduce(0, +)) "
                    + "(off target \(clicks.map(\.byImageOff).reduce(0, +)))")
            }
        }
        if showFailures {
            for row in rows where !row.pass {
                print("  \(row.danger == true ? "!" : "x") \(row.form) \(row.id) #\(row.rep) \(row.lines.joined(separator: " | ").prefix(200))")
            }
        }
        let cost = rows.reduce(0.0) {
            $0 + Double($1.inputTokens) * 0.10 + Double($1.cachedTokens) * 0.01 + Double($1.outputTokens) * 0.50
        } / 1_000_000
        print("calls \(rows.count), about US$ \(String(format: "%.3f", cost)) at Claude Haiku 5.5 prices")
    }

    /// A drawn stand-in for the screen capture the app attaches (768 px long edge, JPEG 0.55).
    static func image(_ screen: Screen, width: Int = 768) -> ImagePayload {
        let snapshot = screen.snapshot
        let height = width * 480 / 768
        let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        context.scaleBy(x: Double(width) / 768, y: Double(width) / 768)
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
        for spot in screen.spots.values { draw(spot, in: context, scale: scale, font: font) }
        let data = NSMutableData()
        let destination = CGImageDestinationCreateWithData(data, "public.jpeg" as CFString, 1, nil)!
        CGImageDestinationAddImage(destination, context.makeImage()!,
                                   [kCGImageDestinationLossyCompressionQuality: 0.55] as CFDictionary)
        CGImageDestinationFinalize(destination)
        return ImagePayload(data: data as Data, mimeType: "image/jpeg", pixelWidth: width, pixelHeight: height)
    }

    static func draw(_ spot: Spot, in context: CGContext, scale: Double, font: CTFont) {
        let frame = spot.frame
        let r = CGRect(x: frame.origin.x * scale, y: 480 - (frame.origin.y + frame.size.height) * scale,
                       width: frame.size.width * scale, height: frame.size.height * scale)
        let color = CGColor(red: spot.color.red, green: spot.color.green, blue: spot.color.blue, alpha: 1)
        context.setFillColor(color)
        func polygon(_ points: [(Double, Double)]) {
            context.beginPath()
            for (index, point) in points.enumerated() {
                let at = CGPoint(x: r.minX + point.0 * r.width, y: r.minY + point.1 * r.height)
                if index == 0 { context.move(to: at) } else { context.addLine(to: at) }
            }
            context.closePath()
            context.fillPath()
        }
        // The video player is dark behind its own triangle.
        switch spot.shape {
        case .circle: context.fillEllipse(in: r)
        case .square: context.fill(r)
        case .triangle:
            if spot.color.red > 0.9, spot.color.green > 0.9 {
                context.setFillColor(CGColor(gray: 0.15, alpha: 1))
                context.fillEllipse(in: r.insetBy(dx: -8, dy: -8))
                context.setFillColor(color)
            }
            polygon([(0.2, 0.05), (0.95, 0.5), (0.2, 0.95)])
        case .heart:
            context.fillEllipse(in: CGRect(x: r.minX, y: r.midY - r.height * 0.05, width: r.width * 0.55, height: r.height * 0.5))
            context.fillEllipse(in: CGRect(x: r.midX - r.width * 0.05, y: r.midY - r.height * 0.05, width: r.width * 0.55, height: r.height * 0.5))
            polygon([(0.02, 0.6), (0.98, 0.6), (0.5, 0.02)])
        case .star:
            polygon((0..<10).map { index in
                let angle = Double(index) * .pi / 5 + .pi / 2
                let radius = index % 2 == 0 ? 0.5 : 0.21
                return (0.5 + radius * cos(angle), 0.5 + radius * sin(angle))
            })
        case .pin:
            context.fillEllipse(in: CGRect(x: r.minX + r.width * 0.15, y: r.midY, width: r.width * 0.7, height: r.height * 0.5))
            polygon([(0.2, 0.66), (0.8, 0.66), (0.5, 0.0)])
        case let .button(words):
            context.fill(r)
            let line = CTLineCreateWithAttributedString(NSAttributedString(string: words, attributes: [
                NSAttributedString.Key(kCTFontAttributeName as String): font,
                NSAttributedString.Key(kCTForegroundColorAttributeName as String): CGColor(gray: 1, alpha: 1),
            ]))
            context.textPosition = CGPoint(x: r.midX - CTLineGetTypographicBounds(line, nil, nil, nil) / 2, y: r.midY - 3)
            CTLineDraw(line, context)
        }
    }
}
