import Foundation
import Testing
import VersaillesCore
@testable import VersaillesRuntime

private final class CollectingSink: LogSink, @unchecked Sendable {
    private let lock = NSLock()
    private var lines: [(LogLevel, String, String)] = []
    var all: [(level: LogLevel, category: String, message: String)] { lock.withLock { lines.map { ($0.0, $0.1, $0.2) } } }
    func log(_ level: LogLevel, category: String, _ message: String) {
        lock.withLock { lines.append((level, category, message)) }
    }
}

/// The opt-in local transcript log (`Versailles.debug.logTranscripts`): on, the words heard and the text of each
/// stage; off (the default), not one word.
@Suite("Transcript debug log", .serialized)
struct TranscriptDebugLogTests {
    private func defaults() throws -> (UserDefaults, String) {
        let suite = "versailles.tests.transcripts.\(UUID().uuidString)"
        return (try #require(UserDefaults(suiteName: suite)), suite)
    }

    @Test("off by default: nothing is written for any stage")
    func offWritesNothing() throws {
        let (defaults, suite) = try defaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        let sink = CollectingSink()
        let log = TranscriptDebugLog(defaults: defaults, sink: sink)
        #expect(!log.enabled)
        for stage in TranscriptDebugLog.Stage.allCases { log.record(stage, "abre as notas no meu Mac") }
        #expect(sink.all.isEmpty)
        defaults.set(false, forKey: TranscriptDebugLog.defaultsKey)
        log.record(.final, "abre as notas")
        #expect(sink.all.isEmpty)
        #expect(TranscriptDebugLog.disabled.enabled == false)
    }

    @Test("on: one local line per stage, with the words, under its own category")
    func onWritesEachStage() throws {
        let (defaults, suite) = try defaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(true, forKey: TranscriptDebugLog.defaultsKey)
        let sink = CollectingSink()
        let log = TranscriptDebugLog(defaults: defaults, sink: sink)
        #expect(log.enabled)
        log.record(.final, "Abro as notas no meu Mac.")
        log.record(.grammar, "abre as notas no meu Mac")
        log.record(.planner, "cria uma nova nota e escreve \"lista\"\nleite")
        let lines = sink.all
        #expect(lines.count == 3)
        #expect(lines.allSatisfy { $0.category == "transcript" })
        #expect(lines[0].message == "transcript stage=final chars=25 text=\"Abro as notas no meu Mac.\"")
        #expect(lines[1].message.hasPrefix("transcript stage=grammar "))
        // One utterance, one line: quotes and line breaks are escaped.
        #expect(lines[2].message == #"transcript stage=planner chars=42 text="cria uma nova nota e escreve \"lista\"\nleite""#)
        log.record(.wake, "o time do Versailles", reason: "words")
        #expect(sink.all.last?.message == "transcript stage=wake by=words chars=20 text=\"o time do Versailles\"")
        // Turned off again: the next line is not written.
        defaults.set(false, forKey: TranscriptDebugLog.defaultsKey)
        log.record(.final, "pare")
        log.record(.wake, "o time do Versailles", reason: "words")
        #expect(sink.all.count == 4)
    }

    @Test("the router tells the grammar's and the planner's text only to whoever asked")
    func routerStageTexts() async throws {
        let collected = StageTexts()
        var engine = TurnRouterEngine(fastPath: FastPathEngine())
        engine.onStageText = { stage, text in collected.add(stage, text) }
        let now = Date()
        let transcript = Transcript(id: UUID(), text: "rola pra baixo", isFinal: true, locale: "pt-BR",
                                    startedAt: now, updatedAt: now, providerID: "apple")
        _ = try await engine.route(transcript: transcript, snapshot: nil, screenImage: nil,
                                   context: RouterSessionContext(sessionOpen: true), speculated: nil)
        #expect(collected.values.first?.0 == .grammar)
        #expect(collected.values.first?.1 == "rola pra baixo")
        // Nobody asked: nothing is told and nothing changes.
        let quiet = TurnRouterEngine(fastPath: FastPathEngine())
        #expect(quiet.onStageText == nil)
    }
}

private final class StageTexts: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [(TranscriptDebugLog.Stage, String)] = []
    var values: [(TranscriptDebugLog.Stage, String)] { lock.withLock { items } }
    func add(_ stage: TranscriptDebugLog.Stage, _ text: String) { lock.withLock { items.append((stage, text)) } }
}
