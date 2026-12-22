import Foundation
#if canImport(CoreGraphics) && canImport(ImageIO) && canImport(UniformTypeIdentifiers)
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
#endif

// MARK: - Image latency bench (Jev only)
// Measures real Jev (`jev-1.16.0`) decision latency with and without synthetic
// desktop screenshots, using the exact grouped payload shape produced by
// `DecisionBatchBuilder` + `JevDecisionProvider`.
//
// Hard cap: 40 Jev calls total per run. Zero Gemini calls. Zero OpenRouter calls.
// Raw data and persistent call counter are written outside the repo to
// `~/versailles-data/image-latency/` (no screenshots committed to the repo).
//
// Usage:
//   swift run --package-path bench/DecisionBench --scratch-path ~/.versailles-build/image-latency decision-bench image-latency --dry-run
//   scripts/with-keys.sh swift run --package-path bench/DecisionBench --scratch-path ~/.versailles-build/image-latency decision-bench image-latency

private let imageLatencyMaxCalls = 40
private let imageLatencyModel = "jev-1.16.0"

private struct ImageLatencyProfile: Sendable {
    let name: String
    let width: Int
    let height: Int
    let jpegQuality: Double
    let freshConnection: Bool
    let rounds: [Int]
}

private struct SyntheticShot: Sendable {
    let data: Data
    let width: Int
    let height: Int
    let mimeFormat: String
    let goldNormalizedCenter: (x: Double, y: Double)
}

private let imageLatencyProfiles: [ImageLatencyProfile] = [
    // Exact `ScreenObserverConfiguration` default (768 px maxDimension, JPEG q0.55)
    ImageLatencyProfile(name: "jpeg_768_q55", width: 768, height: 480, jpegQuality: 0.55, freshConnection: false, rounds: Array(0..<10)),
    // Recommended in `docs/pesquisa/olhos-ax-captura.md` (1280 px, JPEG q0.80)
    ImageLatencyProfile(name: "jpeg_1280_q80", width: 1280, height: 800, jpegQuality: 0.80, freshConnection: false, rounds: Array(0..<10)),
    // Upper bound used by `DecisionBench` box mode (1568 px, JPEG q0.80)
    ImageLatencyProfile(name: "jpeg_1568_q80", width: 1568, height: 980, jpegQuality: 0.80, freshConnection: false, rounds: Array(0..<8)),
    // Cold TCP+TLS connection with production default image (first call before warm-up / after idle)
    ImageLatencyProfile(name: "jpeg_768_q55_fresh", width: 768, height: 480, jpegQuality: 0.55, freshConnection: true, rounds: [2, 5, 8]),
]

private let imageLatencyNoImageRounds = Array(0..<8)

private let syntheticUtterances: [(utterance: String, targetLabel: String, intent: String)] = [
    ("acha o botão de enviar", "Enviar", "target_not_in_ax"),
    ("clica no botão de salvar", "Salvar", "target_not_in_ax"),
    ("abre a aba de configurações", "Configurações", "target_not_in_ax"),
    ("clica em cancelar", "Cancelar", "target_not_in_ax"),
    ("aperta o botão de arquivar", "Arquivar", "target_not_in_ax"),
    ("toca no botão de responder", "Responder", "target_not_in_ax"),
    ("clica em anexar arquivo", "Anexar", "target_not_in_ax"),
    ("aperta em buscar", "Buscar", "target_not_in_ax"),
    ("clica no botão de filtrar", "Filtrar", "target_not_in_ax"),
    ("abre o botão de compartilhar", "Compartilhar", "target_not_in_ax"),
]

