import Foundation

/// A type, or what an extension adds to one.
struct Declared {
    struct Slot {
        var type: [String]
        /// It may be left out, and nothing says so.
        var hasDefault: Bool
        var isStored = true
        /// Something to ask, and not a value.
        var isPort: Bool { type.contains("->") || type.contains("any") }
    }

    var name: String
    var file = ""
    var isProtocol = false, isExtension = false
    /// A class or an actor: something that runs, and not a value.
    var isObject = false
    /// A class, an actor or a struct: there is none until somebody makes it.
    var isMade = false
    /// The type itself is somewhere else.
    var isOnlyExtended = false
    /// The last part of each name after the colon.
    var inherits: Set<String> = []
    /// `address(of:)`.
    var functions: Set<String> = []
    /// Those that others may call, with what each of them lets out.
    var publicFunctions: [String: Set<String>] = [:]
    /// The types that its functions take, and the ones that they answer with.
    var asks: Set<String> = [], gives: Set<String> = []
    var variables: [String: Slot] = [:]
    /// Of its initializers.
    var parameters: [String: Slot] = [:]

    var answers: Set<String> { functions.union(variables.keys) }
    func slot(_ label: String) -> Slot? { parameters[label] ?? variables[label] }

    mutating func add(_ other: Declared) {
        isProtocol = isProtocol || other.isProtocol
        isObject = isObject || other.isObject
        isMade = isMade || other.isMade
        isOnlyExtended = isOnlyExtended && other.isOnlyExtended
        inherits.formUnion(other.inherits)
        functions.formUnion(other.functions)
        publicFunctions.merge(other.publicFunctions) { $0.union($1) }
        asks.formUnion(other.asks)
        gives.formUnion(other.gives)
        variables.merge(other.variables) { first, _ in first }
        // Two initializers may ask for the same thing: what one of them lets out can be let out.
        parameters.merge(other.parameters) { first, second in first.hasDefault ? first : second }
    }
}

/// Every line of a file but the first of each type is in one of these. A function or a variable runs when somebody asks for it.
struct Piece {
    /// Nil for what comes with its owner: the values it keeps, its initializers and what is between two declarations.
    var name: String?
    /// The type it is in; nil for the file.
    var owner: String?
    var isStatic = false
    var range: Range<Int>
}

// MARK: - What a file declares

extension SwiftCode {
    struct Contents {
        /// The outer ones after what is in them. `says`: the tokens before the body, but for the name that a type is given there.
        var declarations: [(declared: Declared, says: Range<Int>, body: Range<Int>)] = []
        var pieces: [Piece] = []
    }

    func contents() -> Contents {
        var found = Contents()
        _ = members(in: tokens.indices, of: nil, into: &found)
        return found
    }

