import CLinux
import Foundation
import VersaillesCore
import VersaillesPlatform
import VersaillesProviders

extension Locale {
    /// See `windowsLanguages`.
    public static var preferredLanguages: [String] { windowsLanguages }
}

/// The desktop file of the program that opens a kind of address.
func defaultHandler(of type: String) -> String? {
    guard let program = g_app_info_get_default_for_type(type, 0) else { return nil }
    defer { g_object_unref(UnsafeMutableRawPointer(program)) }
    return g_app_info_get_id(program).map { String(cString: $0) }
}

/// Hears the microphone for a while and writes the words, with the model chosen in Settings.
public func listen(for seconds: Double) async throws {
    let models = WindowsVoiceModels()
    guard let model = models.inUse, let folder = models.folder(of: model) else {
        throw VersaillesError.unsupported("No voice model on this computer: download one in Settings")
    }
    let engine = WindowsParakeet(folder: folder), microphone = WindowsAudioInput()
    var heard: [AudioChunk] = []
    let end = Date().addingTimeInterval(seconds)
    for try await chunk in try await microphone.start(AudioInputConfiguration(voiceProcessing: false)) {
        heard.append(chunk)
        if Date() > end { break }
    }
    await microphone.stop()
    print(try await engine.words(in: heard))
}

/// Says it as the answers are said.
public func say(_ text: String) async throws {
    let models = WindowsVoiceModels(models: [.answers], key: WindowsVoiceModels.answerChoiceKey)
    let voice: any TextToSpeechProvider = models.inUse.flatMap(models.folder(of:)).map { LinuxAnswerVoice(folder: $0) } ?? WindowsSapiTextToSpeechProvider()
    try await WindowsAudioOutput().play(voice.synthesize(text, voice: nil, locale: Locale.windowsLanguages[0]))
}

/// One Versailles for each session: the name on the bus belongs to the first, and leaves with it.
public final class SingleInstance: @unchecked Sendable {
    private static let name = "dev.versailles.Versailles"
    private let lock = NSLock()
    private var subscription: SessionBus.Subscription?

    /// Nil when another one is running, after telling it to show itself.
    public init?() {
        // 4: without waiting in line for it. The answer 3 is "it has an owner", and no bus is no reason not to start.
        let answer = SessionBus.session.callNow("org.freedesktop.DBus", "/org/freedesktop/DBus", "org.freedesktop.DBus", "RequestName",
                                                [.text(Self.name), .unsigned(4)])
        if answer?[0]?.number == 3 {
            SessionBus.session.tell(Self.name, "/dev/versailles/Versailles", Self.name, "Launched")
            return nil
        }
    }

    public func onSecondLaunch(_ work: @escaping @Sendable () -> Void) {
        let subscription = SessionBus.session.listen(interface: Self.name, member: "Launched") { _ in work() }
        lock.withLock { self.subscription = subscription }
    }
}

/// Ends the program without taking its libraries apart first: the voice engine may still be opening its files.
public func leave(_ code: Int32) -> Never {
    fflush(nil)
    _exit(code)
}

/// Adds the extension to the ones the person has on, the first time only: who turns it off later means it. GNOME finds a new
/// extension at the next login. False while it is not there.
public func turnOnExtension(defaults: UserDefaults = .standard) async -> Bool {
    let shell = GnomeShell(), key = "Versailles.extensionTurnedOn"
    // At login the two start together.
    for _ in 0..<10 {
        if await shell.answers() { return true }
        try? await Task.sleep(for: .milliseconds(500))
    }
    if !defaults.bool(forKey: key), versailles_extension_turn_on(GnomeShell.extensionID) != 0 {
        defaults.set(true, forKey: key)
        defaults.synchronize()
    }
    return false
}
