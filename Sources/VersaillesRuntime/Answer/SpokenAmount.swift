import Foundation

/// A number and what it counts, as said in a sum: "87 reais", "R$ 87", "2 quilos", "dois mil e quinhentos".
struct SpokenAmount: Hashable, Sendable {
    var value: Decimal
    var unit: Unit?

    /// Units are never converted: an amount only meets another of the same unit.
    struct Unit: Hashable, Sendable {
        /// How it is written with one and with more.
        var one: String
        var many: String
        /// The sign before a sum of money, which then has cents.
        var money: String?

        /// What things are sold by and work is paid by: "40 vezes 2 quilos" may be a price.
        var isPaidBy: Bool { weights.contains(one) || volumes.contains(one) || times.contains(one) }
        /// Whether `number` is how many of another unit there are in it, or it in another: 60 minutes, 100 centimeters.
        func turns(with number: Decimal) -> Bool {
            if times.contains(one) || ["minuto", "minute"].contains(one) { return [7, 12, 24, 30, 52, 60, 365].contains(number) }
            return money == nil && [100, 1000].contains(number)
        }
        /// "Duas horas" and "mais 20", "dois quilos" and "mais 300", "cinco metros" and "mais 50": the smaller unit, which people leave out.
        /// `value`: how much there is.
        func leavesOut(_ number: Decimal, of value: Decimal) -> Bool {
            guard isPaidBy || lengths.contains(one), number >= 10 else { return false }
            return ["hora", "hour"].contains(one) || number >= abs(value)
        }
    }
    private static let weights: Set<String> = [
        "kg", "g", "quilo", "quilograma", "grama", "tonelada", "libra", "kilo", "kilogram", "gram", "ton", "pound", "ounce",
    ]
    private static let volumes: Set<String> = ["l", "ml", "litro", "mililitro", "liter", "milliliter", "gallon", "cup"]
    /// Those that are told with a smaller one after them.
    private static let lengths: Set<String> = ["km", "m", "quilômetro", "metro", "milha", "kilometer", "meter", "mile", "yard", "foot"]
    private static let times: Set<String> = ["hora", "dia", "semana", "mês", "ano", "hour", "day", "week", "month", "year"]

