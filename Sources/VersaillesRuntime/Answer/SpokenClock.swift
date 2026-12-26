import Foundation

/// The time and the date asked out loud ("que horas são em Tóquio", "what's the date today"), told by this Mac: at once,
/// and with no model to wait for. The whole request must be the question (``ClockQuestion``), and a place must be one
/// this Mac knows as a single clock (``PlaceNames``); anything else is the model's, as before.
struct SpokenClock: Sendable {
    var now: @Sendable () -> Date = { Date() }
    var timeZone: @Sendable () -> TimeZone = { TimeZone.current }
    var preferredLanguages: @Sendable () -> [String] = { Locale.preferredLanguages }
    /// "14:00" or "2:00 PM", as this Mac is set.
    var uses24Hour: @Sendable () -> Bool = { uses24Hour(languages: Locale.preferredLanguages) }
    var places: PlaceNames = .shared

    static func uses24Hour(languages: [String]) -> Bool {
        #if os(Windows) || os(Linux)
        // Foundation takes everybody there for "en_001", with a 12-hour clock. The language the person uses says more.
        let locale = Locale(identifier: languages.first ?? "en-US")
        #else
        let locale = Locale.current
        #endif
        // "j" is the hour as the person has it; a day period in the pattern means a 12-hour clock.
        return is24Hour(shortTimeFormat: DateFormatter.dateFormat(fromTemplate: "j", options: 0, locale: locale))
    }

    /// What to say to `request`; nil when it is not for this Mac to answer. `locale`: the language it was heard in.
    func answer(_ request: String, locale: String, wakeWords: Set<String> = []) async -> String? {
        guard let question = ClockQuestion.read(request, wakeWords: wakeWords) else { return nil }
        return await answer(question, locale: question.language(heard: locale))
    }

    /// `locale`: the language the name of the place is looked up in (`ClockQuestion.language`).
    func answer(_ question: ClockQuestion, locale: String) async -> String? {
        let now = now(), here = timeZone()
        let portuguese = preferredLanguages().first?.lowercased().hasPrefix("pt") ?? false
        let language = Locale(identifier: portuguese ? "pt_BR" : "en_US")

        var there = here
        var named: PlaceNames.Place?
        if let place = question.place {
            guard let found = await places.find(place, countryOnly: question.article, language: locale) else { return nil }
            // Every zone the name may stand for has to show the same clock now. In a country with several, the person who is
            // in it means their own.
            let zones = found.zones.compactMap { TimeZone(identifier: $0) }
            guard let first = zones.first, zones.count == found.zones.count else { return nil }
            if zones.allSatisfy({ $0.secondsFromGMT(for: now) == first.secondsFromGMT(for: now) }) { there = first }
            else if found.region == nil || !found.zones.contains(here.identifier) { return nil }
            named = found
        }

        // Not a `DateFormatter`: on Linux, one set to a zone crashes without the system's zone files.
        func shown(_ format: Date.FormatString) -> String {
            now.formatted(Date.VerbatimFormatStyle(format: format, locale: language, timeZone: there,
                                                   calendar: Calendar(identifier: .gregorian)))
        }
        func capitalized(_ text: String) -> String { text.prefix(1).uppercased() + text.dropFirst() }

        let what: String
        switch question.kind {
        case .time:
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = here
            let today = calendar.dateComponents([.year, .month, .day], from: now)
            calendar.timeZone = there
            var time: String
            if uses24Hour() {
                time = shown("\(hour: .twoDigits(clock: .twentyFourHour, hourCycle: .zeroBased)):\(minute: .twoDigits)")
            } else {
                time = shown("\(hour: .defaultDigits(clock: .twelveHour, hourCycle: .oneBased)):\(minute: .twoDigits)")
                // Written here to be the same in both languages.
                time += calendar.component(.hour, from: now) < 12 ? " AM" : " PM"
            }
            if calendar.dateComponents([.year, .month, .day], from: now) != today {
                time += (portuguese ? " de " : " on ") + shown("\(weekday: .wide)")
            }
            what = time
        case .weekday:
            what = capitalized(shown("\(weekday: .wide)"))
        case .date:
            what = capitalized(shown(portuguese
                ? "\(weekday: .wide), \(day: .defaultDigits) de \(month: .wide) de \(year: .padded(4))"
                : "\(weekday: .wide), \(month: .wide) \(day: .defaultDigits), \(year: .padded(4))"))
        }

        guard let named else { return what }
        let name = places.name(of: named, language: language.identifier)
        // The person's own "no", "na", "in the" is right for the name; in another language there is none to borrow.
        if question.portuguese == portuguese, let preposition = question.preposition {
            return "\(what) \(preposition) \(question.article ? "the " : "")\(name)"
        }
        if named.region != nil { return "\(name): \(what)" }
        return "\(what) \(portuguese ? "em" : "in") \(name)"
    }
}

