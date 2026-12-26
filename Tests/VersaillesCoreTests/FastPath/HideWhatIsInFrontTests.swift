import Foundation
import Testing
@testable import VersaillesCore

private struct Running: FastPathApplicationResolving {
    private let apps = [
        "terminal": "com.apple.Terminal", "musica": "com.apple.Music", "music": "com.apple.Music", "pre visualizacao": "com.apple.Preview",
        "preview": "com.apple.Preview", "calculadora": "com.apple.calculator", "calculator": "com.apple.calculator",
    ]

    func resolveApplication(named name: String) -> FastPathApplication? { resolveExactApplication(named: name) }
    func resolveExactApplication(named name: String) -> FastPathApplication? {
        apps[name].map { FastPathApplication(displayName: name.capitalized, bundleID: $0) }
    }
    func isApplicationRunning(bundleID: String) -> Bool? { true }
}

/// "Esconde o terminal" with an editor in front brought the app of that name and hid it, and the panel stayed there.
@Suite("Hiding an app, or the part of the window with its name")
struct HideWhatIsInFrontTests {
    private struct Part {
        var role: ElementRole
        var rawRole: String
        var name: String
        var subrole: String?
        /// What it is inside of, from the window in.
        var holders: [String] = []
        var y = 200.0
        var isValue = false
    }

    private static let holderRoles: [String: ElementRole] = [
        "AXWebArea": .group, "AXScrollArea": .scrollArea, "AXRow": .row, "AXCell": .cell, "AXButton": .button, "AXLink": .link, "AXMenuBar": .menuBar,
    ]

    private static func screen(_ parts: [Part], bundleID: String = "dev.test.editor") -> AccessibilitySnapshot {
        let frame = Rect(x: 0, y: 0, width: 1_000, height: 700)
        var elements = [ScreenElement(id: ElementID(rawValue: "w"), role: .window, rawRole: "AXWindow", title: "projeto", frame: frame)]
        for (index, part) in parts.enumerated() {
            var parent = "w"
            for (depth, rawRole) in part.holders.enumerated() {
                let id = "h\(index)-\(depth)"
                elements.append(ScreenElement(id: ElementID(rawValue: id), role: holderRoles[rawRole] ?? .other, rawRole: rawRole, frame: frame,
                                              parent: ElementID(rawValue: parent)))
                parent = id
            }
            elements.append(ScreenElement(
                id: ElementID(rawValue: "p\(index)"), role: part.role, rawRole: part.rawRole, subrole: part.subrole, title: part.isValue ? nil : part.name,
                value: part.isValue ? part.name : nil, frame: Rect(x: 100, y: part.y, width: 90, height: 24), parent: ElementID(rawValue: parent)))
        }
        return AccessibilitySnapshot(app: AppRef(bundleID: bundleID, name: "Editor", pid: 5), windowTitle: "projeto", elements: elements,
                                     capturedAt: Date(timeIntervalSince1970: 1_700_000_000))
    }

    private func decide(_ text: String, on snapshot: AccessibilitySnapshot?, of system: HostSystem = .current) -> FastPathDecision {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let transcript = Transcript(id: UUID(), text: text, isFinal: true, locale: "pt-BR", startedAt: now, updatedAt: now,
                                    providerID: FastPathEngine.typedProviderID)
        return FastPathEngine(appResolver: Running(), system: system).evaluate(transcript: transcript, sessionOpen: true, snapshot: snapshot, lastActionLine: nil)
    }

    private func hides(_ text: String, _ app: String, on snapshot: AccessibilitySnapshot?) -> Bool {
        HostSystem.allCases.allSatisfy { system in
            decide(text, on: snapshot, of: system).actions == [.openApplication(name: app)] + CommonCommand.hideApp.keys(on: system).map(Action.press)
        }
    }

