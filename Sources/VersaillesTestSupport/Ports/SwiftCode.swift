import Foundation

/// The code of a Swift file in tokens, as one of the systems compiles it. Enough of the grammar for this repository.
struct SwiftCode {
    enum System { case mac, windows }

    struct Token {
        var text: String
        /// The first of its line.
        let isFirst: Bool
        /// Where the bracket that this one opens is closed; its own place for all the others.
        var close: Int
    }

    let file: String
    private(set) var tokens: [Token] = []

    init(_ source: String, file: String = "", on system: System) {
        self.file = file
        var code = Self.withoutLiterals(Array(source.utf8))
        Self.keepOnly(system, in: &code)
        tokenize(code)
    }

    func text(_ index: Int) -> String { tokens.indices.contains(index) ? tokens[index].text : "" }

    /// All the others keep their places.
    mutating func blank(_ ranges: [Range<Int>]) { for index in ranges.joined() { tokens[index].text = "" } }

    static func isName(_ text: String) -> Bool { text.utf8.first.map(isLetter) ?? false }
    static func isTypeName(_ text: String) -> Bool { text.utf8.first.map { $0 >= UInt8(ascii: "A") && $0 <= UInt8(ascii: "Z") } ?? false }

    private static func isLetter(_ byte: UInt8) -> Bool {
        byte >= 0x80 || byte | 0x20 >= UInt8(ascii: "a") && byte | 0x20 <= UInt8(ascii: "z") || byte == UInt8(ascii: "_") || byte == UInt8(ascii: "$")
    }
    private static func isDigit(_ byte: UInt8) -> Bool { byte >= UInt8(ascii: "0") && byte <= UInt8(ascii: "9") }

    // MARK: - Comments and strings

    /// The same lines, with blanks where the comments and the text of the strings were.
    private static func withoutLiterals(_ source: [UInt8]) -> [UInt8] {
        var code = source
        let slash = UInt8(ascii: "/"), star = UInt8(ascii: "*"), quote = UInt8(ascii: "\""), hash = UInt8(ascii: "#"), line = UInt8(ascii: "\n")
        code.withUnsafeMutableBufferPointer { code in
            let end = code.count
            func at(_ index: Int) -> UInt8 { index < end ? code[index] : 0 }
            func blank(_ range: Range<Int>) { for index in range where code[index] != line { code[index] = UInt8(ascii: " ") } }

            /// Blanks the string that begins at `start`, but not the code inside it. Returns where it ends.
            func string(at start: Int) -> Int {
                var index = start, hashes = 0
                while at(index) == hash { (index, hashes) = (index + 1, hashes + 1) }
                let quotes = at(index + 1) == quote && at(index + 2) == quote ? 3 : 1
                func isFollowed(by count: Int, _ byte: UInt8, from place: Int) -> Bool { (0..<count).allSatisfy { at(place + $0) == byte } }
                index += quotes
                blank(start..<min(index, end))
                // Something is there: an argument, not an empty place.
                code[start] = UInt8(ascii: "0")
                while index < end {
                    var next = index + 1
                    if at(index) == UInt8(ascii: "\\"), isFollowed(by: hashes, hash, from: next) {
                        next += hashes
                        if at(next) == UInt8(ascii: "(") {
                            blank(index..<next)
                            index = interpolation(at: next)
                            continue
                        }
                        next += 1
                    } else if isFollowed(by: quotes, quote, from: index), isFollowed(by: hashes, hash, from: index + quotes) {
                        blank(index..<index + quotes + hashes)
                        return index + quotes + hashes
                    }
                    blank(index..<min(next, end))
                    index = next
                }
                return end
            }
            func interpolation(at start: Int) -> Int {
                var index = start, depth = 0
                while index < end {
                    switch at(index) {
                    case UInt8(ascii: "("): depth += 1
                    case UInt8(ascii: ")"):
                        depth -= 1
                        if depth == 0 { return index + 1 }
                    case quote:
                        index = string(at: index)
                        continue
                    default: break
                    }
                    index += 1
                }
                return end
            }

            var index = 0
            while index < end {
                let start = index, byte = code[index]
                if byte == slash, at(index + 1) == slash {
                    while index < end, code[index] != line { index += 1 }
                    blank(start..<index)
                } else if byte == slash, at(index + 1) == star {
                    var depth = 0
                    repeat {
                        if at(index) == slash, at(index + 1) == star { (index, depth) = (index + 2, depth + 1) }
                        else if at(index) == star, at(index + 1) == slash { (index, depth) = (index + 2, depth - 1) }
                        else { index += 1 }
                    } while depth > 0 && index < end
                    blank(start..<min(index, end))
                } else if byte == quote || byte == hash && (at(index + 1) == quote || at(index + 1) == hash) {
                    index = string(at: index)
                } else {
                    index += 1
                }
            }
        }
        return code
    }

    // MARK: - `#if`

