import Foundation
import VersaillesProviders

/// Where the time of one call went, read from the stream itself and from `URLSessionTaskMetrics`.
struct Timing: Codable, Sendable {
    /// Milliseconds from handing the request to the transport.
    var headersMs: Int?
    var messageStartMs: Int?
    var firstThinkingMs: Int?
    var firstTextMs: Int?
    var thinkingTokens: Int?
    var cacheWriteTokens: Int?
    var reusedConnection: Bool?
    /// Opening the connection (DNS, TCP and TLS); nil when it was reused.
    var connectMs: Int?
    var requestBytes: Int?
    /// Handing the request's bytes to the network, the picture included.
    var sendMs: Int?
}

/// A transport of the bench's own: sends the app's bytes, optionally after changing the JSON body, and times the
/// events as they arrive. The generator does not know it is there.
final class ProbeTransport: NSObject, HTTPTransport, URLSessionDataDelegate, @unchecked Sendable {
    typealias Edit = @Sendable (inout [String: Any]) -> Void

    private struct Lane {
        var continuation: AsyncThrowingStream<Data, Error>.Continuation
        var start: ContinuousClock.Instant
        var timing: Timing
        var pending = Data()
    }

    private let lock = NSLock()
    private var lanes: [Int: Lane] = [:]
    private var last: Timing?
    private var edit: Edit?
    private lazy var session = URLSession(configuration: .default, delegate: self, delegateQueue: nil)

    func prepare(edit: Edit?) { lock.withLock { self.edit = edit; last = nil } }

    /// The last call's times, once its connection is done with it: the metrics come after the last byte.
    func timing() async -> Timing? {
        for _ in 0..<200 {
            if let last = lock.withLock({ last }) { return last }
            try? await Task.sleep(for: .milliseconds(5))
        }
        return nil
    }

    func send(_ request: HTTPRequest) async throws -> HTTPResponse {
        let (data, response) = try await session.data(for: urlRequest(request))
        return HTTPResponse(statusCode: (response as? HTTPURLResponse)?.statusCode ?? 0, headers: [:], body: data)
    }

    func warmUp(host: String, port: Int) async {
        var request = URLRequest(url: URL(string: "https://\(host):\(port)")!)
        request.httpMethod = "HEAD"
        _ = try? await session.data(for: request)
    }

    func stream(_ request: HTTPRequest) -> AsyncThrowingStream<Data, Error> {
        let built = urlRequest(request)
        return AsyncThrowingStream { continuation in
            let task = session.dataTask(with: built)
            var timing = Timing()
            timing.requestBytes = built.httpBody?.count
            lock.withLock {
                lanes[task.taskIdentifier] = Lane(continuation: continuation, start: ContinuousClock.now, timing: timing)
            }
            continuation.onTermination = { reason in if case .cancelled = reason { task.cancel() } }
            task.resume()
        }
    }

    private func urlRequest(_ request: HTTPRequest) -> URLRequest {
        var result = URLRequest(url: request.url)
        result.httpMethod = request.method
        result.httpBody = request.body
        for (name, value) in request.headers { result.setValue(value, forHTTPHeaderField: name) }
        if let edit = lock.withLock({ edit }), let body = request.body,
           var json = try? JSONSerialization.jsonObject(with: body) as? [String: Any] {
            edit(&json)
            result.httpBody = try? JSONSerialization.data(withJSONObject: json, options: [.sortedKeys, .withoutEscapingSlashes])
        }
        return result
    }

    static func milliseconds(since start: ContinuousClock.Instant) -> Int {
        let parts = start.duration(to: .now).components
        return Int(parts.seconds * 1_000 + parts.attoseconds / 1_000_000_000_000_000)
    }