    /// `text`: lowercase, with no accents. Nil when a word is neither a part of the number nor of its unit.
    static func read(_ text: String, number: (String) -> Decimal?) -> SpokenAmount? {
        var text = text.trimmingCharacters(in: .whitespaces)
        var unit: Unit?
        for (sign, said) in signs where text.hasPrefix(sign) {
            text = String(text.dropFirst(sign.count)).trimmingCharacters(in: .whitespaces)
            unit = Unit(one: said, many: said, money: said)
            break
        }
        var words = text.replacingOccurrences(of: #"(?<=\d)(?=(?:kg|g|km|cm|mm|m|ml|l)$)"#, with: " ", options: .regularExpression)
            .split(separator: " ").map(String.init)
        // "87 reais e 50 centavos".
        var cents: Decimal = 0
        if words.count >= 4, ["centavos", "centavo", "cents", "cent"].contains(words[words.count - 1]),
           let joint = words.lastIndex(where: { ["e", "and"].contains($0) && $0 != words.last }),
           let start = words[..<joint].lastIndex(where: { named[$0]?.money != nil }) {
            guard let said = SpokenNumber.read(Array(words[(start + 2)..<(words.count - 1)]), number: number),
                  said > 0, said < 100, isWhole(said) else { return nil }
            cents = said / 100
            words = Array(words[...start])
        }
        if let last = words.last, let found = named[last] {
            guard unit == nil else { return nil }
            unit = found
            words.removeLast()
            // "2 milhões de reais".
            if words.last == "de" {
                words.removeLast()
                guard let scale = words.last, SpokenNumber.takesOf.contains(scale) else { return nil }
            }
        }
        guard let value = SpokenNumber.read(words, number: number), cents == 0 || isWhole(value) else { return nil }
        // Money with more than cents, as a price by the litre, would be shown as another value.
        if unit?.money != nil, !isWhole(value * 100) { return nil }
        return SpokenAmount(value: value + cents, unit: unit)
    }

    private static func isWhole(_ value: Decimal) -> Bool {
        var value = value, rounded = Decimal()
        NSDecimalRound(&rounded, &value, 0, .plain)
        return rounded == value
    }

    // MARK: Units

    private static let signs: [(String, String)] = [("r$", "R$"), ("us$", "US$"), ("$", "$"), ("€", "€"), ("£", "£")]

    private static let named: [String: Unit] = {
        var units: [String: Unit] = [:]
        for (words, sign) in [(["real", "reais"], "R$"), (["dolar", "dolares", "dollar", "dollars"], "US$"), (["euro", "euros"], "€")] {
            for word in words { units[word] = Unit(one: sign, many: sign, money: sign) }
        }
        for name in ["kg", "g", "km", "cm", "mm", "m", "ml", "l"] { units[name] = Unit(one: name, many: name) }
        for (one, many) in [
            ("quilo", "quilos"), ("quilograma", "quilogramas"), ("grama", "gramas"), ("miligrama", "miligramas"), ("tonelada", "toneladas"),
            ("litro", "litros"), ("mililitro", "mililitros"), ("metro", "metros"), ("centímetro", "centímetros"),
            ("milímetro", "milímetros"), ("quilômetro", "quilômetros"), ("milha", "milhas"), ("polegada", "polegadas"), ("libra", "libras"),
            ("hora", "horas"), ("minuto", "minutos"), ("dia", "dias"), ("semana", "semanas"), ("mês", "meses"), ("ano", "anos"),
            ("centavo", "centavos"),
            ("kilo", "kilos"), ("kilogram", "kilograms"), ("gram", "grams"), ("milligram", "milligrams"), ("ton", "tons"),
            ("liter", "liters"), ("milliliter", "milliliters"), ("meter", "meters"), ("centimeter", "centimeters"),
            ("millimeter", "millimeters"), ("kilometer", "kilometers"), ("mile", "miles"), ("inch", "inches"), ("foot", "feet"),
            ("yard", "yards"), ("pound", "pounds"), ("ounce", "ounces"), ("cup", "cups"), ("gallon", "gallons"),
            ("hour", "hours"), ("minute", "minutes"), ("day", "days"), ("week", "weeks"), ("month", "months"), ("year", "years"),
            ("cent", "cents"),
        ] {
            let unit = Unit(one: one, many: many)
            for name in [one, many] { units[name.folding(options: .diacriticInsensitive, locale: nil)] = unit }
        }
        return units
    }()
}

/// A number in words, in digits, or in both ("2 mil e 500"), in Portuguese and English.
enum SpokenNumber {
    /// Words of magnitude that take "de" before what is counted.
    static let takesOf: Set<String> = ["milhao", "milhoes", "bilhao", "bilhoes"]

