import Foundation
import Testing
import VersaillesCore
import VersaillesProviders
import VersaillesTestSupport
@testable import VersaillesRuntime

// The clock, the zone of the Mac, the language, the hour format, the zones and `zone.tab` are all given here: nothing
// depends on when or where the tests run. Only the names of the places come from the system.

/// Tuesday, 22 December 2026, 23:12 UTC: 20:12 in São Paulo, already Wednesday in Tokyo.
private let instant = Date(timeIntervalSince1970: 1_797_981_120)

private let identifiers = [
    "GMT", "America/Sao_Paulo", "America/New_York", "America/Mexico_City", "America/Cancun", "America/Indiana/Petersburg",
    "America/Argentina/Buenos_Aires", "America/Argentina/San_Juan", "Antarctica/Davis", "Asia/Singapore", "Asia/Tbilisi", "Asia/Tokyo",
    "Australia/Perth", "Australia/Sydney", "Europe/Amsterdam", "Europe/Jersey", "Europe/Lisbon", "Europe/London",
    "America/Grenada", "America/Santarem",
]

private let zoneTable = """
    # code	coordinates	zone	comment
    RE	-2052+05528	Indian/Reunion
    AR	-3436-05827	America/Argentina/Buenos_Aires
    AR	-3124-06411	America/Argentina/Cordoba
    AU	-3352+15113	Australia/Sydney
    AU	-3157+11551	Australia/Perth
    DE	+5230+01322	Europe/Berlin
    DE	+4742+00841	Europe/Busingen
    GD	+1203-06145	America/Grenada
    GE	+4143+04449	Asia/Tbilisi
    JE	+491101-0020624	Europe/Jersey
    JP	+353916+1394441	Asia/Tokyo
    MX	+1924-09909	America/Mexico_City
    MX	+2105-08646	America/Cancun
    NL	+5222+00454	Europe/Amsterdam
    PT	+3843-00908	Europe/Lisbon
    PT	+3744-02540	Atlantic/Azores
    """

/// How many times something was asked for.
private final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    var value: Int { lock.withLock { count } }
    func add() { lock.withLock { count += 1 } }
}

/// Counts model calls; its stream never ends on its own, like a slow model, until it is cancelled.
private final class SlowGenerator: GeneratorProvider, @unchecked Sendable {
    let id = ProviderID(rawValue: "slow-generator")
    let displayName = "Slow"
    let kind = ProviderKind.generator
    let capabilities: Set<Capability> = [.textInput, .textGeneration, .streamingOutput]
    let starts = Counter()

    func generate(_ request: GenerationRequest) -> AsyncThrowingStream<GenerationEvent, Error> {
        starts.add()
        return AsyncThrowingStream { _ in }
    }

    func waitForStart() async -> Bool {
        for _ in 0..<400 {
            if starts.value > 0 { return true }
            try? await Task.sleep(for: .milliseconds(5))
        }
        return false
    }
}

private func testClock(language: String = "pt-BR", uses24Hour: Bool = true, table: String? = zoneTable,
                   now: Date = instant, zone: String = "America/Sao_Paulo") -> SpokenClock {
    SpokenClock(now: { now }, timeZone: { TimeZone(identifier: zone) ?? .gmt }, preferredLanguages: { [language] },
                uses24Hour: { uses24Hour }, places: PlaceNames(identifiers: identifiers, zoneTable: { table }))
}

