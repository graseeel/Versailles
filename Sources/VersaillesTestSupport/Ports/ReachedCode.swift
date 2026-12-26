import Foundation

/// The code of an app that something gets to, from the lines of its `main.swift` on. A function that nobody calls and an object that
/// nobody makes compile and do nothing: what only they connect is not connected.
///
/// It goes by the names, and counts whatever it is not sure of: of the functions with one name, all are called or none is, and what a
/// protocol or a class of the system asks is called.
struct ReachedCode {
    /// The same files, with blanks for all the rest.
    private(set) var files: [SwiftCode]
    /// The names in the rest, each with a file that has it.
    private(set) var unreached: [String: String] = [:]

    private let common: DeclaredTypes
    /// `byPart`: `ListeningVolume.Environment` is by `ListeningVolume` and by `Environment`.
    private var types = DeclaredTypes(), byLastName: [String: [String]] = [:], byPart: [String: [String]] = [:]
    private var pieces: [(file: Int, piece: Piece)] = [], byName: [String: [Int]] = [:], byOwner: [String: [Int]] = [:]
    private var isReached: [Bool] = [], next: [Int] = []
    /// The names said in what is reached. These are called without being said.
    private var said: Set = ["callAsFunction", "projectedValue", "unownedExecutor", "wrappedValue"]
    /// The types that are made there, and the ones that would be if the type they are written in were there: another has the same last name.
    private var made: Set<String> = [], waiting: Set<String> = []

    /// Of the system too, but nobody misses what answers for them.
    private static let marks: Set = ["AnyObject", "CaseIterable", "Codable", "CodingKey", "Comparable", "Decodable", "Encodable",
                                     "Equatable", "Error", "Hashable", "Identifiable", "Int", "Int32", "OptionSet", "Sendable", "String",
                                     "UInt8", "UInt32"]

    /// `common`: the types that these files use and do not declare.
    init(_ read: [(code: SwiftCode, contents: SwiftCode.Contents)], common: DeclaredTypes) {
        (files, self.common) = (read.map(\.code), common)
        for (file, contents) in read.map(\.contents).enumerated() {
            for declaration in contents.declarations { types.add(declaration.declared) }
            pieces += contents.pieces.map { (file, $0) }
        }
        for name in types.all.keys {
            byLastName[Self.parts(of: name).last ?? "", default: []].append(name)
            for part in Set(Self.parts(of: name)) { byPart[part, default: []].append(name) }
        }
        for (index, piece) in pieces.map(\.piece).enumerated() {
            if let name = piece.name { byName[name, default: []].append(index) }
            if let owner = piece.owner { byOwner[owner, default: []].append(index) }
        }

        isReached = pieces.map { _ in false }
        for index in pieces.indices {
            if files[pieces[index].file].file.hasSuffix("main.swift") { reach(index) } else { consider(index) }
        }
        while let index = next.popLast() { follow(pieces[index].piece, in: files[pieces[index].file]) }

        var rest = files.map { _ in [Range<Int>]() }, called = files.map { _ in [Int]() }
        for ((file, piece), isReached) in zip(pieces, isReached) {
            if !isReached { rest[file].append(piece.range) } else if piece.name != nil { called[file].append(piece.range.lowerBound) }
        }
        for (file, contents) in read.map(\.contents).enumerated() {
            // What a type says that it is, when there is none of it, and of what an extension is, when nobody calls what it adds.
            rest[file] += contents.declarations.filter { declared, _, body in
                !isThere(declared.name) || declared.isExtension && declared.inherits.isEmpty && !called[file].contains(where: body.contains)
            }.map(\.says)
            for name in rest[file].joined().map(files[file].text) where SwiftCode.isName(name) {
                unreached[name] = unreached[name] ?? files[file].file
            }
            files[file].blank(rest[file])
        }
    }

    // MARK: - From one to the next

