import Foundation

/// Every port of the common code that the Mac connects and that nothing misses when it is left out, and whether Windows connects it too, in
/// code that its app gets to. Read from the code: a new one of the Mac is here by itself.
public struct PortSurvey: Sendable {
    public struct Port: Sendable {
        /// The file of the Mac that connects it, and the one of Windows.
        public var onTheMac: String
        public var onWindows: String?
        /// The file of Windows with its name in code that nothing gets to yet.
        public var unreached: String?
        /// Of a file, what the Mac uses in it: a line of the list may say one of these.
        public var names: Set<String> = []
    }

    /// By name:
    /// - `Protocol.answer(of:)`, what a common protocol says when nobody else does;
    /// - `Type.label`, what a common type is given, and what a request to the system asks;
    /// - `Type.function()` and `Type.function(label:)`, what an object of the common code is told to do;
    /// - `Protocol`, `Type` or `File` alone, when Windows has nothing of it.
    public private(set) var ports: [String: Port] = [:]
    /// Every name in the code of each side; of Windows, in what its app gets to.
    public private(set) var macWords: Set<String> = [], windowsWords: Set<String> = []

    /// `root`: the folder of `Package.swift`.
    public init(root: URL) async throws {
        let sources = root.appendingPathComponent("Sources", isDirectory: true)
        func files(_ folders: [String]) throws -> [String: String] {
            var found: [String: String] = [:]
            for folder in folders {
                let all = FileManager.default.enumerator(at: sources.appendingPathComponent(folder), includingPropertiesForKeys: nil)
                for case let file as URL in all ?? .init() where file.pathExtension == "swift" {
                    let path = file.standardizedFileURL.pathComponents
                    let name = path[(path.lastIndex(of: folder) ?? 0)...].joined(separator: "/")
                    found[name] = try String(contentsOf: file, encoding: .utf8)
                }
            }
            return found
        }
        let manifest = try String(contentsOf: root.appendingPathComponent("Package.swift"), encoding: .utf8)
        let shared = Set(manifest.split(separator: "\"").filter { $0.hasPrefix("VersaillesMac/") && $0.hasSuffix(".swift") }.map(String.init))
        let mac = try files(["VersaillesMac", "VersaillesApp"])
        await self.init(common: try files(["VersaillesCore", "VersaillesPlatform", "VersaillesProviders", "VersaillesRuntime"]),
                        mac: mac.filter { !shared.contains($0.key) }, windows: try files(["VersaillesWindows", "VersaillesWinApp"]),
                        shared: mac.filter { shared.contains($0.key) })
    }

    /// The source of each file by its path under `Sources`. `shared`: the files of the Mac layer that Windows compiles as they are.
    public init(common: [String: String], mac: [String: String], windows: [String: String], shared: [String: String] = [:]) async {
        async let theMac = Side(mac.merging(shared) { first, _ in first }, on: .mac)
        let everybody = await Side(common.merging(shared) { first, _ in first }, on: .windows)
        let here = await Side(windows.merging(shared) { first, _ in first }, on: .windows, app: everybody.types)
        await survey(everybody, theMac, here, shared: Set(shared.keys))
    }

