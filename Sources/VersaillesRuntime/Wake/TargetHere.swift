import Foundation
import VersaillesCore
import VersaillesPlatform

/// The titles of the tabs open in an app's window, for one that keeps its strip from Accessibility. It only reads: nothing
/// opens, and nothing is pressed.
public protocol OpenTabsReading: Sendable {
    func openTabs(of app: AppRef, within limit: Duration) async -> [String]
}

/// Whether what an order is about is on this Mac now: the tab it names is open, the app it names is running, the item or the
/// button it points at is in sight.
///
/// Asked of words heard over this Mac's own sound that the microphone could prove neither way (`MeasuredVoice.isInDoubt`). A
/// film gives orders too ("fecha a porta", "abre o segundo envelope"), to whoever is in it, and what they are about is not
/// here. An order that names nothing ("fecha a janela") proves nothing: there always is one.
///
/// It is a proof only of the whole order. A tab is not what is written or bought in it, an app is not the address opened in it, and
/// a video speaks of its own page. Even so the order may be a video's: the safety gate takes it for one (`RequestSpeaker.loudspeaker`).
///
/// The words come first, so nothing is read for talk. The screen is read once, on this Mac, only to compare names: nothing of
/// it is kept, written in a log or sent.
public struct TargetHere: Sendable {
    enum Target: Hashable {
        /// "Fecha a aba do clube".
        case tab(String)
        /// "Fecha aquela aba do clube pra mim": the name is somewhere in the sentence.
        case tabNamedIn([String])
        /// "Fecha o clube": the page, a tab or the app, which only the screen tells.
        case closed
        /// `isOnlyBrought`: it comes to the front, and nothing is pressed in it, as to be closed or hidden.
        case application(String, isOnlyBrought: Bool)
        /// "Abre o segundo".
        case item(OrdinalReference)
        /// "Clica em continuar": the words that may be written on it.
        case control(String)
        /// "Envia a mensagem": the button that does it.
        case button(order: String)
    }

    /// Past this the words are left as they were: somebody waits for the pill, or for nothing at all.
    static let limit = Duration.milliseconds(500)
    /// Whoever pressed a key less than this many seconds ago is still writing.
    static let stillWriting = 3.0
    private static let nothingInSight = AccessibilitySnapshot(app: AppRef(bundleID: "", name: "", pid: 0), elements: [], capturedAt: .distantPast)

    private let applications: any FastPathApplicationResolving
    private let reader: any AccessibilityReader
    private let tabs: (any OpenTabsReading)?
    private let secondsSinceLastKey: @Sendable () -> Double?
    var clock = RouterClock.continuous

    /// `secondsSinceLastKey`: since the person last pressed a key, in any app; nil where nobody can tell. Asked only when an app
    /// would come in front of a long text.
    public init(applications: any FastPathApplicationResolving, reader: any AccessibilityReader, tabs: (any OpenTabsReading)? = nil,
                secondsSinceLastKey: @escaping @Sendable () -> Double? = { nil }) {
        self.applications = applications
        self.reader = reader
        self.tabs = tabs
        self.secondsSinceLastKey = secondsSinceLastKey
    }

    /// `measured`: what the microphone says of the words. When some of them were being played (`mixed`), only the name of an open
    /// tab is more than a video says by chance. Nil: nobody could measure them. They pass by the name of what they open or close
    /// (`FastPathEngine.opensOrClosesByName`), and this only says whether that leaves alone whoever is writing.
    public func isHere(for request: String, measured: MeasuredVoice?, fastPath: FastPathEngine, locale: String) async -> Bool {
        guard let measured else { return await leavesTheWritingAlone(request, fastPath: fastPath, locale: locale) }
        guard measured.isInDoubt else { return false }
        let heard = Self.asObeyed(request, measured: measured, locale: locale)
        guard let target = Self.target(of: heard, fastPath: fastPath) else { return false }
        switch target {
        case .tab, .tabNamedIn: break
        case _ where measured == .mixed: return false
        case let .application(name, isOnlyBrought):
            guard let app = applications.resolveExactApplication(named: name), applications.isApplicationRunning(bundleID: app.bundleID) == true else { return false }
            return await inTime { await !takesFromAField(bringing: app.bundleID, goesByTheKeys: isOnlyBrought) }
        default: break
        }
        return await inTime { await isInSight(target, of: heard, fastPath: fastPath) }
    }

    /// The words as they will be read if they pass: nothing else may be found for them.
    private static func asObeyed(_ request: String, measured: MeasuredVoice?, locale: String) -> Transcript {
        let now = Date()
        var heard = Transcript(id: UUID(), text: request, isFinal: true, locale: locale, startedAt: now, updatedAt: now,
                               providerID: "apple-speech", origin: .openMicrophone, soundWhileSaid: true, isJudgedRequest: measured != nil)
        heard.measured = measured
        return heard
    }

