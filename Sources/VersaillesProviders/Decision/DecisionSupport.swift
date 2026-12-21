import Foundation
import VersaillesCore

/// Shared mapping between the portable decision contracts and wire payloads.
///
/// Wire facts measured live (review of 1b):
/// - `score` requires `criteria` as a **flat list of level strings**
///   (2–255 levels), never a plain string and never nested under a `score`
///   key — a string criteria is rejected 422/400 by both APIs.
/// - `choice` requires `criteria` as a key→label map; `allowNone` adds the
///   sentinel option `none`, so a user option keyed `none` is rejected
///   pre-flight instead of being silently overwritten.
/// - Answers: `noul`/`score` are numbers in [0,1]; `choice` is a key plus an
///   optional `confidence`; `box` (Jev only) is `{left,top,right,bottom}` in
///   [0,1] with an optional confidence. Anything outside that domain is a
///   `decoding` error, never clamped or fabricated.
/// - Error previews scrub the literal configured key (and its base64 form)
///   before pattern redaction — the same fix the generator providers got.
enum DecisionSupport {
    // MARK: - Pre-flight

    /// Validates the shared request shape before any network call.
    /// `model` must already be trimmed by the caller.
    static func validatePreflight(
        request: DecisionRequest,
        model: String,
        maxQuestions: Int,
        providerName: String
    ) throws {
        guard !request.questions.isEmpty else {
            throw VersaillesError.invalidInput("\(providerName) request has no questions")
        }
        guard request.questions.count <= maxQuestions else {
            throw VersaillesError.invalidInput(
                "\(providerName) request has \(request.questions.count) questions; limit is \(maxQuestions)"
            )
        }
        guard model == model.trimmingCharacters(in: .whitespacesAndNewlines), !model.isEmpty else {
            throw VersaillesError.invalidInput("\(providerName) model must be non-empty without surrounding whitespace")
        }
        var seenKeys = Set<String>()
        for evidence in request.evidence {
            guard seenKeys.insert(evidence.key).inserted else {
                throw VersaillesError.invalidInput("\(providerName) evidence key `\(evidence.key)` is duplicated")
            }
            guard !evidence.key.isEmpty else {
                throw VersaillesError.invalidInput("\(providerName) evidence key cannot be empty")
            }
        }
        for (key, question) in request.questions {
            guard !key.isEmpty else {
                throw VersaillesError.invalidInput("\(providerName) question key cannot be empty")
            }
            switch question.kind {
            case .score:
                _ = try scoreLevels(criteria: question.criteria, questionKey: key, providerName: providerName)
            case let .choice(options, allowNone):
                guard !options.isEmpty else {
                    throw VersaillesError.invalidInput("\(providerName) choice question `\(key)` has no options")
                }
                // C-R2: reject empty or duplicate option keys pre-flight so
                // criteria never collapse silently in the wire dictionary.
                var seenOptionKeys = Set<String>()
                for option in options {
                    guard !option.key.isEmpty else {
                        throw VersaillesError.invalidInput(
                            "\(providerName) choice question `\(key)` has an empty option key"
                        )
                    }
                    guard seenOptionKeys.insert(option.key).inserted else {
                        throw VersaillesError.invalidInput(
                            "\(providerName) choice question `\(key)` has duplicate option key `\(option.key)`"
                        )
                    }
                }
                if allowNone, seenOptionKeys.contains("none") {
                    throw VersaillesError.invalidInput(
                        "\(providerName) choice question `\(key)` uses option key `none` with allowNone; `none` is the sentinel"
                    )
                }
            case .noul, .box:
                break
            }
        }
    }