@Suite("Spoken clock: what is a question")
struct ClockQuestionTests {
    @Test(arguments: [
        ("que horas são", ClockQuestion.Kind.time, nil), ("Que horas são agora?", .time, nil),
        ("Versailles, que horas são?", .time, nil), ("me diz que horas são, por favor", .time, nil),
        ("que horas são, Versailles", .time, nil), ("que horas são em Tóquio?", .time, "toquio"),
        ("que horas", .time, nil), ("Que hora são em Tóquio?", .time, "toquio"), ("que hora são", .time, nil),
        ("Versailles, me diz que horas são agora em Nova York, por favor", .time, "nova york"),
        ("que horas são no Japão", .time, "japao"), ("que horas são na Austrália", .time, "australia"),
        ("que horas são lá em Londres agora", .time, "londres"), ("qual é o horário em Lisboa", .time, "lisboa"),
        ("que dia é hoje", .date, nil), ("qual é a data de hoje?", .date, nil), ("que dia é hoje em Tóquio", .date, "toquio"),
        ("que dia da semana é hoje", .weekday, nil), ("what time is it", .time, nil),
        ("What time is it in Tokyo?", .time, "tokyo"), ("Versailles, can you tell me what time it is in New York please", .time, "new york"),
        ("what time is it right now in London", .time, "london"), ("what's the date today", .date, nil),
        ("what day is it", .date, nil), ("what day of the week is it today", .weekday, nil),
    ])
    func asked(_ said: String, _ kind: ClockQuestion.Kind, _ place: String?) {
        let question = ClockQuestion.read(said, wakeWords: ["versailles"])
        #expect(question?.kind == kind)
        #expect(question?.place == place)
    }

    @Test(arguments: [
        "que horas começa o jogo", "que horas eram em Lisboa quando ele ligou", "que dia é o Natal", "que dia é amanhã",
        "que horas você chega", "que horas são no", "qual é o horário", "what time does the game start",
        "what time was it in Lisbon", "what day is Christmas", "what's the time difference to Tokyo", "abre o relógio",
        "",
    ])
    func leftToTheModel(_ said: String) {
        #expect(ClockQuestion.read(said) == nil)
    }
}

@Suite("Spoken clock: the answer")
struct SpokenClockTests {
    @Test(arguments: [
        ("que horas são", "20:12"), ("que horas são em São Paulo", "20:12 em São Paulo"),
        ("que horas são em Tóquio?", "08:12 de quarta-feira em Tóquio"), ("que horas são em Nova York", "18:12 em Nova York"),
        ("que horas são no Japão", "08:12 de quarta-feira no Japão"),
        ("que horas são na Alemanha", "00:12 de quarta-feira na Alemanha"),
        ("que horas são na Argentina", "20:12 na Argentina"), ("que horas são em Buenos Aires", "20:12 em Buenos Aires"),
        ("que dia é hoje", "Terça-feira, 22 de dezembro de 2026"), ("que dia da semana é hoje", "Terça-feira"),
        ("que dia é hoje em Tóquio", "Quarta-feira, 23 de dezembro de 2026 em Tóquio"),
        ("que dia da semana é hoje no Japão", "Quarta-feira no Japão"),
        ("what time is it in Tokyo", "08:12 de quarta-feira em Tóquio"),
        ("what time is it in Japan", "Japão: 08:12 de quarta-feira"),
    ])
    func inPortuguese(_ said: String, _ expected: String) async {
        #expect(await testClock().answer(said, locale: "pt-BR") == expected)
    }

    @Test(arguments: [
        ("what time is it", "20:12"), ("what time is it in Tokyo", "08:12 on Wednesday in Tokyo"),
        ("what time is it in Japan", "08:12 on Wednesday in Japan"),
        ("what time is it in the Netherlands", "00:12 on Wednesday in the Netherlands"),
        ("what's the date today", "Tuesday, December 22, 2026"), ("what day of the week is it", "Tuesday"),
        ("que horas são em Nova York", "18:12 in New York"), ("que horas são no Japão", "Japan: 08:12 on Wednesday"),
    ])
    func inEnglish(_ said: String, _ expected: String) async {
        #expect(await testClock(language: "en-US").answer(said, locale: "en-US") == expected)
    }

    @Test(arguments: [
        ("HH:mm", true), ("H:mm", true), ("HH':'mm", true), ("HH 'h' mm", true), ("hh:mm", false), ("h:mm a", false),
        ("h:mm tt", false), ("h':'mm 'às'", false), ("h:mm 'a'", false), ("hh''mm", false), ("h:mm B", false),
        (nil, true),
    ])
    func theHourCycleComesFromTheShortTimePattern(_ format: String?, _ expected: Bool) {
        #expect(is24Hour(shortTimeFormat: format) == expected)
    }

