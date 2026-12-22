import Foundation
import VersaillesCore

/// Where on the screen is what "fecha o <name>" names, without a model: the page in front, another tab of the window in
/// front, or the app. What answers to the name is closed; anything else never is.
enum NamedCloseFinder {
    enum Found: Hashable {
        /// `confirmsTab`: the first step brings the tab forward, and the close waits until it is seen in front.
        case actions([Action], confirmsTab: Bool)
        /// Tabs with that name, and nothing to choose one by.
        case several
    }

    /// Nil when nothing on the screen in hand answers to the name.
    static func find(_ asked: NamedClose, on screen: AccessibilitySnapshot) -> Found? {
        guard let closeTab = try? KeyCombo(key: "w", modifiers: [.command]) else { return nil }
        if PageName.isInFront(asked.words, site: asked.site, on: screen) { return .actions([.press(closeTab)], confirmsTab: false) }
        if let app = asked.application, app.isRunning { return quit(app) }
        // A page's own tab is not one Command-W takes, in a browser or out of it.
        let tabs = TabStrip.strips(in: screen).filter { !$0.isInPage }.flatMap(\.tabs).filter { tab in
            [tab.title, tab.label].compactMap { $0 }.contains { PageName.isNamed($0, asked.words, isSite: asked.site != nil) }
        }
        if tabs.contains(where: TabStrip.isSelected) { return .actions([.press(closeTab)], confirmsTab: false) }
        guard let tab = tabs.first else { return nil }
        guard tabs.count == 1 else { return .several }
        return .actions([.performElementAction(tab.id, name: "AXPress"), .press(closeTab)], confirmsTab: true)
    }

    /// As "fecha a <app>" always did: the app comes to the front and gets Command-Q. What is not saved, it asks about.
    static func quit(_ app: NamedClose.Application) -> Found? {
        (try? KeyCombo(key: "q", modifiers: [.command])).map {
            .actions([.openApplication(name: app.name), .press($0)], confirmsTab: false)
        }
    }

    /// Whether the window in front, of an app that is no browser, has the name in its title: a document, which the words
    /// may well mean and the title alone does not settle.
    static func mayBeTheWindow(_ asked: NamedClose, on screen: AccessibilitySnapshot) -> Bool {
        !KnownApplications.isBrowser(screen.app.bundleID)
            && screen.windowTitle.map { TabStrip.score(title: $0, name: asked.words) > 0 } == true
    }
}

extension TurnRouterEngine {
    /// "Fecha o <name>", closed or answered here. Nil when the name is a common noun nothing answers to: the thing may be
    /// drawn on the page, and the models look for it as before.
    func namedCloseDecision(
        _ asked: NamedClose, transcript: Transcript, snapshot: AccessibilitySnapshot?,
        context: RouterSessionContext, metrics initial: RoutingMetrics, started: ContinuousClock.Instant
    ) async throws -> RouteDecision? {
        var metrics = initial
        func steps(_ actions: [Action], closing: String) -> RouteDecision {
            let steps = actions.map { action in
                var rationale: String?
                if case .performElementAction = action { rationale = TabCommands.switchRationale }
                if case let .press(combo) = action, combo.key == "w" {
                    rationale = closing
                }
                return ActionStep(id: UUID(), action: action, rationale: rationale, origin: .fastPath,
                                  provenance: Self.provenance(for: action, snapshot: snapshot,
                                                              snapshotGeneration: context.snapshotGeneration))
            }
            metrics.totalDuration = started.duration(to: ContinuousClock.now)
            return .steps(steps, metrics: metrics, route: .local)
        }
        func say(_ message: String) -> RouteDecision {
            metrics.totalDuration = started.duration(to: ContinuousClock.now)
            return .unableToDecide(message: message, metrics: metrics)
        }

        let found = snapshot.flatMap { NamedCloseFinder.find(asked, on: $0) }
            ?? asked.application.flatMap { $0.isRunning ? NamedCloseFinder.quit($0) : nil }
        switch found {
        case let .actions(actions, confirmsTab):
            return steps(actions, closing: confirmsTab ? TabCommands.closeRationale : NamedClose.inFrontRationale)
        case .several: return say(SpokenMessages.tabAmbiguous(name: asked.name, said: transcript.text))
        case nil: break
        }

        // A browser that shows no strip still has tabs: its own search tells. It opens in front of the person, so not for a
        // common noun.
        if asked.isName, let tabSearch, let snapshot, KnownApplications.isBrowser(snapshot.app.bundleID),
           !TabStrip.read(in: snapshot).contains(where: { !$0.isInPage }) {
            let joined = asked.words.joined()
            let query = asked.site?.host()?.contains(joined) == true ? joined : asked.name
            let report = try await tabSearch.run(name: asked.words, query: query, closing: true, in: snapshot.app,
                                                 only: { PageName.isNamed($0, asked.words, isSite: asked.site != nil) })
            switch report.end {
            case .switched, .alreadyInFront:
                return steps([.press(try KeyCombo(key: "w", modifiers: [.command]))], closing: NamedClose.rationale)
            case .ambiguous: return say(SpokenMessages.tabAmbiguous(name: asked.name, said: transcript.text))
            case .unconfirmed: return say(SpokenMessages.tabNotConfirmed())
            case .notFound, .noMenu, .noField, .noList, .focusLost, .inputFailed: break
            }
        }

        if let app = asked.application { return say(SpokenMessages.applicationNotRunning(name: app.name)) }
        guard asked.isName, snapshot.map({ NamedCloseFinder.mayBeTheWindow(asked, on: $0) }) != true else { return nil }
        return say(SpokenMessages.nothingOpenByThatName(asked.name, said: transcript.text))
    }
}