    private mutating func reach(_ index: Int) {
        guard !isReached[index] else { return }
        isReached[index] = true
        next.append(index)
    }

    /// Whether what is known by now gets to it.
    private mutating func consider(_ index: Int) {
        let piece = pieces[index].piece
        if let owner = piece.owner, !isThere(owner) {
            // `Owner.name` needs none of it.
            guard piece.isStatic, said.contains(Self.parts(of: owner).last ?? ""), isInAKnownOne(owner) else { return }
        }
        if let name = piece.name, !said.contains(name), piece.owner.map({ isAsked(name, of: $0) }) != true { return }
        reach(index)
    }

    private mutating func follow(_ piece: Piece, in code: SwiftCode) {
        for index in piece.range where SwiftCode.isName(code.text(index)) {
            let name = code.text(index)
            if said.insert(name).inserted {
                for one in byName[name] ?? [] { consider(one) }
                for type in byPart[name] ?? [] {
                    for one in byOwner[type] ?? [] { consider(one) }
                    if waiting.contains(type) { make(type) }
                }
            }
            for type in byLastName[name] ?? [] where types.all[type]?.isMade == false || code.makes(at: index) { make(type) }
            if name == "Self", let owner = piece.owner { make(owner) }
            // `.init(a: 1)` does not say of what: of any that takes an `a`.
            if name == "init", code.text(index - 1) == ".", !SwiftCode.isTypeName(code.text(index - 2)), code.text(index + 1) == "(" {
                let labels = code.arguments(at: index + 1).map(\.label)
                for (type, own) in types.all where own.isMade && !labels.isEmpty && labels.allSatisfy({ own.slot($0) != nil }) {
                    make(type)
                }
            }
        }
    }

    private mutating func make(_ type: String) {
        guard isInAKnownOne(type) else { waiting.insert(type); return }
        guard made.insert(type).inserted else { return }
        for index in byOwner[type] ?? [] { consider(index) }
        for one in byPart[Self.parts(of: type).last ?? ""] ?? [] where waiting.contains(one) { make(one) }
        for above in types.all[type]?.inherits ?? [] { for one in byLastName[above] ?? [] { make(one) } }
    }

    // MARK: - What a type is

    private static func parts(of type: String) -> [String] { type.split(separator: ".").map(String.init) }

    /// Whether the type that `type` is written in is there, or somebody there says it.
    private func isInAKnownOne(_ type: String) -> Bool {
        let outer = Self.parts(of: type).dropLast()
        return outer.allSatisfy(said.contains) || isThere(outer.joined(separator: "."))
    }

    /// A protocol, and a type that these files only extend, are always there.
    private func isThere(_ type: String) -> Bool {
        guard let own = types.all[type], !own.isProtocol, !own.isOnlyExtended else { return true }
        return made.contains(type)
    }

    /// Whether somebody who only knows a protocol, or a class above, may ask `type` for `name`.
    private func isAsked(_ name: String, of type: String) -> Bool {
        var seen = Self.marks, open = [type]
        while let one = open.popLast() {
            guard seen.insert(one).inserted else { continue }
            let known = [types, common].compactMap { types in types.resolve(one, in: nil).flatMap { types.all[$0] } }
            if known.isEmpty || known.contains(where: { $0.isProtocol && $0.asks(for: name) }) { return true }
            open += known.flatMap(\.inherits)
        }
        return false
    }
}

private extension Declared {
    func asks(for name: String) -> Bool { variables[name] != nil || functions.contains { $0.hasPrefix(name + "(") } }
}

private extension SwiftCode {
    /// Whether one of the type that is named at `index` may be made there.
    func makes(at index: Int) -> Bool {
        let after = text(index + 1) == "<" ? afterAngles(index + 1) : index + 1
        if ["(", "{"].contains(text(after)) || text(index - 3) == "typealias" { return true }
        return text(after) == "." && ["init", "self"].contains(text(after + 1))
    }
}
