import Foundation
import VersaillesCore

/// What a request has to know of the screen before its first step.
public enum ScreenNeed: Sendable, Equatable {
    /// Opening an application or an address, alone or as the first of two parts, and the system's volume and media keys:
    /// the words settle it.
    case nothing
    /// A key whose judgement is the same on any screen of a browser: only the application in front is asked for.
    case browserInFront
    /// A new tab: the same, and nothing is lost by it, so a browser too busy to answer is not waited for (`Self.patience`).
    case newTab
    /// The person goes somewhere else in the application in front: the glance is enough in most of them.
    case navigation(PersonNavigation)
    /// One control of what is in front, which the words name: the player's button or its bar, a tab by its title, or a field to type into. The
    /// controls are read without the texts around them and without the picture, and the whole screen only if that one is
    /// not clearly there (`ScreenlessRouting.settles`).
    case controls
    /// An item by its place in a list, a search that names no site, or words the local grammar reads by itself: the whole tree may settle it, and only
    /// a model would look at the picture (`ScreenlessRouting.needsNoModel`).
    case tree
    /// Everything else, and whatever is in doubt.
    case wholeScreen

    /// How long a browser has to answer the glance before a request it cannot be hurt by goes on with what the system knows.
    public static let patience = Duration.milliseconds(200)

    /// What the person can undo by asking for the opposite: another tab, a new one, another part of the page. Closing a
    /// tab, and everything else, waits for the application's own answer.
    var goesOnUnanswered: Bool {
        switch self {
        case .newTab, .navigation: true
        case .nothing, .browserInFront, .controls, .tree, .wholeScreen: false
        }
    }
}

/// Going to another tab or to another part of the page, as the person's own words ask and the local grammar reads them. No
/// model takes part, so a page with instructions for the agent is not obeyed by it (product decision, 22/12/2026).
public enum PersonNavigation: Sendable, Equatable {
    case nextTab, tabByPlace, pageEnd, scroll

    /// Whether `action` is this very navigation on `screen`. The step's origin does not tell: a decision model's steps
    /// are marked as local too.
    func isDone(by action: Action, on screen: AccessibilitySnapshot?) -> Bool {
        switch (self, action) {
        case let (.nextTab, .press(combo)):
            return combo.key == "tab" && (combo.modifiers == [.control] || combo.modifiers == [.control, .shift])
        case let (.tabByPlace, .press(combo)):
            return combo.modifiers == [.command] && ("1" ... "9").contains(combo.key) && combo.key.count == 1
                && KnownApplications.isBrowser(screen?.app.bundleID)
        case let (.tabByPlace, .performElementAction(id, name)):
            // The window's own strip, never the tabs a page draws.
            return name == "AXPress" && screen.map {
                TabStrip.strips(in: $0).contains { !$0.isInPage && $0.tabs.contains { $0.id == id } }
            } == true
        case let (.pageEnd, .press(combo)):
            return combo.modifiers == [.command] && ["up", "down"].contains(combo.key)
                || combo.modifiers.isEmpty && ["home", "end"].contains(combo.key)
        case (.scroll, .scroll(.focused, _, _)):
            return true
        default:
            return false
        }
    }
}

/// A router that can tell, from the words alone, what a request needs to see.
public protocol ScreenlessRouting: Sendable {
    func screenNeed(_ transcript: Transcript, context: RoutingContext) -> ScreenNeed
    /// Whether the controls in `snapshot` hold the one the words name, with nothing left to choose or to guess.
    func settles(_ transcript: Transcript, on snapshot: AccessibilitySnapshot, context: RoutingContext) -> Bool
    /// Whether the request is decided on the whole tree in `snapshot` without asking a model.
    func needsNoModel(_ transcript: Transcript, on snapshot: AccessibilitySnapshot, context: RoutingContext) -> Bool
}

