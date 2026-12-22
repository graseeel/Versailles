import Foundation
import Testing
import VersaillesCore
import VersaillesRuntime

@Suite("AgentTestReport")
struct AgentTestReportTests {
    private let start = Date(timeIntervalSince1970: 1_800_000_000)

    private func recorder(_ command: String = "abre a Calculadora", provider: AgentTestProviderMode = .configured)
        -> AgentTestRecorder {
        AgentTestRecorder(command: command, provider: provider, startedAt: start)
    }

    private func timing(_ stage: LoopTimingStage, _ detail: String?, ms: Int) -> LoopTimingEvent {
        LoopTimingEvent(turnID: UUID(), stage: stage, timestamp: ContinuousClock.now,
                        elapsedSinceTurnStart: .milliseconds(ms), detail: detail)
    }

    private func entry(_ line: String, _ outcome: ActionOutcome, origin: ActionOrigin = .fastPath,
                       risk: RiskLevel? = RiskLevel.none) -> JournalEntry {
        JournalEntry(stepID: UUID(), origin: origin, risk: risk, redactedLine: line, outcome: outcome,
                     effectApplied: outcome == .success, duration: .milliseconds(40), recordedAt: start, undoStrategy: .none(reason: "test"))
    }

    private func decode(_ report: AgentTestReport) throws -> [String: Any] {
        let data = try report.encoded()
        return try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    @Test func successfulRunListsStatesStagesAndActions() async throws {
        let rec = recorder()
        await rec.record(.stateChanged(.thinking), at: start.addingTimeInterval(0.010))
        await rec.record(.stateChanged(.acting), at: start.addingTimeInterval(0.050))
        await rec.record(.stateChanged(.idle), at: start.addingTimeInterval(0.300))
        await rec.record(timing(.routeDecided, "local", ms: 12))
        await rec.record(timing(.gateEvaluated, "allow", ms: 14))
        await rec.record(timing(.turnFinished, "done", ms: 290))
        let report = await rec.finish(succeeded: true, timedOut: false, journal: [
            entry("open \"com.apple.calculator\"", .success),
        ], captures: .init(before: "before.png", after: "after.png"), finishedAt: start.addingTimeInterval(0.4))

        #expect(report.outcome == .succeeded)
        #expect(report.states.map(\.state) == [.thinking, .acting, .idle])
        #expect(report.states.map(\.atMs) == [10, 50, 300])
        #expect(report.stages.map(\.stage) == [.routeDecided, .gateEvaluated, .turnFinished])
        #expect(report.stages.first?.detail == "local")
        #expect(report.actions.count == 1)
        #expect(report.actions.first?.line == "open \"com.apple.calculator\"")
        #expect(report.actions.first?.outcome == "success")
        #expect(report.actions.first?.durationMs == 40)
        #expect(report.durationMs == 400)
        #expect(report.error == nil)
    }

    @Test func confirmationRequestWinsOverEverythingButIsNeverApproved() async throws {
        let rec = recorder(provider: .scripted)
        let step = ActionStep(id: UUID(), action: .press(try KeyCombo(key: "q", modifiers: [.command])), origin: .planner)
        await rec.record(.confirmationRequested(ConfirmationRequest(id: UUID(), summary: "Fechar o app?", risk: .medium,
                                                                 step: step, expiresAt: start.addingTimeInterval(30))),
                         at: start.addingTimeInterval(0.2))
        await rec.record(.interrupted(.ui), at: start.addingTimeInterval(0.5))
        let report = await rec.finish(succeeded: false, timedOut: false, journal: [
            entry("press cmd+q", .skipped(reason: "confirmation cancelled"), origin: .planner, risk: .medium),
        ], captures: .init(before: "before.png", after: "after.png"), finishedAt: start.addingTimeInterval(0.6))
        #expect(report.outcome == .awaitingConfirmation)
        #expect(report.confirmation?.summary == "Fechar o app?")
        #expect(report.confirmation?.risk == .medium)
        #expect(report.confirmation?.approved == false)
        #expect(report.provider == .scripted)
        #expect(report.actions.first?.outcome == "skipped")
    }

    @Test func gateBlockIsReportedAsBlocked() async {
        let rec = recorder()
        await rec.record(timing(.gateEvaluated, "block", ms: 5))
        let report = await rec.finish(succeeded: false, timedOut: false, journal: [],
                                      captures: .init(), finishedAt: start)
        #expect(report.outcome == .blocked)
    }

    @Test func timeoutIsReportedEvenWithAFailure() async {
        let rec = recorder()
        await rec.record(.failure(.network("offline")), at: start)
        let report = await rec.finish(succeeded: false, timedOut: true, journal: [], captures: .init(), finishedAt: start)
        #expect(report.outcome == .timedOut)
        #expect(report.error != nil)
    }

    @Test func failureEventBecomesErrorOutcome() async {
        let rec = recorder()
        await rec.record(.failure(.providerUnavailable("jev")), at: start)
        let report = await rec.finish(succeeded: false, timedOut: false, journal: [], captures: .init(), finishedAt: start)
        #expect(report.outcome == .error)
        #expect(report.error?.contains("providerUnavailable") == true)
    }

    @Test func unsuccessfulRunWithoutErrorIsFailed() async {
        let report = await recorder().finish(succeeded: false, timedOut: false, journal: [],
                                             captures: .init(), finishedAt: start)
        #expect(report.outcome == .failed)
    }

    @Test func setupErrorIsKeptAndRedacted() async {
        let rec = recorder()
        await rec.recordError("missing permission; Authorization: Bearer sk-ant-abcdefghijklmnopqrstuvwxyz0123")
        let report = await rec.finish(succeeded: false, timedOut: false, journal: [], captures: .init(), finishedAt: start)
        #expect(report.outcome == .error)
        #expect(report.error?.contains("sk-ant-abcdefghijklmnopqrstuvwxyz0123") == false)
    }

    @Test func secretsAndCardNumbersNeverReachTheReport() async throws {
        let secret = "sk-proj-AbCdEfGhIjKlMnOpQrStUvWxYz0123456789"
        let rec = recorder("digita \(secret) e paga com 4111 1111 1111 1111")
        await rec.record(.failure(.http(status: 401, bodyPreview: "api_key=\(secret)")), at: start)
        let step = ActionStep(id: UUID(), action: .typeText(text: secret, into: nil), origin: .planner)
        await rec.record(.stepFinished(step, .failed(reason: "token \(secret)")), at: start)
        await rec.record(.assistantSpeech("sua chave é \(secret)"), at: start)
        let report = await rec.finish(succeeded: false, timedOut: false, journal: [
            entry("type <redacted>", .failed(reason: "Bearer \(secret)"), origin: .planner),
        ], captures: .init(), finishedAt: start)
        let json = String(decoding: try report.encoded(), as: UTF8.self)
        #expect(!json.contains(secret))
        #expect(!json.contains("4111 1111 1111 1111"))
    }

    @Test func encodingIsStableJSONWithSchemaVersion() async throws {
        let report = await recorder().finish(succeeded: true, timedOut: false, journal: [],
                                             captures: .init(before: "before.png", after: nil), finishedAt: start)
        let object = try decode(report)
        #expect(object["schemaVersion"] as? Int == 1)
        #expect(object["outcome"] as? String == "succeeded")
        #expect(object["command"] as? String == "abre a Calculadora")
        #expect((object["captures"] as? [String: Any])?["before"] as? String == "before.png")
        #expect(object["startedAt"] as? String == "2027-01-15T08:00:00Z")
        let again = try JSONDecoder.agentTest.decode(AgentTestReport.self, from: report.encoded())
        #expect(again == report)
    }

    @Test func eventsAfterFinishAreIgnored() async {
        let rec = recorder()
        _ = await rec.finish(succeeded: true, timedOut: false, journal: [], captures: .init(), finishedAt: start)
        await rec.record(.stateChanged(.error), at: start)
        let again = await rec.finish(succeeded: true, timedOut: false, journal: [], captures: .init(), finishedAt: start)
        #expect(again.states.isEmpty)
    }

    @Test func logRedactionMasksCredentials() {
        // Invented for this test, in two pieces so that no secret scanner takes the source for a real key.
        let prefix = "AIza"
        let rest = "SyA-abcdefghijklmnopqrstuvwxyz12345"
        let key = prefix + rest
        let raw = "Authorization: Bearer abcdefghijklmnopqrstuvwxyz012345\nkey=\(key)\nok"
        let clean = AgentTestReport.redactLog(raw)
        #expect(!clean.contains("abcdefghijklmnopqrstuvwxyz012345"))
        #expect(!clean.contains(key))
        #expect(clean.hasSuffix("ok"))
    }

    @Test func paidCallLimitOutcomeAndCountAreEncoded() async throws {
        let rec = recorder()
        let report = await rec.finish(succeeded: false, timedOut: false, journal: [],
                                      captures: .init(), finishedAt: start,
                                      paidCalls: 3, paidCallLimitExceeded: true)
        #expect(report.outcome == .paidCallLimit)
        #expect(report.paidCalls == 3)
        let object = try decode(report)
        #expect(object["outcome"] as? String == "paidCallLimit")
        #expect(object["paidCalls"] as? Int == 3)
    }

    @Test func decodingLegacyReportDefaultsPaidCallsToZero() throws {
        let legacy = """
        {"schemaVersion":1,"command":"oi","provider":"configured","outcome":"succeeded",
         "startedAt":"2027-01-15T08:00:00Z","durationMs":10,"states":[],"stages":[],
         "actions":[],"interruptions":[],"captures":{}}
        """
        let decoded = try JSONDecoder.agentTest.decode(AgentTestReport.self, from: Data(legacy.utf8))
        #expect(decoded.paidCalls == 0)
        #expect(decoded.outcome == .succeeded)
        #expect(decoded.providerConfigSource == nil)
    }

    @Test func providerConfigSourceIsEncodedAndDecoded() async throws {
        let testRec = recorder()
        let testReport = await testRec.finish(succeeded: true, timedOut: false, journal: [],
                                              captures: .init(), finishedAt: start,
                                              paidCalls: 1, providerConfigSource: .testConfig)
        #expect((try decode(testReport))["providerConfigSource"] as? String == "testConfig")

        let userRec = recorder()
        let userReport = await userRec.finish(succeeded: true, timedOut: false, journal: [],
                                              captures: .init(), finishedAt: start,
                                              paidCalls: 0, providerConfigSource: .userConfig)
        #expect((try decode(userReport))["providerConfigSource"] as? String == "userConfig")
    }
}
