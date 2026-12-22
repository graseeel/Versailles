import ApplicationServices
import CoreGraphics
import Foundation
import ScreenCaptureKit

/// Probes AX and Screen Recording state without prompting, bypassing, or modifying TCC.
enum PermissionProbe {
    static func run() async -> PermissionProbeReport {
        let axTrusted = AXIsProcessTrusted()
        let screenPreflight = CGPreflightScreenCaptureAccess()
        let shareable = await probeShareableContent()

        let sessionDictionary = CGSessionCopyCurrentDictionary() as? [String: Any]
        let onConsole = sessionDictionary?["kCGSSessionOnConsoleKey"] as? Bool
        let loginDone = sessionDictionary?["kCGSessionLoginDoneKey"] as? Bool
        let managerName = ProcessInspection.output("/bin/launchctl", arguments: ["managername"]) ?? "unknown"
        let parentChain = ProcessInspection.parentChain(startingAt: getpid())

        let rawExecutablePath = CommandLine.arguments.first ?? "eyes-spike"
        let executablePath: String
        if rawExecutablePath.hasPrefix("/") {
            executablePath = rawExecutablePath
        } else {
            executablePath = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
                .appendingPathComponent(rawExecutablePath).path
        }
        let signing = ProcessInspection.codeSigningIdentity(for: executablePath)
        try? await Task.sleep(nanoseconds: 400_000_000)
        let relevantRows = ProcessInspection.relevantTCCRows()

        var notes: [String] = []
        if managerName == "Background" {
            notes.append("launchctl managername is Background: this process is outside the user's Aqua GUI bootstrap session.")
        }
        if ProcessInfo.processInfo.environment["SSH_CONNECTION"] != nil {
            notes.append("SSH_CONNECTION is present in the inherited environment; the Elyra relay was originally launched through SSH.")
        }
        if !axTrusted {
            notes.append("AXIsProcessTrusted() is false; AX benchmarks must be skipped rather than prompted around TCC.")
        }
        if !screenPreflight {
            notes.append("CGPreflightScreenCaptureAccess() is false; capture benchmarks must be skipped rather than prompted around TCC.")
        }
        if relevantRows.isEmpty {
            notes.append("No existing TCC rows matching devin/node/sshd/Elyra/eyes-spike were visible in the read-only system database query.")
        }

        let osVersion = ProcessInfo.processInfo.operatingSystemVersion
        let versionString = "\(osVersion.majorVersion).\(osVersion.minorVersion).\(osVersion.patchVersion)"
        let architecture: String = {
            #if arch(arm64)
            return "arm64"
            #elseif arch(x86_64)
            return "x86_64"
            #else
            return "unknown"
            #endif
        }()

        return PermissionProbeReport(
            timestampISO8601: Timestamp.iso8601(),
            hostName: ProcessInfo.processInfo.hostName,
            macOSVersion: versionString,
            architecture: architecture,
            executablePath: executablePath,
            executableTeamIdentifier: signing.teamIdentifier,
            executableSigningIdentifier: signing.identifier,
            pid: getpid(),
            launchctlManagerName: managerName,
            guiSessionOnConsole: onConsole,
            guiSessionLoginDone: loginDone,
            sshConnectionPresent: ProcessInfo.processInfo.environment["SSH_CONNECTION"] != nil,
            sshTTY: ProcessInfo.processInfo.environment["SSH_TTY"],
            termProgram: ProcessInfo.processInfo.environment["TERM_PROGRAM"],
            cfBundleIdentifier: ProcessInfo.processInfo.environment["__CFBundleIdentifier"],
            axIsProcessTrusted: axTrusted,
            cgPreflightScreenCaptureAccess: screenPreflight,
            shareableContent: shareable,
            parentChain: parentChain,
            relevantTCCRows: relevantRows,
            responsibilityAssessment: assessResponsibility(
                executablePath: executablePath,
                signingIdentifier: signing.identifier,
                teamIdentifier: signing.teamIdentifier,
                parentChain: parentChain,
                tccRows: relevantRows
            ),
            notes: notes
        )
    }