    /// Splits the contract's flat `criteria` string into score levels.
    ///
    /// The contract carries one `String?`; the wire needs a list of 2–255
    /// level names. Convention: one level per
    /// line, with `;` also accepted as separator. Fewer than 2 levels (or
    /// more than 255) fails pre-flight with `invalidInput` — the server
    /// would reject it anyway.
    static func scoreLevels(criteria: String?, questionKey: String, providerName: String) throws -> [String] {
        guard let criteria else {
            throw VersaillesError.invalidInput(
                "\(providerName) score question `\(questionKey)` requires criteria with at least 2 levels (one per line or separated by `;`)"
            )
        }
        var levels: [String] = []
        for chunk in criteria.components(separatedBy: "\n") {
            for part in chunk.components(separatedBy: ";") {
                let level = part.trimmingCharacters(in: .whitespacesAndNewlines)
                if !level.isEmpty { levels.append(level) }
            }
        }
        guard levels.count >= 2 else {
            throw VersaillesError.invalidInput(
                "\(providerName) score question `\(questionKey)` criteria must list at least 2 levels, got \(levels.count)"
            )
        }
        guard levels.count <= 255 else {
            throw VersaillesError.invalidInput(
                "\(providerName) score question `\(questionKey)` criteria has \(levels.count) levels; maximum is 255"
            )
        }
        return levels
    }

    // MARK: - Question encoding

    /// Encodes all questions of one request into the wire dictionary.
    static func encodeQuestions(_ questions: [String: DecisionQuestion], providerName: String = "provider") throws -> [String: Any] {
        var wire: [String: Any] = [:]
        for (key, question) in questions.sorted(by: { $0.key < $1.key }) {
            wire[key] = try encodeQuestion(question, questionKey: key, providerName: providerName)
        }
        return wire
    }

    static func encodeQuestion(_ question: DecisionQuestion, questionKey: String = "", providerName: String = "provider") throws -> [String: Any] {
        var payload: [String: Any] = ["type": typeName(for: question.kind), "instructions": question.instructions]
        switch question.kind {
        case .noul:
            // Wire fact (live, 422 `model_attributes_type` at questions.<key>.noul.criteria):
            // the server wants an OBJECT in `criteria` for `noul`, never a string, and the
            // contract only carries free text. A `noul` question needs no criteria field
            // (minimal body verified live: 200), so the text is folded into `instructions`
            // and `criteria` is omitted. Same encoder for Jev and Gemini Decision.
            if let criteria = question.criteria?.trimmingCharacters(in: .whitespacesAndNewlines), !criteria.isEmpty {
                payload["instructions"] = question.instructions + "\n\nCriteria: " + criteria
            }
        case .score:
            // Wire fact: flat list of level strings at the top of the question.
            payload["criteria"] = try scoreLevels(criteria: question.criteria, questionKey: questionKey, providerName: providerName)
        case let .choice(options, allowNone):
            var criteria: [String: String] = [:]
            for option in options {
                criteria[option.key] = option.label
            }
            if allowNone {
                criteria["none"] = "None of the options matches"
            }
            payload["criteria"] = criteria
        case .box:
            if let criteria = question.criteria, !criteria.isEmpty {
                payload["criteria"] = criteria
            }
        }
        return payload
    }

    static func typeName(for kind: DecisionQuestion.Kind) -> String {
        switch kind {
        case .noul: return "noul"
        case .choice: return "choice"
        case .score: return "score"
        case .box: return "box"
        }
    }

    // MARK: - Answer decoding (validated, never clamped)

    /// Decodes one answer object for the expected question kind.
    ///
    /// - `noul`/`score`: number in [0,1]; Bool is rejected (NSNumber bridging
    ///   would turn `true` into 1.0).
    /// - `choice`: key must be one of the declared options, or the `none`
    ///   sentinel when `allowNone` is set; a missing key or a `none` answer
    ///   with `allowNone == false` is a decoding error. Server-provided
    ///   `scores` are kept as-is (keys validated against the option set);
    ///   when the server sends only `confidence`, scores are derived as a
    ///   documented convention (chosen = confidence, others = 0).
    /// - `box`: coordinates in [0,1] and not inverted; out-of-range or
    ///   inverted boxes are decoding errors, never clamped to zero size.
    static func decodeAnswer(
        object: [String: Any],
        kind: DecisionQuestion.Kind,
        providerName: String
    ) throws -> DecisionAnswer {
        switch kind {
        case .noul:
            guard let value = validatedProbability(object["noul"]) else {
                throw VersaillesError.decoding("\(providerName) answer is missing a valid `noul` probability in [0,1]")
            }
            return .noul(value)
        case .score:
            guard let value = validatedProbability(object["score"]) else {
                throw VersaillesError.decoding("\(providerName) answer is missing a valid `score` in [0,1]")
            }
            return .score(value)
        case let .choice(options, allowNone):
            return try decodeChoice(object: object, options: options, allowNone: allowNone, providerName: providerName)
        case .box:
            return try decodeBox(object: object, providerName: providerName)
        }
    }

