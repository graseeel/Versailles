import Foundation

/// The one owner of what opens after the pill that is closing: the hold of the shortcut, the typing field that leaves
/// for the microphone, and what waits for a session to end.
///
/// What waits is for that session only, and a new pill empties it: nothing asked for before may open later on its own,
/// least of all with the microphone.
@MainActor
public final class NextOpening {
    public var hold = ShortcutHold()
    private let invocation: @MainActor () -> InvocationPanelController?
    private let session: @MainActor () -> AnyObject?
    private var next: (after: AnyObject, open: @MainActor () -> Void)?
    /// The replacement going on, by number: one that was dropped must not touch the hold of whoever came after it.
    private var replacing: (number: Int, gaveUp: @MainActor () -> Void)?
    private var replacements = 0

    public init(invocation: @escaping @MainActor () -> InvocationPanelController?,
                session: @escaping @MainActor () -> AnyObject?) {
        self.invocation = invocation
        self.session = session
    }

    /// The typing field is closing, and listening opens in its place.
    public var replacesTyping: Bool { replacing != nil }

    /// A new pill starts. `held`: by the shortcut, whose hold is then the new pill's.
    public func begins(held: Bool) {
        next = nil
        guard replacing != nil else { return }
        replacing = nil
        if !held { hold.closed() }
    }

    /// Now, or when the session that is ending has ended.
    public func onceIdle(_ open: @escaping @MainActor () -> Void) {
        guard let current = session(), invocation()?.isActive != true else { return open() }
        next = (current, open)
    }

    /// The pill closed. The typing field leaves for the hold that takes its place.
    public func pillClosed() {
        if replacing == nil { hold.closed() }
    }

    /// The session is over, and its pill gone.
    public func ended(_ session: AnyObject) {
        guard let waiting = next else { return }
        next = nil
        if waiting.after === session { waiting.open() }
    }

    /// The session is over with its error still on the pill: nothing opens in the place of the field, and the keys are
    /// free again.
    public func endedShowingFailure() {
        next = nil
        guard let replacing else { return }
        self.replacing = nil
        hold.closed()
        replacing.gaveUp()
    }

    /// The typing field closes and listening opens in its place, unless something was written meanwhile: then it stays.
    /// `releaseFocus` hides the field and gives the front back; `typeAgain` shows it with the keyboard. `gaveUp`: nothing
    /// opens in its place after all, and no other pill took it.
    public func replaceTyping(held: Bool, hasText: @escaping @MainActor () -> Bool,
                              releaseFocus: @escaping @MainActor () async -> Void,
                              typeAgain: @escaping @MainActor () -> Void,
                              gaveUp: @escaping @MainActor () -> Void = {},
                              listen: @escaping @MainActor () -> Void) {
        guard let typing = invocation(), typing.isActive, replacing == nil else { return }
        replacements += 1
        let number = replacements
        replacing = (number, gaveUp)
        Task {
            guard !hasText() else { return giveUp(number, held: held) }
            await releaseFocus()
            guard replacing?.number == number else { return }
            guard invocation() === typing, typing.isActive else { return giveUp(number, held: held) }
            guard !hasText() else {
                giveUp(number, held: held)
                return typeAgain()
            }
            typing.cancel()
            onceIdle { [self] in
                guard replacing?.number == number else { return }
                replacing = nil
                // Only a tap: the field is closed, and that is all.
                if held, hold.isCalledOff { return hold.closed() }
                listen()
            }
        }
    }

    private func giveUp(_ number: Int, held: Bool) {
        guard let replacing, replacing.number == number else { return }
        self.replacing = nil
        if held { hold.closed() }
        replacing.gaveUp()
    }
}

/// Whether the listening that stays open after a request ("Pode falar") follows what just ended.
public enum OpenWindowAfter {
    /// `isTest`: the final test of the setup, said or not, and the same button in Settings. Not a request of the person.
    /// `endedByThePerson`: a listening they closed stays closed.
    public static func follows(madeRequest: Bool, isTest: Bool, endedByThePerson: Bool = false) -> Bool {
        madeRequest && !isTest && !endedByThePerson
    }
}