    private mutating func survey(_ everybody: Side, _ mac: Side, _ windows: Side, shared: Set<String>) async {
        let types = everybody.types.all, files = Dictionary(grouping: types.values.filter { !$0.name.contains(".") }, by: \.file)

        // A file of both that nothing here gets to is one port: what it connects on the Mac is not said again, and here it connects nothing.
        var idle = shared.filter { files[$0] != nil }
        while let used = idle.first(where: { files[$0]?.contains { windows.names($0.name, outside: idle) } == true }) { idle.remove(used) }
        let theMac = mac.without(idle), here = windows.without(idle)
        (macWords, windowsWords) = (Set(mac.places.keys), Set(here.places.keys))
        /// What an idle file uses of the others, and they of theirs.
        func brought(by file: String) -> Set<String> {
            var found: Set<String> = [], open = [file]
            while let one = open.popLast() {
                for next in idle where files[next]?.contains(where: { mac.places[$0.name]?.contains(one) == true }) == true {
                    if found.insert(next).inserted { open.append(next) }
                }
            }
            return found
        }
        let brings = Dictionary(uniqueKeysWithValues: idle.map { ($0, brought(by: $0)) })

        // What a common protocol says by itself.
        for (name, type) in types where type.isProtocol {
            let onTheMac = theMac.conforming(to: name)
            var onWindows = here.conforming(to: name)
            // One of both systems may only pass on what the one of Windows says.
            if onWindows.contains(where: { !shared.contains($0.file) }) { onWindows.removeAll { shared.contains($0.file) } }
            guard let first = onTheMac.first else { continue }
            guard !onWindows.isEmpty else {
                ports[name] = Port(onTheMac: first.file)
                continue
            }
            for answer in type.answers.intersection(everybody.extensions[name]?.answers ?? []) {
                guard let first = onTheMac.first(where: { $0.answers.contains(answer) }) else { continue }
                ports[name + "." + answer] = Port(onTheMac: first.file, onWindows: onWindows.first { $0.answers.contains(answer) }?.file)
            }
        }

        // What a common type is given. A request to the system is not: it is the common code that writes it.
        let ofTheSystem = types.values.filter { $0.isProtocol && $0.file.hasPrefix("VersaillesPlatform/") }
        let answers = Set(ofTheSystem.flatMap { $0.gives.union($0.variables.values.flatMap(\.type)) })
        let requests = Set(ofTheSystem.flatMap(\.asks)).subtracting(answers)
        let onTheMac = await theMac.given(to: everybody.types), onWindows = await here.given(to: everybody.types)
        for (name, labels) in onTheMac where !requests.contains(name) {
            guard let type = types[name], !type.isProtocol, !idle.contains(type.file) else { continue }
            let mayBeLeftOut = labels.filter { type.slot($0.key)?.hasDefault == true }
            let isNamed = here.names(String(name.prefix { $0 != "." }), outside: [type.file])
            if onWindows[name] == nil, isNamed ? labels["init"] != nil && mayBeLeftOut.count > 1
                : type.isObject || mayBeLeftOut.contains(where: { type.slot($0.key)?.isPort == true }) {
                // The Mac makes one and Windows none: one port, and not one for each thing it is given.
                ports[name] = Port(onTheMac: labels.values.min() ?? "")
            } else if isNamed {
                for (label, file) in mayBeLeftOut { ports[name + "." + label] = Port(onTheMac: file, onWindows: onWindows[name]?[label]) }
            }
        }

        // A file of which the Mac uses something and Windows nothing. Idle ones that use one another are one, and what they use comes with it.
        var told = idle.filter { file in brings.contains { $0.value.contains(file) && brings[file]?.contains($0.key) == false } }
        for (file, own) in files.sorted(by: { $0.key < $1.key }) where !told.contains(file) {
            guard idle.contains(file) || !own.contains(where: {
                here.names($0.name, outside: [file]) || onWindows[$0.name] != nil || ports[$0.name] != nil
            }) else { continue }
            let group = idle.filter { brings[file]?.contains($0) == true && !told.contains($0) }.union([file])
            let used = group.flatMap { files[$0] ?? [] }.filter { theMac.places[$0.name] != nil }
            guard let first = used.compactMap({ theMac.places[$0.name]?.first }).min() else { continue }
            told.formUnion(group)
            ports[String((file.split(separator: "/").last ?? "").dropLast(".swift".count))] = Port(onTheMac: first, names: Set(used.map(\.name)))
        }

        // What an object of both is told to do, and what a request asks: a field that is not read is not done.
        let usedOnTheMac = await theMac.used(of: everybody.types), usedOnWindows = await here.used(of: everybody.types)
        for (name, words) in usedOnTheMac {
            let isAlone = ports[name].map { $0.onWindows == nil } == true
            guard let type = types[name], !type.isProtocol, !isAlone, here.names(name, outside: [type.file]) else { continue }
            let told = usedOnWindows[name] ?? [:]
            for (function, mayBeLeftOut) in type.publicFunctions where type.isObject {
                // With a variable of the same name, only a call is of the function.
                let said = type.variables[function] == nil ? function : function + "()"
                guard let file = words[said] else { continue }
                ports[name + "." + function + "()"] = Port(onTheMac: file, onWindows: told[said])
                for label in mayBeLeftOut where told[said] != nil {
                    let word = function + "(" + label + ":)"
                    if let file = words[word] { ports[name + "." + word] = Port(onTheMac: file, onWindows: told[word]) }
                }
            }
            for field in type.variables.keys where requests.contains(name) {
                if let file = words[field] { ports[name + "." + field] = Port(onTheMac: file, onWindows: told[field]) }
            }
        }

        for name in ports.filter({ $0.value.onWindows == nil }).keys {
            // `f` of `Type.f(label:)`. Said for something else too, it tells nothing.
            let word = String(name.prefix { $0 != "(" }.split(separator: ".").last ?? "")
            if word == name || here.places[word] == nil { ports[name]?.unreached = here.unreached[word] }
        }
    }

