import Foundation
import VersaillesRuntime

/// Forgets what was just said and answered when nobody is at this Mac any more (locked, asleep, another user) and when the
/// call by voice is turned off. Only notifications of the system: nothing runs while it waits.
@MainActor
public final class ConversationEnd {
    private let conversation: RecentConversation
    private let presence: SessionPresence
    private let defaults: UserDefaults
    private var wasOn = false
    private var settings: (any NSObjectProtocol)?

    public convenience init(of conversation: RecentConversation) {
        self.init(of: conversation, presence: SessionPresence(), defaults: .standard)
    }

    init(of conversation: RecentConversation, presence: SessionPresence, defaults: UserDefaults) {
        self.conversation = conversation
        self.presence = presence
        self.defaults = defaults
    }

    public func start() {
        guard settings == nil else { return }
        presence.start { [conversation] present in if !present { conversation.forget() } }
        wasOn = WakeSettings.load(from: defaults).isActive
        settings = NotificationCenter.default.addObserver(
            forName: UserDefaults.didChangeNotification, object: defaults, queue: .main
        ) { [weak self] _ in MainActor.assumeIsolated { self?.settingsChanged() } }
    }

    private func settingsChanged() {
        let isOn = WakeSettings.load(from: defaults).isActive
        if wasOn, !isOn { conversation.forget() }
        wasOn = isOn
    }
}
