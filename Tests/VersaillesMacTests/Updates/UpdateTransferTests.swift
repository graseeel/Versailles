import Foundation
#if canImport(CryptoKit)
import CryptoKit
#endif
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
#if canImport(os)
import os
#endif
import Testing
import VersaillesRuntime
import VersaillesTestServer
#if canImport(VersaillesMac)
@testable import VersaillesMac
#else
@testable import VersaillesWindows
#endif

/// Answers in place of the network. Each test has its own path, so they run side by side.
private final class FakeNetwork: URLProtocol {
    /// The Foundation of Windows ends the process when a `URLProtocol` says that it was redirected. Its own network does redirect.
    static let canRedirect: Bool = {
        #if os(Windows)
        false
        #else
        true
        #endif
    }()

    enum Answer: Sendable { case data(Data, status: Int = 200, length: Int? = nil), redirect(String) }

    private static let answers = OSAllocatedUnfairLock<[String: Answer]>(initialState: [:])
    private static let seen = OSAllocatedUnfairLock<[URLRequest]>(initialState: [])

    private static let firsts = OSAllocatedUnfairLock<[String: @Sendable () -> Void]>(initialState: [:])

    /// `first` runs when the address is asked for, before any byte of the answer.
    static func set(_ url: String, _ answer: Answer, first: (@Sendable () -> Void)? = nil) {
        answers.withLock { $0[url] = answer }
        if let first { firsts.withLock { $0[url] = first } }
    }
    static func requests(containing part: String) -> [URLRequest] {
        seen.withLock { $0.filter { $0.url?.absoluteString.contains(part) == true } }
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        let asked = request
        Self.seen.withLock { $0.append(asked) }
        guard let url = request.url, let answer = Self.answers.withLock({ $0[url.absoluteString] }) else {
            client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet))
            return
        }
        Self.firsts.withLock { $0[url.absoluteString] }?()
        switch answer {
        case let .data(data, status, length):
            let headers = ["Content-Length": String(length ?? data.count)]
            client?.urlProtocol(self, didReceive: HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: headers)!,
                                cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        case let .redirect(target):
            guard Self.canRedirect else {
                client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet))
                return
            }
            let response = HTTPURLResponse(url: url, statusCode: 302, httpVersion: nil, headerFields: ["Location": target])!
            // The session goes on by itself: it loads the new address, or ends the task when the redirect is refused. Saying the end here
            // too may come before the refusal, and the task would end well with nothing in it.
            client?.urlProtocol(self, wasRedirectedTo: URLRequest(url: URL(string: target)!), redirectResponse: response)
        }
    }
}

struct UpdateTransferTests {
    private let content = Data((0..<200_000).map { UInt8(truncatingIfNeeded: $0 &* 31) })
    private let id = UUID().uuidString
    private var address: String { "https://github.com/\(id)/Versailles-0.2.2.dmg" }
    private var storage: String { "https://objects.githubusercontent.com/\(id)" }
    private var transfer: UpdateTransfer { UpdateTransfer(source: .gitHub, protocols: [FakeNetwork.self]) }

    private func sha256(_ data: Data) -> String { UpdateDigest.sha256(data) }

    private func image(size: Int? = nil, digest: UpdateOffer.Image.Digest? = nil, at url: String? = nil) -> UpdateOffer.Image {
        .init(name: "Versailles-0.2.2.dmg", url: URL(string: url ?? address)!, size: size ?? content.count,
              digest: digest ?? .sha256(sha256(content)))
    }

