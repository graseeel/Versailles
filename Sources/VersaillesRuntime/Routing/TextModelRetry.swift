import Foundation
import VersaillesCore
import VersaillesProviders

/// The one new try after the text model did not answer in time.
///
/// Field log 07:26: the slow calls were the service's, not the request's (the same request measured 9.1 s and then
/// 1.9 s), and the new try on the same service, on a new connection, was late again in 2 of 3 cases. So the new try
/// goes to the **next text model in the person's list** when there is one with a key; only without another one does
/// it go to the same model, on a connection of its own (`HTTPConnectionScope.requiresFreshConnection`).
///
/// The caller marks the new try with `$isSecondAttempt`; whoever calls the generator (`TurnRouterEngine`,
/// `DirectTextWriter`) asks `route(_:)` which generator to call and whether on a new connection. A task-local value
/// crosses the router and the writer without changing their signatures, and the `Task {}` the generators create
/// inherits it (SE-0311, https://github.com/swiftlang/swift-evolution/blob/main/proposals/0311-task-locals.md).
public enum TextModelRetry {
    /// True while the new try after a late answer is being started.
    @TaskLocal public static var isSecondAttempt = false

    /// Where a call goes: the generator and whether it must use a connection of its own.
    struct Route {
        var generator: any GeneratorProvider
        var freshConnection: Bool
    }

    /// The generator for this call. Outside a new try, `base` as it is. In a new try: with several text models
    /// (`GeneratorFallback`), the list starting at the next one (the late one goes last); with one, the same one on
    /// a new connection.
    static func route(_ base: any GeneratorProvider) -> Route {
        guard isSecondAttempt else { return Route(generator: base, freshConnection: false) }
        if let fallback = base as? GeneratorFallback, fallback.generators.count > 1 {
            return Route(generator: fallback.startingAtNext(), freshConnection: false)
        }
        return Route(generator: base, freshConnection: true)
    }

    /// Calls `generate` on the generator `route(_:)` picks, with the connection scope it needs. The scope only has to
    /// hold while `generate` runs: the tasks the generator creates there inherit it.
    static func generate(
        _ base: any GeneratorProvider,
        _ request: GenerationRequest
    ) -> (stream: AsyncThrowingStream<GenerationEvent, Error>, generator: any GeneratorProvider) {
        let route = route(base)
        let stream = HTTPConnectionScope.$requiresFreshConnection.withValue(
            route.freshConnection || HTTPConnectionScope.requiresFreshConnection
        ) {
            route.generator.generate(request)
        }
        return (stream, route.generator)
    }

    /// A failure that earns the new try: nothing written within `firstText`, or the transport's own timeout.
    /// A stalled answer (text came, then stopped) is not one: steps of it may already have acted.
    public static func isLate(_ error: Error) -> Bool {
        if let late = error as? TextModelTimedOut { return late.phase == .firstText }
        if case .timeout? = error as? VersaillesError { return true }
        return false
    }

    /// The log tag of a late failure: `timeout-firstText` or `transport-timeout` (never a message).
    public static func kind(of error: Error) -> String {
        if let late = error as? TextModelTimedOut { return "timeout-\(late.phase.rawValue)" }
        return TextModelCallReport.kind(of: error)
    }

    /// On the pill while the new try runs.
    public static func retryingMessage(preferredLanguages: [String] = Locale.preferredLanguages) -> String {
        SpokenMessages.isPortuguese(preferredLanguages) ? "Demorou, tentando de novo…" : "Taking too long, trying again…"
    }

    /// On the pill when the new try was late too.
    public static func lateAgainMessage(preferredLanguages: [String] = Locale.preferredLanguages) -> String {
        SpokenMessages.isPortuguese(preferredLanguages)
            ? "O modelo não respondeu a tempo. Tente de novo."
            : "The model did not answer in time. Try again."
    }
}

extension GeneratorFallback {
    /// The same text models, starting at the second: the first one goes last.
    func startingAtNext() -> GeneratorFallback {
        GeneratorFallback(first: generators[1], rest: Array(generators.dropFirst(2)) + [generators[0]])
    }
}
