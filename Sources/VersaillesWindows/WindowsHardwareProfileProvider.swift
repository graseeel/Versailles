import Foundation
import WinSDK
import VersaillesCore
import VersaillesPlatform

/// Hardware profile for onboarding decisions, read from the registry and
/// `GetNativeSystemInfo`/`GlobalMemoryStatusEx`.
public struct WindowsHardwareProfileProvider: HardwareProfileProvider, Sendable {
    private let nativeArchitecture: @Sendable () -> USHORT?

    public init(nativeArchitecture: @escaping @Sendable () -> USHORT? = {
        var processMachine: USHORT = 0, nativeMachine: USHORT = 0
        guard isWow64Process2(GetCurrentProcess(), &processMachine, &nativeMachine) == true, nativeMachine != 0 else { return nil }
        return nativeMachine
    }) {
        self.nativeArchitecture = nativeArchitecture
    }

    public func current() async -> HardwareInfo {
        var sysInfo = SYSTEM_INFO()
        GetNativeSystemInfo(&sysInfo)
        let architecture = nativeArchitecture().flatMap(Self.architectureName(ofMachine:))
            ?? architectureName(of: sysInfo)

        var memory = MEMORYSTATUSEX()
        memory.dwLength = DWORD(MemoryLayout<MEMORYSTATUSEX>.size)
        let physicalMemory: UInt64 = GlobalMemoryStatusEx(&memory)
            ? memory.ullTotalPhys
            : ProcessInfo.processInfo.physicalMemory

        let version = ProcessInfo.processInfo.operatingSystemVersion
        return HardwareInfo(
            chip: cpuBrand(),
            architecture: architecture,
            physicalMemoryBytes: physicalMemory,
            performanceCores: Int(sysInfo.dwNumberOfProcessors),
            efficiencyCores: nil,
            hasNeuralEngine: false,
            osName: "Windows",
            osVersion: OSVersion(
                major: version.majorVersion,
                minor: version.minorVersion,
                patch: version.patchVersion
            )
        )
    }

    /// CPU brand string from the registry; Windows does not expose a
    /// portable equivalent of the macOS `machdep.cpu.brand_string`.
    private func cpuBrand() -> String {
        let subkey = wideString("HARDWARE\\DESCRIPTION\\System\\CentralProcessor\\0")
        let valueName = wideString("ProcessorNameString")
        var data = [WCHAR](repeating: 0, count: 256)
        var byteCount = DWORD(data.count * MemoryLayout<WCHAR>.size)
        var type: DWORD = 0
        let status = subkey.withUnsafeBufferPointer { subkeyBuffer in
            valueName.withUnsafeBufferPointer { nameBuffer in
                data.withUnsafeMutableBufferPointer { dataBuffer in
                    RegGetValueW(
                        HKEY_LOCAL_MACHINE,
                        subkeyBuffer.baseAddress,
                        nameBuffer.baseAddress,
                        DWORD(RRF_RT_REG_SZ),
                        &type,
                        dataBuffer.baseAddress,
                        &byteCount
                    )
                }
            }
        }
        guard status == ERROR_SUCCESS, byteCount > MemoryLayout<WCHAR>.size else { return "Unknown CPU" }
        let charCount = min(Int(byteCount) / MemoryLayout<WCHAR>.size, data.count)
        var scalars = String.UnicodeScalarView()
        for unit in data[..<charCount] where unit != 0 {
            if let scalar = UnicodeScalar(UInt32(unit)) {
                scalars.append(scalar)
            }
        }
        let name = String(scalars)
            .split(whereSeparator: { $0 == " " || $0 == "\t" || $0 == "\n" || $0 == "\r" })
            .joined(separator: " ")
        return name.isEmpty ? "Unknown CPU" : name
    }

    private static func architectureName(ofMachine machine: USHORT) -> String? {
        switch machine {
        case USHORT(IMAGE_FILE_MACHINE_AMD64): return "x86_64"
        case USHORT(IMAGE_FILE_MACHINE_ARM64): return "arm64"
        case USHORT(IMAGE_FILE_MACHINE_I386): return "x86"
        default: return nil
        }
    }

    private func architectureName(of sysInfo: SYSTEM_INFO) -> String {
        // PROCESSOR_ARCHITECTURE_* are plain #defines; compare the WORD
        // directly (AMD64=9, ARM64=12, INTEL=0).
        switch sysInfo.wProcessorArchitecture {
        case 9: return "x86_64"
        case 12: return "arm64"
        case 0: return "x86"
        default: return "unknown"
        }
    }
}
