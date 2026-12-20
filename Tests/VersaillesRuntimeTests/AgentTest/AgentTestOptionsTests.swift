import Foundation
import Testing
import VersaillesRuntime

@Suite("AgentTestOptions")
struct AgentTestOptionsTests {
    private let env = ["VERSAILLES_AGENT_TEST": "1"]
    private let args = ["/Applications/Versailles.app/Contents/MacOS/VersaillesApp",
                        "--agent-test-command", "abre a Calculadora",
                        "--agent-test-report", "/tmp/report"]

    @Test func enabledOnlyWithEnvironmentAndBothArguments() throws {
        guard case let .enabled(options) = AgentTestOptions.parse(arguments: args, environment: env) else {
            Issue.record("expected enabled"); return
        }
        #expect(options.command == "abre a Calculadora")
        #expect(options.reportDirectory.path == "/tmp/report")
        #expect(options.providerScript == nil)
        #expect(options.timeout == AgentTestOptions.defaultTimeout)
    }

    @Test func missingEnvironmentLeavesTheAppUnchanged() {
        #expect(AgentTestOptions.parse(arguments: args, environment: [:]) == .disabled)
        #expect(AgentTestOptions.parse(arguments: args, environment: ["VERSAILLES_AGENT_TEST": "0"]) == .disabled)
        #expect(AgentTestOptions.parse(arguments: args, environment: ["VERSAILLES_AGENT_TEST": "true"]) == .disabled)
    }

    @Test func missingEitherArgumentLeavesTheAppUnchanged() {
        let commandOnly = Array(args.prefix(3))
        let reportOnly = [args[0], args[3], args[4]]
        #expect(AgentTestOptions.parse(arguments: commandOnly, environment: env) == .disabled)
        #expect(AgentTestOptions.parse(arguments: reportOnly, environment: env) == .disabled)
        #expect(AgentTestOptions.parse(arguments: [args[0]], environment: env) == .disabled)
    }

    @Test func flagWithoutValueIsInvalid() {
        let dangling = [args[0], "--agent-test-report", "/tmp/r", "--agent-test-command"]
        guard case .invalid = AgentTestOptions.parse(arguments: dangling, environment: env) else {
            Issue.record("expected invalid"); return
        }
    }

    @Test func emptyOrBlankCommandIsInvalid() {
        var blank = args
        blank[2] = "   "
        guard case .invalid = AgentTestOptions.parse(arguments: blank, environment: env) else {
            Issue.record("expected invalid"); return
        }
    }

    @Test func relativeReportPathIsInvalid() {
        var relative = args
        relative[4] = "report"
        guard case .invalid = AgentTestOptions.parse(arguments: relative, environment: env) else {
            Issue.record("expected invalid"); return
        }
    }

    @Test func repeatedFlagIsInvalid() {
        let repeated = args + ["--agent-test-command", "outra coisa"]
        guard case .invalid = AgentTestOptions.parse(arguments: repeated, environment: env) else {
            Issue.record("expected invalid"); return
        }
    }

    @Test func providerScriptAndTimeoutComeFromTheEnvironment() {
        var environment = env
        environment["VERSAILLES_AGENT_TEST_PROVIDER"] = "/tmp/script.json"
        environment["VERSAILLES_AGENT_TEST_TIMEOUT"] = "12"
        guard case let .enabled(options) = AgentTestOptions.parse(arguments: args, environment: environment) else {
            Issue.record("expected enabled"); return
        }
        #expect(options.providerScript?.path == "/tmp/script.json")
        #expect(options.timeout == .seconds(12))
    }

    @Test func relativeProviderPathIsInvalid() {
        var environment = env
        environment["VERSAILLES_AGENT_TEST_PROVIDER"] = "script.json"
        guard case .invalid = AgentTestOptions.parse(arguments: args, environment: environment) else {
            Issue.record("expected invalid"); return
        }
    }

    @Test func timeoutOutsideTheCeilingIsInvalid() {
        for value in ["0", "-3", "abc", "601"] {
            var environment = env
            environment["VERSAILLES_AGENT_TEST_TIMEOUT"] = value
            guard case .invalid = AgentTestOptions.parse(arguments: args, environment: environment) else {
                Issue.record("expected invalid for \(value)"); continue
            }
        }
    }

    @Test func emptyProviderVariableMeansConfiguredProviders() {
        var environment = env
        environment["VERSAILLES_AGENT_TEST_PROVIDER"] = ""
        guard case let .enabled(options) = AgentTestOptions.parse(arguments: args, environment: environment) else {
            Issue.record("expected enabled"); return
        }
        #expect(options.providerScript == nil)
    }

