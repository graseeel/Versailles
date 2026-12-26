import AppKit
import CoreAudio
import Foundation
import IOKit.pwr_mgt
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
/// An output that runs is not a sound: an app keeps it running for a while after it pauses, and a page may open it to play
/// nothing. For the second question, that is told apart where it can be: ``anotherProcessIsAudible()``.
public struct CoreAudioPlaybackProbe: MediaPlaybackProbing {
    public init() {}

    public func isAudioPlaying() async -> Bool? {
        guard #available(macOS 14.2, *) else { return nil }
        return Self.processObjects()?.contains { Self.counts(Self.output(of: $0), as: .media) { Self.isMedia($0) } }
    }

    public func isAnySoundPlaying() async -> Bool? { Self.anotherProcessIsAudible() }

    /// Whether the microphone may hear another process of this Mac, calls and games included: one is sending sound out,
    /// and not to headphones, to an output with no volume, or only silence. Nil when the system cannot say.
    /// Synchronous: about a millisecond, once the first reading of the process connected to the audio server.
    public static func anotherProcessIsAudible() -> Bool? {
        isAudible(anotherProcessIsPlaying(), inTheEars: SystemOutput.isInTheEars,
                  silence: { isMuted() ? "muted" : MusicFilter.shared.hearsNothing.map { "quiet \($0)" } },
                  told: toldOfSilence, log: { ShortcutTrace.log($0, category: "music") })
    }

    private static let toldOfSilence = MacLockedState(false)

    /// `silence`: why nobody can hear what plays, only asked when something plays. `told`: the log has it already, one line for
    /// each time that it begins.
    static func isAudible(_ playing: Bool?, inTheEars: () -> Bool, silence: () -> String?, told: MacLockedState<Bool>,
                          log: (String) -> Void) -> Bool? {
        let isHeard = isHeardInTheRoom(playing, inTheEars: inTheEars), reason = isHeard == false ? nil : silence()
        let wasTold = told.withValue { told in
            defer { told = reason != nil }
            return told
        }
        guard let reason else { return isHeard }
        if !wasTold { log("sound taken for silence reason=\(reason)") }
        return false
    }

    /// `inTheEars` is only asked when something plays.
    static func isHeardInTheRoom(_ playing: Bool?, inTheEars: () -> Bool) -> Bool? {
        playing != false && inTheEars() ? false : playing
    }

    /// Whether everything that plays goes to outputs that say that nothing comes out of them.
    private static func isMuted() -> Bool {
        guard SystemOutput.isSilent() else { return false }
        // Before that nobody can tell where each process plays, and it is there almost always.
        guard #available(macOS 14.2, *) else { return true }
        return isMuted(playingProcesses()?.map { objects(of: $0, address(kAudioProcessPropertyDevices, kAudioObjectPropertyScopeOutput)) },
                       isSilent: { SystemOutput.isSilent($0) })
    }

    /// `devices`: the outputs of each process that plays. Not known, or none of them: it may be playing anywhere.
    static func isMuted(_ devices: [[AudioObjectID]?]?, isSilent: (AudioObjectID) -> Bool) -> Bool {
        devices?.allSatisfy { $0.map { !$0.isEmpty && $0.allSatisfy(isSilent) } == true } == true
    }

    // MARK: What a capture may not hear

    /// What plays now and a capture of the Mac's sound may give as silence, for the log; nil when there is no sign of any.
    ///
    /// ScreenCaptureKit hears applications. The other side of a call may not be in what it gives, nor what a service of the
    /// system plays, as the sound of a phone sent to this Mac. By some reports a film or a song with copy protection is not
    /// either, and in some versions of macOS a capture may hear nothing at all.
    static func mayBeUnheard(_ reading: PlayedSilence.Reading) -> String? {
        guard #available(macOS 14.2, *), let playing = playingProcesses() else { return "unknown" }
        return mayBeUnheard(playing.map {
            (value(of: $0, kAudioProcessPropertyIsRunningInput) == UInt32(1), path(of: $0))
        }, reading, displayStaysOn: displayStaysOn)
    }

    /// Browsers keep an output open for 5 s after the last sound, and alerts are short: more than this is somebody listening.
    static let longestAlert = 10.0