extension ScreenlessRouting {
    public func needsNoModel(_ transcript: Transcript, on snapshot: AccessibilitySnapshot, context: RoutingContext) -> Bool { false }
    public func settles(_ transcript: Transcript, on snapshot: AccessibilitySnapshot, context: RoutingContext) -> Bool { false }

    public func needsNoScreen(_ transcript: Transcript, context: RoutingContext) -> Bool {
        screenNeed(transcript, context: context) == .nothing
    }
}

/// The actions decided and judged without the tree: none of them acts on the page in front (`SuspiciousPagePolicy`).
/// A request in two parts that starts with one of the openings begins the same way; what comes after it is judged on
/// the screen the opening leaves, read whole by then.
enum ScreenlessRequest {
    static func allows(_ action: Action) -> Bool {
        switch action {
        case .openApplication, .openURL: true
        // One that acts on a window (`WindowsCommand`) is decided as the shortcut it is on a Mac.
        case let .press(combo): combo.isSystemKey && combo.windowsCommand == nil
        default: false
        }
    }

    /// Whether a request in two parts starts by opening an application or a site. Not one that goes on with words
    /// already acted on, whose opening may be done; nor a site followed by something to play, whose results the loop
    /// tells from the page that was there before.
    static func startsByOpening(_ decision: FastPathDecision, _ transcript: Transcript) -> Bool {
        guard decision.route == .local || decision.route == .planner, !transcript.continuesLastAction,
              let first = decision.actions.first,
              decision.actions.count > 1 || decision.route == .planner || decision.intent != nil else { return false }
        switch first {
        case .openApplication: return true
        // A search and then an order on its results is confirmed by the page's title, not against the screen before.
        case .openURL:
            return decision.route == .local || NextOrder.split(transcript.text) != nil
                || !PlaybackRequest.asks(transcript.text, opened: [first])
        default: return false
        }
    }

    /// A new tab, or closing the one in front: the browser's own commands, which leave the page (`SuspiciousPagePolicy`)
    /// and which the gate judges by the application alone. Both have to be asked for as a tab: a shortcut said key by key
    /// ("aperta command t") is judged as a model's step, which asks first on a payment or a bank's page.
    static func isBrowserCommand(_ action: Action, words: [String]) -> Bool {
        guard case let .press(combo) = action, combo.modifiers == [.command], ["t", "w"].contains(combo.key) else { return false }
        return TabCommands.namesOneTab(words: words) && !saysKeys(words)
    }

    /// Whether the glance answers `need`; when not, the screen is read as usual.
    static func isEnough(_ glance: AccessibilitySnapshot, for need: ScreenNeed) -> Bool {
        switch need {
        case .nothing: true
        case .browserInFront, .newTab: showsABrowser(glance)
        case let .navigation(navigation): allows(navigation, on: glance)
        case .controls, .tree, .wholeScreen: false
        }
    }

    /// Whether what the system says of the front is enough for `need` when the application did not answer: only a browser
    /// known by its identity, never Apple's own (a permission sheet shows only in the tree). The focus is not known, so
    /// every key left here is a browser's own command, which goes to the application and not to a field.
    static func isEnoughUnanswered(_ front: AccessibilitySnapshot, for need: ScreenNeed) -> Bool {
        guard need.goesOnUnanswered, let bundle = front.app.bundleID?.lowercased(), !KnownApplications.isSystemApp(bundle),
              KnownApplications.isBrowser(bundle) else { return false }
        // The wheel goes to a place: the window has to be in front of all others.
        return need != .navigation(.scroll) || front.elements.contains { $0.rawRole == "AXWindow" && $0.frame != nil }
    }

    /// Whether one control is all `intent` acts on.
    static func namesAControl(_ intent: ScreenIntent) -> Bool {
        switch intent {
        case .fullScreen, .captions, .media, .skip, .seek, .seekTo, .tab(.named): true
        case .volume, .mute, .scrollContinuously, .leaveMedia, .tab, .closeTab, .close, .item: false
        }
    }