    private static func probeShareableContent() async -> ShareableContentProbe {
        let start = MonotonicClock.nowNanos()
        do {
            let content = try await SCShareableContent.current
            let end = MonotonicClock.nowNanos()
            return ShareableContentProbe(
                success: true,
                latencyMs: MonotonicClock.elapsedMillis(from: start, to: end),
                displayCount: content.displays.count,
                windowCount: content.windows.count,
                applicationCount: content.applications.count,
                errorDomain: nil,
                errorCode: nil,
                errorDescription: nil,
                errorDebugDescription: nil,
                errorFailureReason: nil
            )
        } catch {
            let end = MonotonicClock.nowNanos()
            let nsError = error as NSError
            return ShareableContentProbe(
                success: false,
                latencyMs: MonotonicClock.elapsedMillis(from: start, to: end),
                displayCount: nil,
                windowCount: nil,
                applicationCount: nil,
                errorDomain: nsError.domain,
                errorCode: nsError.code,
                errorDescription: nsError.localizedDescription,
                errorDebugDescription: nsError.userInfo[NSDebugDescriptionErrorKey] as? String,
                errorFailureReason: nsError.userInfo[NSLocalizedFailureReasonErrorKey] as? String
            )
        }
    }

    private static func assessResponsibility(
        executablePath: String,
        signingIdentifier: String?,
        teamIdentifier: String?,
        parentChain: [ProcessChainEntry],
        tccRows: [TCCRow]
    ) -> [String] {
        var result: [String] = []
        let bundleLikeAncestor = parentChain.first { entry in
            entry.command.contains(".app/") || entry.command.contains("/Applications/")
        }

        if let row = tccRows.first(where: { $0.client == "/usr/libexec/sshd-keygen-wrapper" }) {
            result.append("A visible TCC row names '/usr/libexec/sshd-keygen-wrapper' (client_type \(row.clientType), auth_value \(row.authValue)). That is direct local evidence that the SSH server wrapper is the TCC responsible subject for this remote chain.")
        } else if ProcessInfo.processInfo.environment["SSH_CONNECTION"] != nil {
            result.append("SSH_CONNECTION is present. For commands launched through sshd, macOS commonly keeps '/usr/libexec/sshd-keygen-wrapper' as the responsible TCC subject even when a detached relay hides sshd from the live parent chain.")
        } else if let row = tccRows.first {
            result.append("A visible matching TCC row names client '\(row.client)' (client_type \(row.clientType)); this is the strongest local evidence of TCC attribution.")
        } else if let bundleLikeAncestor {
            result.append("The nearest bundle-like ancestor in the process chain is '\(bundleLikeAncestor.command)'; macOS often attributes TCC consent to that responsible app.")
        } else {
            result.append("No .app ancestor appears in the live parent chain; for an unbundled command-line executable, macOS may attribute TCC consent to the executable itself or to an SSH/terminal responsible process.")
        }

        result.append("The eyes-spike executable path is '\(executablePath)'. codesign identifier: '\(signingIdentifier ?? "unknown")', team identifier: '\(teamIdentifier ?? "unknown")'. It is the accessing leaf process, but not necessarily the TCC responsible subject.")
        if teamIdentifier == nil || teamIdentifier == "not signed" || teamIdentifier == "not set" || teamIdentifier == "-" {
            result.append("A SwiftPM debug binary is ad-hoc signed, so a TCC grant to the leaf binary would be brittle across rebuilds; a stable signed app bundle is safer for the production app.")
        }
        if parentChain.contains(where: { $0.command.contains("relay.js") }) {
            result.append("The live chain contains a remote node relay (relay.js), not the local app bundle it belongs to. Granting permissions to that local app is therefore unlikely to cover this remote process.")
        }
        if parentChain.contains(where: { $0.command.contains("devin") }) {
            result.append("The live chain contains the Devin CLI executable, but Devin is still an intermediate leaf in the remote chain; the responsible subject is determined by macOS audit-token attribution, not by the visible parent list alone.")
        }
        return result
    }
}
