import Foundation
import Testing
import VersaillesCore
import VersaillesProviders
import VersaillesRuntime
import WinSDK
@testable import VersaillesWindows

/// What only the Windows side of the sign-in has: its listener, its browser and its vault. The rules of the sign-in are in
/// `ChatGPTSignInTests.swift`, which runs on both systems.
@MainActor
@Suite("Sign in with ChatGPT: what Windows brings", .timeLimit(.minutes(5)))
struct WindowsChatGPTSignInTests {
    private let path = "/auth/callback"

    @Test func theListenerIsBoundToThisComputerAlone() async throws {
        let listener = try LoopbackCallbackListener(path: path)
        _ = try await listener.start()
        #expect(listener.boundAddress == "127.0.0.1")
        // The shared test of the other addresses says nothing on a computer that has none.
        #expect(!nonLoopbackIPv4Addresses().isEmpty)
        await listener.close()
    }

    @Test func noOtherProgramTakesThePortWhileItListens() async throws {
        let listener = try LoopbackCallbackListener(path: path)
        _ = try await listener.start()
        let port = try #require(listener.port)
        #expect(listener.holdsThePortAlone)
        let other = socket(AF_INET, SOCK_STREAM, 0)
        defer { closesocket(other) }
        var reuse: Int32 = 1
        _ = withUnsafeBytes(of: &reuse) {
            setsockopt(other, SOL_SOCKET, SO_REUSEADDR, $0.bindMemory(to: CChar.self).baseAddress, 4)
        }
        var address = sockaddr_in()
        address.sin_family = ADDRESS_FAMILY(AF_INET)
        address.sin_port = htons(port)
        _ = inet_pton(AF_INET, "127.0.0.1", &address.sin_addr)
        let bound = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(other, $0, Int32(MemoryLayout<sockaddr_in>.size)) }
        }
        #expect(bound != 0)
        await listener.close()
    }

    @Test func aPortInUseEndsTheSignInBeforeTheBrowser() async throws {
        let first = try LoopbackCallbackListener(path: path)
        _ = try await first.start()
        let second = try LoopbackCallbackListener(path: path, port: try #require(first.port))
        await #expect(throws: ChatGPTSignInError.callbackUnavailable) { try await second.start() }
        await second.close()
        await first.close()
    }

    @Test func spareConnectionsDoNotKeepTheReturnOut() async throws {
        let listener = try LoopbackCallbackListener(path: path)
        _ = try await listener.start()
        let port = try #require(listener.port)
        // Off the main thread, which this test holds while it waits for the answer.
        let callback = Task.detached { try await listener.callback { _ in true } }
        let idle = (0..<(LoopbackCallbackListener.maximumConnections + 8)).map { _ in
            connectSocket(ipv4: "127.0.0.1", port: port, patience: 5000)
        }
        defer { idle.filter { $0 >= 0 }.forEach(closeSocket) }
        try #require(idle.allSatisfy { $0 >= 0 })
        // The oldest made room.
        #expect(serverEnds(idle[0], after: Data()))
        let browser = connectSocket(ipv4: "127.0.0.1", port: port)
        defer { closeSocket(browser) }
        #expect(answer(browser, to: "GET /auth/callback?state=a+b HTTP/1.1\r\n\r\n").hasPrefix("HTTP/1.1 200 OK"))
        #expect(try await callback.value == [URLQueryItem(name: "state", value: "a b")])
        await listener.close()
    }

    @Test func onlyASecurePageOfTheWebIsOpened() throws {
        let page = try #require(URL(string: "https://auth.openai.com/"))
        #expect(SignInSystem.openBrowser(page) { _ in true })
        #expect(!SignInSystem.openBrowser(page) { _ in false })
        for other in ["file:///C:/Windows/notepad.exe", "http://auth.openai.com/"] {
            #expect(!SignInSystem.openBrowser(try #require(URL(string: other))) { _ in true })
        }
    }

    /// A real session is longer than one credential of Windows. Needs the desktop of a person, as the vault does.
    @Test func aSessionAsLongAsARealOneStaysInTheWindowsVault() async throws {
        let vault = WindowsCredentialStore(service: "dev.versailles.test.\(UUID().uuidString)")
        defer { try? vault.removeAll() }
        let long = String(repeating: "a", count: 5000), gate = ChatGPTSessionGate()
        let openAI = try await FakeOpenAI(access: long)
        let browser = FakeBrowser()
        let flow = ChatGPTSignInFlow(
            session: ChatGPTSession(secretStore: vault, transport: openAI.transport, gate: gate), transport: openAI.transport,
            openBrowser: { url in
                openAI.remember(url)
                return browser.visit(url) { $0 + "&code=c1&client_id=oaiapp_new" }
            })
        #expect(try await flow.signIn() == .connected(email: "ana@example.com"))
        let session = ChatGPTSession(secretStore: vault, transport: openAI.transport, gate: gate)
        #expect(try await session.accessToken() == Secret(long))
        #expect(try await session.signOut())
        #expect(try await vault.secret(for: ChatGPTSecretStoreAdapter.ref(for: .session)) == nil)
    }

    private func answer(_ descriptor: Int, to request: String) -> String {
        let socket = SOCKET(descriptor)
        _ = request.withCString { send(socket, $0, Int32(request.utf8.count), 0) }
        var limit: DWORD = 5000
        _ = withUnsafeBytes(of: &limit) { setsockopt(socket, SOL_SOCKET, SO_RCVTIMEO, $0.bindMemory(to: CChar.self).baseAddress, 4) }
        var all = [UInt8](), buffer = [CChar](repeating: 0, count: 2048)
        while case let count = recv(socket, &buffer, Int32(buffer.count), 0), count > 0 {
            all += buffer.prefix(Int(count)).map { UInt8(bitPattern: $0) }
        }
        return String(decoding: all, as: UTF8.self)
    }
}