/// Whether the person's short-time pattern has a day period. Windows writes quoted literals and `tt` too, so this reads
/// the pattern itself instead of relying on one locale's idea of a 12-hour clock.
func is24Hour(shortTimeFormat: String?) -> Bool {
    guard let shortTimeFormat else { return true }
    var quoted = false
    var index = shortTimeFormat.startIndex
    while index < shortTimeFormat.endIndex {
        let character = shortTimeFormat[index]
        if character == "'" {
            let next = shortTimeFormat.index(after: index)
            if next < shortTimeFormat.endIndex, shortTimeFormat[next] == "'" {
                index = shortTimeFormat.index(after: next)
                continue
            }
            quoted.toggle()
        } else if !quoted {
            // Unicode's hour field is h (1...12) or H (0...23); a day period also makes the clock twelve-hour.
            if character == "h" || character == "a" || character == "A"
                || character == "b" || character == "B" || character == "t" {
                return false
            }
            if character == "H" { return true }
        }
        index = shortTimeFormat.index(after: index)
    }
    return true
}

/// A question about the time or the date, in Portuguese or English, read from its words alone.
struct ClockQuestion: Hashable, Sendable {
    enum Kind: Hashable, Sendable { case time, date, weekday }

    let kind: Kind
    /// The language of the question.
    let portuguese: Bool
    /// "em", "no", "in": how the place was introduced.
    var preposition: String?
    /// The place as said, without case, accents or punctuation.
    var place: String?
    /// "in the …": only a country takes it.
    var article = false

    static func read(_ request: String, wakeWords: Set<String> = []) -> ClockQuestion? {
        var words = PlaceNames.folded(request).split(separator: " ").map(String.init)
        let before = fillersBefore + wakeWords.map { [$0] }
        let after = fillersAfter + wakeWords.map { [$0] }
        while let filler = before.first(where: { words.starts(with: $0) }) { words.removeFirst(filler.count) }
        while let filler = after.first(where: { words.reversed().starts(with: $0.reversed()) }) { words.removeLast(filler.count) }

        // The longest opening that fits, so that "que dia da semana" is not read as "que dia".
        func opening() -> Core? { cores.filter { words.starts(with: $0.words) }.max { $0.words.count < $1.words.count } }
        var opened = opening()
        // "Que hora são": the "s" is one with the next word's.
        if opened == nil, let hour = words.prefix(3).firstIndex(of: "hora") {
            words[hour] = "horas"
            opened = opening()
        }
        guard let core = opened else { return nil }
        var rest = Array(words.dropFirst(core.words.count))
        func drop(_ phrases: [[String]]) {
            while let phrase = phrases.first(where: { rest.starts(with: $0) }) { rest.removeFirst(phrase.count) }
        }
        let today = core.kind == .time ? [] : core.portuguese ? [["hoje"]] : [["today"]]
        drop(today + (core.portuguese ? [["agora"], ["la"]] : [["right", "now"], ["now"]]))

        var question = ClockQuestion(kind: core.kind, portuguese: core.portuguese)
        guard !rest.isEmpty else { return core.needsPlace ? nil : question }
        let preposition = rest.removeFirst()
        guard (core.portuguese ? ["em", "no", "na", "nos", "nas"] : ["in"]).contains(preposition) else { return nil }
        if !core.portuguese, rest.first == "the" {
            rest.removeFirst()
            question.article = true
        }
        // "que dia é hoje em Tóquio" and "que horas são em Tóquio hoje".
        if rest.last == (core.portuguese ? "hoje" : "today") { rest.removeLast() }
        guard !rest.isEmpty, rest.count <= 6 else { return nil }
        question.preposition = preposition
        question.place = rest.joined(separator: " ")
        return question
    }

    /// The language names are looked up in: the one it was heard in, when that is the question's own.
    func language(heard locale: String) -> String {
        locale.lowercased().hasPrefix(portuguese ? "pt" : "en") ? locale : (portuguese ? "pt_BR" : "en_US")
    }

