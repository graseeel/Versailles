import AppKit
import Observation
import VersaillesCore
import VersaillesRuntime

/// Observable state and commands for the unified invocation panel.
@MainActor @Observable public final class InvocationPanelModel {
    /// `failed` shows `announcement` as an error for a moment before the panel closes.
    public enum Phase: Equatable { case hidden, ready, listening, typing, submitting, failed }

    public private(set) var phase: Phase = .hidden
    public private(set) var mode: InvocationMode = .unified
    public private(set) var announcement: String? = nil
    /// A question of the assistant written over the typing field while it waits for the answer.
    public private(set) var question: String? = nil
    public private(set) var audioLevel: Double = 0
    /// How the pill listens when it only listens: no typing field, the words being heard in its place.
    public enum Listening: Equatable { case held, open }
    public internal(set) var listening: Listening?
    /// The words being said, as the recognizer has them now.
    public private(set) var heard = ""
    /// `heard` came after `announcement`: the pill shows the words, and not the older notice.
    private var heardIsNewest = false
    @ObservationIgnored private var noticedAt: ContinuousClock.Instant?
    /// What was just done stays readable at least this long under someone who goes on talking.
    static let noticeHold: Duration = .milliseconds(900)

    /// The pill shows a call whose words are still being said (``EarlyCallPill``). Whatever opens it next goes on from it.
    public private(set) var isEarlyCall = false
    /// That pill is going away.
    private(set) var isLeaving = false
    /// The shortcut was pressed while the words of the request before still become text.
    private(set) var isStillTranscribing = false

    /// Somebody called and what they asked was not understood: this opening asks for it again, in the place of "Pode falar", until
    /// the first word.
    private var asksAgain = false
    /// Right after the opening, which starts from nothing. Returns the line, for who does not see it.
    public func askAgain() -> String {
        asksAgain = true
        return MentionPanelStrings.sayItAgain()
    }

    /// The line of the typing field that teaches the shortcut (`TalkHint`), and whether a click there can listen.
    public private(set) var talkHint: String?
    public private(set) var canTalk = false
    @ObservationIgnored private var talkAction: () -> Void = {}
    @ObservationIgnored private var learnedToTalk: () -> Void = {}

    /// `talk`: starts listening in the place of the typing field; nil without a voice chosen.
    public func offerTalk(hint: String?, learned: @escaping () -> Void = {}, talk: (() -> Void)?) {
        talkHint = hint
        canTalk = talk != nil
        learnedToTalk = learned
        talkAction = talk ?? {}
    }

    public func talk() { if listensInstead { talkAction() } }

    /// Only the typing field: a question of the assistant waits for its answer, and listening would take it away.
    var offersTalk: Bool { (phase == .typing || mode == .textOnly) && phase != .hidden && canTalk && question == nil }
    /// With something written it waits: listening closes the field, and the text would be lost.
    public var listensInstead: Bool { offersTalk && draft.isEmpty }

    /// Whether the typing field gives its place to a call by name: with nothing written, or the text would be lost. A question of
    /// the assistant holds the request that asked, so over one only its answer passes (`isAnswer`).
    public func givesWay(to call: WakeActivation, isAnswer: (_ request: String) -> Bool) -> Bool {
        guard phase == .typing, draft.isEmpty, call.phrase != nil || call.isByTheSound else { return false }
        // Only the name: with no voice chosen, what opens is this same field.
        guard let request = call.request else { return offersTalk }
        return question == nil || isAnswer(request)
    }

    /// A request was said with the shortcut held: the line did its work.
    func talkedWithTheShortcut() {
        talkHint = nil
        learnedToTalk()
    }

    func stillTranscribing(_ still: Bool) {
        if isStillTranscribing != still { isStillTranscribing = still }
    }

    var showsLiveWords: Bool { listening != nil && (phase == .ready || phase == .listening) }
    /// What the line says when it does not show the words: "Pode falar" before the first, else the latest notice.
    var liveNote: String? {
        if heardIsNewest { return nil }
        guard let announcement, !Self.openingAnnouncements.contains(announcement) else {
            return asksAgain ? MentionPanelStrings.sayItAgain() : MentionPanelStrings.speakNow()
        }
        return announcement
    }

