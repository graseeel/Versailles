import Foundation
import Testing
import VersaillesRuntime

private func isolatedDefaults() -> (defaults: UserDefaults, cleanup: @Sendable () -> Void) {
    let name = "VersaillesTests.ActionStyle.\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: name)!
    return (defaults, { UserDefaults(suiteName: name)?.removePersistentDomain(forName: name) })
}

@Suite("Action style settings")
struct ActionStyleSettingsTests {
    @Test func theKeysAndValuesAreTheOnesAjustesBindsTo() {
        #expect(TypingSettings.typingModeKey == "Versailles.typingMode")
        #expect(ActionVisibilitySettings.actionVisibilityKey == "Versailles.actionVisibility")
        #expect(TypingMode.allCases.map(\.rawValue) == ["fastTyping", "paste"])
        #expect(ActionVisibility.allCases.map(\.rawValue) == ["foreground", "background"])
    }

    @Test func defaultsAreRealFastTypingInTheForeground() {
        let (defaults, cleanup) = isolatedDefaults()
        defer { cleanup() }

        #expect(TypingSettings.load(from: defaults).mode == .fastTyping)
        #expect(ActionVisibilitySettings.load(from: defaults).visibility == .foreground)
        #expect(ActionStyle.load(from: defaults) == ActionStyle(typingMode: .fastTyping, visibility: .foreground))
        #expect(ActionStyle() == ActionStyle(typingMode: .fastTyping, visibility: .foreground))
    }

    @Test func eachChoiceRoundTripsThroughUserDefaults() {
        let (defaults, cleanup) = isolatedDefaults()
        defer { cleanup() }

        for mode in TypingMode.allCases {
            TypingSettings(mode: mode).save(to: defaults)
            #expect(TypingSettings.load(from: defaults).mode == mode)
        }
        for visibility in ActionVisibility.allCases {
            ActionVisibilitySettings(visibility: visibility).save(to: defaults)
            #expect(ActionVisibilitySettings.load(from: defaults).visibility == visibility)
        }
    }

    @Test func theTwoChoicesAreIndependent() {
        let (defaults, cleanup) = isolatedDefaults()
        defer { cleanup() }

        TypingSettings(mode: .paste).save(to: defaults)
        #expect(ActionStyle.load(from: defaults) == ActionStyle(typingMode: .paste, visibility: .foreground))
        ActionVisibilitySettings(visibility: .background).save(to: defaults)
        #expect(ActionStyle.load(from: defaults) == ActionStyle(typingMode: .paste, visibility: .background))
    }

    @Test func rawStringsAreWhatIsActuallyStored() {
        let (defaults, cleanup) = isolatedDefaults()
        defer { cleanup() }

        TypingSettings(mode: .paste).save(to: defaults)
        ActionVisibilitySettings(visibility: .background).save(to: defaults)
        #expect(defaults.string(forKey: "Versailles.typingMode") == "paste")
        #expect(defaults.string(forKey: "Versailles.actionVisibility") == "background")
    }

    @Test func anUnknownStringOrAnotherTypeFallsBackToTheDefault() {
        let (defaults, cleanup) = isolatedDefaults()
        defer { cleanup() }

        defaults.set("typewriter", forKey: "Versailles.typingMode")
        defaults.set("sideways", forKey: "Versailles.actionVisibility")
        #expect(TypingSettings.load(from: defaults).mode == .fastTyping)
        #expect(ActionVisibilitySettings.load(from: defaults).visibility == .foreground)

        defaults.set(true, forKey: "Versailles.typingMode")
        defaults.set(3, forKey: "Versailles.actionVisibility")
        #expect(TypingSettings.load(from: defaults).mode == .fastTyping)
        #expect(ActionVisibilitySettings.load(from: defaults).visibility == .foreground)
    }
}

@Suite("Typing plan")
struct TypingPlanTests {
    private func groups(_ plan: TypingPlan) -> (groups: [String], interval: Duration)? {
        if case let .groups(groups, interval) = plan { (groups, interval) } else { nil }
    }

    /// Orchestrator, 20/12/2026: by default text goes out in blocks of one keyboard event each,
    /// with no wait; the focus is still checked before every block by the executor.
    @Test func aShortPhraseGoesOutInBlocksWithNoWaitByDefault() throws {
        let phrase = "Não, você já fez a ação às 10h"
        let (groups, interval) = try #require(self.groups(TypingPlan.make(phrase)))

        #expect(groups == ["Não, você já fez a a", "ção às 10h"])
        #expect(groups.allSatisfy { $0.utf16.count <= 20 })
        #expect(interval == .zero)
        #expect(TypingPlan.make(phrase).totalWait == .zero)
    }

    /// The paced mode is still there for whoever sets an interval.
    @Test func withAnIntervalAShortPhraseIsTypedOneCharacterAtATimeInUnderThreeSeconds() throws {
        let phrase = "Não, você já fez a ação às 10h"
        let plan = TypingPlan.make(phrase, pacing: Self.paced)
        let (groups, interval) = try #require(self.groups(plan))

        #expect(groups.count == phrase.count)
        #expect(groups.allSatisfy { $0.count == 1 })
        #expect(groups.joined() == phrase.precomposedStringWithCanonicalMapping)
        #expect(interval == .milliseconds(50))
        // About 1.5 s: far from the ~15 s a person needs, and still visibly typing.
        #expect(plan.totalWait == .milliseconds(1_450))
    }