    private func members(in range: Range<Int>, of owner: String?, into found: inout Contents) -> Declared {
        var own = Declared(name: owner ?? "")
        var index = range.lowerBound
        /// The one that `index` is in, which ends where the next begins.
        var last = found.pieces.count
        found.pieces.append(Piece(owner: owner, range: range))
        func begins(_ name: String?, isStatic: Bool = false, at place: Int, _ found: inout Contents) {
            found.pieces[last].range = found.pieces[last].range.lowerBound..<place
            last = found.pieces.count
            found.pieces.append(Piece(name: name, owner: owner, isStatic: isStatic, range: place..<range.upperBound))
        }
        while index < range.upperBound {
            switch text(index) {
            case "@":
                index += 2
                while text(index) == "." { index += 2 }
                if text(index) == "(", !tokens[index].isFirst { index = tokens[index].close + 1 }
            case "protocol", "struct", "class", "actor", "enum", "extension":
                guard Self.isTypeName(text(index + 1)) else { index += 1; continue }
                begins(nil, at: index, &found)
                index = type(at: index, in: owner, into: &found)
                // From where that type ends.
                found.pieces[last].range = index..<max(index, range.upperBound)
            case "deinit", "subscript":
                begins(nil, at: index, &found)
                index += 1
            case "func":
                let name = text(index + 1), modifiers = modifiers(before: index, in: range)
                // An operator has no name to look for.
                begins(Self.isName(name) ? name : nil, isStatic: !modifiers.isDisjoint(with: ["static", "class"]), at: index, &found)
                var open = index + 2
                if text(open) == "<" { open = afterAngles(open) }
                guard text(open) == "(" else { index += 1; continue }
                let takes = parameters(at: open)
                own.functions.insert(name + "(" + takes.map { $0.label + ":" }.joined() + ")")
                own.asks.formUnion(takes.flatMap(\.slot.type).filter(Self.isTypeName))
                if !modifiers.isDisjoint(with: ["public", "open"]) { own.publicFunctions[name, default: []].formUnion(takes.filter(\.slot.hasDefault).map(\.label)) }
                index = tokens[open].close + 1
                while ["async", "throws", "rethrows"].contains(text(index)) { index += 1 }
                guard text(index) == "->" else { continue }
                while index < range.upperBound, !["{", ";"].contains(text(index)), !tokens[index].isFirst {
                    if Self.isTypeName(text(index)) { own.gives.insert(text(index)) }
                    index += 1
                }
            case "init" where text(index - 1) != ".":
                begins(nil, at: index, &found)
                var open = index + 1
                if ["?", "!"].contains(text(open)) { open += 1 }
                if text(open) == "<" { open = afterAngles(open) }
                guard text(open) == "(" else { index += 1; continue }
                var one = Declared(name: own.name)
                for (label, slot) in parameters(at: open) { one.parameters[label] = slot }
                own.add(one)
                index = tokens[open].close + 1
            case "var", "let":
                let name = Self.isName(text(index + 1)) ? text(index + 1) : nil
                if !modifiers(before: index, in: range).isDisjoint(with: ["static", "class"]) {
                    begins(name, isStatic: true, at: index, &found)
                    index += 1
                } else {
                    let start = index
                    index = variable(at: start, of: &own)
                    // One that keeps a value is made with its owner.
                    begins(owner == nil || name.map { own.variables[$0]?.isStored == false } == true ? name : nil, at: start, &found)
                }
            case "(", "[", "{":
                index = tokens[index].close + 1
            default:
                index += 1
            }
        }
        return own
    }

    /// The words before a declaration: `public static`, `nonisolated(unsafe)`.
    private func modifiers(before index: Int, in range: Range<Int>) -> Set<String> {
        let all: Set = ["public", "open", "package", "internal", "fileprivate", "private", "(", "set", "unsafe", ")", "nonisolated", "static", "class",
                        "mutating", "final", "override", "lazy", "weak", "unowned"]
        var found: Set<String> = [], place = index - 1
        while place >= range.lowerBound, all.contains(text(place)) { (found, place) = (found.union([text(place)]), place - 1) }
        return found
    }

    private func type(at start: Int, in owner: String?, into found: inout Contents) -> Int {
        var index = start + 2, name = text(start + 1), inherits: Set<String> = []
        while text(index) == "." { (name, index) = (name + "." + text(index + 1), index + 2) }
        let isExtension = text(start) == "extension", says = isExtension ? start + 1 : index
        if text(index) == "<" { index = afterAngles(index) }
        if text(index) == ":" {
            while index < tokens.count, text(index) != "{", text(index) != "where" {
                if text(index) == "<" { index = afterAngles(index); continue }
                if Self.isTypeName(text(index)), text(index + 1) != "." { inherits.insert(text(index)) }
                index += 1
            }
        }
        while index < tokens.count, text(index) != "{" { index += 1 }
        guard index < tokens.count else { return index }
        let body = index + 1..<max(index + 1, tokens[index].close)
        let full = isExtension ? name : (owner.map { $0 + "." } ?? "") + name
        var declared = members(in: body, of: full, into: &found)
        (declared.isProtocol, declared.isExtension, declared.inherits) = (text(start) == "protocol", isExtension, inherits)
        (declared.isObject, declared.file) = (["class", "actor"].contains(text(start)), file)
        (declared.isMade, declared.isOnlyExtended) = (declared.isObject || text(start) == "struct", isExtension)
        found.declarations.append((declared, says..<index, body))
        return tokens[index].close + 1
    }

