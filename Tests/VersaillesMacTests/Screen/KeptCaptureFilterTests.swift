import CoreGraphics
import Testing
import VersaillesCore
import VersaillesPlatform
@testable import VersaillesMac

/// The windows are listed again whenever something that must stay out of the picture may be in it.
struct KeptCaptureFilterTests {
    private static let request = CaptureFilterRequest(excludeOwnWindows: true)
    private static let own: pid_t = 10, passwords: pid_t = 20

    /// A screen whose windows the test moves, and how many times they were listed and pictures taken.
    private final class Desk: @unchecked Sendable {
        let state = MacLockedState((
            now: CaptureSurroundings(displays: ["1 main"], leftOut: [:]) as CaptureSurroundings?,
            looks: 0, listed: 0, windows: Set<CGWindowID>(), processes: Set<pid_t>()))

        /// `afterListing` is told which filter was just made, before anyone uses it.
        func filters(afterListing: @escaping @Sendable (Int) -> Void = { _ in }) -> KeptCaptureFilter<Int> {
            KeptCaptureFilter(surroundings: { _ in
                self.state.withValue { state in
                    state.looks += 1
                    return state.now
                }
            }) { _ in
                let made = self.state.withValue { state in
                    state.listed += 1
                    return KeptCaptureFilter<Int>.Made(filter: state.listed, windows: state.windows, processes: state.processes)
                }
                afterListing(made.filter)
                return made
            }
        }

        var looks: Int { state.read { $0.looks } }
        var listed: Int { state.read { $0.listed } }

        /// A window of `process` on screen, which a list made from now on knows.
        func show(_ window: CGWindowID, of process: pid_t) {
            state.withValue { state in
                state.now?.leftOut[window] = process
                state.windows.insert(window)
                state.processes.insert(process)
            }
        }
    }

    @Test func theSameScreenIsListedOnce() async throws {
        let desk = Desk()
        desk.show(1, of: Self.own)
        let filters = desk.filters()
        for _ in 0..<3 { #expect(try await filters.capture(Self.request) { $0 } == 1) }
        #expect(desk.listed == 1)
    }

    /// Each look at the screen costs a list of its windows, while the person waits.
    @Test func aKeptFilterLooksOnceOnEachSideOfThePicture() async throws {
        let desk = Desk()
        let filters = desk.filters()
        await filters.renewIfNeeded(for: Self.request)
        let ready = desk.looks
        let before = try await filters.capture(Self.request) { _ in desk.looks - ready }
        #expect(before == 1)
        #expect(desk.looks - ready == 2)
    }

    @Test func aWindowThatOpensWhileTheFilterIsMadeIsSeenBeforeThePicture() async throws {
        let desk = Desk()
        let filters = desk.filters { if $0 == 1 { desk.show(3, of: Self.passwords) } }
        let used = MacLockedState<[Int]>([])
        _ = try await filters.capture(Self.request) { filter in used.withValue { $0.append(filter) } }
        #expect(used.read { $0 } == [2])
    }

    /// Versailles' pill, another of its windows, or a password manager opened after the list was made.
    @Test(arguments: [(2, own), (3, passwords)] as [(CGWindowID, pid_t)])
    func aWindowThatMustStayOutAndIsNotKnownIsListedBeforeThePicture(window: CGWindowID, process: pid_t) async throws {
        let desk = Desk()
        desk.show(1, of: Self.own)
        let filters = desk.filters()
        _ = try await filters.capture(Self.request) { $0 }
        desk.show(window, of: process)
        #expect(try await filters.capture(Self.request) { $0 } == 2)
    }

    @Test func aPictureDuringWhichOneOpensIsThrownAway() async throws {
        let desk = Desk()
        let filters = desk.filters()
        _ = try await filters.capture(Self.request) { $0 }
        let used = MacLockedState<[Int]>([])
        let picture = try await filters.capture(Self.request) { filter in
            used.withValue { $0.append(filter) }
            if filter == 1 { desk.show(3, of: Self.passwords) }
            return filter
        }
        #expect(picture == 2 && used.read { $0 } == [1, 2])
    }

    @Test func aPictureIsCheckedAgainstTheFilterThatTookIt() async throws {
        let desk = Desk()
        let filters = desk.filters()
        await filters.renewIfNeeded(for: Self.request)
        let picture = try await filters.capture(Self.request) { filter in
            if filter == 1 {
                desk.show(3, of: Self.passwords)
                await filters.renewIfNeeded(for: Self.request)
            }
            return filter
        }
        #expect(picture > 1)
    }

    /// The first picture is lost to a display that changed, and the password manager opens during the second.
    @Test func thePictureTakenAgainIsLookedAtToo() async throws {
        let desk = Desk()
        let filters = desk.filters()
        _ = try await filters.capture(Self.request) { $0 }
        await #expect(throws: VersaillesError.self) {
            try await filters.capture(Self.request) { filter in
                if filter == 1 { desk.state.withValue { $0.now?.displays = ["2 main"] } } else { desk.show(3, of: Self.passwords) }
                return filter
            }
        }
        // The next one knows it.
        #expect(try await filters.capture(Self.request) { $0 } == 3)
    }

