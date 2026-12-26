import VersaillesCore
import VersaillesPlatform
import VersaillesRuntime

/// The search of the open tabs of a browser. It finds none yet, and is not connected: a request for a tab goes on as before.
struct LinuxTabSearch: TabSearchSurface {
    let input: LinuxInputDriver

    func isInFront(_ app: AppRef) async -> Bool { false }
    func focus(in app: AppRef) async -> TabSearchFocus? { nil }
    func rows(listedWith field: TabSearchFocus, in app: AppRef) async -> [String]? { nil }
    func windowTitle(of app: AppRef) async -> String? { nil }
    func send(_ primitive: InputPrimitive) async throws { throw VersaillesError.unsupported("Tab search") }
}
