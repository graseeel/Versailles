import Foundation

enum GlideResponseValidation {
    static func decode(data: Data?, status: Int, latencyMs: Double, transportError: String,
                       requestedModel: String, questions: [DecisionQuestion], retryAfter: Double?,
                       inputTokenKeys: [String], outputTokenKeys: [String]) -> BenchResult {
        var result = BenchResult(latencyMs: latencyMs, httpStatus: status, model: requestedModel,
                                 retryAfter: retryAfter, requestedModel: requestedModel)
        if status != 0 && !(200..<300).contains(status) {
            result.error = "http_error"
            result.failureKind = "api"
            return result
        }
        guard transportError.isEmpty else {
            result.error = transportError
            result.failureKind = transportError.hasPrefix("transport_") ? "transport" : "local"
            return result
        }
        guard let data, (200..<300).contains(status) else {
            result.error = status == 0 ? "http_no_response" : "http_error"
            result.failureKind = "api"
            return result
        }
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return responseFailure(result, "invalid_json")
        }
        if let returnedModel = root["model"] as? String, !returnedModel.isEmpty {
            result.model = returnedModel
        }
        guard let usage = root["usage"] as? [String: Any],
              let input = tokenValue(usage, keys: inputTokenKeys),
              let output = tokenValue(usage, keys: outputTokenKeys) else {
            return responseFailure(result, "missing_or_invalid_usage")
        }
        result.inputTokens = input
        result.outputTokens = output
        result.usageValid = true
        guard let answers = root["answers"] as? [String: Any] else {
            return responseFailure(result, "missing_answers")
        }
        for question in questions {
            guard let object = answers[question.key] as? [String: Any] else {
                return responseFailure(result, "missing_required_answer_\(question.key)")
            }
            switch question.type {
            case "noul":
                guard let value = finiteNumber(object["noul"]), (0...1).contains(value) else {
                    return responseFailure(result, "invalid_noul_\(question.key)")
                }
                result.nouls[question.key] = value
            case "choice":
                guard let choice = object["choice"] as? String, !choice.isEmpty,
                      let confidence = finiteNumber(object["confidence"]), (0...1).contains(confidence),
                      let criteria = question.criteria, criteria.keys.contains(choice) else {
                    return responseFailure(result, "invalid_choice_\(question.key)")
                }
                result.choices[question.key] = (choice, confidence)
            case "box":
                let coordinates = (object["box"] as? [String: Any]) ?? object
                guard let left = finiteNumber(coordinates["left"]), let top = finiteNumber(coordinates["top"]),
                      let right = finiteNumber(coordinates["right"]), let bottom = finiteNumber(coordinates["bottom"]),
                      let confidence = finiteNumber(object["confidence"]), (0...1).contains(confidence) else {
                    return responseFailure(result, "invalid_box_\(question.key)")
                }
                result.box = (left, top, right, bottom, confidence)
            default:
                return responseFailure(result, "unsupported_question_\(question.key)")
            }
        }
        result.ok = true
        return result
    }

    private static func tokenValue(_ usage: [String: Any], keys: [String]) -> Int? {
        for key in keys {
            guard let number = finiteNumber(usage[key]), number >= 0, number.rounded() == number,
                  number <= Double(Int.max) else { continue }
            return Int(number)
        }
        return nil
    }

    private static func finiteNumber(_ value: Any?) -> Double? {
        guard let number = value as? NSNumber,
              CFGetTypeID(number) != CFBooleanGetTypeID() else { return nil }
        let double = number.doubleValue
        return double.isFinite ? double : nil
    }

    private static func responseFailure(_ result: BenchResult, _ error: String) -> BenchResult {
        var failure = result
        failure.ok = false
        failure.error = error
        failure.failureKind = "response"
        failure.nouls = [:]
        failure.choices = [:]
        failure.box = nil
        return failure
    }
}