    private static let openingAnnouncements: Set<String> = [
        InvocationConfiguration.Announcements.unifiedReady, InvocationConfiguration.Announcements.voiceOnlyReady,
        InvocationConfiguration.Announcements.textOnlyReady, HeldAnswer.speakNow,
    ]

    /// A partial or the final of the words being said.
    func hear(_ text: String, now: ContinuousClock.Instant = .now) {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        asksAgain = false
        heard = text
        if let noticedAt, noticedAt.duration(to: now) < Self.noticeHold { return }
        heardIsNewest = true
    }

    /// The name was heard: the pill of an open listening, with the request so far.
    func showEarlyCall(_ words: String?) {
        if !isEarlyCall {
            resetComposer()
            listening = .open
            update(phase: .listening, mode: .voiceOnly, announcement: nil, audioLevel: 0)
            isEarlyCall = true
        }
        isLeaving = false
        hear(words ?? "")
    }

    func showEarlyLevel(_ level: Float) {
        guard isEarlyCall, !isLeaving else { return }
        audioLevel = min(max(Double(level), 0), 1)
    }

    func earlyCallLeaves() {
        guard isEarlyCall else { return }
        isLeaving = true
    }

    func earlyCallLeft() {
        guard isEarlyCall else { return }
        forgetHeard()
        update(phase: .hidden, mode: mode, announcement: nil, audioLevel: 0)
    }

    public var draft: String = "" {
        didSet {
            guard !suppressDraftSideEffects else { return }
            composer.setPlainText(draft)
            mentionedApplications = []
            desiredCursorUTF16Offset = draft.utf16.count
            composerRevision &+= 1
            refreshMentionTrigger(cursorUTF16Offset: draft.utf16.count)
            draftChanged?(draft)
        }
    }

    /// Applications explicitly tagged by the user with `@` in the current draft.
    public private(set) var mentionedApplications: [MentionedApplication] = []
    /// Pure document backing the inline mention text editor.
    public private(set) var composer = AppMentionComposer()
    /// Monotonic counter bumped on programmatic edits so the rich text view syncs without feedback loops.
    public private(set) var composerRevision: UInt64 = 0
    /// Caret offset requested after a programmatic composer update.
    public private(set) var desiredCursorUTF16Offset: Int? = nil

    /// Current filtered `@` application suggestions (at most 6).
    public private(set) var mentionSuggestions: [InstalledApp] = []
    /// Highlighted row index in `mentionSuggestions`.
    public var selectedMentionIndex: Int = 0
    /// Whether the `@` application picker popover is currently visible.
    public private(set) var isMentionPickerOpen: Bool = false
    /// Active filter query after `@` while the picker is open.
    public private(set) var mentionQuery: String? = nil

    /// Local catalog of installed applications; never leaves this Mac as a list.
    @ObservationIgnored public var installedApplications: InstalledAppsCatalog?
    /// Existing icon cache backed by `NSWorkspace.shared.icon(forFile:)`.
    @ObservationIgnored public let iconLoader: InstalledApplicationIconLoader

    @ObservationIgnored var draftChanged: ((String) -> Void)?
    @ObservationIgnored var mentionPickerChanged: ((Bool) -> Void)?
    @ObservationIgnored private var submitAction: () -> Void = {}
    @ObservationIgnored private var cancelAction: () -> Void = {}
    @ObservationIgnored private var suppressDraftSideEffects = false
    @ObservationIgnored private var activeTrigger: AppMentionTrigger? = nil
    @ObservationIgnored private var dismissedAnchorUTF16Offset: Int? = nil
    @ObservationIgnored private var cachedFilterSnapshot: [InstalledApp]? = nil
    @ObservationIgnored private var cachedFilter: AppMentionFilter? = nil
    /// Count of catalog reads performed during `@` filtering, exposed for performance tests.
    @ObservationIgnored var catalogLookupCountForTesting: Int = 0

    public init(
        installedApplications: InstalledAppsCatalog? = nil,
        iconLoader: InstalledApplicationIconLoader = InstalledApplicationIconLoader()
    ) {
        self.installedApplications = installedApplications
        self.iconLoader = iconLoader
    }

    public func submit() { submitAction() }
    public func cancel() { cancelAction() }

    func configure(
        draftChanged: @escaping (String) -> Void,
        submit: @escaping () -> Void,
        cancel: @escaping () -> Void
    ) {
        self.draftChanged = draftChanged
        submitAction = submit
        cancelAction = cancel
    }

