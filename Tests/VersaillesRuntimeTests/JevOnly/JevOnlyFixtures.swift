import Foundation
import Testing
@testable import VersaillesRuntime
import VersaillesCore
import VersaillesProviders
import VersaillesTestSupport

/// Screens and a scripted Jev for the "Jev only" loop tests.
enum JevOnlyFixtures {
    static let browser = AppRef(bundleID: "dev.test.ardia", name: "Ardia", pid: 42)

    static func element(
        _ id: String, _ role: ElementRole, _ label: String?, y: Double = 0, x: Double = 0,
        focused: Bool = false, enabled: Bool = true, actions: [String] = ["AXPress"],
        rawRole: String? = nil, placeholder: String? = nil, value: String? = nil
    ) -> ScreenElement {
        ScreenElement(
            id: ElementID(rawValue: id), role: role, rawRole: rawRole ?? "AX\(role.rawValue.prefix(1).uppercased())\(role.rawValue.dropFirst())",
            title: nil, label: label, value: value, placeholder: placeholder,
            frame: Rect(x: x, y: y, width: 200, height: 24), isEnabled: enabled, isFocused: focused,
            actions: actions, app: browser
        )
    }

    /// A YouTube-like results page: address bar, search field, then videos in reading order.
    /// With `adAbove`, a sponsored item sits first, with its "Patrocinado" mark over it, so "o primeiro vídeo" is not
    /// settled locally and the Jev chooses (among the list's items, without the ad).
    static func resultsPage(videos: Int = 12, withDistractors: Bool = true, adAbove: Bool = false) -> AccessibilitySnapshot {
        var elements: [ScreenElement] = [
            element("e1", .textField, "Endereço", y: 10, focused: false, placeholder: "Pesquisar ou digitar endereço"),
            element("e2", .textField, "Pesquisar", y: 60, placeholder: "Pesquisar"),
            element("e3", .button, "Pesquisar", y: 60, x: 210),
            element("e4", .button, "Filtros", y: 100),
        ]
        let titles = [
            "lofi hip hop radio - beats to relax/study to", "Lofi Girl - jazzy lofi beats", "Lo-fi para estudar 3 horas",
            "Chill lo-fi mix 2026", "Lo-fi hip hop para dormir", "Beats suaves para trabalhar", "Lo-fi cafe jazz",
            "Rain and lo-fi", "Synthwave lo-fi", "Lo-fi piano", "Deep focus lo-fi", "Sunday morning lo-fi",
        ]
        // With `adAbove`, a sponsored item sits first, its "Patrocinado" mark over it, and the videos follow.
        let listTop = adAbove ? 240.0 : 150.0
        for index in 0..<videos {
            elements.append(element("e\(10 + index)", .link, titles[index % titles.count], y: listTop + Double(index) * 90))
        }
        if adAbove {
            elements.append(element("e8", .staticText, "Patrocinado", y: 130, actions: []))
            elements.append(element("e7", .link, "Oferta de fones de ouvido com desconto", y: 150))
        }
        if withDistractors {
            elements.append(element("e90", .button, "Entrar", y: 5, x: 900))
            elements.append(element("e91", .button, "Menu", y: 5, x: 960))
        }
        return AccessibilitySnapshot(app: browser, windowTitle: "lo-fi - YouTube", elements: elements, capturedAt: Date(), focusedElement: nil)
    }

    static func transcript(_ text: String, locale: String = "pt-BR") -> Transcript {
        let now = Date()
        return Transcript(
            id: UUID(), text: text, isFinal: true, locale: locale,
            startedAt: now, updatedAt: now, providerID: FastPathEngine.typedProviderID
        )
    }

    /// A scripted Jev that picks the first option whose label contains `needle`.
    static func jev(
        picks needle: String?, confidence: Double = 0.97, exists: Double = 0.99, compose: Double = 0.02,
        shortcut shortcutNeedle: String? = nil, shortcutConfidence: Double = 0.97,
        latency: Duration = .zero
    ) -> FakeDecisionProvider {
        FakeDecisionProvider(
            rules: [{ request in
                var answers: [String: DecisionAnswer] = [:]
                if case let .choice(options, _)? = request.questions["element"]?.kind {
                    let key = needle.flatMap { needle in options.first(where: { $0.label.contains(needle) })?.key }
                    answers["element"] = .choice(key: key ?? "none", scores: [key ?? "none": confidence])
                }
                if case let .choice(options, _)? = request.questions["shortcut"]?.kind {
                    let key = shortcutNeedle.flatMap { needle in options.first(where: { $0.label.contains(needle) })?.key }
                    answers["shortcut"] = .choice(key: key ?? "none", scores: [key ?? "none": shortcutConfidence])
                }
                if request.questions["exists"] != nil { answers["exists"] = .noul(exists) }
                if request.questions["compose"] != nil { answers["compose"] = .noul(compose) }
                return DecisionResponse(
                    answers: answers,
                    usage: DecisionUsage(model: "fake-jev", inputTokens: 1, latency: latency, estimatedCostUSD: 0)
                )
            }],
            latency: latency
        )
    }

    static func planner(_ provider: FakeDecisionProvider, apps: [InstalledApp] = []) -> JevOnlyPlanner {
        let catalog = InstalledAppsCatalog(initialApps: apps)
        return JevOnlyPlanner(decision: provider, fastPath: FastPathEngine(appResolver: catalog))
    }

    static func steps(_ planned: [PlannedStep]) -> [ActionStep] {
        planned.compactMap { if case let .action(step) = $0 { return step } else { return nil } }
    }

    static func controls(_ planned: [PlannedStep]) -> [PlannerControl] {
        planned.compactMap { if case let .control(control) = $0 { return control } else { return nil } }
    }
}
