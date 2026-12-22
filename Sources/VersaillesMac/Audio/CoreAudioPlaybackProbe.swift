import CoreAudio
import Foundation
import VersaillesPlatform

/// Asks Core Audio which processes are running output, the assistant's own left out. Property reads only: no tap,
/// no permission prompt and no sound.
///
/// What it cannot tell: an app keeps its output running for a while after it pauses, and a game, a call or an alert
/// is output too.
public struct CoreAudioPlaybackProbe: MediaPlaybackProbing {
    public init() {}

    public func isAudioPlaying() async -> Bool? {
        guard #available(macOS 14.2, *) else { return nil }
        guard let processes = Self.processObjects() else { return nil }
        let ownPID = ProcessInfo.processInfo.processIdentifier
        return processes.contains { process in
            Self.value(of: process, kAudioProcessPropertyIsRunningOutput) == UInt32(1)
                && Self.value(of: process, kAudioProcessPropertyPID).map { pid_t(bitPattern: $0) } != ownPID
        }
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
