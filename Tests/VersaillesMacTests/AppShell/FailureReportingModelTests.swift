import Foundation
import Testing
import VersaillesRuntime
@testable import VersaillesMac

@MainActor
struct FailureReportingModelTests {
    @Test func consentAndPreview() async throws {
        let id = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: id))
        let directory = FileManager.default.temporaryDirectory.appending(path: id)
        defer {
            defaults.removePersistentDomain(forName: id)
            try? FileManager.default.removeItem(at: directory)
        }
        func makeModel() -> FailureReportingModel {
            FailureReportingModel(directory: directory, defaults: defaults, version: "1")
        }
        let model = makeModel()
        #expect(!model.enabled)
        await model.recordSettingsFailure(code: "settings.load")
        #expect(!FileManager.default.fileExists(atPath: directory.path))
        await model.update(enabled: true)
        #expect(makeModel().enabled)
        await model.recordSettingsFailure(code: "settings.save")
        var draft = FailureDraft(environment: model.environment)
        draft.comment = "Test demo@example.com"
        draft.snapshot = try await FailureReportBuilder(store: model.store, environment: model.environment).makePackage()
        let clean = try draft.prepare()
        #expect(!clean.preview().contains("demo@example.com"))
        #expect(clean.package.errors.isEmpty)
        #expect(clean.package.logAttachment == nil)
        draft.includeLog = true
        let attached = try draft.prepare()
        #expect(attached.package.errors.count == 1)
        #expect(attached.package.logAttachment != nil)
        #expect(Data(attached.preview().utf8) == attached.body)
        await model.update()
        #expect(model.enabled)
        #expect(await model.store.existingLogFileURLs().isEmpty)
        await model.recordSettingsFailure(code: "settings.load")
        await model.update(enabled: false)
        #expect(!makeModel().enabled)
        #expect(await model.store.existingLogFileURLs().isEmpty)
    }

    @Test func onlyConfiguredHTTPSAllowsSending() {
        #expect(FailureDraft.sender(endpoint: nil) == nil)
        #expect(FailureDraft.sender(endpoint: URL(string: "http://example.com")) == nil)
        #expect(FailureDraft.sender(endpoint: URL(string: "https://example.com/report")) != nil)
        #expect(FailureCopy(portuguese: true).error != FailureCopy(portuguese: false).error)
    }
}