    /// Synchronizes edits originating from the inline rich text view without bouncing back to it.
    public func updateFromEditor(
        rawText: String,
        mentions: [MentionedApplication],
        cursorUTF16Offset: Int
    ) {
        composer.replace(rawText: rawText, mentions: mentions)
        mentionedApplications = mentions
        let serialized = composer.serializedText
        if draft != serialized {
            suppressDraftSideEffects = true
            draft = serialized
            suppressDraftSideEffects = false
        }
        desiredCursorUTF16Offset = cursorUTF16Offset
        refreshMentionTrigger(cursorUTF16Offset: cursorUTF16Offset)
        draftChanged?(serialized)
    }

    /// Updates mention trigger state when the caret moves without text changes.
    public func updateCursor(utf16Offset: Int) {
        desiredCursorUTF16Offset = utf16Offset
        refreshMentionTrigger(cursorUTF16Offset: utf16Offset)
    }

    /// Moves the highlighted suggestion up or down, wrapping around the visible list.
    public func moveMentionSelection(delta: Int) {
        guard isMentionPickerOpen, !mentionSuggestions.isEmpty else { return }
        let count = mentionSuggestions.count
        selectedMentionIndex = ((selectedMentionIndex + delta) % count + count) % count
    }

    /// Confirms the currently highlighted application suggestion, turning `@query` into an inline mention pill.
    @discardableResult
    public func confirmSelectedMention() -> InstalledApp? {
        guard isMentionPickerOpen, mentionSuggestions.indices.contains(selectedMentionIndex) else {
            return nil
        }
        let chosen = mentionSuggestions[selectedMentionIndex]
        guard selectMention(chosen) else { return nil }
        return chosen
    }

    /// Replaces the active `@query` with an inline mention pill for `app`.
    @discardableResult
    public func selectMention(_ app: InstalledApp) -> Bool {
        guard let trigger = activeTrigger else { return false }
        let mention = MentionedApplication(bundleID: app.bundleID, displayName: app.displayName)
        // Which app was tagged, never the words of the request around it.
        ShortcutTrace.log("mention tagged app=\(app.displayName) bundle=\(app.bundleID)")
        let newCursor = composer.insertMention(mention, replacing: trigger)
        mentionedApplications = composer.mentions
        let serialized = composer.serializedText
        suppressDraftSideEffects = true
        draft = serialized
        suppressDraftSideEffects = false
        desiredCursorUTF16Offset = newCursor
        composerRevision &+= 1
        dismissedAnchorUTF16Offset = nil
        closeMentionPicker(clearCache: true)
        draftChanged?(serialized)
        return true
    }

    /// Handles Escape: closes the `@` list without closing the panel when open.
    /// Returns `true` when Escape was consumed by the list.
    public func handleEscape() -> Bool {
        guard isMentionPickerOpen else { return false }
        dismissedAnchorUTF16Offset = activeTrigger?.anchorUTF16Offset
        closeMentionPicker(clearCache: true)
        return true
    }

    /// Deletes one character or an entire mention pill before `cursorUTF16Offset` (atomic Backspace).
    @discardableResult
    public func deleteBackwardProgrammatically(cursorUTF16Offset: Int? = nil) -> Int {
        let targetCursor = cursorUTF16Offset ?? desiredCursorUTF16Offset ?? composer.rawText.utf16.count
        let newCursor = composer.deleteBackward(cursorUTF16Offset: targetCursor)
        mentionedApplications = composer.mentions
        let serialized = composer.serializedText
        suppressDraftSideEffects = true
        draft = serialized
        suppressDraftSideEffects = false
        desiredCursorUTF16Offset = newCursor
        composerRevision &+= 1
        refreshMentionTrigger(cursorUTF16Offset: newCursor)
        draftChanged?(serialized)
        return newCursor
    }

    /// Clears draft text, mentions, picker state, and any cached filter index.
    /// The words shown are over: the next ones start from an empty line.
    func forgetHeard() {
        heard = ""
        heardIsNewest = false
    }

    public func resetComposer() {
        forgetHeard()
        asksAgain = false
        noticedAt = nil
        composer = AppMentionComposer()
        mentionedApplications = []
        suppressDraftSideEffects = true
        draft = ""
        suppressDraftSideEffects = false
        desiredCursorUTF16Offset = 0
        dismissedAnchorUTF16Offset = nil
        composerRevision &+= 1
        closeMentionPicker(clearCache: true)
    }

