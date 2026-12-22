import Foundation
import VersaillesCore

/// What a request has to know of the screen before its first step.
public enum ScreenNeed: Sendable, Equatable {
    /// Opening an application or an address, alone or as the first of two parts, and the system's volume and media keys:
    /// the words settle it.
    case nothing
    /// A key whose judgement is the same on any screen of a browser: only the application in front is asked for.
    case browserInFront
    /// The person goes somewhere else in the application in front: the glance is enough in most of them.
    case navigation(PersonNavigation)
    /// Everything else, and whatever is in doubt.
    case wholeScreen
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
}

extension ScreenlessRouting {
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
        case let .press(combo): SuspiciousPagePolicy.isSystemKey(combo)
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
        case .browserInFront: showsABrowser(glance)
        case let .navigation(navigation): allows(navigation, on: glance)
        case .wholeScreen: false
        }
    }

    static func saysKeys(_ words: [String]) -> Bool {
        words.contains(where: ["command", "comando", "cmd", "control", "ctrl", "shift", "option", "alt"].contains)
    }

    /// Whether the glance is enough for `navigation`: never in Apple's own applications (a permission sheet shows only in
    /// the tree), a password manager or an installer, nor with an unknown focus.
    static func allows(_ navigation: PersonNavigation, on glance: AccessibilitySnapshot) -> Bool {
        guard let bundle = glance.app.bundleID?.lowercased(), !bundle.hasPrefix("com.apple."), !bundle.contains("install"),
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

    /// Whether the glance shows a browser with its focus known. Apple's own is left out: a permission sheet over it holds
    /// every key, and only the tree shows the sheet.
    static func showsABrowser(_ glance: AccessibilitySnapshot) -> Bool {
        guard let bundle = glance.app.bundleID?.lowercased(), !bundle.hasPrefix("com.apple.") else { return false }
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
        guard PlayerControls.need(of: transcript) == nil else { return .wholeScreen }
        // Without a snapshot: an answer that needs one is no answer here.
        let decision = fastPath.evaluate(
            transcript: transcript, sessionOpen: context.sessionOpen, snapshot: nil,
            lastActionLine: RouterSessionContext(context).lastActionLine)
        // A named thing to play opens its search whatever is on screen (`PlayByName`), unless a player is in front.
        if decision.route != .ignore, decision.clarification == nil, !decision.stop, decision.intent == nil,
           let play = PlayByName.read(transcript, front: nil), play.namesTheKind, play.covers(decision.actions) {
            return .nothing
        }
        guard decision.clarification == nil, !decision.stop else { return .wholeScreen }
        if ScreenlessRequest.startsByOpening(decision, transcript) { return .nothing }
        if decision.route == .planner, decision.actions.isEmpty, siteSearch(before: transcript) != nil { return .nothing }
        guard decision.route == .local else { return .wholeScreen }
        let words = TextNormalizer.words(transcript.text)
        if let intent = decision.intent {
            if decision.actions.isEmpty, case let .tab(place) = intent, !ScreenlessRequest.saysKeys(words) {
                switch place {
                case .last, .position(1 ... 8): return .navigation(.tabByPlace)
                default: return .wholeScreen
                }
            }
            let settled = decision.actions.isEmpty && ScreenlessRequest.allows(
                intent, namesWhatIsHeard: fastPath.namesWhatIsHeard(transcript), audioPlaying: context.audioPlaying)
            return settled ? .nothing : .wholeScreen
        }
        if !decision.actions.isEmpty, decision.actions.allSatisfy(ScreenlessRequest.allows) { return .nothing }
        if decision.actions.count == 1,
           ScreenlessRequest.isBrowserCommand(decision.actions[0], words: words) {
            return .browserInFront
        }
        if !ScreenlessRequest.saysKeys(words), let navigation = navigation(decision.actions, transcript, context) {
            return .navigation(navigation)
        }
        return .wholeScreen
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
