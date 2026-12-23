import Foundation
import Testing

/// A bundle just big enough to be signed on this Mac, with no certificate.
struct TinyApp {
    static let identifier = "dev.versailles.tests.tiny"

    @discardableResult
    static func make(_ version: String, at app: URL, identifier: String = identifier, minimum: String = "14.0",
                     script: String? = nil, signed: Bool = true) throws -> URL {
        let files = FileManager.default, contents = app.appending(path: "Contents")
        try files.createDirectory(at: contents.appending(path: "MacOS"), withIntermediateDirectories: true)
        try files.createDirectory(at: contents.appending(path: "Resources"), withIntermediateDirectories: true)
        let plist: [String: Any] = ["CFBundleIdentifier": identifier, "CFBundleExecutable": "Versailles",
                                    "CFBundlePackageType": "APPL", "CFBundleShortVersionString": version,
                                    "LSMinimumSystemVersion": minimum]
        try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
            .write(to: contents.appending(path: "Info.plist"))
        try Data(version.utf8).write(to: contents.appending(path: "Resources/what.txt"))
        let program = contents.appending(path: "MacOS/Versailles")
        if let script {
            try Data("#!/bin/sh\n\(script)\n".utf8).write(to: program)
        } else {
            try files.copyItem(at: URL(fileURLWithPath: "/usr/bin/true"), to: program)
        }
        try files.setAttributes([.posixPermissions: 0o755], ofItemAtPath: program.path)
        if signed { try run("/usr/bin/codesign", ["--force", "--sign", "-", app.path]) }
        return app
    }

    static func run(_ tool: String, _ arguments: [String]) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: tool)
        process.arguments = arguments
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        try #require(process.terminationStatus == 0, "\(tool)")
    }

    /// Runs a real signature check on a thread of its own. Security hands the work to other threads and blocks
    /// until they are done: with every thread of the Swift pool blocked like that, none is given to the work.
    static func offThePool(_ check: @escaping @Sendable () throws -> Void) async throws {
        try await withCheckedThrowingContinuation { (done: CheckedContinuation<Void, any Error>) in
            Thread { done.resume(with: Result { try check() }) }.start()
        }
    }

    static func temporary() throws -> URL {
        let folder = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appending(path: "updates-" + UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }
}
