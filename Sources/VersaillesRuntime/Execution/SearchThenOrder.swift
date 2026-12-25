import Foundation
import VersaillesCore

/// "entra no <site>, pesquisa X e clica no primeiro": the search page is opened, its results are waited for and the
/// one asked by position is pressed, with no model. What has no local way goes to the model alone, from the new page.
struct SearchThenOrder: Equatable {
    /// The search results to open.
    let page: URL
    /// What is left after the search, as written.
    let orders: String

    /// The mark of the step that opens the search: the loop waits for the results behind it.
    static let rationale = "search then order"
    /// The longest the results are waited for, between short readings.
    static let resultsWait: Duration = .milliseconds(5_000)
    static let pollInterval: Duration = .milliseconds(150)
    /// Readings of a loaded page that the screen cannot settle before the model is asked.
    static let settledReadings = 4
    static let resultsNote = "The search results for what was asked are already open. Do only what is left of the request, on this page."

    /// Nil unless the request has a second order and `page` is a search of the site table: an address the person
    /// named has no results to wait for.
    init?(page: URL, request: String) {
        guard let split = NextOrder.split(request) else { return nil }
        self.page = page
        orders = split.orders
        guard site != nil else { return nil }
    }

    /// The position asked of the results, and what is left after it. A bare "o primeiro" is of what the page lists.
    var pick: (reference: OrdinalReference, after: String?)? {
        let split = NextOrder.split(orders)
        var first = split?.head ?? orders
        if first.lowercased().hasSuffix(" one") { first.removeLast(4) }
        let noun = site?.playsVideo == true ? "video" : "resultado"
        guard let reference = OrdinalReference.parse(first) ?? OrdinalReference.parse(first + " " + noun) else { return nil }
        return (reference, split?.orders)
    }

    private var site: SearchSite? {
        let query = Self.searched(page)
        return SearchSites.standard.first { site in
            guard let search = site.searchURL(for: query, from: page) else { return false }
            return search.host() == page.host() && search.path() == page.path()
        }
    }

    /// Whether the window in front is the results asked for: its title has the words searched next to the site's
    /// name or a word for searching. A page that only starts with them (a video of that name) does not read so.
    func showsResults(_ snapshot: AccessibilitySnapshot) -> Bool {
        let title = Self.spoken((snapshot.windowTitle ?? "").replacingOccurrences(
            of: #"^\s*\(\d+\+?\)"#, with: "", options: .regularExpression))
        let query = Self.spoken(Self.searched(page))
        guard query.count > 2 else { return false }
        let names = (site?.names ?? []).map(Self.spoken)
        let after = names + [" pesquisa ", " search ", " busca "]
        return after.contains { title.hasPrefix(query + $0.dropFirst()) }
            || title.contains(" search" + query) || title.contains(" pesquisa" + query)
            || title.hasSuffix(query) && names.contains { title.hasPrefix($0) }
    }

    /// The words the page searches, as its address carries them.
    private static func searched(_ page: URL) -> String {
        let items = URLComponents(url: page, resolvingAgainstBaseURL: false)?.queryItems
        guard let value = items?.first?.value else { return page.lastPathComponent.replacingOccurrences(of: "-", with: " ") }
        return value.replacingOccurrences(of: "+", with: " ")
    }

    /// The words of a text, spaced on both sides so that a run of them can be looked for.
    private static func spoken(_ text: String) -> String {
        let folded = text.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil).lowercased()
        return " " + folded.split { !$0.isLetter && !$0.isNumber }.joined(separator: " ") + " "
    }

    /// Reads the page as it arrives: the item is pressed on the second reading in a row that has it.
    struct Watch {
        enum Reading: Equatable {
            case waiting
            case chosen(ElementID)
            case none
        }

        let request: SearchThenOrder
        let reference: OrdinalReference
        private var last: String?
        private var unsettled = 0
        private(set) var miss = "title"

        init(_ request: SearchThenOrder, _ reference: OrdinalReference) {
            self.request = request
            self.reference = reference
        }

        mutating func read(_ snapshot: AccessibilitySnapshot) -> Reading {
            guard request.showsResults(snapshot) else {
                (last, unsettled, miss) = (nil, 0, "title")
                return .waiting
            }
            guard case let .target(id) = OrdinalTargeting().resolve(reference, on: snapshot),
                  let element = snapshot.elements.first(where: { $0.id == id }) else {
                last = nil
                miss = "unsettled"
                unsettled += 1
                return unsettled >= SearchThenOrder.settledReadings ? .none : .waiting
            }
            let label = LocalTargetWords.visibleText(element) ?? ""
            defer { last = label }
            miss = "moving"
            return last == label ? .chosen(id) : .waiting
        }
    }
}

/// Whether the words alone have a way with no model: what is left after a search then takes it.
protocol LeftoverRouting {
    func hasLocalPath(_ transcript: Transcript) -> Bool
}

extension TurnRouterEngine: LeftoverRouting {
    func hasLocalPath(_ transcript: Transcript) -> Bool {
        let decision = fastPath.evaluate(transcript: transcript, sessionOpen: true, snapshot: nil, lastActionLine: nil)
        return decision.route == .local && !decision.stop && decision.clarification == nil && decision.remainder == nil
            && (!decision.actions.isEmpty || decision.intent != nil)
    }
}
