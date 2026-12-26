import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import VersaillesCore
import VersaillesProviders

/// Confirmation returned by the relay after it accepts a report.
public struct FailureReportReceipt: Hashable, Codable, Sendable {
    public let reference: String
    public let issueURL: URL?

    public init(reference: String, issueURL: URL? = nil) {
        self.reference = reference
        self.issueURL = issueURL
    }

    private enum CodingKeys: String, CodingKey {
        case reference, issueURL
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let reference = try container.decode(String.self, forKey: .reference)
        guard !reference.isEmpty, reference.utf8.count <= 200,
              reference.unicodeScalars.allSatisfy({
                  CharacterSet.alphanumerics.contains($0) || $0 == "." || $0 == "-" || $0 == "_"
              })
        else {
            throw DecodingError.dataCorruptedError(
                forKey: .reference,
                in: container,
                debugDescription: "Invalid failure report reference"
            )
        }
        let issueURL = try container.decodeIfPresent(URL.self, forKey: .issueURL)
        guard issueURL == nil || issueURL?.scheme?.lowercased() == "https" else {
            throw DecodingError.dataCorruptedError(
                forKey: .issueURL,
                in: container,
                debugDescription: "Failure report issue URL must be HTTPS"
            )
        }
        self.init(reference: reference, issueURL: issueURL)
    }
}

/// Sends the exact bytes shown in the review. Implementations must not add credentials.
public protocol FailureReportSending: Sendable {
    func send(_ preparedReport: PreparedFailureReport) async throws -> FailureReportReceipt
}

/// Immutable send body whose preview and HTTP payload are the same byte sequence.
public struct PreparedFailureReport: Hashable, Sendable {
    public let package: FailureReportPackage
    public let body: Data

    public init(package: FailureReportPackage, maximumBytes: Int = HTTPFailureReportSender.defaultMaximumPackageBytes) throws {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let canonicalPackage = try package.encoded()
        let validatedPackage = try decoder.decode(FailureReportPackage.self, from: canonicalPackage)
        let validatedBody = try validatedPackage.encoded()
        guard validatedBody == canonicalPackage else {
            throw VersaillesError.invalidInput("Failure report did not survive canonical validation")
        }
        guard validatedBody.count <= maximumBytes else {
            throw VersaillesError.invalidInput("Failure report exceeds the configured size limit")
        }
        self.package = validatedPackage
        self.body = validatedBody
    }

    public func preview() -> String {
        String(decoding: body, as: UTF8.self)
    }
}

/// HTTP JSON sender for the intermediate relay; the app contains no GitHub token.
public struct HTTPFailureReportSender: FailureReportSending {
    public static let defaultMaximumPackageBytes = 256 * 1_024

    public let endpoint: URL
    public let maximumPackageBytes: Int
    public let timeout: Duration
    private let transport: (any HTTPTransport)?

    /// Injectable transport for deterministic tests. Production should use the credential-isolated init.
    public init(
        endpoint: URL,
        transport: any HTTPTransport,
        maximumPackageBytes: Int = defaultMaximumPackageBytes,
        timeout: Duration = .seconds(15)
    ) throws {
        guard Self.isAllowedEndpoint(endpoint) else {
            throw VersaillesError.invalidInput(
                "Failure report endpoint must be HTTPS without credentials, query or fragment; loopback HTTP is for tests"
            )
        }
        self.endpoint = endpoint
        self.transport = transport
        self.maximumPackageBytes = max(1, maximumPackageBytes)
        self.timeout = timeout
    }

    /// Creates a sender whose connection cannot reuse cookies, cache or credential storage.
    public init(
        endpoint: URL,
        maximumPackageBytes: Int = defaultMaximumPackageBytes,
        timeout: Duration = .seconds(15)
    ) throws {
        guard Self.isAllowedEndpoint(endpoint) else {
            throw VersaillesError.invalidInput("Invalid failure report endpoint")
        }
        self.endpoint = endpoint
        self.maximumPackageBytes = max(1, maximumPackageBytes)
        self.timeout = timeout
        self.transport = nil
    }

