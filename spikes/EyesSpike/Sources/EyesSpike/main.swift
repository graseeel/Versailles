import Foundation

/// Command-line options for the eyes spike.
struct CommandOptions: Sendable {
    enum Command: String, Sendable {
        case probe
        case ax
        case capture
        case synthetic
        case all
    }

    let command: Command
    let outputDirectory: URL
    let jpegQuality: Double
    let streamDurationSeconds: Double
    let writeReport: Bool

    static func parse(_ arguments: [String]) throws -> CommandOptions {
        var command: Command = .all
        var outputDirectory = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("versailles-data/eyes-spike", isDirectory: true)
        var jpegQuality = 0.80
        var streamDurationSeconds = 4.0
        var writeReport = true

        var index = 1
        if arguments.count > 1, let parsed = Command(rawValue: arguments[1]) {
            command = parsed
            index = 2
        }

        while index < arguments.count {
            let argument = arguments[index]
            switch argument {
            case "--output-dir":
                index += 1
                guard index < arguments.count else { throw UsageError.missingValue(argument) }
                outputDirectory = URL(fileURLWithPath: (arguments[index] as NSString).expandingTildeInPath, isDirectory: true)
            case "--jpeg-quality":
                index += 1
                guard index < arguments.count, let value = Double(arguments[index]), value > 0, value <= 1 else {
                    throw UsageError.invalidValue(argument)
                }
                jpegQuality = value
            case "--stream-duration":
                index += 1
                guard index < arguments.count, let value = Double(arguments[index]), value >= 1, value <= 30 else {
                    throw UsageError.invalidValue(argument)
                }
                streamDurationSeconds = value
            case "--no-write":
                writeReport = false
            case "--help", "-h":
                throw UsageError.help
            default:
                throw UsageError.unknownArgument(argument)
            }
            index += 1
        }

        return CommandOptions(
            command: command,
            outputDirectory: outputDirectory,
            jpegQuality: jpegQuality,
            streamDurationSeconds: streamDurationSeconds,
            writeReport: writeReport
        )
    }
}

enum UsageError: Error, CustomStringConvertible {
    case missingValue(String)
    case invalidValue(String)
    case unknownArgument(String)
    case help

    var description: String {
        switch self {
        case .missingValue(let argument): return "Missing value for \(argument)."
        case .invalidValue(let argument): return "Invalid value for \(argument)."
        case .unknownArgument(let argument): return "Unknown argument: \(argument)."
        case .help:
            return """
            Usage: eyes-spike [probe|ax|capture|synthetic|all] [--output-dir PATH] [--jpeg-quality 0.8] [--stream-duration 4] [--no-write]

            Defaults to `all`. Metrics JSON is written to ~/versailles-data/eyes-spike unless --no-write is passed.
            The spike never clicks, types, prompts for TCC, modifies TCC, or persists screenshots/pixels.
            """
        }
    }
}

@main
struct EyesSpikeMain {
    static func main() async {
        do {
            let options = try CommandOptions.parse(CommandLine.arguments)
            let report = try await run(options: options)
            let json = try ReportWriter.encodePretty(report)
            if let text = String(data: json, encoding: .utf8) {
                print(text)
            }
            if options.writeReport {
                let paths = try ReportWriter.write(report, directory: options.outputDirectory, basename: "eyes-spike")
                FileHandle.standardError.write(Data("metrics written to \(paths.timestamped.path) and \(paths.latest.path)\n".utf8))
            }
        } catch UsageError.help {
            print(UsageError.help.description)
        } catch {
            FileHandle.standardError.write(Data("eyes-spike failed: \(error)\n".utf8))
            Foundation.exit(1)
        }
    }

    private static func run(options: CommandOptions) async throws -> EyesSpikeReport {
        let probe = await PermissionProbe.run()
        var skipped: [String] = []
        var notes: [String] = []
        var accessibility: AccessibilityBenchmarkReport?
        var capture: CaptureBenchmarkReport?
        var synthetic: SyntheticBenchmarkReport?

        switch options.command {
        case .probe:
            skipped.append("Benchmarks not requested (command=probe).")
        case .ax:
            if probe.axIsProcessTrusted {
                accessibility = await AccessibilityBenchmark.run()
            } else {
                skipped.append("AX benchmark skipped: AXIsProcessTrusted() is false.")
            }
        case .synthetic:
            synthetic = SyntheticBenchmark.run(jpegQuality: options.jpegQuality)
            if synthetic == nil {
                skipped.append("Synthetic benchmark failed before producing a report.")
            }
        case .capture:
            if probe.cgPreflightScreenCaptureAccess && probe.shareableContent.success {
                capture = try? await CaptureBenchmark.run(
                    jpegQuality: options.jpegQuality,
                    streamDurationSeconds: options.streamDurationSeconds
                )
                if capture == nil {
                    skipped.append("Capture benchmark failed before producing a report.")
                }
            } else {
                skipped.append("Capture benchmark skipped: screen capture preflight or SCShareableContent failed.")
            }
        case .all:
            if probe.axIsProcessTrusted {
                accessibility = await AccessibilityBenchmark.run()
            } else {
                skipped.append("AX benchmark skipped: AXIsProcessTrusted() is false.")
            }
            if probe.cgPreflightScreenCaptureAccess && probe.shareableContent.success {
                capture = try? await CaptureBenchmark.run(
                    jpegQuality: options.jpegQuality,
                    streamDurationSeconds: options.streamDurationSeconds
                )
                if capture == nil {
                    skipped.append("Capture benchmark failed before producing a report.")
                }
            } else {
                skipped.append("Capture benchmark skipped: screen capture preflight or SCShareableContent failed.")
            }
            synthetic = SyntheticBenchmark.run(jpegQuality: options.jpegQuality)
            if synthetic == nil {
                skipped.append("Synthetic benchmark failed before producing a report.")
            }
        }

        if !probe.axIsProcessTrusted || !probe.cgPreflightScreenCaptureAccess {
            notes.append("No permission prompt was requested. See docs/pesquisa/olhos-ax-captura.md for how to grant access.")
        }

        return EyesSpikeReport(
            generatedAtISO8601: Timestamp.iso8601(),
            command: options.command.rawValue,
            outputDirectory: options.outputDirectory.path,
            probe: probe,
            accessibility: accessibility,
            capture: capture,
            synthetic: synthetic,
            skipped: skipped,
            notes: notes
        )
    }
}
