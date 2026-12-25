import VersaillesRuntime

/// The person's no to the pill that shows as soon as the name is heard, as the Mac's `EarlyCallPill` keeps it: a call they
/// closed while it was still being said opens nothing.
struct WindowsEarlyCall {
    private(set) var isShown = false
    private var wasClosed = false
    /// The same, once the words that called were rewritten: what is left of them may still come as a request.
    private var closedTheLast = false

    /// The name was heard, or what follows it grew, or the pill stays to ask again. False when the person closed this call.
    mutating func shows() -> Bool {
        guard !wasClosed else { return false }
        (closedTheLast, isShown) = (false, true)
        return true
    }

    /// Stopped or closed by the person.
    mutating func closed() {
        if isShown { (wasClosed, isShown) = (true, false) }
    }

    /// It was no call.
    mutating func ended() {
        (closedTheLast, wasClosed, isShown) = (wasClosed, false, false)
    }

    /// Something else opened over it: what is stopped from here on is not this call.
    mutating func taken() {
        self = WindowsEarlyCall()
    }

    /// Whether nothing opens for this call. Asked once for each one that comes to open.
    mutating func refuses(_ call: WakeActivation) -> Bool {
        let refused = wasClosed || (closedTheLast && call.wasTakenBack)
        taken()
        return refused
    }
}
