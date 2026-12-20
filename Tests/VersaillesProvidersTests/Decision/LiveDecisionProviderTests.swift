import Foundation
import Testing
@testable import VersaillesProviders
import VersaillesCore

/// Optional live smoke tests, enabled only with `VERSAILLES_LIVE=1`.
/// Keys are read from the environment (the caller uses `scripts/with-keys.sh`
/// with `~/.config/versailles/keys.env`); they are never printed.
///
/// These exercise the full batch shapes the Saint-Simon review found broken
/// live: `score` with a levels list on both providers, and `box` with
/// speech + image on Jev (400 before the fix).
@Suite("LiveDecisions", .enabled(if: ProcessInfo.processInfo.environment["VERSAILLES_LIVE"] == "1"))
struct LiveDecisionProviderTests {
    @Test func jevLiveBatchWithScore() async throws {
        let env = ProcessInfo.processInfo.environment
        guard let key = env["VERSAILLES_TYPESAFE_API_KEY"], !key.isEmpty else { return }
        let model = env["VERSAILLES_LIVE_JEV_MODEL"] ?? "jev-1.16.0"
        let provider = JevDecisionProvider(
            configuration: .init(model: model, apiKey: Secret(key))
        )
        let response = try await provider.decide(DecisionRequest(
            evidence: [NamedEvidence(key: "utterance", value: .text("Versailles, abre o Mail"))],
            questions: [
                "addressed": DecisionQuestion(instructions: "The speaker is directly addressing their desktop assistant Versailles.", kind: .noul),
                "route": DecisionQuestion(
                    instructions: "Classify the utterance.",
                    kind: .choice(options: [ChoiceOption(key: "local_command", label: "local command"), ChoiceOption(key: "agent_task", label: "agent task")], allowNone: false)
                ),
                "urgency": DecisionQuestion(instructions: "How urgent is this?", criteria: "Baixa\nAlta", kind: .score),
            ]
        ))
        guard case let .noul(probability) = response.answers["addressed"] else {
            Issue.record("expected noul answer, got \(String(describing: response.answers["addressed"]))")
            return
        }
        #expect(probability >= 0.5)
        guard case let .choice(key, _) = response.answers["route"] else {
            Issue.record("expected choice answer, got \(String(describing: response.answers["route"]))")
            return
        }
        #expect(key == "local_command" || key == "agent_task")
        guard case let .score(score) = response.answers["urgency"], score >= 0, score <= 1 else {
            Issue.record("expected valid score answer, got \(String(describing: response.answers["urgency"]))")
            return
        }
    }

    @Test func jevLiveBoxWithSpeechAndImage() async throws {
        let env = ProcessInfo.processInfo.environment
        guard let key = env["VERSAILLES_TYPESAFE_API_KEY"], !key.isEmpty else { return }
        let model = env["VERSAILLES_LIVE_JEV_MODEL"] ?? "jev-1.16.0"
        let provider = JevDecisionProvider(
            configuration: .init(model: model, apiKey: Secret(key))
        )
        // 300×300 solid PNG generated in-binaries: valid minimal image bytes.
        let png = Self.solidPNGData(width: 300, height: 300)
        let response = try await provider.decide(DecisionRequest(
            evidence: [
                NamedEvidence(key: "screen_img", value: .image(ImagePayload(data: png, mimeType: "image/png", pixelWidth: 300, pixelHeight: 300))),
                NamedEvidence(key: "target", value: .text("the center of the image")),
            ],
            questions: [
                "target_box": DecisionQuestion(instructions: "Locate the center of the image.", kind: .box(imageEvidenceKey: "screen_img")),
            ]
        ))
        guard case let .box(rect, _) = response.answers["target_box"] else {
            Issue.record("expected box answer, got \(String(describing: response.answers["target_box"]))")
            return
        }
        #expect(rect.origin.x >= 0 && rect.origin.x <= 1)
        #expect(rect.origin.y >= 0 && rect.origin.y <= 1)
        #expect(rect.size.width >= 0 && rect.size.height >= 0)
    }