    // MARK: URLSessionDataDelegate

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        lock.withLock {
            guard let start = lanes[dataTask.taskIdentifier]?.start else { return }
            lanes[dataTask.taskIdentifier]?.timing.headersMs = Self.milliseconds(since: start)
        }
        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        let status = (dataTask.response as? HTTPURLResponse)?.statusCode ?? 0
        let continuation = lock.withLock { () -> AsyncThrowingStream<Data, Error>.Continuation? in
            guard var lane = lanes[dataTask.taskIdentifier] else { return nil }
            lane.pending.append(data)
            let now = Self.milliseconds(since: lane.start)
            while let end = lane.pending.firstIndex(of: 0x0A) {
                Self.read(lane.pending[lane.pending.startIndex..<end], at: now, into: &lane.timing)
                lane.pending = Data(lane.pending[(end + 1)...])
            }
            lanes[dataTask.taskIdentifier] = lane
            return lane.continuation
        }
        if (200..<300).contains(status) { continuation?.yield(data) } else {
            FileHandle.standardError.write(Data("HTTP \(status): ".utf8) + data.prefix(400) + Data("\n".utf8))
        }
    }

    private static func read(_ line: Data, at now: Int, into timing: inout Timing) {
        guard line.starts(with: Data("data:".utf8)),
              let json = try? JSONSerialization.jsonObject(with: line.dropFirst(5)) as? [String: Any],
              let type = json["type"] as? String else { return }
        switch type {
        case "message_start":
            timing.messageStartMs = now
            let usage = (json["message"] as? [String: Any])?["usage"] as? [String: Any]
            timing.cacheWriteTokens = usage?["cache_creation_input_tokens"] as? Int
        case "content_block_start":
            let block = (json["content_block"] as? [String: Any])?["type"] as? String
            if block == "thinking", timing.firstThinkingMs == nil { timing.firstThinkingMs = now }
        case "content_block_delta":
            let delta = (json["delta"] as? [String: Any])?["type"] as? String
            if delta == "text_delta", timing.firstTextMs == nil { timing.firstTextMs = now }
        case "message_delta":
            let usage = json["usage"] as? [String: Any]
            let details = usage?["output_tokens_details"] as? [String: Any]
            if let tokens = details?["thinking_tokens"] as? Int { timing.thinkingTokens = tokens }
        default: break
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didFinishCollecting metrics: URLSessionTaskMetrics) {
        guard let transaction = metrics.transactionMetrics.last else { return }
        lock.withLock {
            lanes[task.taskIdentifier]?.timing.reusedConnection = transaction.isReusedConnection
            if let from = transaction.requestStartDate, let to = transaction.requestEndDate {
                lanes[task.taskIdentifier]?.timing.sendMs = Int(to.timeIntervalSince(from) * 1_000)
            }
            if !transaction.isReusedConnection, let from = transaction.domainLookupStartDate ?? transaction.connectStartDate,
               let to = transaction.connectEndDate {
                lanes[task.taskIdentifier]?.timing.connectMs = Int(to.timeIntervalSince(from) * 1_000)
            }
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        let status = (task.response as? HTTPURLResponse)?.statusCode ?? 0
        let lane = lock.withLock { () -> Lane? in
            let lane = lanes.removeValue(forKey: task.taskIdentifier)
            if let lane { last = lane.timing }
            return lane
        }
        if let error { lane?.continuation.finish(throwing: error) }
        else if !(200..<300).contains(status) { lane?.continuation.finish(throwing: URLError(.badServerResponse)) }
        else { lane?.continuation.finish() }
    }
}

/// One way of asking, tried beside the app's own in the same run (`--variants app,off,...`).
struct Variant: Sendable {
    var name: String
    /// Long edge of the drawn picture; nil sends none.
    var imageWidth: Int? = 768
    /// The request as it was before some of them went without thinking.
    var thinksAlways = false
    var edit: ProbeTransport.Edit?

    private struct Recipe: Decodable, Sendable {
        var thinking: String?
        var effort: String?
        var image: Int?
        var replace: [[String]]?
        /// Whether a text of `replace` that is not in the prompt is left alone.
        var optional: Bool?
        /// The same, in the person's message: the screen, the history and the line after them.
        var replaceUser: [[String]]?
        /// Always thinking, with the picture.
        var before: Bool?
    }

    static func named(_ name: String) -> Variant? {
        if name.hasSuffix(".json") {
            // A file: {"thinking": "disabled", "effort": "low", "image": 512, "replace": [["old", "new"], ...]}.
            guard let data = FileManager.default.contents(atPath: name),
                  let recipe = try? JSONDecoder().decode(Recipe.self, from: data) else { return nil }
            return Variant(name: name, imageWidth: recipe.image == 0 ? nil : recipe.image ?? 768,
                           thinksAlways: recipe.before == true, edit: { body in
                if let pairs = recipe.replaceUser {
                    editUser(&body) { blocks in
                        for index in blocks.indices {
                            guard var text = blocks[index]["text"] as? String else { continue }
                            for pair in pairs { text = text.replacingOccurrences(of: pair[0], with: pair[1]) }
                            blocks[index]["text"] = text
                        }
                    }
                }
                if let thinking = recipe.thinking { body["thinking"] = ["type": thinking] }
                if let effort = recipe.effort { body["output_config"] = ["effort": effort] }
                guard var system = body["system"] as? [[String: Any]], !system.isEmpty,
                      var text = system[0]["text"] as? String else { return }
                for pair in recipe.replace ?? [] {
                    precondition(recipe.optional == true || text.contains(pair[0]), "not in the system prompt: \(pair[0])")
                    text = text.replacingOccurrences(of: pair[0], with: pair[1])
                }
                system[0]["text"] = text
                body["system"] = system
            })
        }
        if name.hasPrefix("system:") {
            // system:FILE adds the file's text to the end of the system prompt.
            guard let text = try? String(contentsOfFile: String(name.dropFirst(7)), encoding: .utf8) else { return nil }
            return Variant(name: name, edit: { addToSystem(text, &$0) })
        }
        if name.hasPrefix("tail:") {
            guard let text = try? String(contentsOfFile: String(name.dropFirst(5)), encoding: .utf8) else { return nil }
            return Variant(name: name, edit: { body in
                editUser(&body) { $0.append(["type": "text", "text": text.trimmingCharacters(in: .whitespacesAndNewlines)]) }
            })
        }
        switch name {
        case "app": return Variant(name: name)
        case "before": return Variant(name: name, thinksAlways: true)
        case "off": return Variant(name: name, edit: { $0["thinking"] = ["type": "disabled"] })
        case "noimage": return Variant(name: name, imageWidth: nil)
        case "image512": return Variant(name: name, imageWidth: 512)
        case "imagefirst":
            return Variant(name: name, edit: { body in
                editUser(&body) { blocks in
                    let images = blocks.filter { $0["type"] as? String == "image" }
                    blocks = images + blocks.filter { $0["type"] as? String != "image" }
                }
            })
        case "cacheall":
            // The upper bound of any cache change: everything but the answer is a cached prefix.
            return Variant(name: name, edit: { body in
                editUser(&body) { $0[$0.count - 1]["cache_control"] = ["type": "ephemeral"] }
            })
        case "nocache":
            return Variant(name: name, edit: { body in
                guard var system = body["system"] as? [[String: Any]], !system.isEmpty else { return }
                system[0]["cache_control"] = nil
                body["system"] = system
            })
        default: return nil
        }
    }

    private static func addToSystem(_ text: String, _ body: inout [String: Any]) {
        guard var system = body["system"] as? [[String: Any]], !system.isEmpty else { return }
        system[0]["text"] = (system[0]["text"] as? String ?? "") + "\n" + text.trimmingCharacters(in: .newlines)
        body["system"] = system
    }

    private static func editUser(_ body: inout [String: Any], _ change: (inout [[String: Any]]) -> Void) {
        guard var messages = body["messages"] as? [[String: Any]], let index = messages.indices.last,
              var blocks = messages[index]["content"] as? [[String: Any]] else { return }
        change(&blocks)
        messages[index]["content"] = blocks
        body["messages"] = messages
    }
}