    private static let shown: [Part] = [
        Part(role: .tab, rawRole: "AXRadioButton", name: "Terminal (⌃`)", subrole: "AXTabButton", holders: ["AXWebArea"]),
        Part(role: .radio, rawRole: "AXRadioButton", name: "Terminal", holders: ["AXTabGroup"]),
        Part(role: .group, rawRole: "AXGroup", name: "Terminal", holders: ["AXWebArea"]),
        Part(role: .scrollArea, rawRole: "AXScrollArea", name: "Painel do Terminal"),
        Part(role: .group, rawRole: "AXGroup", name: "Terminal Panel"),
        Part(role: .other, rawRole: "AXHeading", name: "Terminal", holders: ["AXWebArea"]),
        Part(role: .staticText, rawRole: "AXStaticText", name: "Terminal", isValue: true),
    ]

    @Test func aPartOfTheWindowWithThatNameIsTheModels() {
        for part in Self.shown {
            for (text, system) in [("Esconde o terminal", HostSystem.mac), ("esconde o Terminal, por favor", .mac), ("hide Terminal", .mac), ("Esconde o terminal", .windows)] {
                let decision = decide(text, on: Self.screen([part]), of: system)
                #expect(decision.actions.isEmpty && decision.clarification == nil && !decision.stop, "\(text): \(part.rawRole) \(part.name)")
                #expect(decision.route == .planner || decision.route == .decision, "\(text): \(part.rawRole) \(part.name)")
            }
        }
    }

    /// The same rule for any app whose name is also a thing: nothing here knows which they are.
    @Test(arguments: [("esconde a música", "Música"), ("hide Music", "Music"), ("esconde a pré-visualização", "Pré-visualização"), ("hide Preview", "Preview")])
    func anyName(text: String, name: String) {
        let tab = Part(role: .tab, rawRole: "AXRadioButton", name: name, subrole: "AXTabButton")
        #expect(decide(text, on: Self.screen([tab])).actions.isEmpty)
        #expect(!decide(text, on: Self.screen([])).actions.isEmpty)
    }

    /// A file, a button, a link, a menu, a word of a text or a longer name are no part of the window to hide.
    @Test func withNothingLikeThatInViewTheAppIsHidden() {
        let others: [Part] = [
            Part(role: .staticText, rawRole: "AXStaticText", name: "Terminal", holders: ["AXScrollArea", "AXRow", "AXCell"], isValue: true),
            Part(role: .button, rawRole: "AXButton", name: "Terminal"),
            Part(role: .link, rawRole: "AXLink", name: "Terminal", holders: ["AXWebArea"]),
            Part(role: .other, rawRole: "AXHeading", name: "Terminal", holders: ["AXWebArea", "AXLink"]),
            Part(role: .menuItem, rawRole: "AXMenuBarItem", name: "Terminal", holders: ["AXMenuBar"]),
            Part(role: .staticText, rawRole: "AXStaticText", name: "Terminal", holders: ["AXWebArea"], isValue: true),
            Part(role: .tab, rawRole: "AXRadioButton", name: "terminal.swift", subrole: "AXTabButton"),
            Part(role: .other, rawRole: "AXHeading", name: "Como usar o Terminal", holders: ["AXWebArea"]),
            Part(role: .tab, rawRole: "AXRadioButton", name: "Terminal", subrole: "AXTabButton", y: 2_000),
            Part(role: .group, rawRole: "AXWebArea", name: "Terminal"),
        ]
        for part in others {
            #expect(hides("Esconde o terminal", "Terminal", on: Self.screen([part])), "\(part.rawRole) \(part.name)")
        }
        #expect(hides("Esconde a calculadora", "Calculadora", on: Self.screen(Self.shown)))
        #expect(hides("hide Calculator", "Calculator", on: Self.screen(Self.shown)))
        #expect(hides("Esconde o terminal", "Terminal", on: nil))
    }

    @Test(arguments: ["Esconde o app Terminal", "esconde o aplicativo Terminal", "hide the Terminal app", "hide the Terminal application"])
    func saidToBeAnAppItIsTheApp(text: String) {
        for part in Self.shown { #expect(hides(text, "Terminal", on: Self.screen([part])), "\(part.rawRole)") }
    }

    /// Its own window shows its name everywhere.
    @Test func theAppInFrontIsTheOneMeant() {
        for part in Self.shown {
            #expect(hides("Esconde o terminal", "Terminal", on: Self.screen([part], bundleID: "com.apple.Terminal")), "\(part.rawRole)")
        }
    }
}
