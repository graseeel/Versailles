import Foundation
import Testing
@testable import VersaillesRuntime

@Suite("Global shortcut grammar")
struct GlobalShortcutGrammarTests {
    private let modifiers = ["Control", "Option", "Shift", "Command"]
    private let aliases = ["Control": "Ctrl", "Option": "Opt", "Shift": "Shift", "Command": "Cmd"]
    private let keys = ["Space", "Return", "Delete", "Right", "Tab", "V", "5", "F10", "F20", "Home"]

    private func subsets() -> [[String]] {
        (1..<16).map { mask in modifiers.enumerated().filter { mask & (1 << $0.offset) != 0 }.map(\.element) }
    }

    @Test func everyModifierChainWithEveryKeyIsAccepted() {
        var count = 0
        for chain in subsets() {
            for key in keys {
                for spelling in [chain, chain.map { aliases[$0]! }] {
                    let value = (spelling + [key]).joined(separator: "+")
                    #expect(OnboardingStateValidator.isValidGlobalShortcut(value), "\(value)")
                    count += 1
                }
            }
        }
        #expect(count == 15 * keys.count * 2)
    }

    @Test func combinationsTheOldHeuristicRefusedAreAccepted() {
        for value in ["Control+Option+Shift+Space", "Control+Shift+Command+Return", "Option+Shift+Command+Delete",
                      "Control+Option+Shift+Command+V", "Control+Option+Shift+Command+F10",
                      "Ctrl+Opt+Shift+Cmd+V", "Ctrl+Opt+Shift+Cmd+Space", "Control+Shift+Command+Right"] {
            #expect(OnboardingStateValidator.isValidGlobalShortcut(value), "\(value)")
        }
    }

    @Test func ordinaryShortcutsStayValid() {
        for value in ["Option+Space", "Command+Shift+V", "F5", "Alt+Space", "alt+space", "Shift+F5"] {
            #expect(OnboardingStateValidator.isValidGlobalShortcut(value), "\(value)")
        }
    }

    @Test func modifierOnlyChordsNeedTwoDifferentModifiers() {
        for value in ["Fn+Control", "fn+ctrl", "Function+Shift", "Control+Option", "Fn+Control+Option+Shift+Command"] {
            #expect(OnboardingStateValidator.isValidGlobalShortcut(value), "\(value)")
        }
        for value in ["Fn", "Control", "Fn+Function", "Control+Ctrl", "Option+Alt", "Fn+", "Fn+Control+", "V+Fn"] {
            #expect(!OnboardingStateValidator.isValidGlobalShortcut(value), "\(value)")
        }
    }

    /// The credential heuristic once refused long chords when the state was saved.
    @Test func everyChordSurvivesSavingAndLoading() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("shortcut-grammar-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("state.json")
        let store = OnboardingStateStore(fileURL: url)
        let all = ["Fn"] + modifiers
        var values = ["Control+Option+Shift+Space", "Control+Option+Shift+Command+V"]
        for mask in 0..<32 where mask.nonzeroBitCount >= 2 {
            values.append(all.enumerated().filter { mask & (1 << $0.offset) != 0 }.map(\.element).joined(separator: "+"))
        }
        #expect(values.count == 28)
        for value in values {
            try store.save(OnboardingState(globalShortcut: value))
            #expect(try store.loadIfPresent()?.globalShortcut == value)
        }
    }

    @Test func secretsAndFreeTextAreStillRefused() {
        let refused = [
            "", " Option+Space", "Option+Space ", "press my favorite keys please",
            "sk-proj-forbiddenvalue123456", "sk-ant-api03-abcdefghijklmnopqrstuvwxyz",
            "ghp_abcdefghijklmnopqrstuvwxyz0123456789", "AKIAIOSFODNN7EXAMPLE",
            "Command+sk-proj-abcdefghijklmnop", "Option+Space+AKIAIOSFODNN7EXAMPLE",
            "Option+c2stcHJvai1hYmNkZWZnaGlqa2xtbm9w", "0123456789abcdef0123456789abcdef",
            "Option+0123456789abcdef0123456789abcdef", "Bad+Key", "Option+", "+V", "Cmd++R",
            "Command+Cmd+V", "Option+Alt+V", "Ctrl+Control+V", "Shift+Shift+V",
            "Option+Space+V", "V+Option", "Option+ab", "Option+é", "Option+Space\nCommand+V",
            String(repeating: "Command+", count: 8) + "V",
        ]
        for value in refused {
            #expect(!OnboardingStateValidator.isValidGlobalShortcut(value), "\(value)")
        }
    }

    @Test func lengthLimitHolds() {
        #expect(!OnboardingStateValidator.isValidGlobalShortcut(String(repeating: "a", count: 65)))
        #expect(!OnboardingStateValidator.isValidGlobalShortcut("Command+" + String(repeating: "V", count: 60)))
    }
}