    /// The same question about another place: "e em Londres?", "e no Brasil?", "what about Paris?". Nil when the words are
    /// anything more than a place. Whether there is such a place, only the names say.
    func goOn(_ request: String) -> ClockQuestion? {
        var words = PlaceNames.folded(request).split(separator: " ").map(String.init)
        var isJoined = false
        while let joint = Self.joints.first(where: { words.starts(with: $0) }) {
            words.removeFirst(joint.count)
            isJoined = true
        }
        while let filler = Self.fillersAfter.first(where: { words.reversed().starts(with: $0.reversed()) }) { words.removeLast(filler.count) }
        var next = ClockQuestion(kind: kind, portuguese: portuguese)
        if let first = words.first, (portuguese ? ["em", "no", "na", "nos", "nas"] : ["in"]).contains(first) {
            next.preposition = first
            words.removeFirst()
            if !portuguese, words.first == "the" {
                words.removeFirst()
                next.article = true
            }
        } else if !isJoined {
            return nil
        }
        guard !words.isEmpty, words.count <= 4 else { return nil }
        next.place = words.joined(separator: " ")
        return next
    }

    private static let joints = phrases([
        "e", "mas", "e la", "la", "agora", "entao", "and", "but", "now", "what about", "how about", "and what about", "and how about",
    ])

    private struct Core {
        let words: [String]
        let kind: Kind
        let portuguese: Bool
        var needsPlace = false
    }

    private static func phrases(_ list: [String]) -> [[String]] { list.map { $0.split(separator: " ").map(String.init) } }

    private static let cores: [Core] = {
        func cores(_ list: [String], _ kind: Kind, portuguese: Bool, needsPlace: Bool = false) -> [Core] {
            phrases(list).map { Core(words: $0, kind: kind, portuguese: portuguese, needsPlace: needsPlace) }
        }
        return cores([
            "que horas sao", "que horas e", "que hora e", "que horas que sao", "que hora que e", "que horas tem",
            "que horas", "sao que horas", "qual a hora", "qual e a hora", "qual a hora certa", "qual e a hora certa",
        ], .time, portuguese: true)
        // On its own, "qual o horário" may ask for a timetable.
        + cores(["qual o horario", "qual e o horario"], .time, portuguese: true, needsPlace: true)
        + cores([
            "what time is it", "what time it is", "whats the time", "what is the time", "whats the local time",
            "what is the local time", "whats the current time", "what is the current time",
        ], .time, portuguese: false)
        + cores([
            "que dia e", "hoje e que dia", "que data e", "que data e hoje", "qual a data", "qual e a data",
            "qual a data de hoje", "qual e a data de hoje", "que dia do mes e", "hoje e que data",
        ], .date, portuguese: true)
        + cores([
            "whats the date", "what is the date", "whats todays date", "what is todays date", "what date is it",
            "what date is today", "what day is it", "what day is today", "what day it is",
        ], .date, portuguese: false)
        + cores(["que dia da semana e", "hoje e que dia da semana", "que dia da semana"], .weekday, portuguese: true)
        + cores([
            "what day of the week is it", "what day of the week is today", "what day of the week it is",
        ], .weekday, portuguese: false)
    }()

    private static let fillersBefore = phrases([
        "ei", "oi", "ok", "hey", "escuta", "listen", "entao", "me diz", "me diga", "me fala", "me fale", "sabe me dizer",
        "voce sabe me dizer", "voce sabe dizer", "voce sabe", "pode me dizer", "pode me falar", "consegue me dizer",
        "por favor", "agora", "tell me", "can you tell me", "could you tell me", "do you know", "please",
    ])
    private static let fillersAfter = phrases([
        "por favor", "agora", "ai", "neste momento", "nesse momento", "me diz", "please", "right now", "now", "currently",
    ])
}

