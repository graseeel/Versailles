import AppKit
import CoreAudio
import Foundation
import VersaillesPlatform

/// Asks Core Audio which processes are running output, the assistant's own left out. Property reads only: no tap, no
/// permission prompt and no sound.
///
/// Two questions, with two answers. `isAudioPlaying`: is there something to pause? Calls and games are left out.
/// `isAnySoundPlaying`: could a voice in the microphone have come out of this Mac? Any process counts: whoever is
/// on the other side of a call is not the person either.
///
/// A call is a known call app, or any process that also has the microphone open (a meeting in a browser). A game
/// is what says so in its category, or runs from Steam's folder.
///
/// What it cannot tell: an app keeps its output running for a while after it pauses, and an alert is output too.
public struct CoreAudioPlaybackProbe: MediaPlaybackProbing {
    public init() {}

    public func isAudioPlaying() async -> Bool? {
        guard #available(macOS 14.2, *) else { return nil }
        return Self.processObjects()?.contains { Self.counts(Self.output(of: $0), as: .media) { Self.isMedia($0) } }
    }

    public func isAnySoundPlaying() async -> Bool? { Self.anotherProcessIsAudible() }

    /// Whether the microphone may hear another process of this Mac, calls and games included: one is sending sound out,
    /// and not to headphones. Nil when the system cannot say.
    /// Synchronous: about a millisecond, once the first reading of the process connected to the audio server.
    public static func anotherProcessIsAudible() -> Bool? {
        isHeardInTheRoom(anotherProcessIsPlaying(), inTheEars: SystemOutput.isInTheEars)
    }

    /// `inTheEars` is only asked when something plays.
    static func isHeardInTheRoom(_ playing: Bool?, inTheEars: () -> Bool) -> Bool? {
        playing != false && inTheEars() ? false : playing
    }

    /// The same wherever the sound comes out.
    public static func anotherProcessIsPlaying() -> Bool? {
        guard #available(macOS 14.2, *) else { return nil }
        return processObjects()?.contains { counts(output(of: $0), as: .anySound) { isMedia($0) } }
    }

    enum Question { case media, anySound }

    struct ProcessOutput {
        var process: AudioObjectID = 0
        var pid: pid_t?
        var isRunning: Bool
    }

    /// Whether the output of one process answers yes. `isMedia` is only asked for `.media`: it looks the app up.
    static func counts(
        _ output: ProcessOutput, as question: Question,
        ownPID: pid_t = ProcessInfo.processInfo.processIdentifier, isMedia: (AudioObjectID) -> Bool
    ) -> Bool {
        guard output.isRunning, output.pid != ownPID else { return false }
        return switch question {
        case .anySound: true
        case .media: isMedia(output.process)
        }
    }

    @available(macOS 14.2, *)
    private static func output(of process: AudioObjectID) -> ProcessOutput {
        ProcessOutput(process: process,
                      pid: value(of: process, kAudioProcessPropertyPID).map { pid_t(bitPattern: $0) },
                      isRunning: value(of: process, kAudioProcessPropertyIsRunningOutput) == UInt32(1))
    }

    @available(macOS 14.2, *)
    private static func isMedia(_ process: AudioObjectID) -> Bool {
        let pid = value(of: process, kAudioProcessPropertyPID).map { pid_t(bitPattern: $0) }
        let bundle = pid.flatMap { NSRunningApplication(processIdentifier: $0)?.bundleURL }
        let category = bundle.flatMap { Bundle(url: $0)?.infoDictionary?["LSApplicationCategoryType"] as? String }
        return countsAsMedia(bundleID: bundleID(of: process), category: category, path: bundle?.path,
                             capturing: value(of: process, kAudioProcessPropertyIsRunningInput) == UInt32(1))
    }

    private static let callApps = [
        "us.zoom.", "com.microsoft.teams", "com.apple.FaceTime", "com.apple.avconferenced", "com.hnc.Discord",
        "com.tinyspeck.slackmacgap", "net.whatsapp.WhatsApp", "com.skype.", "Cisco-Systems.Spark",
        "com.cisco.webex", "com.webex.", "org.whispersystems.signal-desktop",
    ]

    /// Whether the sound of a process is something to play or pause.
    static func countsAsMedia(bundleID: String?, category: String?, path: String?, capturing: Bool) -> Bool {
        if capturing { return false }
        if let bundleID, callApps.contains(where: { bundleID.hasPrefix($0) }) { return false }
        if category?.hasSuffix("games") == true { return false }
        return path?.contains("/steamapps/") != true
    }

    @available(macOS 14.2, *)
    private static func bundleID(of process: AudioObjectID) -> String? {
        var property = address(kAudioProcessPropertyBundleID)
        var value: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(process, &property, 0, nil, &size, &value) == noErr else { return nil }
        return value?.takeRetainedValue() as String?
    }

    private static func address(_ selector: AudioObjectPropertySelector) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal,
                                   mElement: kAudioObjectPropertyElementMain)
    }

    @available(macOS 14.2, *)
    private static func processObjects() -> [AudioObjectID]? {
        var property = address(kAudioHardwarePropertyProcessObjectList)
        let system = AudioObjectID(kAudioObjectSystemObject)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(system, &property, 0, nil, &size) == noErr else { return nil }
        var objects = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.stride)
        guard !objects.isEmpty else { return [] }
        let status = objects.withUnsafeMutableBytes { bytes in
            AudioObjectGetPropertyData(system, &property, 0, nil, &size, bytes.baseAddress!)
        }
        guard status == noErr else { return nil }
        return Array(objects.prefix(Int(size) / MemoryLayout<AudioObjectID>.stride))
    }

    /// A 32-bit property of a process object (a flag, or its process id).
    private static func value(of object: AudioObjectID, _ selector: AudioObjectPropertySelector) -> UInt32? {
        var property = address(selector)
        var value: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        guard AudioObjectGetPropertyData(object, &property, 0, nil, &size, &value) == noErr else { return nil }
        return value
    }
}
