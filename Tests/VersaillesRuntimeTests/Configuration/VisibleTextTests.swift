import Foundation
import Testing

/// Reads the app's own source: every sentence on its screens must come in Portuguese and in English.
@Suite("Visible text in both languages")
struct VisibleTextTests {
    /// Portuguese with no English beside it, on purpose. Each entry is a file and the start of its literal.
    private static let allowed: [(file: String, literal: String, reason: String)] = [
        ("ShortcutEditor.swift", "espaço", "a key name that is read, not shown"),
        ("InvocationPanelController.swift", "para de ouvir", "what the person may say, not a sentence of the app"),
    ] + ["uma", "para", "seu", "sua"].map { ("WebPageContext.swift", $0, "a word of the title of a page, read and never shown") }

    @Test(arguments: ["VersaillesMac", "VersaillesApp"])
    func noSentenceOnTheScreensIsPortugueseOnly(target: String) throws {
        let sources = try Self.sources(of: target)
        #expect(!sources.isEmpty)
        for (file, text) in sources {
            for literal in SourceLiterals.scan(text) where literal.looksPortuguese && !literal.isLocalized {
                let known = Self.allowed.contains { $0.file == file && literal.text.hasPrefix($0.literal) }
                #expect(known, "\(file):\(literal.line) has no English: \"\(literal.text)\"")
            }
        }
    }

    /// What a step that failed tells the person is written away from the screens.
    @Test func noFailureIsToldInOneLanguageOnly() throws {
        for (file, text) in try Self.sources(of: "VersaillesRuntime") {
            for (index, line) in text.split(separator: "\n", omittingEmptySubsequences: false).enumerated() {
                #expect(!line.contains("userMessage: \""), "\(file):\(index + 1)")
            }
        }
    }

    @Test(arguments: ["VersaillesMac", "VersaillesApp", "VersaillesRuntime", "VersaillesCore", "VersaillesProviders"])
    func everyPairHasPortugueseFirstAndEnglishSecond(target: String) throws {
        var pairs = 0
        for (file, text) in try Self.sources(of: target) {
            for pair in SourceLiterals.pairs(text) {
                pairs += 1
                #expect(!pair.portuguese.isEmpty && !pair.english.isEmpty, "\(file):\(pair.line)")
                #expect(!SourceLiterals.hasPortugueseLetters(pair.english), "\(file):\(pair.line): \"\(pair.english)\"")
                #expect(!SourceLiterals.hasPortugueseWord(pair.english), "\(file):\(pair.line): \"\(pair.english)\"")
            }
        }
        #expect(pairs > 0)
    }

    @Test func theScanSeesWhatItShould() {
        func flagged(_ code: String) -> [String] {
            SourceLiterals.scan(code).filter { $0.looksPortuguese && !$0.isLocalized }.map(\.text)
        }
        #expect(flagged(#"Text("Não salvo")"#) == ["Não salvo"])
        #expect(flagged(#"Button("Salvar chave") {}"#) == ["Salvar chave"])
        #expect(flagged(#"Text(appText("Não salvo", "Not saved"))"#).isEmpty)
        #expect(flagged(#"Text(pt ? "Não salvo" : "Not saved")"#).isEmpty)
        #expect(flagged(#"Text(appText("Um", "One")); Text("Não salvo")"#) == ["Não salvo"])
        #expect(flagged(#"Text("a \(appText("não", "no")) b")"#).isEmpty)
        #expect(flagged("// Text(\"Não salvo\")\nlet a = 1 /* \"Não\" */").isEmpty)
        #expect(flagged("Text(\"\"\"\n  Não salvo\n  \"\"\")").count == 1)
        #expect(SourceLiterals.pairs(#"appText("Um \(n)", "One \(n)")"#).map(\.english) == ["One "])
    }

    private static func sources(of target: String) throws -> [(String, String)] {
        var root = URL(fileURLWithPath: #filePath)
        for _ in 0..<4 { root.deleteLastPathComponent() }
        let folder = root.appendingPathComponent("Sources").appendingPathComponent(target)
        let files = try #require(FileManager.default.enumerator(at: folder, includingPropertiesForKeys: nil))
        return try files.compactMap { $0 as? URL }.filter { $0.pathExtension == "swift" }.map {
            ($0.lastPathComponent, try String(contentsOf: $0, encoding: .utf8))
        }
    }
}

/// The string literals of a Swift file, each with the call it is an argument of. Enough of the grammar for this
/// repository: comments, interpolation, raw and multi-line strings.
private struct SourceLiterals {
    struct Literal {
        var text: String
        var line: Int
        /// An argument of a function that takes both languages, or a branch of a choice by language.
        var isLocalized: Bool
        var looksPortuguese: Bool { SourceLiterals.hasPortugueseLetters(text) || SourceLiterals.hasPortugueseWord(text) }
    }

    struct Pair {
        var portuguese: String
        var english: String
        var line: Int
    }