    @Test func anotherWindowOfWhatIsLeftOutDoesNotCostThePictureTakenAgain() async throws {
        let desk = Desk()
        desk.show(1, of: Self.own)
        let filters = desk.filters()
        _ = try await filters.capture(Self.request) { $0 }
        let picture = try await filters.capture(Self.request) { filter in
            desk.show(filter == 1 ? 2 : 3, of: Self.own)
            return filter
        }
        #expect(picture == 2)
    }

    @Test func anotherDisplayOrAnotherRequestIsListedAgain() async throws {
        let desk = Desk()
        let filters = desk.filters()
        _ = try await filters.capture(Self.request) { $0 }
        desk.state.withValue { $0.now?.displays = ["1 main", "2"] }
        #expect(try await filters.capture(Self.request) { $0 } == 2)
        #expect(try await filters.capture(CaptureFilterRequest(excludeOwnWindows: false)) { $0 } == 3)
    }

    /// Before the first picture, or by the time any of them was taken.
    @Test func whenTheWindowsCannotBeSeenThereIsNoPicture() async throws {
        let desk = Desk()
        let filters = desk.filters()
        let seen = desk.state.read { $0.now }
        await #expect(throws: VersaillesError.self) {
            try await filters.capture(Self.request) { filter in
                desk.state.withValue { $0.now = nil }
                return filter
            }
        }
        let used = MacLockedState(0)
        await #expect(throws: VersaillesError.self) {
            try await filters.capture(Self.request) { filter in
                used.withValue { $0 += 1 }
                return filter
            }
        }
        #expect(used.read { $0 } == 0)
        desk.state.withValue { $0.now = seen }
        _ = try await filters.capture(Self.request) { $0 }
    }

    @Test func aFilterThatFailsIsMadeAgainOnceAndItsErrorIsTold() async throws {
        struct Failure: Error {}
        let desk = Desk()
        let filters = desk.filters()
        _ = try await filters.capture(Self.request) { $0 }
        #expect(try await filters.capture(Self.request) { if $0 == 1 { throw Failure() } else { $0 } } == 2)
        await #expect(throws: Failure.self) { try await filters.capture(Self.request) { _ in throw Failure() } as Int }
    }

    @Test func gettingReadyListsOnlyWhenNeeded() async throws {
        let desk = Desk()
        let filters = desk.filters()
        await filters.renewIfNeeded(for: Self.request)
        await filters.renewIfNeeded(for: Self.request)
        #expect(desk.listed == 1)
        desk.show(2, of: Self.own)
        await filters.renewIfNeeded(for: Self.request)
        #expect(try await filters.capture(Self.request) { $0 } == 2)
    }

    @Test func thisScreenCanBeDescribedWithoutAPermission() {
        // Nil on a machine with no window server; otherwise at least one display.
        if let now = CaptureSurroundings.now(Self.request) { #expect(!now.displays.isEmpty) }
    }
}