    @Test func theHourIsWrittenAsTheMacHasIt() async {
        #expect(await testClock(uses24Hour: false).answer("que horas são", locale: "pt-BR") == "8:12 PM")
        #expect(await testClock(language: "en-US", uses24Hour: false).answer("what time is it in Tokyo", locale: "en-US")
            == "8:12 AM on Wednesday in Tokyo")
    }

    #if os(Windows) || os(Linux)
    /// There Foundation calls everybody's place "en_001", and a computer in Portuguese was told "9:57 PM".
    @Test(arguments: [("pt-BR", true), ("pt-PT", true), ("en-GB", true), ("en-US", false)])
    func theLanguageSaysWhichClock(_ language: String, _ is24Hour: Bool) {
        #expect(SpokenClock.uses24Hour(languages: [language, "en-US"]) == is24Hour)
    }
    #endif

    @Test(arguments: [("pt-BR", "que horas são"), ("en-US", "what time is it")])
    func noonAndMidnightAreTwelve(_ language: String, _ said: String) async {
        let noon = testClock(language: language, uses24Hour: false, now: instant - 8 * 3600)
        let midnight = testClock(language: language, uses24Hour: false, now: instant - 20 * 3600)
        #expect(await noon.answer(said, locale: language) == "12:12 PM")
        #expect(await midnight.answer(said, locale: language) == "12:12 AM")
    }

    /// The day is named whenever it is another one there, before as well as after.
    @Test func theDayBeforeIsNamedToo() async {
        #expect(await testClock(zone: "Asia/Tokyo").answer("que horas são em Londres", locale: "pt-BR")
            == "23:12 de terça-feira em Londres")
    }

    @Test(arguments: [
        // More than one clock.
        "que horas são na Austrália", "que horas são no México", "que horas são em Portugal",
        // Unknown, or left out for being too easy to confuse.
        "que horas são em Gotham", "que horas são no relógio da foto", "que horas são em Davis",
        "que horas são em San Juan", "que horas são em Petersburg", "que horas são na cidade", "que horas são na reunião",
        // Only a country takes "the".
        "what time is it in the Tokyo",
    ])
    func leftToTheModel(_ said: String) async {
        #expect(await testClock().answer(said, locale: "pt-BR") == nil)
    }

    /// Each is a place in the list given above, under a name mostly said for another one.
    @Test(arguments: [
        ("que horas são na Geórgia", "pt-BR"), ("que horas são em Jersey", "pt-BR"),
        ("que horas são em Granada", "pt-BR"), ("que horas são em Santarém", "pt-BR"),
        ("what time is it in Georgia", "en-US"), ("what time is it in Jersey", "en-US"),
        ("what time is it in Granada", "en-US"), ("what time is it in Santarem", "en-US"),
    ])
    func aFamousNamesakeIsTheModels(_ said: String, _ locale: String) async {
        #expect(await testClock(language: locale).answer(said, locale: locale) == nil)
    }

    @Test func theCapitalOfGeorgiaStillAnswers() async {
        #expect(await testClock().answer("que horas são em Tbilisi", locale: "pt-BR")
            == "03:12 de quarta-feira em Tbilisi")
        #expect(await testClock(language: "en-US").answer("what time is it in Tbilisi", locale: "en-US")
            == "03:12 on Wednesday in Tbilisi")
    }

    /// Here "Singapura" is made both a city and a country with another clock.
    @Test func aNameForTwoClocksIsNotAnswered() async {
        let both = testClock(table: "SG\t+0117+10351\tAsia/Tokyo")
        #expect(await both.answer("que horas são em Singapura", locale: "pt-BR") == nil)
        #expect(await testClock().answer("que horas são em Singapura", locale: "pt-BR") == "07:12 de quarta-feira em Singapura")
    }

    @Test func withoutZoneTableTheCitiesStillAnswer() async {
        let bare = testClock(table: nil)
        #expect(await bare.answer("que horas são em Tóquio", locale: "pt-BR") == "08:12 de quarta-feira em Tóquio")
        #expect(await bare.answer("que horas são no Japão", locale: "pt-BR") == nil)
        #expect(await bare.answer("que horas são", locale: "pt-BR") == "20:12")
    }

    @Test func theNamesAreReadOnceAndOnlyForAPlace() async {
        let reads = Counter()
        var spoken = testClock()
        spoken.places = PlaceNames(identifiers: identifiers, zoneTable: { reads.add(); return zoneTable })
        for said in ["que horas são", "que dia é hoje", "abre o Safari"] {
            _ = await spoken.answer(said, locale: "pt-BR")
        }
        #expect(reads.value == 0)
        for said in ["que horas são em Tóquio", "que horas são em Londres", "que horas são em Gotham"] {
            _ = await spoken.answer(said, locale: "pt-BR")
        }
        #expect(reads.value == 1)
    }

    /// The list and the table of the system that runs the tests, whatever its version of them.
    @Test func theSystemsOwnListKnowsTheUsualCities() async {
        var spoken = testClock()
        spoken.places = PlaceNames()
        #expect(await spoken.answer("que horas são em Tóquio", locale: "pt-BR") == "08:12 de quarta-feira em Tóquio")
        #expect(await spoken.answer("what time is it in New York", locale: "en-US") == "18:12 em Nova York")
    }
}

