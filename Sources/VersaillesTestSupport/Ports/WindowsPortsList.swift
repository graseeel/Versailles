import Foundation

/// `Tests/Fixtures/windows-ports.txt`: what Windows does not connect yet, by the part of the work that owes it, and what does not apply.
public struct WindowsPortsList: Sendable {
    /// A port, or a rule in words, with its number in the surveys or with why it does not apply.
    public struct Line: Sendable {
        public var name: String, note: String
    }

    public private(set) var missing: [(part: String, lines: [Line])] = []
    public private(set) var notHere: [Line] = []

    /// `root`: the folder of `Package.swift`.
    public init(root: URL) throws {
        self.init(try String(contentsOf: root.appendingPathComponent("Tests/Fixtures/windows-ports.txt"), encoding: .utf8))
    }

    public init(_ text: String) {
        var part = ""
        for line in text.split(whereSeparator: \.isNewline).map({ $0.trimmingCharacters(in: .whitespaces) }) where !line.isEmpty && !line.hasPrefix("#") {
            if line.hasPrefix("[") {
                part = line.trimmingCharacters(in: ["[", "]"])
                if part != "does not apply" { missing.append((part, [])) }
                continue
            }
            let colon = line.range(of: ": ")
            let entry = Line(name: String(line[..<(colon?.lowerBound ?? line.endIndex)]), note: colon.map { String(line[$0.upperBound...]) } ?? "")
            if part == "does not apply" { notHere.append(entry) } else if !missing.isEmpty { missing[missing.count - 1].lines.append(entry) }
        }
    }

    /// What does not match `survey`, one sentence each. None: nothing goes away in silence.
    public func problems(in survey: PortSurvey) -> [String] {
        let lines = missing.flatMap(\.lines) + notHere, names = Set(lines.map(\.name))
        var found: [String] = []
        for (name, port) in survey.ports.sorted(by: { $0.key < $1.key }) where port.onWindows == nil && names.isDisjoint(with: port.names.union([name])) {
            found.append("The Mac connects \(name) (\(port.onTheMac)), and Windows does not"
                + (port.unreached.map { ": \($0) has it, in code that the app never gets to" } ?? "")
                + ". Connect it, or give it a line in windows-ports.txt: with its number, or with why it does not apply.")
        }
        for (name, all) in Dictionary(grouping: lines, by: \.name).sorted(by: { $0.key < $1.key }) {
            if all.count > 1 { found.append("\(name) has \(all.count) lines in windows-ports.txt.") }
            if all.contains(where: \.note.isEmpty) { found.append("\(name) has no number or reason in windows-ports.txt.") }
            if !isOwed(name, in: survey) { found.append("Windows connects \(name), or the Mac no longer does. Take its line out of windows-ports.txt.") }
        }
        return found
    }

    /// A name that the survey has no port for is looked for in the whole code; one with spaces, by nobody.
    private func isOwed(_ name: String, in survey: PortSurvey) -> Bool {
        if name.contains(" ") { return true }
        if let port = survey.ports[name] { return port.onWindows == nil }
        return survey.macWords.contains(name) && !survey.windowsWords.contains(name)
    }

    /// How far the port is, in a line for everything and one for each part.
    public func count(in survey: PortSurvey) -> [String] {
        let connected = survey.ports.values.filter { $0.onWindows != nil }.count
        return ["PORTS connected=\(connected) doesNotApply=\(notHere.count) missing=\(missing.map(\.lines.count).reduce(0, +))"]
            + missing.map { "PORTS missing=\($0.lines.count) of \($0.part)" }
    }
}