    @Test func withAnIntervalAboutFiftyCharactersTakeAboutTwoAndAHalfSeconds() {
        let plan = TypingPlan.make(String(repeating: "a", count: 50), pacing: Self.paced)
        #expect(plan.totalWait == .milliseconds(2_450))
    }

    private static let paced = TypingPacing(characterInterval: .milliseconds(50))

    @Test func accentsStayWithTheirLetterWhetherComposedOrNot() throws {
        let decomposed = "a\u{0303}o c\u{0327}a\u{0303}o ve\u{0302}"
        let (groups, _) = try #require(self.groups(TypingPlan.make(decomposed)))

        #expect(groups.joined() == "ão ção vê")
        for group in groups {
            let first = try #require(group.unicodeScalars.first)
            #expect(first.properties.generalCategory != .nonspacingMark)
        }
    }

    @Test func eachLineBreakIsItsOwnGroupSoReturnIsCheckedLikeAnyOtherGroup() throws {
        let (groups, _) = try #require(self.groups(TypingPlan.make("oi\nlá\r\nbye")))

        #expect(groups.map { TypingPlan.isLineBreak($0) } == groups.map { $0 == "\n" || $0 == "\r\n" })
        #expect(groups.filter { TypingPlan.isLineBreak($0) }.count == 2)
        #expect(groups.joined() == "oi\nlá\r\nbye")
        #expect(groups.allSatisfy { TypingPlan.isLineBreak($0) || !$0.contains(where: \.isNewline) })
    }

    @Test func textWithLineBreaksSplitsIntoTextAndBreakPieces() {
        #expect(TypingPlan.splittingLineBreaks("a\n\nb") == ["a", "\n", "\n", "b"])
        #expect(TypingPlan.splittingLineBreaks("\r\n") == ["\r\n"])
        #expect(TypingPlan.splittingLineBreaks("sem quebra") == ["sem quebra"])
        #expect(TypingPlan.splittingLineBreaks("").isEmpty)
    }

    @Test func emojiSequencesAreNeverSplit() throws {
        let text = "Oi 👨‍👩‍👧‍👦 🇧🇷 👍🏽 ✅"
        for pacing in [TypingPacing(), Self.paced] {
            let (groups, _) = try #require(self.groups(TypingPlan.make(text, pacing: pacing)))
            // Same visible characters, in the same order, whole.
            #expect(groups.flatMap(Array.init) == Array(text.precomposedStringWithCanonicalMapping))
            #expect(groups.allSatisfy { $0.utf16.count <= 20 })
        }
        let (paced, _) = try #require(self.groups(TypingPlan.make(text, pacing: Self.paced)))
        #expect(paced.allSatisfy { $0.count == 1 })
    }

    @Test(arguments: [60, 61, 120, 300, 800])
    func longerTextIsWrittenInBiggerGroupsAndNeverPassesThreeSeconds(count: Int) throws {
        let text = String((0..<count).map { Character(UnicodeScalar(UInt8(97 + $0 % 26))) })
        let plan = TypingPlan.make(text)
        let (groups, _) = try #require(self.groups(plan))

        #expect(groups.joined() == text)
        #expect(plan.totalWait <= .seconds(3))
        #expect(groups.allSatisfy { $0.utf16.count <= TypingPacing().maxGroupUTF16Units })
    }

    @Test func textBeyondTheLimitIsInsertedAtOnce() {
        #expect(TypingPlan.make(String(repeating: "a", count: 800)) != .insertAtOnce)
        #expect(TypingPlan.make(String(repeating: "a", count: 801)) == .insertAtOnce)
    }

    @Test func wideCharactersThatCannotFitTheBudgetAreInsertedAtOnce() throws {
        let family = "👨‍👩‍👧‍👦"  // 11 UTF-16 units each, so one per group
        let fits = TypingPlan.make(String(repeating: family, count: 100))
        let (groups, _) = try #require(self.groups(fits))
        #expect(groups.count == 100)
        #expect(fits.totalWait <= .seconds(3))

        // 400 of them would need 400 blocks, each with its own focus check: inserted at once instead.
        #expect(TypingPlan.make(String(repeating: family, count: 400)) == .insertAtOnce)
    }

    @Test func emptyTextHasNothingToType() {
        #expect(TypingPlan.make("") == .groups([], interval: .zero))
        #expect(TypingPlan.make("").totalWait == .zero)
    }

    @Test func pacingIsConfigurable() throws {
        let pacing = TypingPacing(characterInterval: .milliseconds(20), maxDuration: .seconds(1))
        let plan = TypingPlan.make(String(repeating: "x", count: 100), pacing: pacing)
        let (groups, interval) = try #require(self.groups(plan))
        #expect(interval == .milliseconds(20))
        #expect(plan.totalWait <= .seconds(1))
        #expect(groups.count <= 50)
    }
}