    @Test func geminiLiveBatchWithScore() async throws {
        let env = ProcessInfo.processInfo.environment
        guard let key = env["VERSAILLES_GEMINI_API_KEY"], !key.isEmpty else { return }
        let model = env["VERSAILLES_LIVE_GEMINI_DECISION_MODEL"] ?? "gemini-decision-2"
        let provider = GeminiDecisionProvider(
            configuration: .init(model: model, apiKey: Secret(key))
        )
        let response = try await provider.decide(DecisionRequest(
            evidence: [NamedEvidence(key: "utterance", value: .text("Versailles, open Mail"))],
            questions: [
                "addressed": DecisionQuestion(instructions: "The speaker is directly addressing their desktop assistant Versailles.", kind: .noul),
                "urgency": DecisionQuestion(instructions: "How urgent is this?", criteria: "Low;High", kind: .score),
            ]
        ))
        guard case let .noul(probability) = response.answers["addressed"] else {
            Issue.record("expected noul answer, got \(String(describing: response.answers["addressed"]))")
            return
        }
        #expect(probability >= 0.5)
        guard case let .score(score) = response.answers["urgency"], score >= 0, score <= 1 else {
            Issue.record("expected valid score answer, got \(String(describing: response.answers["urgency"]))")
            return
        }
    }

    @Test func geminiLiveBoxIsRejectedPreflight() async throws {
        let env = ProcessInfo.processInfo.environment
        guard let key = env["VERSAILLES_GEMINI_API_KEY"], !key.isEmpty else { return }
        let provider = GeminiDecisionProvider(
            configuration: .init(model: env["VERSAILLES_LIVE_GEMINI_DECISION_MODEL"] ?? "gemini-decision-2", apiKey: Secret(key))
        )
        #expect(!provider.capabilities.contains(.decisionBox))
        // No network: the provider must throw before sending.
        await #expect(throws: VersaillesError.self) {
            _ = try await provider.decide(DecisionRequest(
                evidence: [NamedEvidence(key: "screen", value: .image(ImagePayload(data: Self.solidPNGData(width: 300, height: 300), mimeType: "image/png", pixelWidth: 300, pixelHeight: 300)))],
                questions: ["b": DecisionQuestion(instructions: "Where?", kind: .box(imageEvidenceKey: "screen"))]
            ))
        }
    }

    /// Builds a valid solid-color PNG without any image framework, so the
    /// live box test stays portable (Foundation only).
    static func solidPNGData(width: Int, height: Int) -> Data {
        func chunk(type: String, data: Data) -> Data {
            var out = Data()
            var length = UInt32(data.count).bigEndian
            out.append(Data(bytes: &length, count: 4))
            out.append(Data(type.utf8))
            out.append(data)
            var crcInput = Data(type.utf8)
            crcInput.append(data)
            var crc = crc32PNG(crcInput)
            out.append(Data(bytes: &crc, count: 4))
            return out
        }
        var data = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])
        var ihdr = Data()
        var w = UInt32(width).bigEndian
        var h = UInt32(height).bigEndian
        ihdr.append(Data(bytes: &w, count: 4))
        ihdr.append(Data(bytes: &h, count: 4))
        ihdr.append(contentsOf: [8, 2, 0, 0, 0]) // 8-bit RGB, no interlace
        data.append(chunk(type: "IHDR", data: ihdr))
        var raw = Data()
        let row = Data(repeating: 0x80, count: width * 3)
        for _ in 0..<height {
            raw.append(0)
            raw.append(row)
        }
        data.append(chunk(type: "IDAT", data: zlibStore(raw)))
        data.append(chunk(type: "IEND", data: Data()))
        return data
    }

    /// zlib stream of stored (uncompressed) DEFLATE blocks, ≤65535 bytes each.
    static func zlibStore(_ raw: Data) -> Data {
        var out = Data([0x78, 0x01]) // zlib header, lowest compression
        var offset = 0
        while true {
            let remaining = raw.count - offset
            let take = min(remaining, 65535)
            let isFinal: UInt8 = (offset + take == raw.count) ? 0x01 : 0x00 // BFINAL
            out.append(isFinal)
            var length = UInt16(take).littleEndian
            out.append(Data(bytes: &length, count: 2))
            var nlength = (~UInt16(take)).littleEndian
            out.append(Data(bytes: &nlength, count: 2))
            if take > 0 {
                out.append(raw.subdata(in: offset..<(offset + take)))
            }
            offset += take
            if isFinal == 1 { break }
        }
        var adler = adler32(raw).bigEndian
        out.append(Data(bytes: &adler, count: 4))
        return out
    }

    static func adler32(_ data: Data) -> UInt32 {
        var a: UInt32 = 1
        var b: UInt32 = 0
        for byte in data {
            a = (a + UInt32(byte)) % 65521
            b = (b + a) % 65521
        }
        return (b << 16) | a
    }

    static func crc32PNG(_ data: Data) -> UInt32 {
        var crc: UInt32 = 0xFFFF_FFFF
        for byte in data {
            crc ^= UInt32(byte)
            for _ in 0..<8 {
                crc = (crc >> 1) ^ (0xEDB8_8320 & (0 &- (crc & 1)))
            }
        }
        return (crc ^ 0xFFFF_FFFF).bigEndian
    }
}
