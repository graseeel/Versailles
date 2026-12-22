import Foundation
import VersaillesCore

/// A router that can tell, from the words alone, that a request is the same whatever is on screen.
public protocol ScreenlessRouting: Sendable {
    /// True for opening applications and addresses and for the system's volume and media keys. In doubt, false: the
    /// screen is read before deciding, as always.
    func needsNoScreen(_ transcript: Transcript, context: RoutingContext) -> Bool
}

/// The actions decided and judged without the tree: none of them acts on the page in front (`SuspiciousPagePolicy`).
enum ScreenlessRequest {
    static func allows(_ action: Action) -> Bool {
        switch action {
        case .openApplication, .openURL: true
        case let .press(combo): SuspiciousPagePolicy.isSystemKey(combo)
        default: false
        }
    }

    /// Whether the glance shows all that the gate judges `action` by. A key is held while a system application shows a
    /// security dialog, and that dialog may be anywhere in its tree (`SurfaceClassifier.isSystemSecurityDialog`).
    static func isSettledOnGlance(_ action: Action, front: AppRef?) -> Bool {
        guard allows(action) else { return false }
        guard case .press = action else { return true }
        guard let front, front.bundleID != nil else { return false }
        return !SurfaceClassifier.isAppleSystemBundle(front) && !SurfaceClassifier.isUserNotificationCenter(front)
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
        guard decision.route == .local, decision.clarification == nil, !decision.stop else { return false }
        if let intent = decision.intent {
            return decision.actions.isEmpty && ScreenlessRequest.allows(
                intent, namesWhatIsHeard: fastPath.namesWhatIsHeard(transcript), audioPlaying: context.audioPlaying)
        }
        return !decision.actions.isEmpty && decision.actions.allSatisfy(ScreenlessRequest.allows)
    }
}
