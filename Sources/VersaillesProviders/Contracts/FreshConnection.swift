import Foundation

/// Asks the transport for a request on a connection of its own, not the warm one it keeps.
///
/// The planner's one new try after a text model wrote nothing in time (`timeout-firstText`, field log of
/// 21/12/2026: 3 of 23 calls) runs with this set: the connection the first call waited on may be the reason,
/// so the second call opens a new one. A task-local, so it reaches the transport through any generator without
/// a new parameter on every request type; a task started inside the scope inherits it (`Task {}` copies the
/// task-local values, `Task.detached` does not). Transports that keep no connections ignore it.
public enum HTTPConnectionScope {
    @TaskLocal public static var requiresFreshConnection = false
}
