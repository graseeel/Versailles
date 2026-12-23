import Foundation
import Observation
import VersaillesRuntime

@MainActor @Observable
public final class FailureReportingModel {
    public static let shared = FailureReportingModel(
        directory: URL.homeDirectory.appending(path: "Library/Logs/Versailles"),
        defaults: .standard,
        version: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "dev"
    )

    private static let key = "storeFailureLogs"
    private let defaults: UserDefaults
    let store: FailureLogStore
    let environment: FailureReportEnvironment
    /// How the listening is now, read when a report opens. Nil until the app starts it.
    @ObservationIgnored public var voice: (@MainActor () async -> FailureReportVoice?)?
    private(set) var enabled: Bool
    private(set) var busy = false
    private(set) var failed = false
    private(set) var revision = 0

    init(directory: URL, defaults: UserDefaults, version: String) {
        self.defaults = defaults
        let optedIn = defaults.bool(forKey: Self.key)
        enabled = optedIn
        store = FailureLogStore(directoryURL: directory, appVersion: version, isEnabled: optedIn)
        environment = .current(appVersion: version, macModel: MacHardwareProfileProvider.sysctlString("hw.model"))
    }

    func update(enabled value: Bool? = nil) async {
        guard !busy else { return }
        busy = true
        failed = false
        defer { busy = false }
        do {
            if let value {
                try await store.setEnabled(value)
                defaults.set(value, forKey: Self.key)
                enabled = value
            } else {
                try await store.removeAllFiles()
            }
            revision += 1
        } catch {
            failed = true
        }
    }

    func recordSettingsFailure(code: String) async {
        guard enabled else { return }
        try? await store.record(area: .configuration, code: code, message: "Settings operation failed")
        revision += 1
    }
}

struct FailureDraft {
    let environment: FailureReportEnvironment
    let date = Date()
    var comment = ""
    var includeLog = false
    var snapshot: FailureReportPackage?
    var voice: FailureReportVoice?

    func prepare() throws -> PreparedFailureReport {
        let log = includeLog ? snapshot : nil
        return try PreparedFailureReport(package: FailureReportPackage(
            createdAt: date, environment: environment, errors: log?.errors ?? [],
            comment: comment.isEmpty ? nil : comment, logAttachment: log?.logAttachment, voice: voice
        ))
    }

    static func sender(endpoint: URL?) -> HTTPFailureReportSender? {
        guard let endpoint, endpoint.scheme?.lowercased() == "https" else { return nil }
        return try? HTTPFailureReportSender(endpoint: endpoint)
    }
}