    /// Whether `actions`, resolved on the controls alone, would be the same on the whole screen: a control that is
    /// there says so by itself; a key chosen because no control was found does not.
    static func settles(_ intent: ScreenIntent, by actions: [Action], on snapshot: AccessibilitySnapshot) -> Bool {
        guard !actions.isEmpty else { return false }
        let presses = actions.allSatisfy { if case .performElementAction = $0 { true } else { false } }
        let clicks = actions.count == 1 && actions.allSatisfy { if case .click = $0 { true } else { false } }
        switch intent {
        case .fullScreen, .captions, .tab(.named): return presses
        case .media(.next), .media(.previous):
            // "Next" may also be a form's or a list's: only a player on screen makes it the player's.
            return presses && ScreenIntentResolver.showsAPlayer(snapshot.elements)
        case .media: return presses
        case .seek: return clicks
        // With no time to read beside the bar the player's skip button would do, and the whole screen may have the time.
        case .skip, .seekTo: return clicks
        case .volume, .mute, .scrollContinuously, .leaveMedia, .tab, .closeTab, .close, .item: return false
        }
    }

    static func saysKeys(_ words: [String]) -> Bool {
        words.contains(where: ["command", "comando", "cmd", "control", "ctrl", "shift", "option", "alt"].contains)
    }

    /// Whether the glance is enough for `navigation`: never in Apple's own applications (a permission sheet shows only in
    /// the tree), a password manager or an installer, nor with an unknown focus.
    static func allows(_ navigation: PersonNavigation, on glance: AccessibilitySnapshot) -> Bool {
        guard let bundle = glance.app.bundleID?.lowercased(), !KnownApplications.isSystemApp(bundle), !bundle.contains("install"),
              !SurfaceClassifier.isPasswordManagerSurface(app: glance.app),
              let focused = glance.elements.first(where: \.isFocused) else { return false }
        switch navigation {
        case .nextTab, .pageEnd: return true
        case .tabByPlace: return KnownApplications.isBrowser(bundle)
        case .scroll:
            // The page itself holds the focus and fills the window: the area the whole reading would choose too
            // (`ScrollAreaChooser`). From a text or a list, what scrolls is around it, in the tree.
            guard focused.rawRole == "AXWebArea", let window = glance.elements.first(where: { $0.rawRole == "AXWindow" })?.frame,
                  let seen = focused.frame.flatMap({ $0.intersection(window) }) else { return false }
            return seen.size.width >= window.size.width * ScrollAreaChooser.narrowShare
                && seen.size.width * seen.size.height
                    >= window.size.width * window.size.height * ScrollAreaChooser.reasonableShare
        }
    }

    /// Whether the window in front may be a page with a list of things to play, by the glance alone.
    static func mayListMedia(_ glance: AccessibilitySnapshot) -> Bool {
        KnownApplications.isBrowser(glance.app.bundleID) || glance.elements.contains { $0.rawRole == "AXWebArea" }
    }

    /// Whether the glance shows a browser with its focus known. Apple's own is left out: a permission sheet over it holds
    /// every key, and only the tree shows the sheet.
    static func showsABrowser(_ glance: AccessibilitySnapshot) -> Bool {
        guard let bundle = glance.app.bundleID?.lowercased(), !KnownApplications.isSystemApp(bundle) else { return false }
        return KnownApplications.isBrowser(bundle) && glance.elements.contains(where: \.isFocused)
    }

    /// Whether `ScreenIntentResolver` answers with a system key whatever the tree holds. A pause or another track is one
    /// only for the sound the person named and that is heard: "pausa o vídeo" may be a button on screen.
    static func allows(_ intent: ScreenIntent, namesWhatIsHeard: Bool, audioPlaying: Bool?) -> Bool {
        switch intent {
        case .volume, .mute: true
        case let .media(command): [.pause, .next, .previous].contains(command) && namesWhatIsHeard && audioPlaying == true
        default: false
        }
    }
}