    /// Blanks what `system` does not compile.
    private static func keepOnly(_ system: System, in code: inout [UInt8]) {
        /// What is open: whether its lines count, and whether one of its branches already did.
        var open: [(counts: Bool, taken: Bool)] = []
        var start = 0
        while start < code.count {
            let end = code[start...].firstIndex(of: UInt8(ascii: "\n")) ?? code.count
            defer { start = end + 1 }
            let first = code[start..<end].firstIndex { $0 != UInt8(ascii: " ") && $0 != UInt8(ascii: "\t") && $0 != UInt8(ascii: "\r") }
            var isDirective = false
            if let first, code[first] == UInt8(ascii: "#") {
                let words = String(decoding: code[first..<end], as: UTF8.self)
                isDirective = true
                if words.hasPrefix("#if") {
                    let holds = isTrue(words.dropFirst(3), on: system)
                    open.append((holds, holds))
                } else if words.hasPrefix("#elseif"), let last = open.last {
                    let holds = !last.taken && isTrue(words.dropFirst(7), on: system)
                    open[open.count - 1] = (holds, last.taken || holds)
                } else if words.hasPrefix("#else"), let last = open.last {
                    open[open.count - 1] = (!last.taken, true)
                } else if words.hasPrefix("#endif"), !open.isEmpty {
                    open.removeLast()
                } else {
                    isDirective = false
                }
            }
            guard isDirective || !open.allSatisfy(\.counts) else { continue }
            for index in start..<end { code[index] = UInt8(ascii: " ") }
        }
    }

    /// `os(…)`, `canImport(…)`, `!`, `&&`, `||` and parentheses. What a build decides (`DEBUG`, a compiler version) holds.
    static func isTrue(_ condition: some StringProtocol, on system: System) -> Bool {
        var words = condition.split { $0 == " " || $0 == "\t" || $0 == "\r" }.joined(separator: " ")[...]
        func trimmed() { while words.first == " " { words.removeFirst() } }
        func takes(_ prefix: String) -> Bool {
            trimmed()
            guard words.hasPrefix(prefix) else { return false }
            words.removeFirst(prefix.count)
            return true
        }
        func any() -> Bool {
            var holds = all()
            while takes("||") { let next = all(); holds = holds || next }
            return holds
        }
        func all() -> Bool {
            var holds = one()
            while takes("&&") { let next = one(); holds = holds && next }
            return holds
        }
        func one() -> Bool {
            if takes("!") { return !one() }
            if takes("(") { let holds = any(); _ = takes(")"); return holds }
            trimmed()
            let name = words.prefix { $0.isLetter || $0.isNumber || $0 == "_" }
            words.removeFirst(name.count)
            guard takes("(") else { return true }
            let argument = words.prefix { $0 != ")" }
            words.removeFirst(argument.count)
            _ = takes(")")
            let isNotApples = ["CRT", "CWinNative", "Dispatch", "Foundation", "FoundationEssentials", "FoundationNetworking", "Observation",
                               "Synchronization", "WinSDK", "ucrt"].contains(String(argument))
            let isNotTheMacs = ["Android", "CRT", "CWinNative", "FoundationNetworking", "Glibc", "Musl", "WinSDK", "ucrt"].contains(String(argument))
            switch name {
            case "os": return argument == (system == .mac ? "macOS" : "Windows")
            case "canImport": return system == .mac ? !isNotTheMacs : isNotApples
            default: return true
            }
        }
        return any()
    }

    // MARK: - Tokens

    private mutating func tokenize(_ code: [UInt8]) {
        var found: [Token] = [], open: [Int] = [], isFirst = true
        found.reserveCapacity(code.count / 5)
        code.withUnsafeBufferPointer { code in
            let end = code.count
            var index = 0
            while index < end {
                let start = index, byte = code[index]
                if byte == UInt8(ascii: "\n") { (index, isFirst) = (index + 1, true); continue }
                if byte <= UInt8(ascii: " ") || byte == UInt8(ascii: "`") { index += 1; continue }
                if Self.isLetter(byte) || Self.isDigit(byte) {
                    while index < end, Self.isLetter(code[index]) || Self.isDigit(code[index]) { index += 1 }
                } else {
                    index += 1
                    // Two or three that are one: only `=` alone sets something, and an arrow closes no angle.
                    let next = index < end ? code[index] : 0
                    if next == UInt8(ascii: "="), "=!<>+-*/%&|^".utf8.contains(byte) {
                        index += 1
                        if index < end, code[index] == UInt8(ascii: "=") { index += 1 }
                    } else if byte == UInt8(ascii: "-") && next == UInt8(ascii: ">") || byte == next && (byte == UInt8(ascii: "&") || byte == UInt8(ascii: "|")) {
                        index += 1
                    }
                }
                let text = String(decoding: code[start..<index], as: UTF8.self)
                switch text {
                case "(", "[", "{": open.append(found.count)
                case ")", "]", "}": if let opened = open.popLast() { found[opened].close = found.count }
                default: break
                }
                found.append(Token(text: text, isFirst: isFirst, close: found.count))
                isFirst = false
            }
        }
        tokens = found
    }
}
