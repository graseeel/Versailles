import AppKit
import Foundation
import Testing
import VersaillesCore
@testable import VersaillesRuntime
@testable import VersaillesMac

@Suite("When a conversation ends")
@MainActor
struct ConversationEndTests {
    private func conversation() -> RecentConversation {
        let conversation = RecentConversation()
        conversation.note(.init(said: "quanto é 20 vezes 30", outcome: .answered("20 × 30 = 600"), thread: .sum(.init(value: 600))), at: .now)
        return conversation
    }

    @Test func lockingTheScreenEndsIt() {
        let workspace = NotificationCenter(), distributed = NotificationCenter(), conversation = conversation()
        let end = ConversationEnd(of: conversation, presence: SessionPresence(
            workspace: workspace, distributed: distributed, read: { .init(locked: false, onScreen: true) }), defaults: UserDefaults())
        end.start()
        #expect(conversation.exchanges().count == 1)
        distributed.post(name: SessionPresence.screenLocked, object: nil)
        #expect(conversation.exchanges().isEmpty)
    }

    @Test func turningTheCallByVoiceOffEndsItAndAnotherSettingDoesNot() throws {
        let name = "dev.versailles.tests.conversation-end"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        var settings = WakeSettings.load(from: defaults)
        settings.isEnabled = true
        settings.save(to: defaults)
        let conversation = conversation()
        let end = ConversationEnd(of: conversation, presence: SessionPresence(
            workspace: NotificationCenter(), distributed: NotificationCenter(), read: { .init(locked: false, onScreen: true) }), defaults: defaults)
        end.start()
        settings.setFollowUpSeconds(settings.followUpSeconds + 1)
        settings.save(to: defaults)
        #expect(conversation.exchanges().count == 1)
        settings.isEnabled = false
        settings.save(to: defaults)
        #expect(conversation.exchanges().isEmpty)
    }

    @Test func theOpenWindowTakesWhatGoesOnInSilenceOnly() {
        let conversation = conversation(), fast = FastPathEngine()
        func passes(_ text: String, _ playing: Bool?) -> Bool {
            HeardVoice.isForTheAssistant(text, fastPath: fast, locale: "pt-BR", soundPlaying: playing, conversation: conversation)
        }
        #expect(passes("-200.", false) && passes("e menos 200 fica quanto?", false))
        #expect(!passes("-200.", true) && !passes("-200.", nil))
        #expect(!passes("e o cachorro?", false) && !passes("e aí, vamos?", false))
    }

    /// "De nada!" leaves the pill in a moment; an answer stays to be read.
    @Test func aWordBackIsGoneInAMoment() {
        let now = ContinuousClock.now
        #expect(AnswerReadingTime(lasting: AnswerReadingTime.courtesy, now: now).remaining(now: now) == .milliseconds(1500))
        #expect(AnswerReadingTime(characters: 8, now: now).remaining(now: now) == .milliseconds(3480))
    }

    @Test func smallTalkPassesInSilenceOnly() {
        let conversation = conversation(), fast = FastPathEngine()
        func passes(_ text: String, _ playing: Bool?) -> Bool {
            HeardVoice.isForTheAssistant(text, fastPath: fast, locale: "pt-BR", soundPlaying: playing, conversation: conversation)
        }
        #expect(passes("Muito obrigado.", false) && passes("me conta uma piada", false) && passes("quem é você?", false))
        #expect(!passes("Muito obrigado.", true) && !passes("me conta uma piada", nil) && !passes("quem é você?", true))
        #expect(!passes("obrigado por ter vindo, viu", false) && !passes("me conta como foi na escola", false))
    }
}
