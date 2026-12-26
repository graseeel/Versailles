import CLinux
import CWinNative
import Foundation
import Glibc
import VersaillesCore
import VersaillesPlatform

/// The keyring of the desktop (Secret Service): locked with the person's password, and open while they are in.
public struct LinuxSecretStore: SecretStore {
    private let service: String

    public init(service: String = "dev.versailles.secrets") { self.service = service }

    private func name(_ ref: SecretRef) -> String { "\(service)/\(ref.name)" }

    /// The keyring may ask the person for its password, so nobody else waits behind it.
    private func ask<Answer: Sendable>(_ operation: String, _ body: @escaping @Sendable (inout UnsafeMutablePointer<GError>?) -> Answer) async throws -> Answer {
        try await withCheckedThrowingContinuation { done in
            DispatchQueue.global(qos: .userInitiated).async {
                var error: UnsafeMutablePointer<GError>?
                let answer = body(&error)
                guard let error else { return done.resume(returning: answer) }
                let (refusal, code) = (versailles_secret_refusal(error), error.pointee.code)
                g_error_free(error)
                done.resume(throwing: Self.problem(operation, refusal: refusal, code: code))
            }
        }
    }

    /// `SecretAccessProblem` knows a refusal by the numbers of the other systems. The library has small ones of its own, which would say
    /// "something else" of a keyring that is only closed.
    static func problem(_ operation: String, refusal: Int32, code: Int32) -> VersaillesError {
        .system(operation: "credential.\(operation)", code: refusal == 1 ? 1312 : refusal == 2 ? 1223 : code)
    }

    public func secret(for ref: SecretRef) async throws -> Secret? {
        let name = name(ref)
        return try await ask("read") { error in
            guard let text = versailles_secret_read(name, &error) else { return nil }
            defer { secret_password_free(text) }
            return Secret(String(cString: text))
        }
    }

    public func setSecret(_ secret: Secret, for ref: SecretRef) async throws {
        let name = name(ref)
        let isWritten = try await ask("write") { error in versailles_secret_write(name, "Versailles", secret.reveal(), &error) }
        // The person who closes the question of the keyring gives no error, and at times the answer of who said yes.
        guard isWritten != 0, try await self.secret(for: ref) == secret else { throw Self.problem("write", refusal: 2, code: 0) }
    }

    public func removeSecret(for ref: SecretRef) async throws {
        let name = name(ref)
        _ = try await ask("remove") { error in versailles_secret_remove(name, &error) }
    }
}

/// The only thing the person allows here is the extension, which comes with the app and is on after the next login.
public struct LinuxPermissionsProvider: PermissionsProvider {
    public init() {}

    public func status(_ permission: Permission) async -> PermissionStatus {
        switch permission {
        case .accessibility, .screenRecording, .inputMonitoring: await GnomeShell().answers() ? .granted : .denied
        case .speechRecognition: .granted
        case .microphone: versailles_win_has_microphone() != 0 ? .granted : .unknown
        }
    }

    public func request(_ permission: Permission) async -> PermissionStatus { await status(permission) }

    private struct Program: Encodable, Sendable { var app: String }

    public func openSystemSettings(for permission: Permission) async {
        _ = try? await GnomeShell().call("Open", Program(app: permission == .microphone ? "gnome-sound-panel.desktop" : "org.gnome.Settings.desktop"))
    }
}

public struct LinuxHardwareProfileProvider: HardwareProfileProvider {
    public init() {}

    public func current() async -> HardwareInfo {
        Self.read(cpu: try? String(contentsOfFile: "/proc/cpuinfo", encoding: .utf8), release: try? String(contentsOfFile: "/etc/os-release", encoding: .utf8))
    }

    static func read(cpu: String?, release: String?) -> HardwareInfo {
        func value(_ key: String, _ text: String?, _ separator: Character) -> String? {
            text?.split(separator: "\n").first { $0.hasPrefix(key) }?.split(separator: separator, maxSplits: 1).last
                .map { $0.trimmingCharacters(in: CharacterSet(charactersIn: " \t\"")) }
        }
        let version = (value("VERSION_ID", release, "=") ?? "").split(separator: ".").map { Int($0) ?? 0 }
        var machine = utsname()
        uname(&machine)
        let architecture = withUnsafeBytes(of: machine.machine) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
        return HardwareInfo(
            chip: value("model name", cpu, ":") ?? architecture, architecture: architecture,
            physicalMemoryBytes: ProcessInfo.processInfo.physicalMemory, performanceCores: ProcessInfo.processInfo.processorCount,
            efficiencyCores: nil, hasNeuralEngine: false, osName: value("NAME", release, "=") ?? "Linux",
            osVersion: OSVersion(major: version.first ?? 0, minor: version.dropFirst().first ?? 0, patch: 0))
    }
}