private func syntheticSnapshotText(round: Int) -> String {
    let target = syntheticUtterances[round % syntheticUtterances.count].targetLabel
    var lines = ["app \"Correio\""]
    lines.append("@e1 button \"Fechar\"")
    lines.append("@e2 button \"Minimizar\"")
    lines.append("@e3 button \"Zoom\"")
    lines.append("@e4 textField \"Buscar mensagens\"")
    lines.append("@e5 button \"Nova mensagem\"")
    lines.append("@e6 row \"Caixa de entrada (12)\"")
    lines.append("@e7 row \"Rascunhos (3)\"")
    lines.append("@e8 row \"Enviados\"")
    lines.append("@e9 row \"Arquivo\"")
    lines.append("@e10 row \"Lixeira\"")
    let fillerLabels = [
        "Relatório semanal", "Agenda de terça", "Notas da reunião", "Revisão de texto",
        "Lista de tarefas", "Planejamento mensal", "Resumo do projeto", "Atualização de status",
        "Feedback do cliente", "Proposta comercial", "Confirmar horário", "Dúvida técnica",
        "Links de referência", "Roteiro de viagem", "Documentação interna", "Aviso do sistema",
        "Convite de evento", "Balanço trimestral", "Guia rápido",
    ]
    for i in 0..<19 {
        let label = fillerLabels[(i + round) % fillerLabels.count]
        lines.append("@e\(i + 11) row \"\(label) \(i + 1)\"")
    }
    lines.append("@e30 button \"\(target)\" focused")
    return lines.joined(separator: "\n")
}

private func routerQuestions(includeBox: Bool) -> [DecisionQuestion] {
    var questions: [DecisionQuestion] = [
        DecisionQuestion(
            key: "addressed",
            type: "noul",
            instructions: "The speaker's utterance in `utterance` is directly addressed to a desktop assistant named Versailles (a wake word, a command, or a question for it) rather than side conversation, a citation, or speech to someone else."
        ),
        DecisionQuestion(
            key: "route",
            type: "choice",
            instructions: "Classify the utterance in `utterance`: local_command = one instant command with a single clear target; agent_task = open-ended, multi-step, or needs composing text; not_for_me = conversational, cited, or addressed to someone else.",
            criteria: [
                "local_command": "One instant command with a single clear target",
                "agent_task": "Open-ended or multi-step task, or text to compose",
                "not_for_me": "Not addressed to the assistant",
            ]
        ),
    ]
    if includeBox {
        questions.append(
            DecisionQuestion(
                key: "target_box",
                type: "box",
                instructions: "Locate the UI element the utterance refers to in the screenshot evidence."
            )
        )
    }
    return questions
}

private func routerState(round: Int, imageKey: String?) -> [String: Any] {
    let item = syntheticUtterances[round % syntheticUtterances.count]
    var state: [String: Any] = [
        "utterance": item.utterance,
        "snapshot": syntheticSnapshotText(round: round),
        "fastpath_intent": item.intent,
    ]
    if let imageKey {
        state[imageKey] = imageKey
    }
    return state
}

private func encodeJSONByteCount(model: String, state: [String: Any], questions: [DecisionQuestion], assets: [String: Any]?) -> Int {
    var qs: [String: Any] = [:]
    for q in questions {
        var d: [String: Any] = ["type": q.type, "instructions": q.instructions]
        if let c = q.criteria { d["criteria"] = c }
        qs[q.key] = d
    }
    var body: [String: Any] = ["model": model, "state": state, "questions": qs]
    if let assets { body["assets"] = assets }
    guard let data = try? JSONSerialization.data(withJSONObject: body, options: [.withoutEscapingSlashes]) else { return 0 }
    return data.count
}

