// versailles-linux - Versailles from a terminal, for diagnostics and tests: the same session as the app, without its icon and bar.
import Foundation
import VersaillesCore
import VersaillesPlatform
import VersaillesProviders
import VersaillesRuntime
import VersaillesLinux

let help = """
    versailles-linux <command>

      probe [--app <name>]         what the program in front (or another) shows, as Versailles reads it
      windows                      the programs with a window
      screenshot <file> [--png]    the picture a provider would receive, password fields painted over
      run "<request>" [--quiet]    does what is asked, as the app does; --quiet shows nothing on the screen
      open <name>                  opens a program, or brings it to the front
      say "<text>"                 speaks with the voice of the system
      listen [seconds]             writes what the microphone hears, with the voice model of Settings
      permissions | hardware       what there is on this computer
      secrets set|status|remove <reference>    keys in the system keyring; `set` reads the key from the standard input

    """

struct Refused: Error { let words: String }

func option(_ name: String, in arguments: inout [String]) -> String? {
    guard let place = arguments.firstIndex(of: name), place + 1 < arguments.count else { return nil }
    defer { arguments.removeSubrange(place...(place + 1)) }
    return arguments[place + 1]
}

func flag(_ name: String, in arguments: inout [String]) -> Bool {
    guard let place = arguments.firstIndex(of: name) else { return false }
    arguments.remove(at: place)
    return true
}

func number(_ value: Double) -> String { String(Int(value.rounded())) }

func describe(_ element: ScreenElement) -> String {
    let place = element.frame.map { "[\(number($0.minX)),\(number($0.minY)) \(number($0.size.width))x\(number($0.size.height))]" } ?? "[-]"
    let marks = (element.isFocused ? " focused" : "") + (element.isSelected ? " selected" : "") + (element.isEnabled ? "" : " disabled")
    return String(repeating: "  ", count: min(element.depth, 20)) + element.rawRole + (element.subrole.map { "/\($0)" } ?? "")
        + (element.title.map { " \"\($0)\"" } ?? "") + (element.value.map { " = \"\($0)\"" } ?? "") + " \(place)"
        + (element.actions.isEmpty ? "" : " " + element.actions.joined(separator: ",")) + marks
}

func main() async throws {
    var arguments = Array(CommandLine.arguments.dropFirst())
    let command = arguments.isEmpty ? "help" : arguments.removeFirst()
    let reader = LinuxAccessibilityReader()
    switch command {
    case "probe":
        var app: AppRef?
        if let name = option("--app", in: &arguments) {
            app = try await LinuxApplicationController().runningApplications().first { $0.name.lowercased() == name.lowercased() || $0.bundleID?.lowercased() == name.lowercased() }
            if app == nil { throw Refused(words: "No window of \(name)") }
        }
        let began = ContinuousClock.now
        let snapshot = try await reader.snapshot(AccessibilityQuery(app: app, maxElements: 1500, maxDepth: 60, interactiveOnly: false, includeOffscreen: false))
        let took = began.duration(to: .now)
        print("\(snapshot.app.name) (\(snapshot.app.bundleID ?? "-"), \(snapshot.app.pid)): \(snapshot.elements.count) elements in \(took)")
        snapshot.elements.forEach { print(describe($0)) }
    case "windows":
        for app in try await LinuxApplicationController().runningApplications() { print("\(app.pid)\t\(app.bundleID ?? "-")\t\(app.name)") }
    case "screenshot":
        let format: CaptureFormat = flag("--png", in: &arguments) ? .png : .jpeg(quality: 0.85)
        guard let file = arguments.first else { throw Refused(words: help) }
        let began = ContinuousClock.now
        let frame = try await LinuxScreenSource(reader: reader).capture(CaptureConfiguration(
            maxDimension: 1600, format: format, idleFPS: 1, activeFPS: 1, changeThreshold: 0, excludeOwnWindows: true, showsCursor: true))
        try frame.image.data.write(to: URL(fileURLWithPath: file))
        print("\(frame.image.pixelWidth)x\(frame.image.pixelHeight), \(frame.image.data.count) bytes in \(began.duration(to: .now))")
    case "run":
        let host = flag("--quiet", in: &arguments) ? nil : LinuxUIHost()
        guard let request = arguments.first else { throw Refused(words: help) }
        let assembly = WindowsSessionAssembly(uiHost: host)
        host?.onAction = { action in
            assembly.uiOverlay?.handleAction(action)
            if action == .stopRequested { Task { await assembly.interrupt() } }
        }
        await assembly.start()
        await assembly.submitText(request)
        await assembly.stop()
        host?.stop()
    case "open":
        let app = try await LinuxApplicationController().open(application: arguments.joined(separator: " "))
        print("\(app.pid)\t\(app.bundleID ?? "-")\t\(app.name)")
    case "say":
        try await WindowsAudioOutput().play(WindowsSapiTextToSpeechProvider().synthesize(arguments.joined(separator: " "), voice: nil, locale: Locale.windowsLanguages[0]))
    case "listen":
        try await listen(for: arguments.first.flatMap(Double.init) ?? 5)
    case "permissions":
        for permission in Permission.allCases { print("\(permission.rawValue)\t\(await LinuxPermissionsProvider().status(permission).rawValue)") }
    case "hardware":
        let computer = await LinuxHardwareProfileProvider().current()
        print("\(computer.chip), \(computer.architecture), \(computer.physicalMemoryBytes / 1_073_741_824) GB, \(computer.osName) \(computer.osVersion.major).\(String(computer.osVersion.minor + 100).dropFirst())")
    case "secrets":
        guard arguments.count == 2 else { throw Refused(words: help) }
        let store = LinuxSecretStore(), ref = SecretRef(name: arguments[1])
        switch arguments[0] {
        case "set":
            guard let key = readLine(), !key.isEmpty else { throw Refused(words: "No key in the standard input") }
            try await store.setSecret(Secret(key), for: ref)
        case "status": print(try await store.secret(for: ref) == nil ? "missing" : "present")
        case "remove": try await store.removeSecret(for: ref)
        default: throw Refused(words: help)
        }
    default:
        print(help, terminator: "")
    }
}

do {
    try await main()
    leave(0)
} catch let refused as Refused {
    FileHandle.standardError.write(Data((refused.words + "\n").utf8))
    leave(2)
} catch {
    FileHandle.standardError.write(Data("\(error)\n".utf8))
    leave(1)
}
