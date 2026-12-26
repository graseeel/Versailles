import Testing
@testable import VersaillesCore

@Suite("The system a rule speaks of")
struct HostSystemTests {
    /// What a rule does when nobody says which system.
    private func asked(on system: HostSystem = .current) -> HostSystem { system }

    @Test("With nothing said, it is the system of this build, the same one the texts name")
    func theCurrentOne() {
        #if os(Windows)
        #expect(asked() == .windows && SystemNames.system == "Windows")
        #elseif os(Linux)
        #expect(asked() == .linux && SystemNames.system == "Linux")
        #else
        #expect(asked() == .mac && SystemNames.system == "macOS")
        #endif
    }

    @Test("Each can be asked for on any machine", arguments: HostSystem.allCases)
    func eachOnAny(system: HostSystem) {
        #expect(asked(on: system) == system)
    }
}