private func makeSyntheticScreenshot(width: Int, height: Int, jpegQuality: Double, variant: Int) -> SyntheticShot? {
    #if canImport(CoreGraphics) && canImport(ImageIO) && canImport(UniformTypeIdentifiers)
    let colorSpace = CGColorSpaceCreateDeviceRGB()
    let bitmapInfo = CGImageAlphaInfo.premultipliedLast.rawValue
    guard let ctx = CGContext(
        data: nil,
        width: width,
        height: height,
        bitsPerComponent: 8,
        bytesPerRow: width * 4,
        space: colorSpace,
        bitmapInfo: bitmapInfo
    ) else { return nil }

    let w = CGFloat(width)
    let h = CGFloat(height)
    let sx = w / 1280.0
    let sy = h / 800.0

    // Deterministic wallpaper gradient (shifted slightly per variant so rounds differ)
    let hueShift = CGFloat(variant % 10) * 0.015
    let topColor = CGColor(red: 0.14 + hueShift, green: 0.22 + hueShift * 0.5, blue: 0.42, alpha: 1)
    let bottomColor = CGColor(red: 0.36, green: 0.26 + hueShift * 0.4, blue: 0.52 - hueShift, alpha: 1)
    if let gradient = CGGradient(colorsSpace: colorSpace, colors: [topColor, bottomColor] as CFArray, locations: [0, 1]) {
        ctx.drawLinearGradient(gradient, start: CGPoint(x: 0, y: h), end: CGPoint(x: w, y: 0), options: [])
    }

    // Subtle wallpaper diagonal lines for realistic visual frequency / JPEG entropy
    ctx.setLineWidth(max(1, 1.5 * sx))
    for i in 0..<28 {
        let alpha = 0.04 + Double((i + variant) % 5) * 0.015
        ctx.setStrokeColor(CGColor(red: 1, green: 1, blue: 1, alpha: alpha))
        let x0 = CGFloat(i) * 58 * sx - 120 * sx
        ctx.move(to: CGPoint(x: x0, y: 0))
        ctx.addLine(to: CGPoint(x: x0 + 260 * sx, y: h))
        ctx.strokePath()
    }

    // Top menu bar
    ctx.setFillColor(CGColor(red: 0.95, green: 0.96, blue: 0.98, alpha: 0.92))
    ctx.fill(CGRect(x: 0, y: h - 28 * sy, width: w, height: 28 * sy))
    for i in 0..<7 {
        ctx.setFillColor(CGColor(red: 0.18, green: 0.20, blue: 0.24, alpha: 0.75))
        let bw = CGFloat(32 + (i * 11) % 34) * sx
        ctx.fill(CGRect(x: (22 + CGFloat(i) * 76) * sx, y: h - 19 * sy, width: bw, height: 10 * sy))
    }

    // Main app window
    let winRect = CGRect(x: 68 * sx, y: 56 * sy, width: 1144 * sx, height: 676 * sy)
    ctx.setFillColor(CGColor(red: 0.97, green: 0.97, blue: 0.98, alpha: 1))
    ctx.fill(winRect)
    ctx.setStrokeColor(CGColor(red: 0.55, green: 0.57, blue: 0.62, alpha: 0.8))
    ctx.setLineWidth(max(1, 2 * sx))
    ctx.stroke(winRect)

    // Window toolbar
    let tbRect = CGRect(x: winRect.minX, y: winRect.maxY - 56 * sy, width: winRect.width, height: 56 * sy)
    ctx.setFillColor(CGColor(red: 0.91, green: 0.92, blue: 0.94, alpha: 1))
    ctx.fill(tbRect)

    // Traffic lights
    let lights: [(CGFloat, CGFloat, CGFloat)] = [(0.95, 0.36, 0.33), (0.98, 0.75, 0.21), (0.24, 0.78, 0.35)]
    for (i, rgb) in lights.enumerated() {
        ctx.setFillColor(CGColor(red: rgb.0, green: rgb.1, blue: rgb.2, alpha: 1))
        let d = 14 * min(sx, sy)
        ctx.fillEllipse(in: CGRect(x: winRect.minX + (20 + CGFloat(i) * 22) * sx, y: tbRect.midY - d / 2, width: d, height: d))
    }

    // Search field in toolbar
    ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
    ctx.fill(CGRect(x: winRect.minX + 260 * sx, y: tbRect.minY + 13 * sy, width: 320 * sx, height: 30 * sy))
    ctx.setStrokeColor(CGColor(red: 0.75, green: 0.77, blue: 0.82, alpha: 1))
    ctx.setLineWidth(max(1, 1.2 * sx))
    ctx.stroke(CGRect(x: winRect.minX + 260 * sx, y: tbRect.minY + 13 * sy, width: 320 * sx, height: 30 * sy))

    // Left sidebar
    let sidebarW = 240 * sx
    ctx.setFillColor(CGColor(red: 0.93, green: 0.94, blue: 0.96, alpha: 1))
    ctx.fill(CGRect(x: winRect.minX, y: winRect.minY, width: sidebarW, height: winRect.height - 56 * sy))
    for i in 0..<12 {
        let ry = winRect.maxY - (92 + CGFloat(i) * 44) * sy
        if i == (variant % 5) {
            ctx.setFillColor(CGColor(red: 0.22, green: 0.48, blue: 0.92, alpha: 0.20))
            ctx.fill(CGRect(x: winRect.minX + 12 * sx, y: ry - 6 * sy, width: sidebarW - 24 * sx, height: 30 * sy))
        }
        ctx.setFillColor(CGColor(red: 0.32, green: 0.35, blue: 0.42, alpha: 0.9))
        ctx.fillEllipse(in: CGRect(x: winRect.minX + 22 * sx, y: ry + 2 * sy, width: 14 * sx, height: 14 * sy))
        let lw = CGFloat(78 + ((i * 29 + variant * 13) % 92)) * sx
        ctx.setFillColor(CGColor(red: 0.22, green: 0.24, blue: 0.30, alpha: 0.82))
        ctx.fill(CGRect(x: winRect.minX + 46 * sx, y: ry + 4 * sy, width: lw, height: 10 * sy))
    }

    // Message list column (middle)
    let listX = winRect.minX + sidebarW
    let listW = 340 * sx
    ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
    ctx.fill(CGRect(x: listX, y: winRect.minY, width: listW, height: winRect.height - 56 * sy))
    for i in 0..<10 {
        let ry = winRect.maxY - (108 + CGFloat(i) * 58) * sy
        ctx.setStrokeColor(CGColor(red: 0.88, green: 0.89, blue: 0.91, alpha: 1))
        ctx.setLineWidth(1)
        ctx.move(to: CGPoint(x: listX + 14 * sx, y: ry - 8 * sy))
        ctx.addLine(to: CGPoint(x: listX + listW - 14 * sx, y: ry - 8 * sy))
        ctx.strokePath()
        // Avatar circle
        let r = CGFloat(0.25 + Double((i * 3 + variant) % 6) * 0.12)
        let g = CGFloat(0.32 + Double((i * 5 + variant) % 6) * 0.10)
        let b = CGFloat(0.55 + Double((i * 2 + variant) % 4) * 0.11)
        ctx.setFillColor(CGColor(red: r, green: g, blue: b, alpha: 0.9))
        ctx.fillEllipse(in: CGRect(x: listX + 16 * sx, y: ry + 12 * sy, width: 26 * sx, height: 26 * sy))
        // Pseudo-text lines (high-frequency bars emulate typical desktop text entropy)
        for line in 0..<3 {
            let barW = CGFloat(120 + ((i * 37 + line * 53 + variant * 19) % 140)) * sx
            let yOff = CGFloat(28 - line * 11) * sy
            let shade = line == 0 ? 0.15 : 0.48
            ctx.setFillColor(CGColor(red: shade, green: shade + 0.02, blue: shade + 0.05, alpha: 1))
            ctx.fill(CGRect(x: listX + 52 * sx, y: ry + yOff, width: barW, height: (line == 0 ? 8 : 5) * sy))
        }
    }

    // Detail pane (right) with rich cards and text bars
    let paneX = listX + listW + 1 * sx
    let paneW = winRect.maxX - paneX
    ctx.setFillColor(CGColor(red: 0.985, green: 0.988, blue: 0.995, alpha: 1))
    ctx.fill(CGRect(x: paneX, y: winRect.minY, width: paneW, height: winRect.height - 56 * sy))

    // Detail header card
    ctx.setFillColor(CGColor(red: 0.95, green: 0.96, blue: 0.98, alpha: 1))
    ctx.fill(CGRect(x: paneX + 24 * sx, y: winRect.maxY - 148 * sy, width: paneW - 48 * sx, height: 74 * sy))

    // Body pseudo-text lines (fine horizontal glyph-like dashes)
    for row in 0..<18 {
        let ry = winRect.maxY - (182 + CGFloat(row) * 22) * sy
        var cx = paneX + 28 * sx
        let maxX = paneX + paneW - 36 * sx
        var word = 0
        while cx < maxX - 30 * sx && word < 14 {
            let ww = CGFloat(16 + ((row * 31 + word * 17 + variant * 11) % 44)) * sx
            let drawW = min(ww, maxX - cx)
            ctx.setFillColor(CGColor(red: 0.24, green: 0.26, blue: 0.30, alpha: 0.78))
            ctx.fill(CGRect(x: cx, y: ry, width: drawW, height: max(1, 6 * sy)))
            cx += drawW + CGFloat(6 + (word % 4) * 2) * sx
            word += 1
        }
    }

    // Decorative embedded chart thumbnail inside detail pane (adds realistic mid/high-frequency detail)
    let chartRect = CGRect(x: paneX + 28 * sx, y: winRect.minY + 96 * sy, width: paneW - 56 * sx, height: 112 * sy)
    ctx.setFillColor(CGColor(red: 0.91, green: 0.94, blue: 0.99, alpha: 1))
    ctx.fill(chartRect)
    for b in 0..<14 {
        let bh = CGFloat(24 + ((b * 23 + variant * 17) % 72)) * sy
        let bx = chartRect.minX + (14 + CGFloat(b) * 36) * sx
        let color = CGColor(
            red: CGFloat(0.18 + Double(b % 3) * 0.18),
            green: CGFloat(0.45 + Double((b + variant) % 4) * 0.11),
            blue: 0.86,
            alpha: 0.88
        )
        ctx.setFillColor(color)
        ctx.fill(CGRect(x: bx, y: chartRect.minY + 10 * sy, width: 22 * sx, height: bh))
    }

    // Target primary action button (bottom-right of detail pane, position varies slightly)
    let btnW = 132 * sx
    let btnH = 38 * sy
    let btnX = winRect.maxX - 168 * sx - CGFloat((variant % 3) * 48) * sx
    let btnY = winRect.minY + 28 * sy
    let btnRect = CGRect(x: btnX, y: btnY, width: btnW, height: btnH)
    ctx.setFillColor(CGColor(red: 0.08, green: 0.45, blue: 0.95, alpha: 1))
    ctx.fill(btnRect)

    // Secondary button next to it
    ctx.setFillColor(CGColor(red: 0.86, green: 0.88, blue: 0.91, alpha: 1))
    ctx.fill(CGRect(x: btnX - 116 * sx, y: btnY, width: 100 * sx, height: btnH))

    guard let cgImage = ctx.makeImage() else { return nil }
    let out = NSMutableData()
    guard let dest = CGImageDestinationCreateWithData(out, UTType.jpeg.identifier as CFString, 1, nil) else {
        return nil
    }
    let props: [CFString: Any] = [kCGImageDestinationLossyCompressionQuality: jpegQuality]
    CGImageDestinationAddImage(dest, cgImage, props as CFDictionary)
    guard CGImageDestinationFinalize(dest) else { return nil }

    // CGContext origin is bottom-left; convert button center to normalized top-left coords
    let cx = Double(btnRect.midX / w)
    let cy = Double((h - btnRect.midY) / h)
    return SyntheticShot(data: out as Data, width: width, height: height, mimeFormat: "jpeg", goldNormalizedCenter: (cx, cy))
    #else
    return nil
    #endif
}