    @Test func launchServicesArgumentsAreIgnored() {
        let withPSN = [args[0], "-psn_0_12345"] + args.dropFirst()
        guard case .enabled = AgentTestOptions.parse(arguments: withPSN, environment: env) else {
            Issue.record("expected enabled"); return
        }
    }

    // MARK: - R4: path validation (.., symlinks, system ancestors)

    @Test func reportPathWithParentTraversalIsInvalid() {
        for bad in ["/tmp/report/../escaped", "/tmp/..", "/..", "/tmp/a/b/../../c"] {
            var badArgs = args
            badArgs[4] = bad
            guard case .invalid = AgentTestOptions.parse(arguments: badArgs, environment: env) else {
                Issue.record("expected invalid for \(bad)"); continue
            }
        }
    }

    @Test func rootReportPathIsInvalid() {
        var rootArgs = args
        rootArgs[4] = "/"
        guard case .invalid = AgentTestOptions.parse(arguments: rootArgs, environment: env) else {
            Issue.record("expected invalid for /"); return
        }
    }

    @Test func validateReportDestinationAllowsSystemAncestorSymlinks() throws {
        let id = UUID().uuidString
        // On macOS /tmp -> /private/tmp and /var -> /private/var are standard system symlinks.
        let tmpReport = "/tmp/versailles-r4-test-\(id)"
        let tmpURL = try AgentTestOptions.validateReportDestination(tmpReport)
        #expect(tmpURL.lastPathComponent == "versailles-r4-test-\(id)")

        let varBase = FileManager.default.temporaryDirectory.path
        let varReport = "\(varBase)/versailles-r4-var-\(id)"
        let varURL = try AgentTestOptions.validateReportDestination(varReport)
        #expect(varURL.lastPathComponent == "versailles-r4-var-\(id)")
    }

    @Test func validateReportDestinationAllowsTrailingSlashOnRegularDirectory() throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("versailles-r4-dir-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: base) }
        let validated = try AgentTestOptions.validateReportDestination(base.path + "/")
        #expect(validated.lastPathComponent == base.lastPathComponent)
    }

    @Test func validateReportDestinationRejectsSymlinkAndDanglingSymlinkAndFile() throws {
        let fm = FileManager.default
        let base = fm.temporaryDirectory.appendingPathComponent("versailles-r4-sym-\(UUID().uuidString)")
        try fm.createDirectory(at: base, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: base) }

        let targetDir = base.appendingPathComponent("real-dir")
        try fm.createDirectory(at: targetDir, withIntermediateDirectories: true)
        let dirLink = base.appendingPathComponent("dir-link")
        try fm.createSymbolicLink(at: dirLink, withDestinationURL: targetDir)

        #expect(throws: (any Error).self) {
            try AgentTestOptions.validateReportDestination(dirLink.path)
        }
        // Trailing slash must NOT hide that the final component is a symlink.
        #expect(throws: (any Error).self) {
            try AgentTestOptions.validateReportDestination(dirLink.path + "/")
        }

        let danglingLink = base.appendingPathComponent("dangling-link")
        try fm.createSymbolicLink(atPath: danglingLink.path, withDestinationPath: base.appendingPathComponent("missing").path)
        #expect(throws: (any Error).self) {
            try AgentTestOptions.validateReportDestination(danglingLink.path)
        }

        let regularFile = base.appendingPathComponent("file.txt")
        try Data("x".utf8).write(to: regularFile)
        #expect(throws: (any Error).self) {
            try AgentTestOptions.validateReportDestination(regularFile.path)
        }

        // Parent traversal must also be rejected by validateReportDestination directly.
        #expect(throws: (any Error).self) {
            try AgentTestOptions.validateReportDestination(base.path + "/../escape")
        }
    }

    // MARK: - Part 2: --agent-test-keys

    @Test func keysFlagAloneDoesNothing() {
        #expect(AgentTestOptions.parse(arguments: [args[0], "--agent-test-keys"], environment: [:]) == .disabled)
        #expect(AgentTestOptions.parse(arguments: [args[0], "--agent-test-keys"], environment: env) == .disabled)
        #expect(AgentTestOptions.parse(arguments: args + ["--agent-test-keys"], environment: [:]) == .disabled)
    }

    @Test func keysFlagEnablesLoadKeysOnlyWithTestMode() {
        guard case let .enabled(options) = AgentTestOptions.parse(arguments: args + ["--agent-test-keys"],
                                                                  environment: env) else {
            Issue.record("expected enabled"); return
        }
        #expect(options.loadKeys == true)

        guard case .invalid = AgentTestOptions.parse(arguments: args + ["--agent-test-keys", "--agent-test-keys"],
                                                     environment: env) else {
            Issue.record("expected invalid for repeated --agent-test-keys"); return
        }
    }
}
