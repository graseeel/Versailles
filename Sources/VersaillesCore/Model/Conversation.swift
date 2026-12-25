import Foundation

/// An application explicitly tagged by the user with `@` in text input.
///
/// Only the applications chosen by the user travel with the transcript; the
/// installed-application catalog itself stays local on the Mac.
public struct MentionedApplication: Hashable, Codable, Sendable {
    public var bundleID: String
    public var displayName: String

    public init(bundleID: String, displayName: String) {
        self.bundleID = bundleID
        self.displayName = displayName
    }
}

/// One transcript update for a user utterance.
public struct Transcript: Hashable, Codable, Sendable {
    public var id: UUID
    public var text: String
    public var isFinal: Bool
    public var locale: String
    public var confidence: Double?
    public var startedAt: Date
    public var updatedAt: Date
    public var providerID: String
    /// Applications explicitly tagged with `@` by the user (only the chosen ones, never the full catalog).
    public var mentionedApplications: [MentionedApplication]
    /// Whether the person called the assistant for these words (shortcut, keyboard) or it only overheard them.
    public var origin: RequestOrigin
    /// Set for the words of a conversation the person opened to be listened to, and for no others: whether this Mac was
    /// playing sound while they were said.
    public var conversation: ConversationSound?
    /// Whether this Mac was playing sound at some moment while these words were said, or just before; nil when nobody
    /// watched. A voice message that ends with its own sentence is silent by the time the words are read.
    public var soundWhileSaid: Bool?
    /// Words of a microphone left open that whoever opened it already judged to be for the assistant. It says what they
    /// are, not who said them (`speaker(soundPlaying:)`).
    public var isJudgedRequest: Bool
    /// A partial published because the person stopped talking: the words so far are a whole stretch, and the planner
    /// may start on them at once. False when the recognizer does not say.
    public var endsSegment: Bool
    /// These words hold what the turn just before already did, because it ran while they were still being said ("pausa a
    /// música", then "… quando acabar"): the request is whole, and that part is not done again.
    public var continuesLastAction = false
    /// When each word started, and then when the last one ended, on the clock of `AudioChunk.hostTimeNanos`; nil when the
    /// recognizer does not say. A word's time may have the pause before it. Only good while the audio is fresh: never
    /// written down.
    public var wordTimes: [UInt64]?
    /// Set only by who measured these words, and never written down. Of somebody near this Mac
    /// (`MeasuredVoice.isSomebodyNear`), they are read as words said in silence, by whoever decides whether they are for the
    /// assistant and by the safety gate. Nil: nobody can tell.
    public var measured: MeasuredVoice?
    /// Set only for words with no name said right after an exchange, and never written down.
    public var goesOn: GoingOn?

    /// `origin`: when not given, the keyboard provider's text is typed and anything else is overheard speech.
    public init(
        id: UUID,
        text: String,
        isFinal: Bool,
        locale: String,
        confidence: Double? = nil,
        startedAt: Date,
        updatedAt: Date,
        providerID: String,
        mentionedApplications: [MentionedApplication] = [],
        origin: RequestOrigin? = nil,
        conversation: ConversationSound? = nil,
        endsSegment: Bool = false,
        soundWhileSaid: Bool? = nil,
        isJudgedRequest: Bool = false,
        wordTimes: [UInt64]? = nil
    ) {
        self.id = id
        self.text = text
        self.isFinal = isFinal
        self.locale = locale
        self.confidence = confidence
        self.startedAt = startedAt
        self.updatedAt = updatedAt
        self.providerID = providerID
        self.mentionedApplications = mentionedApplications
        self.endsSegment = endsSegment
        self.origin = origin ?? Self.defaultOrigin(providerID: providerID)
        self.conversation = conversation
        self.soundWhileSaid = soundWhileSaid
        self.isJudgedRequest = isJudgedRequest
        self.wordTimes = wordTimes
    }

    /// The person called the assistant for these words, so they are a request whatever their first word: a deliberate
    /// origin, or a conversation the person opened, with nothing else on this Mac to be heard. Words already judged count too.
    public var isDeliberate: Bool { origin.isDeliberate || conversation == .silence || isJudgedRequest }

    /// They were said over sound, and nobody measured that they did not come from it.
    public var mayBeTheLoudspeaker: Bool { !isMeasuredNear && (conversation == .playing || soundWhileSaid == true) }

    /// Nothing of this Mac could be heard while they were said: nothing played, or it was measured that only silence did. Not
    /// the same as `soundWhileSaid != true`, which nobody may have watched.
    public var wasSaidInSilence: Bool { soundWhileSaid == false || measured == .silence }

    private var isMeasuredNear: Bool { measured?.isSomebodyNear == true }

    /// Who may have said the words, for the safety gate. A conversation the person opened knows what it heard them
    /// over; for the rest, `soundPlaying` as in `RequestOrigin.speaker(soundPlaying:)`. Sound heard while they were said
    /// counts even when it is over by now, unless they were measured. Somebody in the room of an open conversation, over
    /// sound, is anyone: what plays may have led them to speak, or spoken with them. Words that may be for somebody else are
    /// overheard at most, even when the model takes them: nobody but the model says that they are a request.
    public func speaker(soundPlaying: Bool?) -> RequestSpeaker {
        let speaker = whoSpoke(soundPlaying: soundPlaying)
        return goesOn == .perhaps ? speaker.lessTrusted(.overheard) : speaker
    }