    private func variable(at start: Int, of own: inout Declared) -> Int {
        let name = text(start + 1)
        guard Self.isName(name) else { return start + 1 }
        var index = start + 2, type: [String] = [], depth = 0
        if text(index) == ":" {
            index += 1
            while index < tokens.count {
                let next = text(index)
                if depth == 0, ["=", "{", "}", ","].contains(next) { break }
                let goesOn = ["->", "&", "."].contains(next) || ["->", "&", ".", "any", "some"].contains(type.last)
                if depth == 0, tokens[index].isFirst, !type.isEmpty, !goesOn { break }
                if next == "<" { depth += 1 } else if next == ">" { depth -= 1 }
                let end = tokens[index].close
                type += (index...max(index, end)).map(text)
                index = max(index, end) + 1
            }
        }
        let isSet = text(index) == "="
        let isStored = text(index) != "{" || ["didSet", "willSet"].contains(text(index + 1))
        let isOptional = type.last == "?" && text(start) == "var" && isStored
        own.variables[name] = Declared.Slot(type: type, hasDefault: isStored && (isSet && text(start) == "var" || isOptional), isStored: isStored)
        return index
    }

    private func parameters(at open: Int) -> [(label: String, slot: Declared.Slot)] {
        let end = tokens[open].close
        var found: [(String, Declared.Slot)] = [], index = open + 1
        while index < end {
            while text(index) == "@" { index += 2 }
            let label = text(index)
            while index < end, text(index) != ":" { index += 1 }
            index += 1
            var type: [String] = [], hasDefault = false, depth = 0
            while index < end, depth > 0 || text(index) != "," {
                if depth == 0, text(index) == "=" {
                    hasDefault = true
                    while index < end, text(index) != "," { index = tokens[index].close + 1 }
                    break
                }
                if text(index) == "<" { depth += 1 } else if text(index) == ">" { depth -= 1 }
                type += (index...tokens[index].close).map(text)
                index = tokens[index].close + 1
            }
            found.append((label, Declared.Slot(type: type, hasDefault: hasDefault)))
            index += 1
        }
        return found
    }

    func afterAngles(_ open: Int) -> Int {
        var index = open, depth = 0
        while index < tokens.count {
            if text(index) == "<" { depth += 1 } else if text(index) == ">" { depth -= 1 }
            index = tokens[index].close + 1
            if depth == 0 { break }
        }
        return index
    }
}

// MARK: - What a file builds and sets

/// The types one can speak of, each with all that its file and its extensions say.
struct DeclaredTypes {
    private(set) var all: [String: Declared] = [:]
    /// Names that are of somebody else where these are looked for: only the whole name is one of these.
    var taken: Set<String> = []
    var lastNames: Set<String> { Set(byLastName.keys) }
    private var byLastName: [String: [String]] = [:]

    mutating func add(_ declared: Declared) {
        if all[declared.name] == nil {
            all[declared.name] = declared
            byLastName[String(declared.name.split(separator: ".").last ?? ""), default: []].append(declared.name)
        } else {
            all[declared.name]?.add(declared)
        }
    }

    /// The type that `name` is, written inside `owner`.
    func resolve(_ name: String, in owner: String?) -> String? {
        var around = owner?.split(separator: ".").map(String.init) ?? []
        while !around.isEmpty {
            let nested = (around + [name]).joined(separator: ".")
            if all[nested] != nil { return nested }
            around.removeLast()
        }
        if all[name] != nil { return name }
        let same = taken.contains(name) ? [] : byLastName[name] ?? []
        return same.count == 1 ? same[0] : nil
    }
}