    /// Functions whose first two arguments are the Portuguese and the English sentence.
    private static let localizers: Set<String> = ["appText", "localizedText", "pick", "text", "say", "localized"]
    /// Words with no accent that only a Portuguese sentence has.
    private static let words: Set<String> = [
        "para", "seu", "sua", "uma", "pelo", "pela", "nenhum", "nenhuma", "abrir", "salvar", "cancelar", "fechar", "escolha",
        "tente", "adicionar", "remover", "testar", "configurar", "ajustes", "chave", "modelo", "falhou", "ativo", "desativado",
    ]

    static func hasPortugueseLetters(_ text: String) -> Bool {
        text.contains { "áàâãéêíóôõúçÁÀÂÃÉÊÍÓÔÕÚÇ".contains($0) }
    }

    static func hasPortugueseWord(_ text: String) -> Bool {
        text.lowercased().split { !$0.isLetter }.contains { words.contains(String($0)) }
    }

    static func scan(_ source: String) -> [Literal] {
        var scanner = SourceLiterals(source)
        scanner.code(until: nil)
        return scanner.literals
    }

    static func pairs(_ source: String) -> [Pair] {
        var scanner = SourceLiterals(source)
        scanner.code(until: nil)
        return scanner.found
    }

    private struct Call {
        var name: String
        var line: Int
        var argument = 0
        var arguments: [Int: String] = [:]
    }

    private let characters: [Character]
    private var index = 0
    private var line = 1
    /// The code read so far with every literal emptied, to look back at `pt ?`.
    private var before = ""
    private var calls: [Call] = []
    private var literals: [Literal] = []
    private var found: [Pair] = []

    private init(_ source: String) { characters = Array(source) }

    /// Asked several times at every character of the sources: it builds no array.
    private func starts(_ text: String) -> Bool {
        var at = index
        for wanted in text {
            guard at < characters.count, characters[at] == wanted else { return false }
            at += 1
        }
        return true
    }

    private mutating func advance(_ count: Int = 1) {
        for _ in 0..<count where index < characters.count {
            if characters[index].isNewline { line += 1 }
            index += 1
        }
    }

    /// Reads code up to `closing` at its own depth, or to the end.
    private mutating func code(until closing: Character?) {
        let depth = calls.count
        while index < characters.count {
            let character = characters[index]
            if starts("//") {
                while index < characters.count, !characters[index].isNewline { advance() }
            } else if starts("/*") {
                while index < characters.count, !starts("*/") { advance() }
                advance(2)
            } else if character == "\"" || character == "#" && (starts("#\"") || starts("##\"")) {
                string()
            } else if character == "(" || character == "[" || character == "{" {
                let name = character == "(" ? String(before.reversed().prefix { $0.isLetter || $0.isNumber || $0 == "_" }.reversed()) : ""
                calls.append(Call(name: name, line: line))
                before.append(character)
                advance()
            } else if character == ")" || character == "]" || character == "}" {
                if character == closing, calls.count == depth { return }
                if calls.count > depth { close() }
                before.append(character)
                advance()
            } else {
                if character == ",", !calls.isEmpty { calls[calls.count - 1].argument += 1 }
                before.append(character)
                advance()
            }
        }
    }

    private mutating func close() {
        let call = calls.removeLast()
        guard Self.localizers.contains(call.name), let portuguese = call.arguments[0], let english = call.arguments[1] else { return }
        found.append(Pair(portuguese: portuguese, english: english, line: call.line))
    }

    private var isLocalized: Bool {
        if calls.contains(where: { Self.localizers.contains($0.name) }) { return true }
        let tail = String(before.suffix(120)).trimmingCharacters(in: .whitespacesAndNewlines)
        // Both patterns end in one of these, and compiling them for every literal is what was slow.
        guard tail.hasSuffix("?") || tail.hasSuffix(":") else { return false }
        return tail.range(of: #"(\bpt|\bportuguese|\.ptBR|(isPortuguese|portuguese)\([^)]*\))\s*\?$"#, options: .regularExpression) != nil
            || tail.range(of: #"\benglish\s*\?\s*""\s*:$"#, options: .regularExpression) != nil
    }

    private mutating func string() {
        let start = line, localized = isLocalized
        var hashes = ""
        while characters[index] == "#" { hashes.append("#"); advance() }
        let quote = starts("\"\"\"") ? "\"\"\"" : "\""
        advance(quote.count)
        var text = ""
        while index < characters.count, !starts(quote + hashes) {
            if starts("\\" + hashes + "(") {
                advance(hashes.count + 2)
                let outside = before
                before = ""
                code(until: ")")
                before = outside
                advance()
            } else if characters[index] == "\\", hashes.isEmpty {
                advance(2)
            } else {
                text.append(characters[index])
                advance()
            }
        }
        advance(quote.count + hashes.count)
        before.append("\"\"")
        literals.append(Literal(text: text, line: start, isLocalized: localized))
        if let last = calls.indices.last { calls[last].arguments[calls[last].argument, default: ""] += text }
    }
}
