import Testing
@testable import VersaillesCore

@Suite("The system a rule speaks of")
struct HostSystemTests {
    /// What a rule does when nobody says which system.
    private func asked(on system: HostSystem = .current) -> HostSystem { system }

    @Test("With nothing said, it is the system of this build, the same one the texts name")
    func theCurrentOne() {
        #if os(Windows)
        #expect(asked() == .windows)
        #else
        #expect(asked() == .mac)
        #endif
        #expect(SystemNames.system == (HostSystem.current == .windows ? "Windows" : "macOS"))
    }

    @Test("Both can be asked for on either machine", arguments: HostSystem.allCases)
    func bothOnEither(system: HostSystem) {
        #expect(asked(on: system) == system)
    }
}