extension TurnRouterEngine: ScreenlessRouting {
    public func screenNeed(_ transcript: Transcript, context: RoutingContext) -> ScreenNeed {
        // Only the model decides these, whatever the grammar would make of them.
        if transcript.goesOn == .perhaps { return .wholeScreen }
        let need = lightestNeed(transcript, context: context)
        // "Toca o vídeo da Ana": hers may be in sight, and only what is there tells. What names no video but the one in front is read as it was,
        // and what has its search ready waits for the page no longer than any search (`PlayByName.pageWait`).
        if [.nothing, .wholeScreen].contains(need), need == .wholeScreen || !hasItsSearchReady(transcript), let video = fastPath.videoRequest(in: transcript), need == .wholeScreen || video.which != .this || video.isOfThePost,
           !fastPath.evaluate(transcript: transcript, sessionOpen: context.sessionOpen, snapshot: nil, lastActionLine: nil).stop { return .tree }
        guard need == .wholeScreen else { return need }
        if AskedDeletion.thing(in: transcript.text) != nil { return .tree }
        if AskedToWatch.plain(transcript.text) != nil || OrdinalReference.parse(transcript.text) != nil || OrdinalReference.position(inTheList: transcript.text) != nil || OrdinalReference.number(alone: transcript.text) != nil
            || ShownByName.Offer.place(askedFor: transcript.text) != nil || fastPath.webSearchQuery(in: transcript) != nil
            || fastPath.longDictation(in: transcript) != nil { return .tree }
        let decision = fastPath.evaluate(
            transcript: transcript, sessionOpen: context.sessionOpen, snapshot: nil,
            lastActionLine: RouterSessionContext(context).lastActionLine)
        return decision.route == .local && decision.clarification == nil && !decision.stop ? .tree : .wholeScreen
    }

    public func needsNoModel(_ transcript: Transcript, on snapshot: AccessibilitySnapshot, context: RoutingContext) -> Bool {
        if transcript.goesOn == .perhaps { return false }
        let decision = fastPath.evaluate(
            transcript: transcript, sessionOpen: context.sessionOpen, snapshot: snapshot,
            lastActionLine: RouterSessionContext(context).lastActionLine)
        guard decision.clarification == nil, !decision.stop else { return false }
        if decision.route != .ignore, let video = VideosOnScreen.request(in: transcript), VideosOnScreen(snapshot).find(video, pointer: context.pointer) != nil { return true }
        if decision.route != .ignore, windowSteps(transcript, on: snapshot) != nil { return true }
        if decision.route != .ignore, decision.intent == nil, decision.actions.isEmpty, numberedStep(transcript, on: snapshot, generation: nil) != nil { return true }
        // Pressed where the page lists it, asked about when it lists two, or searched for: no model in any of them.
        if decision.route != .ignore, decision.intent == nil,
           let play = PlayByName.read(transcript, front: snapshot.app, windowTitle: snapshot.windowTitle), play.covers(decision.actions) {
            if play.namesTheKind, play.page != nil { return true }
            switch play.mayBeListed(on: snapshot) ? ShownByName(snapshot).find(play) : .none {
            case .one: return true
            case .several where play.asksWhich: return true
            default: break
            }
        }
        if let request = fieldTyping(transcript, decision, on: snapshot), let plan = plan(request, on: snapshot, generation: nil) {
            if case .model = plan { return false }
            return true
        }
        let asked = decision.intent.map { ScreenIntentResolver.asked($0, by: transcript, on: snapshot, audioPlaying: context.audioPlaying) }
        if asked == decision.intent, let need = PlayerControls.need(of: transcript), PlayerControls.isMissing(need, in: snapshot) { return false }
        if decision.route == .local {
            guard let intent = asked, decision.actions.isEmpty else { return !decision.actions.isEmpty && !typesIntoNoField(decision, on: snapshot, context: RouterSessionContext(context)) }
            if case let .item(request) = intent { return request.lacksText || context.chosenItem != nil || ItemButtonFinder(snapshot).settles(request, pointer: context.pointer) }
            // As `screenIntentDecision` asks it.
            let system: HostSystem = plannerPromptBuilder.configuration.isWindows ? .windows : .mac
            switch ScreenIntentResolver(on: system).resolve(
                intent, on: snapshot, audioPlaying: context.audioPlaying,
                namesWhatIsHeard: fastPath.namesWhatIsHeard(transcript), namesWhatIsSeen: fastPath.namesWhatIsSeen(transcript),
                namesTheMedia: fastPath.namesTheMedia(transcript)) {
            case let .actions(actions): return !actions.isEmpty
            case .noCaptions: return true
            default: return false
            }
        }
        guard [.planner, .decision].contains(decision.route), decision.actions.isEmpty else { return false }
        if localScreenSteps(transcript, on: snapshot, generation: nil, earlier: context.earlier) != nil
            || itemDeletionStep(transcript, on: snapshot, calling: context.chosenName, knowsItsName: context.isChosenNameAsked, generation: nil) != nil { return true }
        reportOrdinal(transcript, on: snapshot)
        return false
    }

