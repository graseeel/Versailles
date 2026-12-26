import Foundation
import Testing
import VersaillesTestSupport

/// A port of the common code that Windows leaves out answers something empty, and what the person has on the Mac is not there: nothing
/// fails. Here it has to be connected, or to be on the list.
@Suite("Ports of Windows")
struct WindowsPortsTests {
    private static let root = (0..<4).reduce(URL(fileURLWithPath: #filePath)) { path, _ in path.deletingLastPathComponent() }

    @Test func noneGoesAwayInSilence() async throws {
        let survey = try await PortSurvey(root: Self.root), list = try WindowsPortsList(root: Self.root)
        // Read well: these have been connected for long, one of each kind.
        for port in ["Overlay.showAnswer(_:isComplete:)", "SessionCoordinator.Dependencies.frontWaiter", "TurnRouterEngine.citedApplications",
                     "CaptureConfiguration.showsCursor", "SessionCoordinator.setSilentMode()"] {
            #expect(survey.ports[port]?.onWindows != nil, "\(port)")
        }
        for problem in list.problems(in: survey) { Issue.record("\(problem)") }
        print(list.count(in: survey).joined(separator: "\n"))
    }

    // MARK: - The reading

    /// The common code of the tests below: one port of each kind.
    private static let common = [
        "VersaillesPlatform/Eyes.swift": """
        public struct Look: Sendable { public var deep: Bool; public var limit: Int; public init(deep: Bool = false, limit: Int) {} }
        public protocol Eyes: Sendable { func read(_ look: Look) async -> String; func address(of name: String) async -> URL? }
        public extension Eyes { func address(of name: String) async -> URL? { nil } }
        public protocol Ears { func hear() }
        """,
        "VersaillesRuntime/Session.swift": """
        public actor Session {
            public struct Dependencies: Sendable {
                public var clock: Int
                public var stopListener: (any Stopping)? = nil
                public var measure: (@Sendable (String) -> Bool)?
                public var origin: Origin = .typed
                public init(clock: Int, measure: (@Sendable (String) -> Bool)? = nil) {}
            }
            public init(dependencies: Dependencies) {}
            public func begin(quietly: Bool = false) {}
            public func hold() {}
        }
        """,
        "VersaillesRuntime/Listener.swift": "public final class Listener { public init(names: [String]) {} }",
        "VersaillesRuntime/Hint.swift": "public enum Hint { public static func text() -> String { \"\" } }",
        "VersaillesRuntime/Origin.swift": "public enum Origin: Sendable { case typed, said }",
    ]
    private static let mac = [
        "VersaillesMac/App.swift": """
        struct MacEyes: Eyes {
            func read(_ look: Look) async -> String { look.deep ? "a" : "\\(look.limit)" }
            func address(of name: String) async -> URL? { URL(string: name) }
        }
        final class MacEars: Ears { func hear() {} }
        func start() async {
            var dependencies = Session.Dependencies(clock: 1) { !$0.isEmpty }
            dependencies.stopListener = Stopper(Listener(names: []))
            dependencies.origin = Origin.said
            let session = Session(dependencies: dependencies)
            await session.begin(quietly: true)
            await session.hold()
            print(Hint.text())
        }
        """,
    ]

    private static func survey(_ windows: String, from main: String = Self.main, and mac: [String: String] = [:],
                               shared: [String: String] = [:]) async -> PortSurvey {
        await PortSurvey(common: common, mac: Self.mac.merging(mac) { $1 },
                         windows: ["VersaillesWindows/App.swift": windows, "VersaillesWinApp/main.swift": main], shared: shared)
    }
    private static func missing(_ windows: String, from main: String = Self.main) async -> Set<String> {
        await survey(windows, from: main).missing
    }

    private static let main = "import VersaillesWindows\nstart(WindowsEyes(), WindowsEars())"
    /// Windows as it would be with nothing left out.
    private static let whole = """
        struct WindowsEyes: Eyes {
            func read(_ look: Look) async -> String { look.deep ? "a" : "\\(look.limit)" }
            func address(of name: String) async -> URL? { URL(string: name) }
        }
        final class WindowsEars: Ears { func hear() {} }
        func connect(_ dependencies: inout Session.Dependencies) { dependencies.stopListener = Stopper(Listener(names: [])) }
        func start(_ eyes: any Eyes, _ ears: any Ears) async {
            var dependencies = Session.Dependencies(clock: 1, measure: { !$0.isEmpty })
            connect(&dependencies)
            dependencies.origin = .said
            let session = Session(dependencies: dependencies)
            await session.begin(quietly: true)
            await session.hold()
            print(Hint.text())
        }
        """

    @Test func nothingIsMissingWhenEverythingIsConnected() async {
        #expect(await Self.missing(Self.whole) == [])
    }

    /// What is taken from Windows, and the port that goes away with it.
    @Test(arguments: [
        ("    func address(of name: String) async -> URL? { URL(string: name) }\n", "", "Eyes.address(of:)"),
        ("look.deep ? \"a\" : ", "", "Look.deep"),
        ("final class WindowsEars: Ears { func hear() {} }", "", "Ears"),
        ("dependencies.stopListener = Stopper(Listener(names: []))", "print(Listener.self)", "Session.Dependencies.stopListener"),
        ("dependencies.stopListener = Stopper(Listener(names: []))", "dependencies.stopListener = nil; print(Listener.self)", "Session.Dependencies.stopListener"),
        ("dependencies.stopListener = Stopper(Listener(names: []))", "dependencies.stopListener = Stopper()", "Listener"),
        ("dependencies.origin = .said", "print(Origin.said)", "Session.Dependencies.origin"),
        (", measure: { !$0.isEmpty }", "", "Session.Dependencies.measure"),
        (", measure: { !$0.isEmpty }", ", measure: nil", "Session.Dependencies.measure"),
        (", measure: { !$0.isEmpty }", " /* , measure: { !$0.isEmpty } */", "Session.Dependencies.measure"),
        ("quietly: true", "", "Session.begin(quietly:)"),
        ("await session.hold()", "print(\"session.hold()\")", "Session.hold()"),
        ("await session.hold()", "#if os(macOS)\nawait session.hold()\n#endif", "Session.hold()"),
        ("print(Hint.text())", "// Hint.text()", "Hint"),
    ])
    func whatIsLeftOutIsSeen(_ was: String, _ became: String, _ port: String) async {
        let windows = Self.whole.replacingOccurrences(of: was, with: became)
        #expect(windows != Self.whole)
        #expect(await Self.missing(windows) == [port])
    }

    /// A piece can be written, with its own tests, and nothing in the app get to it: the person has nothing of it yet.
    @Test(arguments: [
        ("connect(&dependencies)", "", ["Session.Dependencies.stopListener", "Listener"]),
        // Two that only call one another.
        ("await session.hold()", "}\nfunc press() { release() }\nfunc release() { press(); Session(dependencies: .init(clock: 1)).hold()",
         ["Session.hold()", "Hint"]),
        // An object that nobody makes, but for what it answers without being made.
        ("await session.hold()", "print(Held.text)\n}\nfinal class Held { static let text = Hint.text()\nfunc press(_ one: Session) { one.hold() }",
         ["Session.hold()"]),
        // Another one with the same name is the one that is called.
        ("await session.hold()", "clock.measure()\n}\nenum Room { static func measure(_ one: Session) { one.hold() }",
         ["Session.hold()", "Hint"]),
        // What it would add to a type says nothing of that type.
        ("print(Hint.text())", "}\nextension Hint { static func press() { print(text()) }", ["Hint"]),
        ("WindowsEyes()", "nil", ["Eyes"]),
    ])
    func whatNothingGetsToIsMissing(_ was: String, _ became: String, _ ports: [String]) async {
        let windows = Self.whole.replacingOccurrences(of: was, with: became), main = Self.main.replacingOccurrences(of: was, with: became)
        #expect(windows != Self.whole || main != Self.main)
        let survey = await Self.survey(windows, from: main)
        #expect(survey.missing == Set(ports))
        for port in ports { #expect(survey.ports[port]?.unreached == "VersaillesWindows/App.swift", "\(port)") }
    }

    /// There is more than one way to get to an object or to call a function.
    @Test(arguments: [
        ("WindowsEyes()", "WindowsEyes.shared", "\nextension WindowsEyes { static let shared = Self() }"),
        ("WindowsEyes()", "eyes()", "\nfunc eyes() -> any Eyes { FarEyes() }\nfinal class FarEyes: WindowsEyes {}"),
        ("WindowsEyes()", "make(WindowsEyes.self)", ""),
        ("WindowsEyes()", "Seen()", "\ntypealias Seen = WindowsEyes"),
        ("WindowsEyes()", "Both(eyes: .init(depth: 2)).eyes",
         "\nstruct Both { let eyes: WindowsEyes }\nextension WindowsEyes { init(depth: Int) {} }"),
        // By somebody else, who only knows what it is.
        ("start(", "let app = App()\nrun(app, ", "\nfinal class App: Application { func applicationDidStart() { start(eyes, ears) } }"),
        ("start(", "App.launch(", "\nenum App { static let launch = start }"),
    ])
    func whatIsGotToInAnotherWayIsConnected(_ was: String, _ became: String, _ more: String) async {
        #expect(await Self.missing(Self.whole + more, from: Self.main.replacingOccurrences(of: was, with: became)) == [])
        #expect(await Self.missing(Self.whole + more, from: "") != [])
    }

    /// The same object by another variable, which may be empty or come from a closure.
    @Test(arguments: [
        ("dependencies.origin = ", "var held: Session.Dependencies? = dependencies\nheld?.origin = "),
        ("await session.hold()", "let held: Session? = session\nif let other = held { await other.hold() }"),
        ("await session.hold()", "let make: @Sendable () -> Session = { session }\nlet other = make()\nawait other.hold()"),
    ])
    func whatIsHeldInAnotherWayIsConnected(_ was: String, _ became: String) async {
        let windows = Self.whole.replacingOccurrences(of: was, with: became)
        #expect(windows != Self.whole)
        #expect(await Self.missing(windows) == [])
    }

    /// A file of the Mac in the package of Windows connects nothing until somebody there uses it.
    @Test func aSharedFileThatNobodyUsesIsMissing() async {
        let shared = ["VersaillesMac/Wake.swift": """
        final class Wake {
            struct Environment { var sound: (() -> Bool)? = nil }
            init(_ environment: Environment) {}
        }
        """]
        func missing(_ main: String) async -> Set<String> {
            await Self.survey(Self.whole, from: Self.main + main, and: ["VersaillesMac/Uses.swift": "let wake = Wake(Wake.Environment(sound: { true }))"],
                              shared: shared).missing
        }
        #expect(await missing("").contains("Wake"))
        #expect(await missing("\nlet wake = Wake(Wake.Environment())") == ["Wake.Environment.sound"])
        #expect(await missing("\nlet wake = Wake(.init(sound: { false }))") == [])
    }

    /// Files that only use one another are one thing to connect, with all that they do for the Mac.
    @Test func sharedFilesThatComeTogetherAreOne() async {
        let shared = [
            "VersaillesMac/Filter.swift": """
            final class Filter {
                struct Environment { var now: () -> Int }
                static let shared = Filter(.live)
                init(_ environment: Environment) {}
                func lane() -> Lane { Lane(self) }
                func judge() -> Bool { Hint.text().isEmpty }
            }
            """,
            "VersaillesMac/Lane.swift": "final class Lane { init(_ filter: Filter) { print(Level.quiet) } }",
            "VersaillesMac/Level.swift": "enum Level { static let quiet = 1 }",
        ]
        let mac = ["VersaillesMac/Uses.swift": "let lane: Lane = Filter.shared.lane(); let isHeard = Filter.shared.judge(); let least = Level.quiet"]
        let windows = Self.whole.replacingOccurrences(of: "print(Hint.text())", with: "") + "\nextension Filter.Environment { static let live = Self(now: { 1 }) }"
        func survey(_ main: String) async -> PortSurvey { await Self.survey(windows, from: Self.main + main, and: mac, shared: shared) }
        let nobody = await survey("")
        #expect(nobody.missing == ["Filter", "Hint"])
        // Another one may have the same names inside.
        let other = "\nstruct Sound { struct Environment { static let live = Self() }\nlet environment: Environment }\nprint(Sound(environment: .live))"
        #expect(await survey(other).missing == ["Filter", "Hint"])
        // By any of the names that the Mac says.
        for name in ["Filter", "Lane"] { #expect(WindowsPortsList("[sound]\n\(name): V1\nHint: A1").problems(in: nobody) == []) }
        #expect(WindowsPortsList("[sound]\nHint: A1").problems(in: nobody).count == 1)
        // Then what is left of them.
        #expect(await survey("\nprint(Filter.shared.judge())").missing == ["Lane"])
        #expect(await survey("\nprint(Filter.shared.judge(), Filter.shared.lane())").missing == [])
    }

    /// By the name of what has to be connected, and not by everything that comes with it.
    @Test func whatIsMissingIsSaidOnce() async {
        func missing(_ common: String, shared: String = "", mac: String, windows: String = "") async -> Set<String> {
            await PortSurvey(common: ["VersaillesRuntime/One.swift": common], mac: ["VersaillesMac/App.swift": mac],
                             windows: ["VersaillesWinApp/main.swift": windows], shared: ["VersaillesMac/Shared.swift": shared]).missing
        }
        // Until Windows makes one too, and then what it leaves out.
        let call = "public struct Call { public init(phrase: String? = nil, sound: [Int]? = nil) {} }", made = "print(Call(phrase: \"a\", sound: [1]))"
        #expect(await missing(call, mac: made, windows: "func heard(_ call: Call) {}") == ["Call"])
        #expect(await missing(call, mac: made, windows: "print(Call(phrase: nil))") == ["Call.phrase", "Call.sound"])
        #expect(await missing(call, mac: made, windows: made) == [])
        // The same for what it is told to do.
        let flow = "public actor Flow { public static let least = 8\npublic init(step: Int = 0, page: Int = 0) {}\npublic func advance() {} }"
        let steps = "let flow = Flow(step: 1, page: 2); await flow.advance()"
        #expect(await missing(flow, mac: steps, windows: "print(Flow.least)") == ["Flow"])
        #expect(await missing(flow, mac: steps, windows: "let flow = Flow(step: 1, page: 2)") == ["Flow.advance()"])
        // The file of both, and not also the protocol that it answers for.
        let nose = "public protocol Nose { func smell() }", shared = "final class Smell: Nose { func smell() {} }"
        #expect(await missing(nose, shared: shared, mac: "print(Smell())") == ["Shared"])
        #expect(await missing(nose, shared: shared, mac: "print(Smell())", windows: "print(Smell())") == [])
        // A variable is not the function with its name.
        let room = "public final class Room { public var place: Int { 1 }\npublic func place(of name: Int) -> Int { name }\npublic init() {} }"
        #expect(await missing(room, mac: "let room = Room(); print(room.place)", windows: "print(Room())") == [])
        #expect(await missing(room, mac: "let room = Room(); print(room.place(of: 1))", windows: "print(Room())") == ["Room.place()"])
    }

    // MARK: - The list

    @Test func theListOnlyGetsShorter() async {
        func problems(_ windows: String, _ list: String) async -> Int { WindowsPortsList(list).problems(in: await Self.survey(windows)).count }
        let noHint = Self.whole.replacingOccurrences(of: "print(Hint.text())", with: "")
        #expect(await problems(Self.whole, "") == 0)
        #expect(await problems(noHint, "") == 1)
        #expect(await problems(noHint, "[eyes]\nHint: A1") == 0)
        #expect(await problems(noHint, "[does not apply]\nHint: there is none") == 0)
        // Connected, gone from the Mac, there twice, with no number.
        #expect(await problems(Self.whole, "[eyes]\nHint: A1") == 1)
        #expect(await problems(noHint, "[eyes]\nHint: A1\nSession.sing(): A2") == 1)
        #expect(await problems(noHint, "[eyes]\nHint: A1\n[ears]\nHint: A1") == 1)
        #expect(await problems(noHint, "[eyes]\nHint") == 1)
        // A name that is no port is looked for in the whole code; a rule in words is left to whoever makes it true.
        #expect(await problems(Self.whole, "[eyes]\nMacEyes: A3\nA rule in words: A4") == 0)
        #expect(await problems(Self.whole + "\ntypealias Mine = MacEyes", "[eyes]\nMacEyes: A3") == 1)
    }
}

private extension PortSurvey {
    var missing: Set<String> { Set(ports.filter { $0.value.onWindows == nil }.keys) }
}