private func imageLatencyPct(_ xs: [Double], _ p: Double) -> Double {
    guard !xs.isEmpty else { return 0 }
    let s = xs.sorted()
    // Linear interpolation (R-7, standard percentile definition)
    let pos = (p / 100.0) * Double(s.count - 1)
    let lo = Int(floor(pos))
    let hi = Int(ceil(pos))
    if lo == hi { return s[lo] }
    let frac = pos - Double(lo)
    return s[lo] + frac * (s[hi] - s[lo])
}

private func imageLatencyNearestRank(_ xs: [Double], _ p: Double) -> Double {
    guard !xs.isEmpty else { return 0 }
    let s = xs.sorted()
    let idx = min(s.count - 1, max(0, Int(ceil((p / 100.0) * Double(s.count))) - 1))
    return s[idx]
}

private func imageLatencyReadCount(at path: String) -> Int {
    guard let text = try? String(contentsOfFile: path, encoding: .utf8),
          let n = Int(text.trimmingCharacters(in: .whitespacesAndNewlines)) else { return 0 }
    return n
}

private func imageLatencyWriteCount(_ count: Int, to path: String) {
    try? "\(count)\n".write(toFile: path, atomically: true, encoding: .utf8)
}

private struct ImageLatencyCall {
    let condition: String
    let round: Int
    let profile: ImageLatencyProfile?
}

