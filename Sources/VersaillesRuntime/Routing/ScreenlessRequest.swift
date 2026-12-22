import Foundation
import VersaillesCore

/// A router that can tell, from the words alone, that a request is the same whatever is on screen.
public protocol ScreenlessRouting: Sendable {
    /// True for opening applications and addresses, alone or as the first of two parts, and for the system's volume and
    /// media keys. In doubt, false: the screen is read before deciding, as always.
    func needsNoScreen(_ transcript: Transcript, context: RoutingContext) -> Bool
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
        case .openURL: return decision.route == .local || !PlaybackRequest.asks(transcript.text, opened: [first])
        default: return false
        }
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
    public func needsNoScreen(_ transcript: Transcript, context: RoutingContext) -> Bool {
        guard PlayerControls.need(of: transcript) == nil else { return false }
        // Without a snapshot: an answer that needs one is no answer here.
        let decision = fastPath.evaluate(
            transcript: transcript, sessionOpen: context.sessionOpen, snapshot: nil,
            lastActionLine: RouterSessionContext(context).lastActionLine)
        // A named thing to play opens its search whatever is on screen (`PlayByName`), unless a player is in front.
        if decision.route != .ignore, decision.clarification == nil, !decision.stop, decision.intent == nil,
           let play = PlayByName.read(transcript, front: nil), play.namesTheKind, play.covers(decision.actions) {
            return true
        }
        guard decision.clarification == nil, !decision.stop else { return false }
        if ScreenlessRequest.startsByOpening(decision, transcript) { return true }
        guard decision.route == .local else { return false }
        if let intent = decision.intent {
            return decision.actions.isEmpty && ScreenlessRequest.allows(
                intent, namesWhatIsHeard: fastPath.namesWhatIsHeard(transcript), audioPlaying: context.audioPlaying)
        }
        return !decision.actions.isEmpty && decision.actions.allSatisfy(ScreenlessRequest.allows)
    }
}
