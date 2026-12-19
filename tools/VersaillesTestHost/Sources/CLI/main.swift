import Darwin
import Foundation
import TestHostProtocol

enum CLI {
    static func run() -> Int32 {
        let args = Array(CommandLine.arguments.dropFirst())
        guard let command = args.first else {
            printUsage()
            return 2
        }

        switch command {
        case "status":
            let asJSON = args.contains("--json")
            return runStatus(requestType: .status, asJSON: asJSON)

        case "request-permissions":
            let asJSON = args.contains("--json")
            let microphoneOnly = args.contains("--microphone-only")
            let requestType: TestHostRequest.Kind = microphoneOnly ? .requestMicrophonePermission : .requestPermissions
            return runStatus(requestType: requestType, asJSON: asJSON)

        case "run":
            return runJob(args: Array(args.dropFirst()))

        case "-h", "--help", "help":
            printUsage()
            return 0

        default:
            fputs("Unknown command: \(command)\n", stderr)
            printUsage()
            return 2
        }
    }

    private static func runStatus(requestType: TestHostRequest.Kind, asJSON: Bool) -> Int32 {
        let fd: Int32
        do {
            fd = try UnixSocket.connect(to: TestHostPaths.socketURL)
        } catch {
            fputs("Failed to connect to VersaillesTestHost at \(TestHostPaths.socketURL.path): \(error)\n", stderr)
            fputs("Is the LaunchAgent loaded? Check: launchctl print gui/$(id -u)/dev.versailles.testhost\n", stderr)
            return 1
        }
        defer { Darwin.close(fd) }

        let req = TestHostRequest(type: requestType)
        guard UnixSocket.writeJSONLine(req, to: fd) else {
            fputs("Failed to send status request.\n", stderr)
            return 1
        }

        do {
            let line = try UnixSocket.readLine(fd: fd)
            let msg = try JSONDecoder().decode(TestHostMessage.self, from: line)
            if msg.type == .error {
                fputs("Error: \(msg.errorMessage ?? "unknown")\n", stderr)
                return msg.exitCode ?? 1
            }
            guard let status = msg.status else {
                fputs("Unexpected response without status payload.\n", stderr)
                return 1
            }
            if asJSON {
                let encoder = JSONEncoder()
                encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
                if let data = try? encoder.encode(status) {
                    FileHandle.standardOutput.write(data)
                    FileHandle.standardOutput.write(Data([0x0A]))
                }
            } else {
                printStatus(status)
            }
            return 0
        } catch {
            fputs("Failed to read status response: \(error)\n", stderr)
            return 1
        }
    }

    private static func runJob(args: [String]) -> Int32 {
        var timeoutSeconds: Double?
        var cwd: String?
        var idx = 0

        while idx < args.count {
            let arg = args[idx]
            if arg == "--" {
                idx += 1
                break
            } else if arg == "--timeout", idx + 1 < args.count {
                guard let parsed = Double(args[idx + 1]), parsed > 0 else {
                    fputs("Invalid --timeout value: \(args[idx + 1])\n", stderr)
                    return 2
                }
                timeoutSeconds = parsed
                idx += 2
            } else if arg == "--cwd", idx + 1 < args.count {
                cwd = args[idx + 1]
                idx += 2
            } else {
                break
            }
        }

        guard idx < args.count else {
            fputs("Usage: versailles-testhost run [--timeout <seconds>] [--cwd <dir>] -- <command> [args...]\n", stderr)
            return 2
        }

        let commandArgs = Array(args[idx...])
        let executable = commandArgs[0]
        let passArgs = Array(commandArgs.dropFirst())
        let effectiveCWD = cwd ?? FileManager.default.currentDirectoryPath

        let fd: Int32
        do {
            fd = try UnixSocket.connect(to: TestHostPaths.socketURL)
        } catch {
            fputs("Failed to connect to VersaillesTestHost at \(TestHostPaths.socketURL.path): \(error)\n", stderr)
            return 1
        }
        defer { Darwin.close(fd) }

        let req = TestHostRequest(
            type: .run,
            executable: executable,
            arguments: passArgs,
            cwd: effectiveCWD,
            environment: nil,
            timeoutSeconds: timeoutSeconds
        )
        guard UnixSocket.writeJSONLine(req, to: fd) else {
            fputs("Failed to send run request.\n", stderr)
            return 1
        }

        let decoder = JSONDecoder()
        while true {
            let line: Data
            do {
                line = try UnixSocket.readLine(fd: fd, maxBytes: 16 * 1024 * 1024)
            } catch UnixSocketError.closed {
                fputs("Connection closed unexpectedly before exit frame.\n", stderr)
                return 1
            } catch {
                fputs("Read error: \(error)\n", stderr)
                return 1
            }

            let msg: TestHostMessage
            do {
                msg = try decoder.decode(TestHostMessage.self, from: line)
            } catch {
                fputs("Protocol decode error: \(error)\n", stderr)
                return 1
            }

            switch msg.type {
            case .stdout:
                if let b64 = msg.dataBase64, let data = Data(base64Encoded: b64) {
                    FileHandle.standardOutput.write(data)
                }
            case .stderr:
                if let b64 = msg.dataBase64, let data = Data(base64Encoded: b64) {
                    FileHandle.standardError.write(data)
                }
            case .exit:
                if msg.timedOut == true {
                    fputs("versailles-testhost: command timed out.\n", stderr)
                }
                return msg.exitCode ?? 0
            case .error:
                fputs("versailles-testhost: \(msg.errorMessage ?? "unknown error")\n", stderr)
                return msg.exitCode ?? 1
            case .status:
                break
            }
        }
    }

    private static func printStatus(_ s: TestHostStatus) {
        print("VersaillesTestHost \(s.version)")
        print("  Bundle ID:                      \(s.bundleIdentifier)")
        print("  PID / UID:                      \(s.pid) / \(s.uid)")
        print("  launchctl manager:              \(s.launchctlManagerName)")
        print("  CGSession onConsole/loginDone:  \(fmtBool(s.guiSessionOnConsole)) / \(fmtBool(s.guiSessionLoginDone))")
        print("  AXIsProcessTrusted():           \(s.axIsProcessTrusted)")
        print("  CGPreflightScreenCaptureAccess: \(s.screenCaptureAccess)")
        print("  CGPreflightListenEventAccess:   \(s.listenEventAccess)")
        print("  CGPreflightPostEventAccess:     \(s.postEventAccess)")
        print("  Microphone (AVCaptureDevice):   \(s.microphoneAuthorizationStatus)")
        print("  CGEventTap (.cgSession,listen): \(s.sessionListenOnlyTapCreated)")
        print("  Jobs (active / queued):         \(s.activeJobCount) / \(s.queuedJobCount)")
        print("  Repo root allowlist:            \(s.repoRootPath)")
        print("  Extra allowlist file:           \(s.allowlistFilePath)")
        print("  Timestamp:                      \(s.timestampISO8601)")
    }

    private static func fmtBool(_ value: Bool?) -> String {
        guard let value else { return "nil" }
        return value ? "true" : "false"
    }

    private static func printUsage() {
        fputs(
            """
            Usage:
              versailles-testhost status [--json]
              versailles-testhost request-permissions [--microphone-only] [--json]
              versailles-testhost run [--timeout <seconds>] [--cwd <dir>] -- <command> [args...]

            """,
            stderr
        )
    }
}

Foundation.exit(CLI.run())