    /// What the words are about, by the grammar alone; nil for talk, and for an order that names nothing.
    static func target(of heard: Transcript, fastPath: FastPathEngine) -> Target? {
        let decision = fastPath.evaluate(transcript: heard, sessionOpen: true, snapshot: nothingInSight, lastActionLine: nil)
        guard decision.remainder == nil else { return nil }
        switch decision.intent {
        case let .closeTab(name): return .tab(name)
        case .close: return .closed
        default: break
        }
        // It comes to the front first, whatever is done with it: to be closed, or hidden. An address asked for in the same breath is
        // not the app's, and an advertisement gives one all the time.
        if case let .openApplication(name)? = decision.actions.first {
            let others = decision.actions.dropFirst()
            return others.allSatisfy { if case .press = $0 { true } else { false } } ? .application(name, isOnlyBrought: others.isEmpty) : nil
        }
        // A question about a page is no order, and neither is a like or a share, which a video asks for all the time.
        guard decision.actions.isEmpty, CalledByName.opensWithAnOrder(heard.text) else { return nil }
        if let item = OrdinalReference.parse(heard.text) { return .item(item) }
        if let position = OrdinalReference.position(alone: heard.text) { return .item(OrdinalReference(position: position, noun: .item)) }
        if OpenMicrophoneFilter.hasAConsequence(heard.text) { return .button(order: heard.text) }
        let words = TabStrip.words(heard.text)
        if !words.dropFirst().filter(calledATab.contains).isEmpty { return movesATab(words) ? .tabNamedIn(words) : nil }
        return OpenMicrophoneFilter.mayBeNamed(heard.text).flatMap { $0.isPointed ? .control($0.words) : nil }
    }

    /// What people call a tab, in the sentences the grammar leaves to the models.
    private static let calledATab: Set<String> = ["aba", "guia", "separador", "pagina", "site", "tab", "page", "website"]

    /// Whether the verb is one the tab grammar goes to a tab with, or closes it. What is bought, written or accepted "na página do
    /// clube" is not the page, and the video in it says that name all the time.
    private static func movesATab(_ words: [String]) -> Bool {
        LocalTargetWords.trimCourtesy(words).first.map { TabCommands.parse(words: [$0, "aba", "do", "clube"]) != nil } == true
    }

    /// Whether the sentence goes to the tab called `title`, or closes it, and asks for nothing more: not "abre o site do clube e escreve oi".
    private static func isOnlyAbout(_ title: String, _ words: [String]) -> Bool {
        let order = LocalTargetWords.trimCourtesy(words)
        guard let name = place(of: title, in: order) else { return false }
        let rest = Array((order[..<name.lowerBound] + order[name.upperBound...]).dropFirst())
        return !rest.indices.contains { at in
            // "Fecha para mim aquela aba" stops nothing.
            ["e", "and"].contains(rest[at]) || rest[at] != "para" && CalledByName.opensWithAnOrder(rest[at...].joined(separator: " "))
        }
    }

    /// Whether the sentence has the name of `title` in it: two words in a row that say something, or all of one of its parts.
    static func names(_ title: String, in words: [String]) -> Bool { place(of: title, in: words) != nil }

    /// The longest of them.
    private static func place(of title: String, in words: [String]) -> Range<Int>? {
        PageName.titleParts(of: title).filter { part in part.contains { $0.count > 2 && !calledATab.contains($0) } }.flatMap { part in
            part.indices.flatMap { start in
                part.indices[start...].flatMap { end -> [Range<Int>] in
                    let run = Array(part[start...end]), isWhole = run.count == part.count
                    guard isWhole || run.count(where: { $0.count > 3 }) > 1 else { return [] }
                    return words.indices.filter { words[$0...].starts(with: run) }.map { $0..<($0 + run.count) }
                }
            }
        }.max { $0.count < $1.count }
    }

    private func isInSight(_ target: Target, of heard: Transcript, fastPath: FastPathEngine) async -> Bool {
        var query = AccessibilityQuery(maxElements: 500, maxDepth: 32, interactiveOnly: false, includeOffscreen: false)
        // Only the controls of a page, and nothing a step points at: the reading waits for no other.
        query.controlsOnly = true
        query.record = .nothing
        guard let screen = try? await reader.snapshot(query), !Task.isCancelled else { return false }
        switch target {
        case let .tab(name):
            let asked = TabStrip.words(name)
            return await isATab(of: screen) { TabStrip.score(title: $0, name: asked) > 0 }
        case let .tabNamedIn(words): return await isATab(of: screen) { Self.isOnlyAbout($0, words) }
        case .closed:
            let decision = fastPath.evaluate(transcript: heard, sessionOpen: true, snapshot: screen, lastActionLine: nil)
            guard case let .close(asked) = decision.intent else { return false }
            if NamedCloseFinder.find(asked, on: screen) != nil { return true }
            return await isATab(of: screen) { PageName.isNamed($0, asked.words, isSite: asked.site != nil) }
        case .application: return false
        case let .item(item):
            let shown = Self.withoutThePlayer(screen)
            return switch OrdinalTargeting().resolve(item, on: shown) {
            case .target: true
            case let .ambiguous(candidates, _): !candidates.isEmpty && candidates.count >= item.position
            // Videos among other results: something is there to count, and the model tells what.
            case .noCandidates: [.result, .item].contains(item.noun) && OrdinalTargeting.isOfAnotherList(on: shown) && OrdinalTargeting.playable(in: shown).count >= item.position
            case .tooFew: false
            }
        case let .control(words): return NamedInFront.isNamed((words, true), on: Self.withoutThePlayer(screen))
        case let .button(order):
            return Self.withoutThePlayer(screen).elements.contains { element in
                element.role == .button && element.isEnabled
                    && LocalTargetWords.visibleText(element).map { OpenMicrophoneFilter.isAsked(by: order, button: $0) } == true
            }
        }
    }