@Suite("The time before the model")
struct ClockRoutingTests {
    private let snapshot = RoutingFixtures.snapshot(named: "mail-compose-pt")!

    private func router(_ generator: any GeneratorProvider) -> TurnRouterEngine {
        var router = TurnRouterEngine(fastPath: FastPathEngine(), generator: generator, plannerSpeculationEnabled: true)
        router.spokenClock = testClock()
        return router
    }

    private func route(_ said: String) async throws -> ([PlannedStep], Int) {
        let generator = FakeGeneratorProvider(events: [.textDelta("done\n"), .finished(GenerationUsage(model: "fake", total: .zero))])
        var transcript = RoutingFixtures.transcript(said)
        transcript.origin = .shortcut
        let decision = try await router(generator).route(
            transcript: transcript, snapshot: snapshot, screenImage: nil,
            context: RouterSessionContext(sessionOpen: true), speculated: nil)
        guard case let .planned(stream, _) = decision else { return ([], generator.recordedRequests().count) }
        var steps: [PlannedStep] = []
        for try await step in stream { steps.append(step) }
        return (steps, generator.recordedRequests().count)
    }

    @Test(arguments: [
        "que horas são em Tóquio?", "Versailles, me diz que horas são em Tóquio, por favor", "what time is it in Tokyo",
    ])
    func theTimeNeedsNoModel(_ said: String) async throws {
        let (steps, calls) = try await route(said)
        #expect(steps == [.control(.answer(PlannerAnswer(text: "08:12 de quarta-feira em Tóquio", readsScreen: false)))])
        #expect(calls == 0)
    }

    @Test(arguments: ["que horas começa o jogo", "que horas são no relógio da foto", "que horas são na Austrália", "que dia é o Natal"])
    func theRestStillGoesToTheModel(_ said: String) async throws {
        #expect(try await route(said).1 == 1)
    }

    @Test func noDraftIsPaidForWhileItIsSaid() async throws {
        let answered = SlowGenerator(), other = SlowGenerator()
        let context = RoutingContext(snapshot: snapshot, snapshotGeneration: 7)
        _ = await router(answered).speculate(
            transcript: RoutingFixtures.transcript("Versailles, que horas são em Tóquio", final: false).paused, context: context)
        let drafting = router(other)
        _ = await drafting.speculate(
            transcript: RoutingFixtures.transcript("Versailles, que horas são na Austrália", final: false).paused, context: context)
        #expect(await other.waitForStart(), "a question left to the model is drafted as before")
        #expect(answered.starts.value == 0)
        await drafting.cancelSpeculation()
    }
}