    static func mayBeUnheard(_ playing: [(usesMicrophone: Bool, path: String?)], _ reading: PlayedSilence.Reading,
                             displayStaysOn: () -> Bool) -> String? {
        if playing.contains(where: \.usesMicrophone) { return "call" }
        if !reading.heardLately, playing.contains(where: { !isApplication($0.path) }) { return "service" }
        // Whoever plays a film keeps the screen from going to sleep, until it is paused. With nothing heard of it, that alone tells
        // it from an alert, and what is said as it begins is said over it too.
        if !reading.heardSince, displayStaysOn() { return "film" }
        guard reading.openFor >= longestAlert else { return nil }
        // An app that was paused was heard before it.
        if !reading.heardSince { return "unheard" }
        return displayStaysOn() ? "film" : nil
    }

    /// An app, or a part of one: a browser plays from a helper of its own.
    private static func isApplication(_ path: String?) -> Bool {
        [".app/", ".xpc/", ".appex/"].contains { path?.contains($0) == true }
    }

    @available(macOS 14.2, *)
    private static func path(of process: AudioObjectID) -> String? {
        guard let pid = value(of: process, kAudioProcessPropertyPID) else { return nil }
        var buffer = [UInt8](repeating: 0, count: 4 * Int(MAXPATHLEN))
        let length = proc_pidpath(pid_t(bitPattern: pid), &buffer, UInt32(buffer.count))
        return length > 0 ? String(decoding: buffer.prefix(Int(length)), as: UTF8.self) : nil
    }

    private static func displayStaysOn() -> Bool {
        var levels: Unmanaged<CFDictionary>?
        guard IOPMCopyAssertionsStatus(&levels) == kIOReturnSuccess,
              let levels = levels?.takeRetainedValue() as? [String: Int] else { return true }
        return levels[kIOPMAssertPreventUserIdleDisplaySleep as String, default: 0] > 0
    }

    // MARK: Processes

    /// The same wherever the sound comes out.
    public static func anotherProcessIsPlaying() -> Bool? {
        guard #available(macOS 14.2, *) else { return nil }
        return processObjects()?.contains { counts(output(of: $0), as: .anySound) { isMedia($0) } }
    }

    @available(macOS 14.2, *)
    private static func playingProcesses() -> [AudioObjectID]? {
        processObjects()?.filter { counts(output(of: $0), as: .anySound) { isMedia($0) } }
    }

    enum Question { case media, anySound }

    struct ProcessOutput {
        var process: AudioObjectID = 0
        /// Only for one that plays: every answer is a trip to the audio server, and almost every open app is in the list.
        var pid: () -> pid_t?
        var isRunning: Bool
    }

    /// Whether the output of one process answers yes. `isMedia` is only asked for `.media`: it looks the app up.
    static func counts(
        _ output: ProcessOutput, as question: Question,
        ownPID: pid_t = ProcessInfo.processInfo.processIdentifier, isMedia: (AudioObjectID) -> Bool
    ) -> Bool {
        guard output.isRunning, output.pid() != ownPID else { return false }
        return switch question {
        case .anySound: true
        case .media: isMedia(output.process)
        }
    }

    @available(macOS 14.2, *)
    private static func output(of process: AudioObjectID) -> ProcessOutput {
        ProcessOutput(process: process,
                      pid: { value(of: process, kAudioProcessPropertyPID).map { pid_t(bitPattern: $0) } },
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

    private static func address(_ selector: AudioObjectPropertySelector, _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal)
        -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
    }

    @available(macOS 14.2, *)
    private static func processObjects() -> [AudioObjectID]? {
        objects(of: AudioObjectID(kAudioObjectSystemObject), address(kAudioHardwarePropertyProcessObjectList))
    }

    /// A property that is a list of objects.
    private static func objects(of object: AudioObjectID, _ property: AudioObjectPropertyAddress) -> [AudioObjectID]? {
        var property = property
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(object, &property, 0, nil, &size) == noErr else { return nil }
        var objects = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.stride)
        guard !objects.isEmpty else { return [] }
        let status = objects.withUnsafeMutableBytes { bytes in
            AudioObjectGetPropertyData(object, &property, 0, nil, &size, bytes.baseAddress!)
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