    /// The files of one side, as its system compiles them.
    private struct Side: Sendable {
        private let read: [(code: SwiftCode, contents: SwiftCode.Contents)]
        private var codes: [SwiftCode] { read.map(\.code) }
        /// The names in what is not counted, each with a file that has it.
        var unreached: [String: String] = [:]
        var types = DeclaredTypes()
        /// Of the protocols, only what the extensions answer.
        var extensions: [String: Declared] = [:]
        /// The files that have each name.
        var places: [String: [String]] = [:]

        /// `app`: only what an app gets to counts. These are the types it uses and does not declare.
        init(_ sources: [String: String], on system: SwiftCode.System, app common: DeclaredTypes? = nil) async {
            var unreached: [String: String] = [:]
            var read = await Self.each(sources.sorted { $0.key < $1.key }) { file, source in
                let code = SwiftCode(source, file: file, on: system)
                return (code: code, contents: code.contents())
            }
            if let common {
                let reached = ReachedCode(read, common: common)
                unreached = reached.unreached
                read = await Self.each(reached.files) { ($0, $0.contents()) }
            }
            self.init(read, unreached: unreached)
        }

        private init(_ read: [(code: SwiftCode, contents: SwiftCode.Contents)], unreached: [String: String]) {
            (self.read, self.unreached) = (read, unreached)
            var added: [Declared] = []
            for (code, contents) in read {
                for declared in contents.declarations.map(\.declared) {
                    if declared.isExtension { added.append(declared) } else { types.add(declared) }
                }
                for token in code.tokens where SwiftCode.isName(token.text) && places[token.text]?.last != code.file {
                    places[token.text, default: []].append(code.file)
                }
            }
            for declared in added {
                if types.all[declared.name]?.isProtocol == true {
                    if extensions[declared.name] == nil { extensions[declared.name] = declared } else { extensions[declared.name]?.add(declared) }
                } else {
                    types.add(declared)
                }
            }
        }

        func without(_ files: Set<String>) -> Side { Side(read.filter { !files.contains($0.code.file) }, unreached: unreached) }

        func names(_ word: String, outside files: Set<String>) -> Bool { places[word]?.contains { !files.contains($0) } == true }

        func conforming(to name: String) -> [Declared] {
            types.all.values.filter { !$0.isProtocol && $0.inherits.contains(name) }.sorted { $0.name < $1.name }
        }

        /// By type, each label with the file it is in. What the file of a type does with it connects nothing.
        func given(to types: DeclaredTypes) async -> [String: [String: String]] {
            let types = seen(types)
            return await gather(types) { $0.given(to: types) }
        }

        func used(of types: DeclaredTypes) async -> [String: [String: String]] {
            let types = seen(types)
            let kinds = await Self.each(codes) { $0.kindsOfVariables() }.reduce(into: [:]) { $0.merge($1) { $0.union($1) } }
            return await gather(types) { $0.used(of: types, elsewhere: kinds) }
        }

        /// `Ready` in a file of this side may be its own, and not the one of the common code.
        private func seen(_ types: DeclaredTypes) -> DeclaredTypes {
            var types = types, own = DeclaredTypes()
            for declared in self.types.all.values where types.all[declared.name] == nil { own.add(declared) }
            types.taken = own.lastNames
            return types
        }

        private func gather(_ types: DeclaredTypes, _ read: @escaping @Sendable (SwiftCode) -> [String: Set<String>]) async -> [String: [String: String]] {
            var all: [String: [String: String]] = [:]
            for (code, found) in zip(codes, await Self.each(codes, read)) {
                for (type, labels) in found where types.all[type]?.file != code.file {
                    for label in labels where all[type]?[label] == nil { all[type, default: [:]][label] = code.file }
                }
            }
            return all
        }

        /// `work` of each, side by side, in the order of `items`.
        private static func each<Item: Sendable, Result: Sendable>(_ items: [Item], _ work: @escaping @Sendable (Item) -> Result) async -> [Result] {
            await withTaskGroup(of: (Int, Result).self) { group in
                for (place, item) in items.enumerated() { group.addTask { (place, work(item)) } }
                return await group.reduce(into: []) { $0.append($1) }.sorted { $0.0 < $1.0 }.map(\.1)
            }
        }
    }
}