    private func download(_ image: UpdateOffer.Image, with transfer: UpdateTransfer? = nil) async throws -> Data {
        let file = FileManager.default.temporaryDirectory.appending(path: "update-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        try await (transfer ?? self.transfer).download(image, to: file)
        return try Data(contentsOf: file)
    }

    #if canImport(CryptoKit)
    @Test func aFreshP256KeyAcceptsOnlyItsOwnSignature() throws {
        let privateKey = P256.Signing.PrivateKey()
        let publicBytes = privateKey.publicKey.x963Representation.dropFirst()
        let message = Data("Versailles-Setup-0.2.2.exe.sha256\n".utf8)
        let signature = try privateKey.signature(for: message)
        #expect(UpdateReleaseSignature.verify(message: message, signature: signature.rawRepresentation,
                                              publicKey: Array(publicBytes)))
        #expect(UpdateReleaseSignature.verify(message: message, signature: signature.derRepresentation,
                                              publicKey: Array(publicBytes)))
        #expect(!UpdateReleaseSignature.verify(message: Data("trocado".utf8), signature: signature.rawRepresentation,
                                               publicKey: Array(publicBytes)))
        #expect(!UpdateReleaseSignature.verify(message: message, signature: signature.rawRepresentation,
                                               publicKey: Array(P256.Signing.PrivateKey().publicKey.x963Representation.dropFirst())))
    }
    #endif

    @Test(.enabled(if: FakeNetwork.canRedirect, "corelibs-foundation on Windows traps on a URLProtocol redirect; real HTTP covers it"))
    func bringsTheImageThroughGitHubsStorageAndSaysNothingOfThePerson() async throws {
        FakeNetwork.set(address, .redirect(storage))
        FakeNetwork.set(storage, .data(content))
        #expect(try await download(image()) == content)
        let requests = FakeNetwork.requests(containing: id)
        #expect(requests.count == 2)
        for request in requests {
            let headers = request.allHTTPHeaderFields ?? [:]
            #expect(Set(headers.keys.map { $0.lowercased() }).isSubset(of: ["user-agent", "accept", "accept-language", "accept-encoding"]),
                    "\(headers.keys)")
            #expect((headers["User-Agent"] ?? "Versailles") == "Versailles")
        }
    }

    @Test func refusesAnotherContentOrSize() async throws {
        FakeNetwork.set(address, .data(content))
        await #expect(throws: UpdateTransferError.wrongDigest) {
            try await download(image(digest: .sha256(String(repeating: "0", count: 64))))
        }
        await #expect(throws: UpdateTransferError.wrongSize) { try await download(image(size: content.count - 1)) }
        await #expect(throws: UpdateTransferError.wrongSize) { try await download(image(size: content.count + 1)) }
        // More than it said it would send.
        FakeNetwork.set(address, .data(content + content, length: content.count))
        await #expect(throws: (any Error).self) { try await download(image()) }
        FakeNetwork.set(address, .data(content.prefix(1_000), length: 1_000))
        await #expect(throws: UpdateTransferError.wrongSize) { try await download(image()) }
        FakeNetwork.set(address, .data(content, status: 404))
        await #expect(throws: UpdateTransferError.refusedByServer) { try await download(image()) }
    }

    @Test(.enabled(if: FakeNetwork.canRedirect, "corelibs-foundation on Windows traps on a URLProtocol redirect; real HTTP covers it"))
    func neverLeavesTheSource() async throws {
        let outside = "https://example.com/\(id)"
        FakeNetwork.set(outside, .data(content))
        await #expect(throws: UpdateTransferError.foreignAddress) { try await download(image(at: outside)) }
        FakeNetwork.set(address, .redirect(outside))
        await #expect(throws: UpdateTransferError.foreignAddress) { try await download(image()) }
        FakeNetwork.set(address, .redirect(storage))
        FakeNetwork.set(storage, .redirect("http://objects.githubusercontent.com/\(id)"))
        await #expect(throws: UpdateTransferError.foreignAddress) { try await download(image()) }
        #expect(FakeNetwork.requests(containing: outside).isEmpty)
    }

    @Test func realHTTPRedirectsStayInsideTheSource() async throws {
        let server = try LocalHTTPServer()
        defer { server.stop() }
        let source = try #require(UpdateSource(localFeed: server.url("/feed").absoluteString))
        let transfer = UpdateTransfer(source: source)
        #expect(try await transfer.data(from: server.url("/redirect-same")) == Data("ok".utf8))
        let requests = server.recordedRequests
        #expect(requests.map(\.path) == ["/redirect-same", "/ok"])
        for request in requests {
            #expect(Set(request.headers.keys).isSubset(of: ["host", "user-agent", "accept", "accept-language", "accept-encoding", "connection"]),
                    "\(request.headers)")
            #expect(request.headers["authorization"] == nil)
            #expect(request.headers["cookie"] == nil)
            #expect(request.headers["user-agent"] == "Versailles")
        }

        let other = try LocalHTTPServer()
        defer { other.stop() }
        server.redirectLocation = other.url("/secret").absoluteString
        await #expect(throws: UpdateTransferError.foreignAddress) {
            try await transfer.data(from: server.url("/redirect-elsewhere"))
        }
        #expect(other.recordedRequests.isEmpty, "a foreign origin is never contacted")

        await #expect(throws: UpdateTransferError.foreignAddress) {
            try await transfer.data(from: server.url("/redirect-https"))
        }
        #expect(server.recordedRequests.filter { $0.path == "/ok" }.count == 1,
                "a redirect that changes the local scheme or port is not followed")
        #expect(!source.allowsRedirect(from: URL(string: "https://127.0.0.1/feed")!, to: server.url("/ok")))
        #expect(!UpdateSource.gitHub.allowsRedirect(from: URL(string: "https://github.com/a")!,
                                                    to: URL(string: "http://github.com/a")!))

        server.setResponse(.init(status: 200, contentType: "application/octet-stream", body: content), for: "/ok")
        let localImage = UpdateOffer.Image(name: "Versailles-0.2.2.dmg", url: server.url("/redirect-file"),
                                           size: content.count, digest: .sha256(sha256(content)))
        #expect(try await download(localImage, with: transfer) == content)
    }

    @Test func readsTheDigestFromItsFile() async throws {
        let list = address + ".sha256"
        FakeNetwork.set(address, .data(content))
        FakeNetwork.set(list, .data(Data("\(sha256(content))  Versailles-0.2.2.dmg\n".utf8)))
        #expect(try await download(image(digest: .listed(at: URL(string: list)!))) == content)
        FakeNetwork.set(list, .data(Data("\(sha256(content))  other.dmg\n".utf8)))
        await #expect(throws: UpdateTransferError.wrongDigest) { try await download(image(digest: .listed(at: URL(string: list)!))) }
    }

    @Test func aLocalFeedWorksFromFiles() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "feed-" + id)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appending(path: "Versailles-0.2.2.dmg"), feed = folder.appending(path: "feed.json")
        try content.write(to: file)
        try Data("""
        {"tag_name": "v0.2.2", "assets": [{"name": "Versailles-0.2.2.dmg", "size": \(content.count),
         "digest": "sha256:\(sha256(content))", "browser_download_url": "\(file.absoluteString)"}]}
        """.utf8).write(to: feed)
        #if !os(Windows)
        let source = try #require(UpdateSource(localFeed: feed.path))
        #else
        let source = try #require(UpdateSource(localFeed: feed.absoluteString))
        #endif
        let transfer = UpdateTransfer(source: source)
        #if !os(Windows)
        let offer = try #require(try await transfer.offer())
        #else
        // This test is about local files, not about which installer each host selects.
        let offer = try #require(try UpdateFeed.offer(from: Data(contentsOf: feed), source: source, on: .mac))
        #endif
        #expect(try await download(try #require(offer.image), with: transfer) == content)
        await #expect(throws: UpdateTransferError.foreignAddress) { try await download(image(), with: transfer) }
    }

    #if canImport(CryptoKit)
    /// An image may be as large as the limit allows: its digest is taken as it arrives, and the file is not read back.
    @Test func theDigestIsTakenFromWhatArrivesAndNotFromTheFileReadBack() async throws {
        let file = FileManager.default.temporaryDirectory.appending(path: "gone-" + id)
        defer { try? FileManager.default.removeItem(at: file) }
        FakeNetwork.set(address, .data(content)) { try? FileManager.default.removeItem(at: file) }
        try await transfer.download(image(), to: file)
        #expect(!FileManager.default.fileExists(atPath: file.path), "gone before the first byte: nothing could read it back")
    }
    #endif

    #if !canImport(CryptoKit)
    @Test func sha256StreamsFilesAndReportsReadErrors() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "digest-" + id)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let chunked = Data((0..<(2 * (1 << 20) + 123)).map { UInt8(truncatingIfNeeded: $0 &* 37) })
        let file = folder.appending(path: "chunked.bin")
        try chunked.write(to: file)
        #expect(try UpdateDigest.sha256(of: file) == UpdateDigest.sha256(chunked))

        for unreadable in [folder, folder.appending(path: "missing.bin")] {
            do {
                _ = try UpdateDigest.sha256(of: unreadable)
                Issue.record("expected read error for \(unreadable.lastPathComponent)")
            } catch let error as UpdateTransferError {
                Issue.record("expected read error, got transfer error \(error)")
            } catch {
                // Any read error is right; never an empty-buffer digest.
            }
        }
    }
    #endif
}
