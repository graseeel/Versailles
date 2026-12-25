import Foundation
import Testing
@testable import VersaillesCore

#if os(Windows)
// The fixture shells out to scripts/check-portable.sh, which needs a POSIX shell;
// on Windows the check is run manually (sh scripts/check-portable.sh) instead.
@Test(.disabled("check-portable.sh requires a POSIX shell; run it manually on Windows"))
#else
@Test
#endif
func portableCheckDetectsForbiddenImportsAfterSemicolonsNewlinesAndBlockComments() throws {
    for source in [
        "import Foundation; import AppKit\n",
        "import\nAppKit\n",
        "import /*c*/ AppKit\n",
        "import/*c*/AppKit\n",
        "import /* multi\nline */ AppKit\n",
        "import /* outer /* inner */ outer */ AppKit\n",
        "import//c\nAppKit\n",
    ] {
        let fixture = try PortableCheckFixture(source: source)
        let result = try fixture.run()

        #expect(result.status != 0, "Script accepted \(source.debugDescription): \(result.output)")
        #expect(result.output.contains("Bad.swift"))
    }
}

#if os(Windows)
@Test(.disabled("check-portable.sh requires a POSIX shell; run it manually on Windows"))
#else
@Test
#endif
func portableCheckRejectsPortableTrapsWithoutAnExplicitAllowance() throws {
    for trap in ["precondition(", "preconditionFailure(", "fatalError(", "precondition/*c*/("] {
        let source = "func probe() {\n    \(trap)\"bad input\")\n}\n"
        let fixture = try PortableCheckFixture(source: source)
        let result = try fixture.run()

        #expect(result.status != 0, "Script accepted \(trap): \(result.output)")
        #expect(result.output.contains("Bad.swift"))
    }
}

#if os(Windows)
@Test(.disabled("check-portable.sh requires a POSIX shell; run it manually on Windows"))
#else
@Test
#endif
func portableCheckAcceptsOnlyDocumentedTrapAllowances() throws {
    let allowed = try PortableCheckFixture(
        source: "func probe() {\n    // portable-allow-trap: the file format parser already rejected external input\n    preconditionFailure(\"unreachable\")\n}\n"
    )
    let allowedResult = try allowed.run()
    #expect(allowedResult.status == 0, "Allowlisted trap was rejected: \(allowedResult.output)")

    let undocumented = try PortableCheckFixture(
        source: "// portable-allow-trap:\nfunc probe() {\n    preconditionFailure(\"unreachable\")\n}\n"
    )
    let undocumentedResult = try undocumented.run()
    #expect(undocumentedResult.status != 0, "Undocumented trap allowance was accepted: \(undocumentedResult.output)")
    #expect(undocumentedResult.output.contains("Bad.swift"))
}

#if os(Windows)
@Test(.disabled("check-portable.sh requires a POSIX shell; run it manually on Windows"))
#else
@Test
#endif
func portableCheckReadsTheImportsOfThePortableTests() throws {
    let file = "Tests/VersaillesRuntimeTests/Bad.swift"
    for source in ["import os\n", "import Foundation\n@testable import AppKit\n", "#if DEBUG\nimport Darwin\n#endif\n"] {
        let result = try PortableCheckFixture(source: source, file: file).run()

        #expect(result.status != 0, "Script accepted \(source.debugDescription): \(result.output)")
        #expect(result.output.contains("Bad.swift"))
    }
    for source in [
        "#if canImport(Darwin)\nimport Darwin\n#else\nimport Glibc\n#endif\n",
        "#if os(macOS)\nimport os\n#endif\n",
    ] {
        let result = try PortableCheckFixture(source: source, file: file).run()

        #expect(result.status == 0, "Script rejected \(source.debugDescription): \(result.output)")
    }
}

private struct PortableCheckFixture {
    var root: URL

    init(source: String, file: String = "Sources/VersaillesCore/Bad.swift") throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("versailles-portable-check-\(UUID().uuidString)")

        let scriptTarget = root.appendingPathComponent("scripts")
        try FileManager.default.createDirectory(at: scriptTarget, withIntermediateDirectories: true)
        for target in [
            "Sources/VersaillesCore",
            "Sources/VersaillesProviders",
            "Sources/VersaillesPlatform",
            "Sources/PortableAccelerate",
            "Sources/VersaillesRuntime",
            "Sources/VersaillesTestSupport",
            "Sources/versailles-mcp",
        ] {
            try FileManager.default.createDirectory(
                at: root.appendingPathComponent(target),
                withIntermediateDirectories: true
            )
        }

        let script = try String(contentsOf: repositoryRoot().appendingPathComponent("scripts/check-portable.sh"), encoding: .utf8)
        try script.write(to: scriptTarget.appendingPathComponent("check-portable.sh"), atomically: true, encoding: .utf8)
        let bad = root.appendingPathComponent(file)
        try FileManager.default.createDirectory(at: bad.deletingLastPathComponent(), withIntermediateDirectories: true)
        try source.write(
            to: bad,
            atomically: true,
            encoding: .utf8
        )
    }

    func run() throws -> (status: Int32, output: String) {
        defer { try? FileManager.default.removeItem(at: root) }

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = [root.appendingPathComponent("scripts/check-portable.sh").path]
        let outputPipe = Pipe()
        process.standardOutput = outputPipe
        process.standardError = outputPipe
        try process.run()
        process.waitUntilExit()
        let outputData = outputPipe.fileHandleForReading.readDataToEndOfFile()
        let output = String(data: outputData, encoding: .utf8) ?? ""
        return (process.terminationStatus, output)
    }
}

private func repositoryRoot() -> URL {
    var url = URL(fileURLWithPath: String(describing: #filePath))
    while url.pathComponents.count > 1 {
        if FileManager.default.fileExists(atPath: url.appendingPathComponent("Package.swift").path) {
            return url
        }
        url.deleteLastPathComponent()
    }
    return URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
}