    public func send(_ preparedReport: PreparedFailureReport) async throws -> FailureReportReceipt {
        let body = preparedReport.body
        guard body.count <= maximumPackageBytes else {
            throw VersaillesError.invalidInput("Failure report exceeds the configured size limit")
        }

        // Deliberately no Authorization, API-key, cookie or device identifier header.
        let request = HTTPRequest(
            url: endpoint,
            method: "POST",
            headers: [
                "Accept": "application/json",
                "Content-Type": "application/json",
            ],
            body: body,
            timeout: timeout
        )
        let response: HTTPResponse
        if let transport {
            response = try await transport.send(request)
        } else {
            response = try await Self.sendWithoutAmbientCredentials(request)
        }
        guard (200..<300).contains(response.statusCode) else {
            let responseText = String(decoding: response.body.prefix(1_024), as: UTF8.self)
            let preview = String(FailureReportRedaction.message(responseText).prefix(300))
            throw VersaillesError.http(status: response.statusCode, bodyPreview: preview)
        }
        guard !response.body.isEmpty else {
            throw VersaillesError.decoding("Failure report relay returned an empty receipt")
        }
        guard !Self.isAuthenticationChallenge(response) && !Self.isRedirect(response) else {
            throw VersaillesError.network("Failure report relay requested authentication or redirection; refused")
        }
        guard response.body.count <= 4_096 else {
            throw VersaillesError.decoding("Failure report relay receipt is too large")
        }
        do {
            return try JSONDecoder().decode(FailureReportReceipt.self, from: response.body)
        } catch {
            throw VersaillesError.decoding("Failure report relay returned an invalid receipt")
        }
    }

    private static func isAllowedEndpoint(_ url: URL) -> Bool {
        guard url.user == nil, url.password == nil,
              url.query == nil, url.fragment == nil,
              let host = url.host, !host.isEmpty
        else { return false }
        switch url.scheme?.lowercased() {
        case "https": return true
        case "http": return host == "localhost" || host == "127.0.0.1" || host == "::1"
        default: return false
        }
    }

    private static func isAuthenticationChallenge(_ response: HTTPResponse) -> Bool {
        response.statusCode == 401 || response.statusCode == 407 || response.headers.keys.contains {
            $0.lowercased() == "www-authenticate" || $0.lowercased() == "proxy-authenticate"
        }
    }

    private static func isRedirect(_ response: HTTPResponse) -> Bool {
        [301, 302, 303, 307, 308].contains(response.statusCode)
    }

    /// Refuses authentication challenges and every redirect before a second request can occur. The check of the
    /// server certificate, which every HTTPS connection goes through, is left to the system.
    final class NoCredentialRedirectDelegate: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
        /// `NSURLAuthenticationMethodServerTrust`, spelled out: Foundation on Linux marks the constant unavailable.
        private static let serverTrust = "NSURLAuthenticationMethodServerTrust"

        // Without a method for the session, the system brings the server certificate here too.
        func urlSession(
            _ session: URLSession,
            task: URLSessionTask,
            didReceive challenge: URLAuthenticationChallenge,
            completionHandler: @escaping @Sendable (URLSession.AuthChallengeDisposition, URLCredential?) -> Void
        ) {
            // Default handling validates the certificate as always; an invalid one still fails the connection.
            let checksServer = challenge.protectionSpace.authenticationMethod == Self.serverTrust
            completionHandler(checksServer ? .performDefaultHandling : .cancelAuthenticationChallenge, nil)
        }

        func urlSession(
            _ session: URLSession,
            task: URLSessionTask,
            willPerformHTTPRedirection response: HTTPURLResponse,
            newRequest request: URLRequest,
            completionHandler: @escaping @Sendable (URLRequest?) -> Void
        ) {
            completionHandler(nil)
        }
    }

    private static func sendWithoutAmbientCredentials(_ request: HTTPRequest) async throws -> HTTPResponse {
        #if os(Windows)
        return try await WindowsHTTPSession().send(request, redirects: .refuse)
        #else
        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCache = nil
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        let session = URLSession(configuration: configuration, delegate: NoCredentialRedirectDelegate(), delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }

        var urlRequest = URLRequest(url: request.url)
        urlRequest.httpMethod = request.method
        urlRequest.httpBody = request.body
        urlRequest.cachePolicy = .reloadIgnoringLocalCacheData
        if let timeout = request.timeout {
            urlRequest.timeoutInterval = Double(timeout.components.seconds)
                + Double(timeout.components.attoseconds) / 1_000_000_000_000_000_000
        }
        // Only the two explicit, non-sensitive headers from the report request.
        urlRequest.setValue("application/json", forHTTPHeaderField: "Accept")
        urlRequest.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let (data, response) = try await session.data(for: urlRequest)
        guard let httpResponse = response as? HTTPURLResponse else {
            throw VersaillesError.network("Response was not HTTP")
        }
        var headers: [String: String] = [:]
        for (key, value) in httpResponse.allHeaderFields {
            headers[String(describing: key)] = String(describing: value)
        }
        return HTTPResponse(statusCode: httpResponse.statusCode, headers: headers, body: data)
        #endif
    }
}