    /// The window in front as somebody else could not speak of it: a video talks about its own page all the time ("clica em
    /// inscrever-se", "abre o primeiro link"), so where one plays only the tabs of the window are left.
    private static func withoutThePlayer(_ screen: AccessibilitySnapshot) -> AccessibilitySnapshot {
        guard PlayerOnScreen.isPlainlyThere(among: screen.elements) else { return screen }
        var others = screen
        others.elements = TabStrip.strips(in: screen).filter { !$0.isInPage }.flatMap(\.tabs)
        return others
    }

    /// Whether what the words open may come in front now. Nothing is read for words that open nothing.
    private func leavesTheWritingAlone(_ request: String, fastPath: FastPathEngine, locale: String) async -> Bool {
        let heard = Self.asObeyed(request, measured: nil, locale: locale)
        switch fastPath.evaluate(transcript: heard, sessionOpen: true, snapshot: Self.nothingInSight, lastActionLine: nil).actions.first {
        case let .openApplication(name):
            let app = applications.resolveExactApplication(named: name)
            return await inTime { await !takesFromAField(bringing: app?.bundleID, goesByTheKeys: true) }
        // A new page takes the place of the one in front, in the same browser too.
        case .openURL: return await inTime { await !takesFromAField(bringing: nil, goesByTheKeys: true) }
        default: return true
        }
    }

    /// Whether the app would come in front of a field with something written in it, and take the keys of whoever is filling it in.
    /// What is typed in a search is there to be left. What a password holds is not read, so there it may always be half written.
    /// `goesByTheKeys`: a note, a document or a terminal has something in it all day, and only the last key says whether somebody
    /// is writing there. Without it, or with nobody to tell, somebody may be.
    private func takesFromAField(bringing bundleID: String?, goesByTheKeys: Bool) async -> Bool {
        guard let front = try? await reader.frontmostApplication(), front.bundleID != bundleID,
              let field = (try? await reader.focusedElementNow(in: front)).flatMap({ $0 }) else { return false }
        if WrittenFieldReading.isSecure(rawRole: field.rawRole, subrole: field.subrole) { return true }
        guard FieldFinder.isTextField(field), !ComposerNeighborhood.isSearchField(field), field.value?.isEmpty == false else { return false }
        guard goesByTheKeys, ExistingTextProtection.isMultiline(field), let seconds = secondsSinceLastKey() else { return true }
        return seconds < Self.stillWriting
    }

    /// Whether the page in front, a tab of the strip, or one that only the app's own menu lists has the name. In a browser the
    /// tabs of a page are not its own.
    private func isATab(of screen: AccessibilitySnapshot, _ isNamed: (String) -> Bool) async -> Bool {
        let isBrowser = KnownApplications.isBrowser(screen.app.bundleID)
        if isBrowser, let title = screen.windowTitle, isNamed(PageName.pageTitle(of: title, in: screen.app) ?? title) { return true }
        let strips = TabStrip.strips(in: screen).filter { !isBrowser || !$0.isInPage }
        if strips.flatMap(\.tabs).contains(where: { tab in [tab.title, tab.label, tab.help].compactMap { $0 }.contains(where: isNamed) }) { return true }
        guard isBrowser, strips.isEmpty, let tabs else { return false }
        return await tabs.openTabs(of: screen.app, within: Self.limit).contains(where: isNamed)
    }

    /// What `answer` says before the limit; false past it, without waiting for the screen any longer.
    private func inTime(_ answer: @escaping @Sendable () async -> Bool) async -> Bool {
        let (answers, answered) = AsyncStream<Bool>.makeStream(bufferingPolicy: .bufferingOldest(1))
        let reading = Task(priority: .userInitiated) {
            answered.yield(await answer())
            answered.finish()
        }
        let waiting = Task { [clock] in
            try? await clock.sleep(Self.limit)
            answered.finish()
        }
        defer {
            waiting.cancel()
            reading.cancel()
        }
        for await isHere in answers { return isHere }
        return false
    }
}
