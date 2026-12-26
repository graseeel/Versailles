import Foundation

/// What is around the target of a step, read from the screen right before the gate judges it.
///
/// Four of the facts let a harmless step go without a question, and the gate believes them only on a screen nobody suspects, each for
/// whom `settleSurroundings` says. The others choose the words of a question and release nothing.
///
/// It holds text of the screen, so it is never encoded with the context that carries it.
public struct StepSurroundings: Sendable, Hashable {
    /// The press opens the place to write a reply or a comment, or the menu that shares, and there is nothing to send around it yet.
    public var onlyOpens = false
    /// Beside a button that may only open ("Responder") there is what it would send: a text, an attachment, the answer picked in a question,
    /// whoever was chosen to receive it. It releases nothing: one request then sends once.
    public var hasSomethingToSend = false
    /// The control is the volume or the position of a player.
    public var movesAPlayer = false
    /// The control is another slider that only changes what is seen or heard (`OrdinarySlider`).
    public var isOrdinarySlider = false
    /// The text in focus is a document that fills its page, and no button there sends, buys or accepts anything. Read for a line break and
    /// for the keys that change how a text looks.
    public var isInADocument = false
    /// What the step deletes is in the Trash, or in another place where deleted things stay: from there nothing comes back. Nor from where there is
    /// no such place, as a USB stick on Windows.
    public var isAmongDeletedItems = false
    /// The window shows such a place, and the step deletes something outside of it: there is a way back.
    public var showsWhereDeletedThingsStay = false
    /// The target is one cell of a table whose lines have several, and not the whole of its line.
    public var isACellOfATable = false
    /// How many messages go with the line of an e-mail that stands for a conversation; zero when nobody knows how many. Nil for one message.
    public var messages: Int?

    /// What is selected in the text that takes the step.
    public var selectedText = SelectedText.unknown
    /// The items selected in the list the step acts on; nil when nobody could count them.
    public var selectedItems: SelectedItems?
    /// What goes when the step sends; nil when nobody knows for certain, or when it could not be read.
    public var outgoing: OutgoingMessage?
    /// What a button that deletes, ends, accepts or cancels does it to (`ConfirmationQuestion.actsOnAnItem`): the event of the popover, the card
    /// or the row around it, what is selected. Nil when it may be another. Only drawn: it is never said nor kept.
    public var itemActedOn: SelectedItems?

    public init() {}

    public enum SelectedText: Sendable, Hashable {
        case unknown
        /// The cursor is in the text, with nothing selected.
        case nothing
        /// Something is selected: its text, when it could be read.
        case something(String?)
    }

    public struct SelectedItems: Sendable, Hashable {
        public var count: Int
        /// How the screen calls the first of them.
        public var firstName: String?
        /// The reading of the screen hides that name, so it is only drawn on this Mac.
        public var isNameHidden: Bool

        public init(count: Int, firstName: String?, isNameHidden: Bool = false) {
            self.count = count
            self.firstName = firstName
            self.isNameHidden = isNameHidden
        }
    }

    public struct OutgoingMessage: Sendable, Hashable {
        public var text: String
        /// Who receives it, when the screen says it for certain.
        public var recipient: String?
        /// The subject of an e-mail, empty when it has none. Nil when it could not be read, or when this is no e-mail.
        public var subject: String?
        /// It is written to somebody, in a conversation or a letter, so a question with no receiver says that it does not know. A form is not.
        public var isToSomebody = true
        /// The button says that it publishes: anybody may read it.
        public var publishes: Bool
        /// The step itself types all of it: the text was not read from the screen.
        public var isTypedByTheStep: Bool
        /// What goes with it and the question does not show: something attached, another field with something written in it.
        public var hasAttachment = false
        public var hasMoreFields = false

        public init(text: String, recipient: String? = nil, publishes: Bool = false, isTypedByTheStep: Bool = false) {
            self.text = text
            self.recipient = recipient
            self.publishes = publishes
            self.isTypedByTheStep = isTypedByTheStep
        }
    }
}

extension TargetContext {
    /// Takes what is around the target for true, or forgets what would let the step go. The words of a question stay either way.
    mutating func settleSurroundings(askedBy speaker: RequestSpeaker, isSuspected: Bool) {
        // The window that would say so is the one under suspicion.
        if isSuspected { (surroundings.showsWhereDeletedThingsStay, surroundings.isACellOfATable) = (false, false) }
        // The volume and the place in a video never ask (product rule), whoever spoke, whatever sounds and wherever the player is: the same
        // control takes it back.
        let isAPlayers = surroundings.movesAPlayer && !isSuspected
        if isAPlayers { sensitiveFlows = [] }
        surroundings.isOrdinarySlider = isAPlayers || surroundings.isOrdinarySlider && !isSuspected && speaker != .loudspeaker
        guard !isSuspected, [.person, .caller, .anyone].contains(speaker) else {
            surroundings.onlyOpens = false
            surroundings.isInADocument = false
            return
        }
        // Nothing is written yet, so the place being a conversation says nothing of the press that only opens where to write.
        if surroundings.onlyOpens, OpeningButton.kind(of: element) != nil { sensitiveFlows.remove(.messaging) }
        if surroundings.isInADocument { returnSendsNothing = true }
    }
}