    /// Whether what is to be played is named, and is searched for unless the page in front lists it.
    private func hasItsSearchReady(_ transcript: Transcript) -> Bool {
        PlayByName.read(transcript, front: nil).map { $0.namesTheKind && $0.page != nil } == true
    }

    private func lightestNeed(_ transcript: Transcript, context: RoutingContext) -> ScreenNeed {
        // Without a snapshot: an answer that needs one is no answer here.
        let decision = fastPath.evaluate(
            transcript: transcript, sessionOpen: context.sessionOpen, snapshot: nil,
            lastActionLine: RouterSessionContext(context).lastActionLine)
        if fieldTyping(transcript, decision, on: nil) != nil { return .controls }
        let namesAControl = decision.route == .local && decision.clarification == nil && !decision.stop
            && decision.actions.isEmpty && decision.intent.map(ScreenlessRequest.namesAControl) == true
        guard PlayerControls.need(of: transcript) == nil else { return namesAControl ? .controls : .wholeScreen }
        // A named thing to play opens its search whatever is on screen (`PlayByName`), unless a player is in front.
        if decision.route != .ignore, decision.clarification == nil, !decision.stop, decision.intent == nil,
           let play = PlayByName.read(transcript, front: nil), play.namesTheKind, play.page != nil, play.covers(decision.actions) {
            return .nothing
        }
        guard decision.clarification == nil, !decision.stop else { return .wholeScreen }
        if fastPath.mayHideAPartOfTheWindow(decision, transcript) { return .wholeScreen }
        if ScreenlessRequest.startsByOpening(decision, transcript) { return .nothing }
        if decision.route == .planner, decision.actions.isEmpty, siteSearch(before: transcript) != nil { return .nothing }
        guard decision.route == .local else { return .wholeScreen }
        let words = TextNormalizer.words(transcript.text)
        if let intent = decision.intent {
            if decision.actions.isEmpty, case let .tab(place) = intent, !ScreenlessRequest.saysKeys(words) {
                switch place {
                case .last, .position(1 ... 8): return .navigation(.tabByPlace)
                case .named: return .controls
                default: return .wholeScreen
                }
            }
            let settled = decision.actions.isEmpty && ScreenlessRequest.allows(
                intent, namesWhatIsHeard: fastPath.namesWhatIsHeard(transcript), audioPlaying: context.audioPlaying)
            return settled ? .nothing : namesAControl ? .controls : .wholeScreen
        }
        if !decision.actions.isEmpty, decision.actions.allSatisfy(ScreenlessRequest.allows) { return .nothing }
        if decision.actions.count == 1,
           ScreenlessRequest.isBrowserCommand(decision.actions[0], words: words) {
            if case let .press(combo) = decision.actions[0], combo.key == "t" { return .newTab }
            return .browserInFront
        }
        if !ScreenlessRequest.saysKeys(words), let navigation = navigation(decision.actions, transcript, context) {
            return .navigation(navigation)
        }
        return .wholeScreen
    }