    /// Returns the macOS application icon using the existing `InstalledApplicationIconLoader` cache.
    public func icon(for app: InstalledApp) -> NSImage? {
        iconLoader.icon(for: app)
    }

    /// Returns the macOS application icon for an already-tagged mention pill.
    public func icon(for mention: MentionedApplication) -> NSImage? {
        if let installed = installedApplications?.snapshot().first(where: {
            $0.bundleID.caseInsensitiveCompare(mention.bundleID) == .orderedSame
        }) {
            return iconLoader.icon(for: installed)
        }
        if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: mention.bundleID) {
            let fallback = InstalledApp(displayName: mention.displayName, bundleID: mention.bundleID, path: url.path)
            return iconLoader.icon(for: fallback)
        }
        return nil
    }

    /// An error to show in the pill when no invocation could be opened (permissions, recognizer, session).
    public func showFailure(_ message: String) {
        update(phase: .failed, mode: mode, announcement: message, audioLevel: 0)
    }

    /// Writes the assistant's question over the typing field, or takes it away (nil).
    public func showQuestion(_ question: String?) {
        self.question = question
    }

    public func clearFailure() {
        guard phase == .failed else { return }
        update(phase: .hidden, mode: mode, announcement: nil, audioLevel: 0)
    }

    func update(
        phase: Phase,
        mode: InvocationMode,
        announcement: String?,
        audioLevel: Double
    ) {
        self.phase = phase
        self.mode = mode
        isEarlyCall = false
        isLeaving = false
        if phase != .submitting { stillTranscribing(false) }
        if announcement != self.announcement {
            heardIsNewest = false
            noticedAt = announcement.map(Self.openingAnnouncements.contains) == false ? .now : nil
        }
        self.announcement = announcement
        self.audioLevel = audioLevel
    }

    // MARK: - Mention Picker Internals

    private func refreshMentionTrigger(cursorUTF16Offset: Int) {
        guard let trigger = composer.activeTrigger(cursorUTF16Offset: cursorUTF16Offset) else {
            dismissedAnchorUTF16Offset = nil
            if isMentionPickerOpen || activeTrigger != nil {
                closeMentionPicker(clearCache: true)
            }
            return
        }

        if let dismissed = dismissedAnchorUTF16Offset, dismissed == trigger.anchorUTF16Offset {
            activeTrigger = trigger
            if isMentionPickerOpen {
                closeMentionPicker(clearCache: true)
            }
            return
        }
        dismissedAnchorUTF16Offset = nil

        guard let catalog = installedApplications else {
            activeTrigger = trigger
            if isMentionPickerOpen {
                closeMentionPicker(clearCache: true)
            }
            return
        }

        let previousQuery = mentionQuery
        activeTrigger = trigger
        mentionQuery = trigger.query

        let filter = currentMentionFilter(from: catalog)
        let results = filter.filter(query: trigger.query, limit: AppMentionFilter.defaultLimit)
        mentionSuggestions = results

        if results.isEmpty {
            selectedMentionIndex = 0
        } else if previousQuery != trigger.query || selectedMentionIndex >= results.count {
            selectedMentionIndex = 0
        }

        if !isMentionPickerOpen {
            isMentionPickerOpen = true
            mentionPickerChanged?(true)
        }
    }

    private func currentMentionFilter(from catalog: InstalledAppsCatalog) -> AppMentionFilter {
        catalogLookupCountForTesting += 1
        let apps = catalog.snapshot()
        if let cachedFilter, cachedFilterSnapshot == apps {
            return cachedFilter
        }
        let built = AppMentionFilter(apps: apps)
        cachedFilterSnapshot = apps
        cachedFilter = built
        return built
    }

    private func closeMentionPicker(clearCache: Bool) {
        let wasOpen = isMentionPickerOpen
        isMentionPickerOpen = false
        mentionSuggestions = []
        mentionQuery = nil
        selectedMentionIndex = 0
        activeTrigger = nil
        if clearCache {
            cachedFilter = nil
            cachedFilterSnapshot = nil
        }
        if wasOpen {
            mentionPickerChanged?(false)
        }
    }
}