private func buildImageLatencySchedule() -> [ImageLatencyCall] {
    var schedule: [ImageLatencyCall] = []
    for round in 0..<10 {
        if imageLatencyNoImageRounds.contains(round) {
            schedule.append(ImageLatencyCall(condition: "no_image", round: round, profile: nil))
        }
        for profile in imageLatencyProfiles where profile.rounds.contains(round) {
            schedule.append(ImageLatencyCall(condition: profile.name, round: round, profile: profile))
        }
    }
    return schedule
}

func runImageLatency(dryRun: Bool, dataRoot: String) async {
    let schedule = buildImageLatencySchedule()
    let totalPlannedCalls = 1 + schedule.count // 1 warm-up + scheduled calls
    guard totalPlannedCalls <= imageLatencyMaxCalls else {
        FileHandle.standardError.write("image-latency: schedule has \(totalPlannedCalls) calls, exceeding hard cap \(imageLatencyMaxCalls)\n".data(using: .utf8)!)
        exit(2)
    }

    // Pre-generate synthetic images once per (profile, round)
    var shotCache: [String: SyntheticShot] = [:]
    for call in schedule {
        guard let p = call.profile else { continue }
        let key = "\(p.name)#\(call.round)"
        guard let shot = makeSyntheticScreenshot(width: p.width, height: p.height, jpegQuality: p.jpegQuality, variant: call.round) else {
            FileHandle.standardError.write("image-latency: failed to generate synthetic screenshot \(key)\n".data(using: .utf8)!)
            exit(2)
        }
        shotCache[key] = shot
    }

    if dryRun {
        print("IMAGE-LATENCY DRY RUN (0 API calls) — planned total: \(totalPlannedCalls) / cap \(imageLatencyMaxCalls)")
        print("warmup: 1 call (minimal noul, excluded from percentiles)")
        var byCond: [String: [Int]] = [:]
        var bodyByCond: [String: [Int]] = [:]
        for call in schedule {
            let includeBox = call.profile != nil
            let state = routerState(round: call.round, imageKey: includeBox ? "screen_img" : nil)
            let qs = routerQuestions(includeBox: includeBox)
            var assets: [String: Any]? = nil
            var imgBytes = 0
            if let p = call.profile, let shot = shotCache["\(p.name)#\(call.round)"] {
                imgBytes = shot.data.count
                assets = ["screen_img": ["type": "image", "format": shot.mimeFormat, "data_base64": shot.data.base64EncodedString()]]
            }
            byCond[call.condition, default: []].append(imgBytes)
            bodyByCond[call.condition, default: []].append(
                encodeJSONByteCount(model: imageLatencyModel, state: state, questions: qs, assets: assets)
            )
        }
        let order = ["no_image"] + imageLatencyProfiles.map(\.name)
        for name in order {
            let imgs = byCond[name] ?? []
            let bodies = bodyByCond[name] ?? []
            let avgImg = imgs.isEmpty ? 0 : imgs.reduce(0, +) / imgs.count
            let avgBody = bodies.isEmpty ? 0 : bodies.reduce(0, +) / bodies.count
            print(String(format: "  %-20s n=%2d avg_img=%7d B (%.1f KiB) avg_json_body=%7d B (%.1f KiB)",
                         (name as NSString).utf8String!, imgs.count, avgImg, Double(avgImg) / 1024.0, avgBody, Double(avgBody) / 1024.0))
        }
        return
    }

    let typesafeKey = ProcessInfo.processInfo.environment["VERSAILLES_TYPESAFE_API_KEY"] ?? ""
    guard !typesafeKey.isEmpty else {
        FileHandle.standardError.write("image-latency: missing VERSAILLES_TYPESAFE_API_KEY (run via scripts/with-keys.sh)\n".data(using: .utf8)!)
        exit(2)
    }

    let outDir = dataRoot + "/image-latency"
    let fm = FileManager.default
    try? fm.createDirectory(atPath: outDir, withIntermediateDirectories: true)
    let counterPath = outDir + "/jev-calls.count"
    let runTimestamp = ISO8601DateFormatter().string(from: Date()).replacingOccurrences(of: ":", with: "-")
    let rawPath = outDir + "/image-latency-\(runTimestamp).jsonl"
    let summaryPath = outDir + "/image-latency-\(runTimestamp)-summary.json"

    let startingGlobalCount = imageLatencyReadCount(at: counterPath)
    let jevClient = BenchClient(gemini: "", typesafe: typesafeKey, fastino: "")
    var runCalls = 0
    var rows: [[String: Any]] = []

    func recordCall() {
        runCalls += 1
        imageLatencyWriteCount(startingGlobalCount + runCalls, to: counterPath)
    }

    // 1. Warm-up call (matches JevDecisionProvider.warmUp())
    let warmQs = [DecisionQuestion(key: "warm", type: "noul", instructions: "Is this a greeting?")]
    recordCall()
    let warmRes = await jevClient.jev(state: "oi", questions: warmQs, model: imageLatencyModel)
    rows.append([
        "condition": "warmup",
        "round": -1,
        "ok": warmRes.ok,
        "http_status": warmRes.httpStatus,
        "latency_ms": warmRes.latencyMs,
        "input_tokens": warmRes.inputTokens,
        "output_tokens": warmRes.outputTokens,
        "image_bytes": 0,
        "json_body_bytes": encodeJSONByteCount(model: imageLatencyModel, state: ["state": "oi"], questions: warmQs, assets: nil),
        "error": warmRes.error,
        "call_index": runCalls,
    ])
    print(String(format: "[%2d/%2d] warmup ok=%@ status=%d lat=%.1f ms",
                 runCalls, totalPlannedCalls, warmRes.ok ? "true" : "false", warmRes.httpStatus, warmRes.latencyMs))

    var authAborted = false
    if warmRes.httpStatus == 401 || warmRes.httpStatus == 403 {
        authAborted = true
        FileHandle.standardError.write(
            "image-latency: aborting after auth failure (HTTP \(warmRes.httpStatus)) on warmup; check VERSAILLES_TYPESAFE_API_KEY in ~/.config/versailles/keys.env\n".data(using: .utf8)!
        )
    }

    // 2. Interleaved steady-state schedule
    for call in schedule {
        guard !authAborted else { break }
        guard runCalls < imageLatencyMaxCalls else { break }
        let includeBox = call.profile != nil
        let state = routerState(round: call.round, imageKey: includeBox ? "screen_img" : nil)
        let qs = routerQuestions(includeBox: includeBox)
        var assets: [String: Any]? = nil
        var imgBytes = 0
        var b64Bytes = 0
        var width = 0
        var height = 0
        var fresh = false
        if let p = call.profile, let shot = shotCache["\(p.name)#\(call.round)"] {
            let b64 = shot.data.base64EncodedString()
            imgBytes = shot.data.count
            b64Bytes = b64.count
            width = shot.width
            height = shot.height
            fresh = p.freshConnection
            assets = ["screen_img": ["type": "image", "format": shot.mimeFormat, "data_base64": b64]]
        }
        let bodyBytes = encodeJSONByteCount(model: imageLatencyModel, state: state, questions: qs, assets: assets)

        recordCall()
        let res: BenchResult
        if fresh {
            res = await jevClient.jevFresh(state: state, questions: qs, model: imageLatencyModel, assets: assets)
        } else {
            res = await jevClient.jev(state: state, questions: qs, model: imageLatencyModel, assets: assets)
        }

        let routeChoice = res.choices["route"]?.choice ?? ""
        let boxPresent = res.box != nil
        let validResponse = res.ok && (200..<300).contains(res.httpStatus) && !routeChoice.isEmpty && (!includeBox || boxPresent)
        rows.append([
            "condition": call.condition,
            "round": call.round,
            "fresh_connection": fresh,
            "width": width,
            "height": height,
            "image_bytes": imgBytes,
            "base64_bytes": b64Bytes,
            "json_body_bytes": bodyBytes,
            "ok": res.ok,
            "valid_response": validResponse,
            "http_status": res.httpStatus,
            "latency_ms": res.latencyMs,
            "input_tokens": res.inputTokens,
            "output_tokens": res.outputTokens,
            "addressed": res.nouls["addressed"] as Any,
            "route": routeChoice,
            "box_present": boxPresent,
            "error": res.error,
            "call_index": runCalls,
        ])
        print(String(format: "[%2d/%2d] %-18s r=%d ok=%@ valid=%@ status=%d lat=%6.1f ms tok=%d img=%dB",
                     runCalls, totalPlannedCalls, (call.condition as NSString).utf8String!,
                     call.round, res.ok ? "true" : "false", validResponse ? "true" : "false",
                     res.httpStatus, res.latencyMs, res.inputTokens, imgBytes))
        if res.httpStatus == 401 || res.httpStatus == 403 {
            authAborted = true
            FileHandle.standardError.write(
                "image-latency: aborting after auth failure (HTTP \(res.httpStatus)) on \(call.condition); check VERSAILLES_TYPESAFE_API_KEY in ~/.config/versailles/keys.env\n".data(using: .utf8)!
            )
        }
    }

    // Write raw JSONL
    var jsonl = ""
    for r in rows {
        if let d = try? JSONSerialization.data(withJSONObject: r, options: [.sortedKeys]),
           let s = String(data: d, encoding: .utf8) {
            jsonl += s + "\n"
        }
    }
    try? jsonl.write(toFile: rawPath, atomically: true, encoding: .utf8)

    // Summarize by condition
    let order = ["warmup", "no_image"] + imageLatencyProfiles.map(\.name)
    var summaryConditions: [String: Any] = [:]
    print("\n=== IMAGE-LATENCY SUMMARY (calls=\(runCalls), global_total=\(startingGlobalCount + runCalls)) ===")
    for name in order {
        let subset = rows.filter { ($0["condition"] as? String) == name }
        let okRows = subset.filter { ($0["ok"] as? Bool) == true }
        let lats = okRows.compactMap { $0["latency_ms"] as? Double }
        let toks = okRows.compactMap { $0["input_tokens"] as? Int }
        let imgSizes = subset.compactMap { $0["image_bytes"] as? Int }
        let bodySizes = subset.compactMap { $0["json_body_bytes"] as? Int }
        let validCount = subset.filter { ($0["valid_response"] as? Bool) == true || name == "warmup" && ($0["ok"] as? Bool) == true }.count
        let p50 = imageLatencyPct(lats, 50)
        let p95 = imageLatencyPct(lats, 95)
        let p95nr = imageLatencyNearestRank(lats, 95)
        let avg = lats.isEmpty ? 0 : lats.reduce(0, +) / Double(lats.count)
        let minV = lats.min() ?? 0
        let maxV = lats.max() ?? 0
        let avgTok = toks.isEmpty ? 0 : toks.reduce(0, +) / toks.count
        let avgImg = imgSizes.isEmpty ? 0 : imgSizes.reduce(0, +) / imgSizes.count
        let avgBody = bodySizes.isEmpty ? 0 : bodySizes.reduce(0, +) / bodySizes.count
        summaryConditions[name] = [
            "n": subset.count,
            "ok": okRows.count,
            "valid": validCount,
            "errors": subset.count - okRows.count,
            "p50_ms": p50,
            "p95_ms": p95,
            "p95_nearest_rank_ms": p95nr,
            "mean_ms": avg,
            "min_ms": minV,
            "max_ms": maxV,
            "avg_input_tokens": avgTok,
            "avg_image_bytes": avgImg,
            "avg_json_body_bytes": avgBody,
        ]
        print(String(format: "%-20s n=%2d ok=%2d valid=%2d p50=%6.1f p95=%6.1f nr95=%6.1f min=%6.1f max=%6.1f mean=%6.1f tok=%5d img=%.1fKiB",
                     (name as NSString).utf8String!, subset.count, okRows.count, validCount,
                     p50, p95, p95nr, minV, maxV, avg, avgTok, Double(avgImg) / 1024.0))
    }

    let summary: [String: Any] = [
        "mode": "image-latency",
        "model": imageLatencyModel,
        "run_calls": runCalls,
        "global_jev_calls_total": startingGlobalCount + runCalls,
        "hard_cap": imageLatencyMaxCalls,
        "gemini_calls": 0,
        "openrouter_calls": 0,
        "raw_jsonl": rawPath,
        "conditions": summaryConditions,
    ]
    if let d = try? JSONSerialization.data(withJSONObject: summary, options: [.prettyPrinted, .sortedKeys]) {
        try? d.write(to: URL(fileURLWithPath: summaryPath))
    }
    print("Raw JSONL: \(rawPath)")
    print("Summary JSON: \(summaryPath)")
    print("Call counter: \(counterPath) -> \(startingGlobalCount + runCalls)")
    if authAborted {
        exit(3)
    }
}
