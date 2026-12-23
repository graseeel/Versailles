import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Testing
@testable import VersaillesRuntime
import VersaillesCore

private final class SilentSender: NSObject, URLAuthenticationChallengeSender {
    func use(_ credential: URLCredential, for challenge: URLAuthenticationChallenge) {}
    func continueWithoutCredential(for challenge: URLAuthenticationChallenge) {}
    func cancel(_ challenge: URLAuthenticationChallenge) {}
    func performDefaultHandling(for challenge: URLAuthenticationChallenge) {}
    func rejectProtectionSpaceAndContinue(with challenge: URLAuthenticationChallenge) {}
}

/// Nothing here opens a connection: the delegate is called directly and the task is never resumed.
@Suite("FailureReportSending")
struct FailureReportSendingTests {
    private let delegate = HTTPFailureReportSender.NoCredentialRedirectDelegate()
    private let url = URL(string: "https://reports.example.com/")!

    private func answer(to space: URLProtectionSpace) async -> (URLSession.AuthChallengeDisposition, hasCredential: Bool) {
        let challenge = URLAuthenticationChallenge(
            protectionSpace: space, proposedCredential: nil, previousFailureCount: 0,
            failureResponse: nil, error: nil, sender: SilentSender())
        let task = URLSession.shared.dataTask(with: url)
        defer { task.cancel() }
        return await withCheckedContinuation { continuation in
            delegate.urlSession(URLSession.shared, task: task, didReceive: challenge) { disposition, credential in
                continuation.resume(returning: (disposition, hasCredential: credential != nil))
            }
        }
    }

    private func server(_ method: String) -> URLProtectionSpace {
        URLProtectionSpace(host: "reports.example.com", port: 443, protocol: "https", realm: nil, authenticationMethod: method)
    }

    @Test func theServerCertificateIsCheckedByTheSystem() async {
        let given = await answer(to: server("NSURLAuthenticationMethodServerTrust"))
        #expect(given.0 == .performDefaultHandling)
        #expect(!given.hasCredential)
        #if !canImport(FoundationNetworking)
        #expect(NSURLAuthenticationMethodServerTrust == "NSURLAuthenticationMethodServerTrust")
        #endif
    }

    @Test(arguments: [
        "NSURLAuthenticationMethodDefault", "NSURLAuthenticationMethodHTTPBasic", "NSURLAuthenticationMethodHTTPDigest",
        "NSURLAuthenticationMethodHTMLForm", "NSURLAuthenticationMethodNTLM", "NSURLAuthenticationMethodNegotiate",
        "NSURLAuthenticationMethodClientCertificate",
    ])
    func everyOtherChallengeOfTheServerIsRefused(method: String) async {
        let given = await answer(to: server(method))
        #expect(given.0 == .cancelAuthenticationChallenge)
        #expect(!given.hasCredential)
    }

    @Test(arguments: [
        "NSURLAuthenticationMethodDefault", "NSURLAuthenticationMethodHTTPBasic", "NSURLAuthenticationMethodHTTPDigest",
        "NSURLAuthenticationMethodNTLM", "NSURLAuthenticationMethodNegotiate",
    ])
    func everyProxyChallengeIsRefused(method: String) async {
        let proxy = URLProtectionSpace(proxyHost: "proxy.example.com", port: 3128, type: "NSURLProtectionSpaceHTTPSProxy",
                                       realm: nil, authenticationMethod: method)
        let given = await answer(to: proxy)
        #expect(given.0 == .cancelAuthenticationChallenge)
        #expect(!given.hasCredential)
    }

    @Test(arguments: [301, 302, 303, 307, 308])
    func noRedirectIsFollowed(status: Int) async throws {
        let response = try #require(HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil))
        let task = URLSession.shared.dataTask(with: url)
        defer { task.cancel() }
        let followed: URLRequest? = await withCheckedContinuation { continuation in
            delegate.urlSession(URLSession.shared, task: task, willPerformHTTPRedirection: response,
                                newRequest: URLRequest(url: url)) { continuation.resume(returning: $0) }
        }
        #expect(followed == nil)
    }

    @Test(arguments: [
        (URLError(.notConnectedToInternet) as any Error, "Sem conexão com a internet.", "No internet connection."),
        (URLError(.cannotFindHost), "Não foi possível alcançar o serviço. Confira a internet.",
         "Could not reach the service. Check your internet connection."),
        (URLError(.serverCertificateUntrusted), "A conexão segura com o serviço falhou.",
         "The secure connection to the service failed."),
        (URLError(.timedOut), "O serviço demorou demais para responder.", "The service took too long to answer."),
        (VersaillesError.timeout, "O serviço demorou demais para responder.", "The service took too long to answer."),
        (VersaillesError.http(status: 429, bodyPreview: ""), "O limite de relatos foi atingido. Tente amanhã.",
         "The report limit was reached. Try again tomorrow."),
        (VersaillesError.http(status: 502, bodyPreview: ""), "O serviço não conseguiu registrar o relato agora.",
         "The service couldn't record the report right now."),
        (VersaillesError.http(status: 413, bodyPreview: ""), "O serviço recusou o relato (erro 413).",
         "The service refused the report (error 413)."),
        (URLError(.cancelled), "Não foi possível enviar.", "Could not send."),
    ])
    func aFailedSendSaysWhatHappenedAndWhatIsLeftToDo(error: any Error, portuguese: String, english: String) {
        #expect(FailureReportStrings.sendFailure(error, preferredLanguages: ["pt-BR"])
            == portuguese + " Você pode copiar ou salvar o relatório.")
        #expect(FailureReportStrings.sendFailure(error, preferredLanguages: ["en-US"])
            == english + " You can copy or save the report.")
    }
}
