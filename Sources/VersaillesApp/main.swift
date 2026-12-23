import AppKit
import VersaillesMac
import VersaillesRuntime

// SwiftPM launches a bare executable. Embed the launch metadata directly in Mach-O.
// The loader reads these bytes on every supported macOS; Swift never accesses the array.
#if compiler(>=6.4)
@available(macOS 26, *)
@used @section("__TEXT,__info_plist")
private let launchMetadata: InlineArray<455, UInt8> = [
    // <plist version="1.0"><dict>
    60, 112, 108, 105, 115, 116, 32, 118, 101, 114, 115, 105, 111, 110, 61, 34, 49, 46, 48, 34, 62, 60,
    100, 105, 99, 116, 62,
    // <key>LSUIElement</key><true/>
    60, 107, 101, 121, 62, 76, 83, 85, 73, 69, 108, 101, 109, 101, 110, 116, 60, 47, 107, 101, 121, 62,
    60, 116, 114, 117, 101, 47, 62,
    // <key>NSMicrophoneUsageDescription</key>
    60, 107, 101, 121, 62, 78, 83, 77, 105, 99, 114, 111, 112, 104, 111, 110, 101, 85, 115, 97, 103, 101,
    68, 101, 115, 99, 114, 105, 112, 116, 105, 111, 110, 60, 47, 107, 101, 121, 62,
    // <string>Ouvir seus comandos quando você ativa a escuta.</string>
    60, 115, 116, 114, 105, 110, 103, 62, 79, 117, 118, 105, 114, 32, 115, 101, 117, 115, 32, 99, 111, 109,
    97, 110, 100, 111, 115, 32, 113, 117, 97, 110, 100, 111, 32, 118, 111, 99, 195, 170, 32, 97, 116, 105,
    118, 97, 32, 97, 32, 101, 115, 99, 117, 116, 97, 46, 60, 47, 115, 116, 114, 105, 110, 103, 62,
    // <key>NSSpeechRecognitionUsageDescription</key>
    60, 107, 101, 121, 62, 78, 83, 83, 112, 101, 101, 99, 104, 82, 101, 99, 111, 103, 110, 105, 116, 105,
    111, 110, 85, 115, 97, 103, 101, 68, 101, 115, 99, 114, 105, 112, 116, 105, 111, 110, 60, 47, 107, 101,
    121, 62,
    // <string>Transcrever comandos de voz para o Versailles.</string>
    60, 115, 116, 114, 105, 110, 103, 62, 84, 114, 97, 110, 115, 99, 114, 101, 118, 101, 114, 32, 99, 111,
    109, 97, 110, 100, 111, 115, 32, 100, 101, 32, 118, 111, 122, 32, 112, 97, 114, 97, 32, 111, 32, 86,
    101, 114, 115, 97, 105, 108, 108, 101, 115, 46, 60, 47, 115, 116, 114, 105, 110, 103, 62,
    // <key>NSAudioCaptureUsageDescription</key>
    60, 107, 101, 121, 62, 78, 83, 65, 117, 100, 105, 111, 67, 97, 112, 116, 117, 114, 101, 85, 115, 97,
    103, 101, 68, 101, 115, 99, 114, 105, 112, 116, 105, 111, 110, 60, 47, 107, 101, 121, 62,
    // <string>O Versailles usa o som que o Mac está tocando só para separar a sua voz da música. Nada é gravado em arquivo.</string>
    60, 115, 116, 114, 105, 110, 103, 62, 79, 32, 86, 101, 114, 115, 97, 105, 108, 108, 101, 115, 32, 117,
    115, 97, 32, 111, 32, 115, 111, 109, 32, 113, 117, 101, 32, 111, 32, 77, 97, 99, 32, 101, 115, 116, 195,
    161, 32, 116, 111, 99, 97, 110, 100, 111, 32, 115, 195, 179, 32, 112, 97, 114, 97, 32, 115, 101, 112,
    97, 114, 97, 114, 32, 97, 32, 115, 117, 97, 32, 118, 111, 122, 32, 100, 97, 32, 109, 195, 186, 115, 105,
    99, 97, 46, 32, 78, 97, 100, 97, 32, 195, 169, 32, 103, 114, 97, 118, 97, 100, 111, 32, 101, 109, 32,
    97, 114, 113, 117, 105, 118, 111, 46, 60, 47, 115, 116, 114, 105, 110, 103, 62,
    // </dict></plist>
    60, 47, 100, 105, 99, 116, 62, 60, 47, 112, 108, 105, 115, 116, 62,
]
#endif

// Install-time key hand-off between builds (scripts/package-app.sh --install). Runs and exits before
// any UI; a normal launch never has these arguments.
if let code = KeychainHandoff.runIfRequested(arguments: CommandLine.arguments) { exit(code) }

// The passage from one version to another, before any window. An ordinary start goes on.
if let code = UpdateHandoff.runIfRequested(arguments: CommandLine.arguments) { exit(code) }

// An Objective-C exception that AppKit catches is otherwise logged and the app keeps running in an
// inconsistent state (for example with a UI lock still held), which looks like a silent freeze. Crash
// instead, so the failure produces a report with the throwing stack. Registered before NSApplication
// is created because AppKit reads the default while it sets up exception handling.
UserDefaults.standard.register(defaults: ["NSApplicationCrashOnExceptions": true])

// One-shot agent test mode: only with VERSAILLES_AGENT_TEST=1, --agent-test-report and a command or a recording.
// Redirect the logs before anything prints, so the report's log.txt is complete.
let agentTest = AgentTestOptions.parse(arguments: CommandLine.arguments,
                                       environment: ProcessInfo.processInfo.environment)
if case let .enabled(options) = agentTest, !AgentTestRunner.prepare(options) { exit(73) }
// The app in front before Versailles takes the front: each request of the test runs there, not on Versailles.
let agentTestFront = AgentTestFrontApplication.live()
if case .enabled = agentTest { agentTestFront.recordNow() }

let application = NSApplication.shared
application.setActivationPolicy(.accessory)
let delegate = MenuController(agentTest: agentTest, agentTestFront: agentTestFront)
application.delegate = delegate
application.run()