    private static let small: [String: Int] = [
        "zero": 0, "um": 1, "uma": 1, "dois": 2, "duas": 2, "tres": 3, "treis": 3, "quatro": 4, "cinco": 5, "seis": 6, "sete": 7,
        "oito": 8, "nove": 9, "dez": 10, "onze": 11, "doze": 12, "treze": 13, "quatorze": 14, "catorze": 14, "quinze": 15,
        "dezesseis": 16, "dezessete": 17, "dezoito": 18, "dezenove": 19, "vinte": 20, "trinta": 30, "quarenta": 40, "cinquenta": 50,
        "sessenta": 60, "setenta": 70, "oitenta": 80, "noventa": 90, "cem": 100, "cento": 100, "duzentos": 200, "duzentas": 200,
        "trezentos": 300, "trezentas": 300, "quatrocentos": 400, "quatrocentas": 400, "quinhentos": 500, "quinhentas": 500,
        "seiscentos": 600, "seiscentas": 600, "setecentos": 700, "setecentas": 700, "oitocentos": 800, "oitocentas": 800,
        "novecentos": 900, "novecentas": 900,
        "one": 1, "two": 2, "three": 3, "four": 4, "five": 5, "six": 6, "seven": 7, "eight": 8, "nine": 9, "ten": 10, "eleven": 11,
        "twelve": 12, "thirteen": 13, "fourteen": 14, "fifteen": 15, "sixteen": 16, "seventeen": 17, "eighteen": 18, "nineteen": 19,
        "twenty": 20, "thirty": 30, "forty": 40, "fifty": 50, "sixty": 60, "seventy": 70, "eighty": 80, "ninety": 90,
    ]
    private static let scales: [String: Int] = [
        "mil": 1000, "thousand": 1000, "milhao": 1_000_000, "milhoes": 1_000_000, "million": 1_000_000,
        "bilhao": 1_000_000_000, "bilhoes": 1_000_000_000, "billion": 1_000_000_000,
    ]

    /// Nil unless every word belongs to one number: "vinte trinta" and "cinco seis" are two.
    static func read(_ said: [String], number: (String) -> Decimal?) -> Decimal? {
        var words = said, half: Decimal = 0
        // "dois e meio", "two and a half".
        for ending in [["e", "meio"], ["e", "meia"], ["and", "a", "half"]] where words.count > ending.count && words.suffix(ending.count) == ending[...] {
            words.removeLast(ending.count)
            // "Um milhão e meio" is half a million more.
            half = Decimal(words.last.flatMap { scales[$0] } ?? 1) / 2
        }
        if words.count == 1, let value = number(words[0]) { return half == 0 || value == whole(value) ? value + half : nil }
        // "1,5 milhão".
        if words.count == 2, let scale = scales[words[1]], let value = number(words[0]), value != whole(value) {
            return half == 0 ? value * Decimal(scale) : nil
        }
        // `room`: the next part must be smaller than this, the place the last one filled.
        var total = 0, group: Int?, room = 1000, scaleRoom = Int.max, joined = true
        for (index, word) in words.enumerated() {
            // "100 e 50" and "cem e cinquenta" are of reais and cents: a hundred and fifty is written "150", and said "cento e cinquenta".
            let next = words.dropFirst(index + 1).first { !["e", "and"].contains($0) }
            if let next, number(word) != nil && number(next) != nil || word == "cem" && scales[next] == nil { return nil }
            if ["e", "and"].contains(word) {
                guard !joined, index + 1 < words.count else { return nil }
                joined = true
                continue
            }
            if word == "a", index + 1 < words.count, group == nil, words[index + 1] == "hundred" || scales[words[index + 1]] != nil {
                group = 1
                room = 1
            } else if word == "hundred" {
                guard let current = group, (1..<100).contains(current) else { return nil }
                group = current * 100
                room = 100
            } else if let scale = scales[word] {
                guard scale < scaleRoom, group != nil || word == "mil" else { return nil }
                guard group != 0 else { return nil }
                total += (group ?? 1) * scale
                (group, room, scaleRoom) = (nil, 1000, scale)
            } else {
                let digits = number(word).flatMap { $0 == whole($0) && $0 < 1000 ? NSDecimalNumber(decimal: $0).intValue : nil }
                guard let part = small[word] ?? digits, part < room, part > 0 || words.count == 1 else { return nil }
                group = (group ?? 0) + part
                room = part >= 100 ? (part % 100 == 0 ? 100 : 1) : part >= 20 && part % 10 == 0 ? 10 : 1
            }
            joined = false
        }
        guard !words.isEmpty, !joined else { return nil }
        return Decimal(total + (group ?? 0)) + half
    }

    private static func whole(_ value: Decimal) -> Decimal {
        var value = value, rounded = Decimal()
        NSDecimalRound(&rounded, &value, 0, .plain)
        return rounded
    }
}