extension SwiftCode {
    /// What this file gives to `types`, in a construction or by setting it later: only what is not `nil`. `init` is the construction itself,
    /// or a value that does not say its type: `x.origin = .shortcut`.
    func given(to types: DeclaredTypes) -> [String: Set<String>] {
        var given: [String: Set<String>] = [:]
        let bodies = contents().declarations.map { ($0.declared.name, $0.body) }
        func owner(of index: Int) -> String? { bodies.first { $0.1.contains(index) }?.0 }
        func kind(of label: String, in type: String) -> String? {
            types.all[type]?.slot(label).flatMap { slot in types.resolve(slot.type.filter { Self.isTypeName($0) }.joined(separator: "."), in: type) }
        }

        /// What `.init(` builds, by the place it is in.
        var expected: [Int: String] = [:]
        for open in tokens.indices where text(open) == "(" {
            guard let name = expected[open] ?? constructed(before: open), let type = types.resolve(name, in: owner(of: open)) else { continue }
            var labels = given[type] ?? ["init"]
            for (label, value) in arguments(at: open) where !(value.count == 1 && text(value.lowerBound) == "nil") {
                labels.insert(label)
                guard text(value.lowerBound) == ".", let wanted = kind(of: label, in: type) else { continue }
                if text(value.lowerBound + 1) == "init", text(value.lowerBound + 2) == "(" {
                    expected[value.lowerBound + 2] = wanted
                } else {
                    given[wanted, default: []].insert("init")
                }
            }
            given[type] = labels.union(trailingClosures(after: open, given: labels, to: types.all[type]))
        }
        let kinds = kindsOfVariables()
        for index in tokens.indices where text(index) == "=" && text(index + 1) != "nil" {
            for (variable, label) in set(before: index) {
                for name in kinds[variable] ?? [] {
                    guard let type = types.resolve(name, in: owner(of: index)) else { continue }
                    given[type, default: []].insert(label)
                    if text(index + 1) == ".", let wanted = kind(of: label, in: type) { given[wanted, default: []].insert("init") }
                }
            }
        }
        return given
    }

    /// `A.B` of `A.B(` and of `A.B.init(`; nil when no type is built there.
    private func constructed(before open: Int) -> String? {
        var index = open - 1
        if text(index) == "init", text(index - 1) == "." { index -= 2 }
        guard Self.isTypeName(text(index)) else { return nil }
        var name = text(index)
        while text(index - 1) == ".", Self.isTypeName(text(index - 2)) { (index, name) = (index - 2, text(index - 2) + "." + name) }
        return ["func", "struct", "class", "enum", "actor", "extension", "protocol", "case", "typealias", "@"].contains(text(index - 1)) ? nil : name
    }

    func arguments(at open: Int) -> [(label: String, value: Range<Int>)] {
        let end = tokens[open].close
        var found: [(String, Range<Int>)] = [], index = open + 1
        while index < end {
            let isLabeled = Self.isName(text(index)) && text(index + 1) == ":"
            let start = isLabeled ? index + 2 : index, label = isLabeled ? text(index) : "_"
            index = start
            while index < end, text(index) != "," { index = tokens[index].close + 1 }
            found.append((label, start..<max(start, index)))
            index += 1
        }
        return found
    }

    /// The first closure behind the parentheses has no name: it is for the last one that `type` takes and nobody gave.
    private func trailingClosures(after open: Int, given: Set<String>, to type: Declared?) -> Set<String> {
        var index = tokens[open].close + 1, found: Set<String> = []
        var first = open
        while first > 0, !tokens[first].isFirst { first -= 1 }
        // `for a in A(b) {`: the braces are of the loop.
        guard text(index) == "{", !["if", "guard", "for", "while", "switch", "else", "}"].contains(text(first)) else { return [] }
        let closures = type?.parameters.filter { $0.value.type.contains("->") && !given.contains($0.key) }.keys.sorted() ?? []
        if closures.count == 1 { found.insert(closures[0]) }
        index = tokens[index].close + 1
        while Self.isName(text(index)), text(index + 1) == ":", text(index + 2) == "{" {
            found.insert(text(index))
            index = tokens[index + 2].close + 1
        }
        return found
    }

