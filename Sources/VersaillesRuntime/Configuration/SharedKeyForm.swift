import Foundation
import VersaillesCore
import VersaillesProviders

/// What the form of a service whose one key decides and writes holds until it is saved, on every system.
/// Whoever has the form asks the service, and hands it the answers here.
public struct SharedKeyForm: Equatable, Sendable {
    public typealias Use = SharedKeyService.Use

    public let service: SharedKeyService
    public let uses: [Use]
    public var chosen: Set<Use>
    public var names: [Use: String]
    /// A key typed after a test may belong to another account.
    public var key = "" { didSet { if key != oldValue { wasAsked = false } } }
    public private(set) var keySaved = false
    /// The person wants another key, and the saved one stays as it is for whoever uses it.
    public private(set) var ownKey = false
    public private(set) var plan: OpenCodePlan
    public private(set) var planIsByHand = false
    /// The account answered which plan this key has.
    public private(set) var found = false
    /// It has, for the key and the plan that are here now.
    public private(set) var wasAsked = false { didSet { if !wasAsked { found = false } } }
    private var suggested: [Use: String]

    public init(_ service: SharedKeyService, uses: [Use], in editing: ProviderEditing) {
        self.service = service
        self.uses = uses
        let entries = uses.map { editing.entry(turningOn: $0, of: service) }
        chosen = Set(uses)
        suggested = Dictionary(uniqueKeysWithValues: zip(uses, entries.map(\.model)))
        names = suggested
        plan = entries.lazy.compactMap(\.openCodePlan).first ?? .balance
    }

    public var needsKey: Bool { !keySaved || ownKey }
    public var secret: Secret? { needsKey && !key.isEmpty ? Secret(key) : nil }
    public var canSave: Bool {
        !chosen.isEmpty && !chosen.contains { name(of: $0).isEmpty } && !(ownKey && key.isEmpty)
    }
    /// Whether the account still has to say which plan pays, and which models it has. `secret`: the key that is being saved.
    public func hasToAsk(with secret: Secret?) -> Bool { service == .openCode && !wasAsked && (secret != nil || keySaved) }

    public func name(of use: Use) -> String {
        (names[use] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public func entry(for use: Use, in editing: ProviderEditing) -> ConfiguredProvider {
        let name = name(of: use)
        return editing.entry(turningOn: use, of: service, model: name.isEmpty ? nil : name,
                             ownKey: ownKey, plan: service == .openCode ? plan : nil)
    }

    /// One is saved for every use, and may go to the service.
    public func hasSavedKey(in editing: ProviderEditing) async -> Bool {
        for use in uses where await !editing.hasSavedKey(for: service.preset(use), of: service) { return false }
        return true
    }

    public mutating func savedKeyWasFound() { keySaved = true }

    public mutating func useAnotherKey(_ another: Bool) {
        ownKey = another
        key = ""
        wasAsked = false
    }

    public mutating func choose(_ plan: OpenCodePlan) {
        self.plan = plan
        planIsByHand = true
        wasAsked = false
    }

    // MARK: - What the account answered, in this order

    public mutating func take(_ account: ProviderConnectionTester.OpenCodeAccount?) {
        if let account, !planIsByHand { plan = account.plan }
    }

    /// A name the person typed is theirs; saving refuses it when it does not work.
    public mutating func take(_ models: [ProviderModelInfo], in editing: ProviderEditing) throws {
        for use in uses where name(of: use) == suggested[use] {
            guard let name = models.suggestion(for: entry(for: use, in: editing)) else {
                if chosen.contains(use) { throw UnsuitableModel(group: use.group, plan: plan) }
                continue
            }
            suggested[use] = name
            names[use] = name
        }
    }

    /// `typed`: the key it was asked about. Another one typed meanwhile was not.
    public mutating func asked(about typed: String, found answered: Bool) {
        guard typed == key else { return }
        wasAsked = true
        found = answered
    }

    /// Which plan pays, and how that is known.
    public func planNote(preferredLanguages: [String] = Locale.preferredLanguages) -> String {
        func text(_ portuguese: String, _ english: String) -> String { appText(portuguese, english, preferredLanguages: preferredLanguages) }
        if planIsByHand { return text("Escolhido por você.", "Chosen by you.") }
        guard found else {
            return text("O Versailles descobre ao testar ou salvar a chave.", "Versailles finds out when it tests or saves the key.")
        }
        return plan == .go ? text("Esta chave tem o plano Go.", "This key has the Go plan.")
            : text("Esta chave usa o saldo da API.", "This key uses the API balance.")
    }
}

public extension SharedKeyService.Use {
    var switchTitle: String { switchTitle(preferredLanguages: Locale.preferredLanguages) }

    func switchTitle(preferredLanguages: [String]) -> String {
        self == .decision ? appText("Usar para decidir", "Use for deciding", preferredLanguages: preferredLanguages)
            : appText("Usar para escrever", "Use for writing", preferredLanguages: preferredLanguages)
    }
}

public extension OpenCodePlan {
    var title: String { title(preferredLanguages: Locale.preferredLanguages) }

    func title(preferredLanguages: [String]) -> String {
        self == .go ? appText("Plano Go", "Go Plan", preferredLanguages: preferredLanguages)
            : appText("Saldo da API", "API Balance", preferredLanguages: preferredLanguages)
    }
}