    private static func decodeChoice(
        object: [String: Any],
        options: [ChoiceOption],
        allowNone: Bool,
        providerName: String
    ) throws -> DecisionAnswer {
        guard let rawChoice = object["choice"] as? String, !rawChoice.isEmpty else {
            throw VersaillesError.decoding("\(providerName) choice answer is missing its `choice` key")
        }
        let optionKeys = Set(options.map(\.key))
        // C-R1: when allowNone is false and the caller declared a literal
        // "none" option, treat "none" as that option instead of the sentinel.
        let isNoneSentinel: Bool
        if rawChoice == "none" {
            if optionKeys.contains("none"), !allowNone {
                isNoneSentinel = false
            } else if allowNone {
                isNoneSentinel = true
            } else {
                throw VersaillesError.decoding("\(providerName) choice answer `none` is not allowed for this question")
            }
        } else {
            guard optionKeys.contains(rawChoice) else {
                throw VersaillesError.decoding("\(providerName) choice answer `\(rawChoice)` is not one of the declared options")
            }
            isNoneSentinel = false
        }

        var scores: [String: Double] = [:]
        if let rawScores = object["scores"] as? [String: Any] {
            for (key, value) in rawScores {
                guard let number = validatedProbability(value) else {
                    throw VersaillesError.decoding("\(providerName) choice score for `\(key)` is not a valid probability in [0,1]")
                }
                guard key == "none" ? (allowNone || optionKeys.contains("none")) : optionKeys.contains(key) else {
                    throw VersaillesError.decoding("\(providerName) choice score key `\(key)` is not a declared option")
                }
                scores[key] = number
            }
        }
        if scores.isEmpty, let confidence = validatedProbability(object["confidence"]) {
            for option in options {
                scores[option.key] = option.key == rawChoice ? confidence : 0.0
            }
            if isNoneSentinel {
                scores["none"] = confidence
            }
        }
        return .choice(key: isNoneSentinel ? nil : rawChoice, scores: scores)
    }

    private static func decodeBox(object: [String: Any], providerName: String) throws -> DecisionAnswer {
        let coords = (object["box"] as? [String: Any]) ?? object
        guard let left = validatedProbability(coords["left"]),
              let top = validatedProbability(coords["top"]),
              let right = validatedProbability(coords["right"]),
              let bottom = validatedProbability(coords["bottom"]) else {
            throw VersaillesError.decoding("\(providerName) box answer coordinates must be numbers in [0,1]")
        }
        guard right >= left, bottom >= top else {
            throw VersaillesError.decoding("\(providerName) box answer is inverted (right < left or bottom < top)")
        }
        // C-R4: reject present-but-invalid box confidence instead of silently
        // coercing it to nil.
        let confidence: Double?
        if let rawConfidence = object["confidence"], !(rawConfidence is NSNull) {
            guard let valid = validatedProbability(rawConfidence) else {
                throw VersaillesError.decoding("\(providerName) box answer `confidence` must be a number in [0,1]")
            }
            confidence = valid
        } else {
            confidence = nil
        }
        let rect = Rect(x: left, y: top, width: right - left, height: bottom - top)
        return .box(rect, confidence: confidence)
    }