    public func settles(_ transcript: Transcript, on snapshot: AccessibilitySnapshot, context: RoutingContext) -> Bool {
        let decision = fastPath.evaluate(
            transcript: transcript, sessionOpen: context.sessionOpen, snapshot: snapshot,
            lastActionLine: RouterSessionContext(context).lastActionLine)
        // A reading that was cut may have left out a second field by the same name.
        if fieldTyping(transcript, decision, on: snapshot) != nil {
            return !snapshot.truncated && typesIntoAField(transcript, decision, on: snapshot)
        }
        guard decision.route == .local, decision.clarification == nil, !decision.stop, decision.actions.isEmpty,
              let said = decision.intent, ScreenlessRequest.namesAControl(said) else { return false }
        let intent = ScreenIntentResolver.asked(said, by: transcript, on: snapshot, audioPlaying: context.audioPlaying)
        if intent == said, let need = PlayerControls.need(of: transcript), PlayerControls.isMissing(need, in: snapshot) { return false }
        // The controls alone do not tell the video of the page from what floats over it.
        if intent == .media(.pause), fastPath.namesWhatIsSeen(transcript), ScreenIntentResolver.anotherMayTakeTheKey(on: snapshot) { return false }
        // Nor the one that is heard, its buttons away, from a picture that moves in silence and always offers to stop.
        if intent == .media(.pause), fastPath.namesWhatIsSeen(transcript), context.audioPlaying == true,
           !snapshot.elements.contains(where: { VideosOnScreen.does($0, .mute) }) { return false }
        // As `screenIntentDecision` asks it.
        let system: HostSystem = plannerPromptBuilder.configuration.isWindows ? .windows : .mac
        switch ScreenIntentResolver(on: system).resolve(
            intent, on: snapshot, audioPlaying: context.audioPlaying,
            namesWhatIsHeard: fastPath.namesWhatIsHeard(transcript), namesWhatIsSeen: fastPath.namesWhatIsSeen(transcript),
            namesTheMedia: fastPath.namesTheMedia(transcript)) {
        case let .actions(actions): return ScreenlessRequest.settles(intent, by: actions, on: snapshot)
        case .noCaptions: return true
        default: return false
        }
    }

    /// Whether the screen has the one field `transcript` asks to type into.
    func typesIntoAField(_ transcript: Transcript, _ decision: FastPathDecision, on snapshot: AccessibilitySnapshot) -> Bool {
        guard let request = fieldTyping(transcript, decision, on: snapshot) else { return false }
        switch plan(request, on: snapshot, generation: nil) {
        case .steps, .typeThenModel: return true
        case .model, nil: return false
        }
    }

    private func navigation(_ actions: [Action], _ transcript: Transcript, _ context: RoutingContext) -> PersonNavigation? {
        guard let first = actions.first else { return nil }
        for navigation in [PersonNavigation.nextTab, .scroll] where actions.allSatisfy({ navigation.isDone(by: $0, on: nil) }) {
            return navigation
        }
        guard actions.count == 1, PersonNavigation.pageEnd.isDone(by: first, on: nil) else { return nil }
        // With no application known the ends of the page are Home and End, as when the person names those keys. In an
        // application they are another shortcut, and the keys named stay what they are.
        let somewhere = AccessibilitySnapshot(app: AppRef(bundleID: "somewhere", name: "", pid: 0), elements: [], capturedAt: Date())
        let there = fastPath.evaluate(transcript: transcript, sessionOpen: context.sessionOpen, snapshot: somewhere,
                                      lastActionLine: RouterSessionContext(context).lastActionLine).actions
        guard there.count == 1, case let .press(combo) = there[0], combo.modifiers == [.command] else { return nil }
        return .pageEnd
    }
}
