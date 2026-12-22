import CoreGraphics
import Foundation
import ImageIO
import VersaillesCore
import VersaillesProviders
import VersaillesRuntime

struct Look: Codable {
    var size: Double
    /// The part of the screen shown, and the box in it, both from 0 to 1.
    var region: [Double]
    var box: [Double]?
    var boxConfidence: Double?
    var visible: Double?
    var ms: Double
}

struct CloserRow: Codable {
    var first: Row
    var looks: [Look]
}

/// A part of the screen `size` as wide and as high, around the point, moved to stay inside.
func region(around point: Point, size: Double) -> Rect {
    let x = min(max(point.x / 1440 - size / 2, 0), 1 - size), y = min(max(point.y / 900 - size / 2, 0), 1 - size)
    return Rect(x: x, y: y, width: size, height: size)
}

/// Cut from the 768 px JPEG the app has, enlarged back to 768 px.
func cut(_ payload: ImagePayload, _ part: Rect) -> ImagePayload {
    let source = CGImageSourceCreateWithData(payload.data as CFData, nil)!
    let image = CGImageSourceCreateImageAtIndex(source, 0, nil)!
    let (w, h) = (Double(image.width), Double(image.height))
    let piece = image.cropping(to: CGRect(x: part.minX * w, y: part.minY * h, width: part.size.width * w, height: part.size.height * h).integral)!
    let context = CGContext(data: nil, width: 768, height: 480, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
    context.interpolationQuality = .high
    context.draw(piece, in: CGRect(x: 0, y: 0, width: 768, height: 480))
    let data = NSMutableData()
    let destination = CGImageDestinationCreateWithData(data, "public.jpeg" as CFString, 1, nil)!
    CGImageDestinationAddImage(destination, context.makeImage()!, [kCGImageDestinationLossyCompressionQuality: 0.7] as CFDictionary)
    CGImageDestinationFinalize(destination)
    return ImagePayload(data: data as Data, mimeType: "image/jpeg", pixelWidth: 768, pixelHeight: 480)
}

/// The box and whether the target is there, asked with the app's own words, on the enlarged part alone.
func closerRequest(_ pair: Pair, _ part: ImagePayload) -> DecisionRequest {
    var request = request(for: pair)
    request.questions = request.questions.filter { ["target_box", "target_visible"].contains($0.key) }
    request.evidence = request.evidence.filter { $0.key == "utterance" } + [NamedEvidence(key: "screen_img", value: .image(part))]
    return request
}

func lookCloser(_ file: String) async throws {
    guard !FileManager.default.fileExists(atPath: file) else { print("\(file) exists; not overwriting paid answers"); return }
    guard let key = ProcessInfo.processInfo.environment["VERSAILLES_TYPESAFE_API_KEY"], !key.isEmpty else { print("no key"); return }
    let provider = JevDecisionProvider(configuration: .init(apiKey: Secret(key)))
    await provider.warmUp()
    var saved: [String: Row] = [:]
    for path in value(after: "--first")?.split(separator: ",") ?? [] {
        for line in try String(contentsOfFile: String(path), encoding: .utf8).split(separator: "\n") {
            let row = try JSONDecoder().decode(Row.self, from: Data(line.utf8))
            saved[row.id] = row
        }
    }
    let ids = Set(value(after: "--ids")?.split(separator: ",").map(String.init) ?? [])
    let sizes = value(after: "--sizes")?.split(separator: ",").compactMap { Double($0) } ?? [0.33]
    let everyone = arguments.contains("--every")
    var rows: [CloserRow] = []
    var calls = 0
    for pair in pairs where ids.contains(pair.id) || ids.contains(String(pair.id.prefix(1))) {
        var first = saved[pair.id]
        if first == nil { first = await ask(provider, pair); calls += 1 }
        guard let first else { continue }
        var row = CloserRow(first: first, looks: [])
        // Only where a click would follow with no known element to go by; elsewhere the second look is never made.
        if let point = point(of: first), everyone || asksAgain(first, pair) {
            for size in sizes {
                let part = region(around: point, size: size)
                let request = closerRequest(pair, cut(picture(of: pair.scene), part))
                let started = ContinuousClock.now
                var look = Look(size: size, region: [part.minX, part.minY, part.maxX, part.maxY], ms: 0)
                calls += 1
                if let answers = try? await provider.decide(request).answers {
                    if case let .box(rect, confidence)? = answers["target_box"] {
                        (look.box, look.boxConfidence) = ([rect.minX, rect.minY, rect.maxX, rect.maxY], confidence)
                    }
                    if case let .noul(probability)? = answers["target_visible"] { look.visible = probability }
                }
                let elapsed = started.duration(to: .now).components
                look.ms = Double(elapsed.seconds) * 1000 + Double(elapsed.attoseconds) / 1e15
                row.looks.append(look)
            }
        }
        rows.append(row)
    }
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys]
    try rows.map { String(decoding: try encoder.encode($0), as: UTF8.self) }.joined(separator: "\n").write(toFile: file, atomically: true, encoding: .utf8)
    print("calls \(calls)")
    try gradeCloser(file)
}