    /// Decodes the `answers` dictionary against the requested questions.
    static func decodeAnswers(
        root: [String: Any],
        questions: [String: DecisionQuestion],
        providerName: String
    ) throws -> [String: DecisionAnswer] {
        guard let rawAnswers = root["answers"] as? [String: Any] else {
            throw VersaillesError.decoding("\(providerName) response is missing an `answers` object")
        }
        var answers: [String: DecisionAnswer] = [:]
        for (key, question) in questions {
            guard let object = rawAnswers[key] as? [String: Any] else {
                throw VersaillesError.decoding("\(providerName) response is missing an answer for question `\(key)`")
            }
            answers[key] = try decodeAnswer(object: object, kind: question.kind, providerName: providerName)
        }
        return answers
    }

    // MARK: - Numeric extraction (no Bool bridging)

    static func intValue(_ value: Any?) -> Int? {
        if isBoolNumber(value) { return nil }
        if let number = value as? NSNumber { return number.intValue }
        if let int = value as? Int { return int }
        if let string = value as? String { return Int(string) }
        return nil
    }

    static func doubleValue(_ value: Any?) -> Double? {
        if isBoolNumber(value) { return nil }
        if let number = value as? NSNumber { return number.doubleValue }
        if let double = value as? Double { return double }
        if let int = value as? Int { return Double(int) }
        if let string = value as? String { return Double(string) }
        return nil
    }

    /// JSON `true`/`false` arrive as NSNumber (objCType "c") and would
    /// otherwise bridge to 1.0/0.0 in `doubleValue`.
    private static func isBoolNumber(_ value: Any?) -> Bool {
        guard let number = value as? NSNumber else { return false }
        return String(cString: number.objCType) == "c"
    }

    /// A probability/coordinate: finite number in [0,1], Bool rejected.
    static func validatedProbability(_ value: Any?) -> Double? {
        guard let number = doubleValue(value), number.isFinite, number >= 0, number <= 1 else { return nil }
        return number
    }

    // MARK: - JSON helpers

    /// Encodes a JSON object without escaping slashes (matches the bench wire).
    static func encodeJSON(_ payload: [String: Any]) throws -> Data {
        do {
            // Sorted keys: the same request is the same bytes on every call (Swift dictionaries have no stable
            // order), and the fixed `questions` come before the changing `state` in the body.
            return try JSONSerialization.data(withJSONObject: payload, options: [.withoutEscapingSlashes, .sortedKeys])
        } catch {
            throw VersaillesError.invalidInput("decision payload is not valid JSON: \(Redactor.redact(error.localizedDescription))")
        }
    }

    static func parseJSONObject(_ data: Data, providerName: String) throws -> [String: Any] {
        guard let json = try? JSONSerialization.jsonObject(with: data),
              let object = json as? [String: Any] else {
            throw VersaillesError.decoding("\(providerName) response is not a JSON object")
        }
        return object
    }

    // MARK: - Error previews (literal key scrubbed first)

    /// Builds an HTTP error whose preview never contains the literal
    /// configured key (nor its base64 form): the key is replaced before
    /// pattern redaction, mirroring `GeneratorSupport.preview`.
    static func httpError(status: Int, body: Data, apiKey: Secret? = nil) -> VersaillesError {
        let text = String(data: body, encoding: .utf8) ?? ""
        return .http(status: status, bodyPreview: preview(text, apiKey: apiKey))
    }

    static func preview(_ text: String, limit: Int = 300, apiKey: Secret? = nil) -> String {
        var scrubbed = text
        if let revealed = apiKey?.reveal(), !revealed.isEmpty {
            scrubbed = scrubbed.replacingOccurrences(of: revealed, with: "<redacted>")
            let base64 = Data(revealed.utf8).base64EncodedString()
            if !base64.isEmpty {
                scrubbed = scrubbed.replacingOccurrences(of: base64, with: "<redacted>")
            }
        }
        let redacted = Redactor.redact(scrubbed)
        return String(redacted.prefix(max(0, limit)))
    }

    /// Scrubs a transport error message the same way `httpError` scrubs bodies.
    static func networkError(_ message: String, apiKey: Secret? = nil) -> VersaillesError {
        .network(preview(message, apiKey: apiKey))
    }
}