    /// `x.a =`, `x?.a =` and `(x.a, x.b) =`.
    private func set(before index: Int) -> [(variable: String, label: String)] {
        func one(endingAt last: Int) -> (String, String)? {
            let variable = text(["?", "!"].contains(text(last - 2)) ? last - 3 : last - 2)
            return text(last - 1) == "." && Self.isName(text(last)) && Self.isName(variable) ? (variable, text(last)) : nil
        }
        guard text(index - 1) == ")" else { return one(endingAt: index - 1).map { [$0] } ?? [] }
        var found: [(String, String)] = [], place = index - 2
        while place > 0, text(place) != "(" {
            if [",", ")"].contains(text(place + 1)), let next = one(endingAt: place) { found.append(next) }
            place -= 1
        }
        return found
    }

    /// The types that a name of this file is said to be of: `x: T`, `x: inout T`, `x: () -> T`, `var x = T(…)`, `var x = T.default`.
    func kindsOfVariables() -> [String: Set<String>] {
        var kinds: [String: Set<String>] = [:]
        for index in tokens.indices where text(index) == ":" || text(index) == "=" {
            guard Self.isName(text(index - 1)), !tokens[index].isFirst else { continue }
            var start = index + 1
            func skip() { while ["inout", "any", "some", "try", "await", "?", "sending", "->"].contains(text(start)) || text(start) == "@" {
                start += text(start) == "@" ? 2 : 1
            } }
            skip()
            // What a closure answers with.
            if text(index) == ":", text(start) == "(", text(tokens[start].close + 1) == "->" { start = tokens[start].close + 1; skip() }
            guard Self.isTypeName(text(start)) else { continue }
            var name = text(start)
            while text(start + 1) == ".", Self.isTypeName(text(start + 2)) { (start, name) = (start + 2, name + "." + text(start + 2)) }
            kinds[text(index - 1), default: []].insert(name)
        }
        // `func session() -> T?`.
        for index in tokens.indices where text(index) == "func" && Self.isName(text(index + 1)) {
            var after = index + 2
            if text(after) == "<" { after = afterAngles(after) }
            guard text(after) == "(" else { continue }
            after = tokens[after].close + 1
            while ["async", "throws", "rethrows", "->", "any", "some"].contains(text(after)) { after += 1 }
            if text(after - 1) != ")", Self.isTypeName(text(after)) { kinds[text(index + 1), default: []].insert(text(after)) }
        }
        // `var said = heard`, `if let said = heard {`, `let said = hear()`.
        for index in tokens.indices where text(index) == "=" && ["var", "let"].contains(text(index - 2)) && Self.isName(text(index + 1)) {
            let after = text(index + 2) == "(" && !tokens[index + 2].isFirst ? tokens[index + 2].close + 1 : index + 2
            guard after >= tokens.count || tokens[after].isFirst || [",", "{", "else"].contains(text(after)) else { continue }
            if let same = kinds[text(index + 1)] { kinds[text(index - 1), default: []].formUnion(same) }
        }
        return kinds
    }

    /// `f`, `f()` and `f(a:)` of each `x.f(a: …)`, and `p` of each `x.p` that is not set there, by the types that `x` may be. `elsewhere`:
    /// what the other files say of a name that this one only uses.
    func used(of types: DeclaredTypes, elsewhere: [String: Set<String>]) -> [String: Set<String>] {
        let kinds = kindsOfVariables()
        var used: [String: Set<String>] = [:], opening: [Int: Int] = [:]
        for index in tokens.indices where text(index) == "(" { opening[tokens[index].close] = index }
        for index in tokens.indices where text(index) == "." && Self.isName(text(index + 1)) {
            var receiver = index - 1
            while ["?", "!"].contains(text(receiver)) { receiver -= 1 }
            if text(receiver) == ")", let open = opening[receiver] { receiver = open - 1 }
            let name = text(receiver)
            guard Self.isName(name), text(index + 2) != "=" else { continue }
            let owners = Self.isTypeName(name) ? [name] : kinds[name] ?? elsewhere[name] ?? []
            guard !owners.isEmpty else { continue }
            var words: Set = [text(index + 1)]
            if text(index + 2) == "(" {
                words.insert(text(index + 1) + "()")
                for argument in arguments(at: index + 2) { words.insert(text(index + 1) + "(" + argument.label + ":)") }
            }
            for owner in owners { if let type = types.resolve(owner, in: nil) { used[type, default: []].formUnion(words) } }
        }
        return used
    }
}