/// The names of the cities and countries this Mac knows, as said, and the time zones each stands for.
///
/// Nothing is listed here: cities are the system's time zones under their localized names, and countries are those of the
/// system's `zone.tab`. Built at the first question about a place in a language, off the main thread, and kept.
actor PlaceNames {
    struct Place: Sendable, Equatable {
        /// More than one when the name stands for several zones; they may still show the same clock.
        var zones: [String]
        /// The country code, when the name is a country's.
        var region: String?
    }

    static let shared = PlaceNames()

    /// Names the system knows as one place and people mostly mean as something else: an everyday word ("na reunião" is
    /// a meeting far more often than the island) or a famous namesake the system has no zone for (the state of Georgia,
    /// New Jersey, the Granada of Spain, the Santarém of Portugal). Left to the model: a slower answer beats a wrong one.
    private static let namesForTheModel: Set<String> = ["reuniao", "oral", "georgia", "jersey", "granada", "santarem"]

    private let identifiers: [String]
    private let zoneTable: @Sendable () -> String?
    private var indexes: [String: [String: Place]] = [:] {
        didSet { let built = indexes; ready.withLock { $0 = built } }
    }
    /// The same, for whoever cannot wait: only what was already built.
    private nonisolated let ready = Ready()

    private final class Ready: @unchecked Sendable {
        private let lock = NSLock()
        private var indexes: [String: [String: Place]] = [:]
        func withLock<Value>(_ body: (inout [String: [String: Place]]) -> Value) -> Value { lock.withLock { body(&indexes) } }
    }

    /// Whether the place of `question` is known, as far as the names already read say. False before `prepare`.
    nonisolated func isKnown(_ question: ClockQuestion, language: String) -> Bool {
        guard let name = question.place, let place = ready.withLock({ $0[language]?[name] }) else { return false }
        return !question.article || place.region != nil
    }

    /// Reads the names of `language`, once: the place may only come in the next words.
    func prepare(_ language: String) {
        if indexes[language] == nil { indexes[language] = build(language) }
    }

    /// `zoneTable`: the text of `zone.tab`; nil when the system has none, and then no country is known.
    init(identifiers: [String] = TimeZone.knownTimeZoneIdentifiers,
         zoneTable: @escaping @Sendable () -> String? = {
             try? String(contentsOfFile: "/usr/share/zoneinfo/zone.tab", encoding: .utf8)
         }) {
        self.identifiers = identifiers
        self.zoneTable = zoneTable
    }

    /// The place called `name` in the language of the request or in English.
    func find(_ name: String, countryOnly: Bool, language: String) -> Place? {
        let index = indexes[language] ?? build(language)
        indexes[language] = index
        guard let place = index[name], !countryOnly || place.region != nil else { return nil }
        return place
    }

    /// The name of a place found here, written in `language`.
    nonisolated func name(of place: Place, language: String) -> String {
        let locale = Locale(identifier: language)
        if let region = place.region, let name = locale.localizedString(forRegionCode: region) { return name }
        return Self.city(of: place.zones.first ?? "", locale: locale)
    }

    /// Without case, accents or punctuation: how a name is compared with what was heard.
    static func folded(_ text: String) -> String {
        text.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "en_US_POSIX"))
            .lowercased()
            .replacingOccurrences(of: "['’]", with: "", options: .regularExpression)
            .split { !$0.isLetter && !$0.isNumber }.joined(separator: " ")
    }

    /// The city the zone is named after. Not a `DateFormatter`, for the same reason as in the answer.
    private static func city(of identifier: String, locale: Locale) -> String {
        Date(timeIntervalSince1970: 0).formatted(Date.VerbatimFormatStyle(
            format: "\(timeZone: .exemplarLocation)", locale: locale,
            timeZone: TimeZone(identifier: identifier) ?? .gmt, calendar: Calendar(identifier: .gregorian)))
    }

    private func build(_ language: String) -> [String: Place] {
        let languages = language.lowercased().hasPrefix("en") ? [language] : [language, "en_US"]
        let locales = languages.map { Locale(identifier: $0) }

        var countries: [String: [String]] = [:]
        var main: Set<String> = []
        for line in (zoneTable() ?? "").split(whereSeparator: \.isNewline) where !line.hasPrefix("#") {
            let fields = line.split(separator: "\t")
            guard fields.count >= 3 else { continue }
            let code = String(fields[0]), zone = String(fields[2])
            if countries[code] == nil { main.insert(zone) }
            countries[code, default: []].append(zone)
        }

        var index: [String: Place] = [:]
        func add(_ name: String, zones: [String], region: String?) {
            let key = Self.folded(name)
            guard !key.isEmpty, !Self.namesForTheModel.contains(key) else { return }
            var place = index[key] ?? Place(zones: [], region: nil)
            place.zones += zones.filter { !place.zones.contains($0) }
            place.region = place.region ?? region
            index[key] = place
        }
        for identifier in identifiers {
            let parts = identifier.split(separator: "/")
            // Left out: what is no city ("GMT"); the stations of Antarctica, named like people and places elsewhere;
            // and the provinces and small towns under a region ("America/…/San_Juan"), but for a country's main zone.
            guard parts.count >= 2, parts[0] != "Antarctica", parts.count == 2 || main.contains(identifier),
                  TimeZone(identifier: identifier) != nil else { continue }
            for locale in locales { add(Self.city(of: identifier, locale: locale), zones: [identifier], region: nil) }
        }
        for (code, zones) in countries {
            for locale in locales {
                guard let name = locale.localizedString(forRegionCode: code) else { continue }
                add(name, zones: zones, region: code)
            }
        }
        return index
    }
}