/// A click would follow, and nothing known on the screen says whether it is the right place.
func asksAgain(_ row: Row, _ pair: Pair) -> Bool {
    guard let place = point(of: row), let clicked = click(row, pair, without: false) else { return false }
    return abs(clicked.x - place.x) < 0.01 && abs(clicked.y - place.y) < 0.01 && TargetClickCheck.textEvidence(for: pair.said, at: place, on: pair.scene.snapshot) != .agrees
}

func gradeCloser(_ file: String) throws {
    let byID = Dictionary(uniqueKeysWithValues: pairs.map { ($0.id, $0) })
    var tally: [String: [String: Int]] = [:]
    var order: [String] = []
    var times: [String: [Double]] = [:]
    for line in try String(contentsOfFile: file, encoding: .utf8).split(separator: "\n") {
        let row = try JSONDecoder().decode(CloserRow.self, from: Data(line.utf8))
        guard let pair = byID[row.first.id] else { continue }
        func verdict(_ clicked: Point?) -> String {
            guard let clicked else { return pair.isPresent ? "to planner" : "ok" }
            return lands(clicked, on: pair.right, in: pair.scene) ? "ok" : lands(clicked, on: pair.harmless, in: pair.scene) ? "harmless" : "WRONG"
        }
        func count(_ way: String, _ clicked: Point?, _ ms: Double) -> String {
            if !order.contains(way) { order.append(way) }
            let result = verdict(clicked)
            tally[way, default: [:]]["\(pair.isPresent ? "present" : "absent") \(result)", default: 0] += 1
            times[way, default: []].append(ms)
            return result
        }
        let today = click(row.first, pair, without: false)
        var text = "\(row.first.id) today=\(count("today", today, row.first.ms))"
        let again = asksAgain(row.first, pair)
        for look in row.looks {
            var closer = today
            if again {
                closer = nil
                if let box = look.box, (look.visible ?? 0) >= 0.5, (look.boxConfidence ?? 1) >= 0.3 {
                    closer = Point(x: (look.region[0] + (box[0] + box[2]) / 2 * (look.region[2] - look.region[0])) * 1440,
                                   y: (look.region[1] + (box[1] + box[3]) / 2 * (look.region[3] - look.region[1])) * 900)
                }
            }
            let box = row.first.box ?? [0, 0, 1, 1]
            // Flat or small: a button or an icon, not a drawing or a big key.
            let small = min((box[2] - box[0]) * 1440, (box[3] - box[1]) * 900) <= 48
            text += " | \(look.size) always=\(count("\(look.size) always", closer, row.first.ms + (again ? look.ms : 0)))"
            text += " small=\(count("\(look.size) small", small ? closer : today, row.first.ms + (again && small ? look.ms : 0)))"
            text += " v=\(String(format: "%.2f", look.visible ?? -1)) c=\(String(format: "%.2f", look.boxConfidence ?? -1)) \(Int(look.ms))ms"
            if let closer { text += " at \(Int(closer.x)),\(Int(closer.y))" }
        }
        let place = point(of: row.first)
        print(text + " | first at \(Int(place?.x ?? -1)),\(Int(place?.y ?? -1)) v=\(String(format: "%.2f", row.first.visible["target_visible"] ?? -1)) again=\(again) | \(pair.said)")
    }
    for way in order {
        let all = (times[way] ?? []).sorted()
        print("\(way): \((tally[way] ?? [:]).sorted { $0.key < $1.key }.map { "\($0.key) \($0.value)" }.joined(separator: ", ")); median \(Int(all[all.count / 2])) ms")
    }
}