    private func whoSpoke(soundPlaying: Bool?) -> RequestSpeaker {
        switch (conversation, measured) {
        case (.silence, _), (.playing, .silence): .person
        // Nobody proved who spoke. That what they ask for is here (`TargetHere`) makes it an order, and a video may still have given it:
        // it asks what the loudspeaker's would, and is approved like it, with the sound over by then too.
        case (_, let measured?) where measured.isInDoubt && isJudgedRequest: .loudspeaker
        case (.playing, .room): .anyone
        case (.playing, _): .loudspeaker
        case (nil, _) where isMeasuredNear: origin.speaker(soundPlaying: false)
        // Nobody looked whether this Mac was playing: that is not silence.
        case (nil, _) where origin == .openMicrophone && soundWhileSaid == nil && soundPlaying == nil: .overheard
        case (nil, _): origin.speaker(soundPlaying: soundWhileSaid == true ? true : soundPlaying)
        }
    }

    private static func defaultOrigin(providerID: String) -> RequestOrigin {
        providerID == FastPathEngine.typedProviderID ? .typed : .openMicrophone
    }

    private enum CodingKeys: String, CodingKey {
        case id, text, isFinal, locale, confidence, startedAt, updatedAt, providerID, mentionedApplications, origin
        case conversation, endsSegment, continuesLastAction, soundWhileSaid, isJudgedRequest
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        text = try container.decode(String.self, forKey: .text)
        isFinal = try container.decode(Bool.self, forKey: .isFinal)
        locale = try container.decode(String.self, forKey: .locale)
        confidence = try container.decodeIfPresent(Double.self, forKey: .confidence)
        startedAt = try container.decode(Date.self, forKey: .startedAt)
        updatedAt = try container.decode(Date.self, forKey: .updatedAt)
        providerID = try container.decode(String.self, forKey: .providerID)
        mentionedApplications = try container.decodeIfPresent([MentionedApplication].self, forKey: .mentionedApplications) ?? []
        endsSegment = try container.decodeIfPresent(Bool.self, forKey: .endsSegment) ?? false
        continuesLastAction = try container.decodeIfPresent(Bool.self, forKey: .continuesLastAction) ?? false
        origin = try container.decodeIfPresent(RequestOrigin.self, forKey: .origin)
            ?? Self.defaultOrigin(providerID: providerID)
        conversation = try container.decodeIfPresent(ConversationSound.self, forKey: .conversation)
        soundWhileSaid = try container.decodeIfPresent(Bool.self, forKey: .soundWhileSaid)
        isJudgedRequest = try container.decodeIfPresent(Bool.self, forKey: .isJudgedRequest) ?? false
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(text, forKey: .text)
        try container.encode(isFinal, forKey: .isFinal)
        try container.encode(locale, forKey: .locale)
        try container.encodeIfPresent(confidence, forKey: .confidence)
        try container.encode(startedAt, forKey: .startedAt)
        try container.encode(updatedAt, forKey: .updatedAt)
        try container.encode(providerID, forKey: .providerID)
        if !mentionedApplications.isEmpty {
            try container.encode(mentionedApplications, forKey: .mentionedApplications)
        }
        if origin != Self.defaultOrigin(providerID: providerID) {
            try container.encode(origin, forKey: .origin)
        }
        try container.encodeIfPresent(conversation, forKey: .conversation)
        if endsSegment { try container.encode(endsSegment, forKey: .endsSegment) }
        if continuesLastAction { try container.encode(true, forKey: .continuesLastAction) }
        try container.encodeIfPresent(soundWhileSaid, forKey: .soundWhileSaid)
        if isJudgedRequest { try container.encode(isJudgedRequest, forKey: .isJudgedRequest) }
    }
}

/// The user-visible state of the agent.
public enum AgentState: String, CaseIterable, Hashable, Codable, Sendable {
    case idle
    case listening
    case thinking
    case acting
    case awaitingConfirmation
    case interrupted
    case error
}

/// The source that interrupted the agent.
public enum InterruptSource: String, CaseIterable, Hashable, Codable, Sendable {
    case voice
    case text
    case escapeKey
    /// The global shortcut pressed again while a request runs.
    case shortcut
    case userMouse
    case userKeyboard
    case ui
    case safety
}

/// A request for user confirmation before executing a risky step.
public struct ConfirmationRequest: Hashable, Codable, Sendable {
    public var id: UUID
    public var summary: String
    /// `summary` with text of the screen in it, when there is some: only for what is drawn on this Mac. It is not encoded, and
    /// goes to no voice, event or report.
    public var shown: String?
    public var risk: RiskLevel
    public var step: ActionStep
    public var expiresAt: Date

    /// The question as it is drawn.
    public var onScreen: String { shown ?? summary }

    private enum CodingKeys: String, CodingKey { case id, summary, risk, step, expiresAt }

    public init(id: UUID, summary: String, risk: RiskLevel, step: ActionStep, expiresAt: Date) {
        self.id = id
        self.summary = summary
        self.risk = risk
        self.step = step
        self.expiresAt = expiresAt
    }
}

/// A system permission required by the agent.
public enum Permission: String, CaseIterable, Hashable, Codable, Sendable {
    case screenRecording
    case accessibility
    case microphone
    case speechRecognition
    case inputMonitoring
}

/// The state of one system permission.
public enum PermissionStatus: String, CaseIterable, Hashable, Codable, Sendable {
    case granted
    case denied
    case notDetermined
    case restricted
    case unknown
}
