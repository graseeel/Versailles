import Foundation
import VersaillesCore

/// Where a search that names no site goes, decided from what is in front and never by a model: the same request always
/// does the same thing.
enum WebSearchRouting {
    enum Place: Equatable {
        /// The page in front, or the app's own search: as the screen allows (`SearchFieldTargeting`), else the planner.
        case inFront
        /// This page, in the default browser.
        case page(URL)
    }

    static func place(for query: String, utterance: String, on snapshot: AccessibilitySnapshot?) -> Place? {
        let web = SearchSites.webSearchPage(for: query).map(Place.page)
        guard let snapshot, !snapshot.elements.isEmpty else { return web }
        guard KnownApplications.isBrowser(snapshot.app.bundleID) else { return hasItsOwnSearch(snapshot) ? .inFront : web }
        let targeting = SearchFieldTargeting()
        if let site = SearchSites.site(ofPageTitled: snapshot.windowTitle) {
            // Its field when it is there and empty; else its search page, which needs no field.
            if targeting.actions(for: utterance, on: snapshot) != nil { return .inFront }
            return site.searchURL(for: query).map(Place.page)
        }
        // "… no Receitas Caseiras", with that page in front: its name is left out of what is typed.
        if let typed = targeting.query(in: utterance, on: snapshot), count(typed) + 1 < count(query) { return .inFront }
        return web
    }

    private static func count(_ text: String) -> Int { TextNormalizer.words(TextNormalizer.normalize(text)).count }

    /// An app with a search of its own: a field for it, wherever it is and whatever it holds, or the button that shows one.
    private static func hasItsOwnSearch(_ snapshot: AccessibilitySnapshot) -> Bool {
        snapshot.elements.contains { SearchFieldTargeting.isSearchField($0) || SearchFieldTargeting.isSearchButton($0) }
    }
}
