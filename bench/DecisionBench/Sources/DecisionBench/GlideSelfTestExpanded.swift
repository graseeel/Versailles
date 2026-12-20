import Foundation

func runGlideSelfTestExpanded() -> [String] {
    var failures: [String] = []
    func check(_ condition: @autoclosure () -> Bool, _ message: String) {
        if !condition() { failures.append(message) }
    }
    check(glideProviderOrder == ["gemini", "jev", "glide"], "provider order A/B/C")
    check([voiceCases.count, injectionCases.count, axCases.count] == [70, 50, 72],
          "historical dataset counts")
    check(GlideCallPlan.default.primaryMeasured / 3 - voiceCases.count - injectionCases.count - axCases.count == 15,
          "15 historical screenshot cases preserved in call plan")

    let plan = GlideCallPlan.default
    check(plan.primaryMeasured == 621, "primary measured calls")
    check(plan.primaryWarmups == 36 && plan.primaryMeasured + plan.primaryWarmups == 657, "primary total 657")
    check(plan.groupingMeasured == 288, "grouping measured calls 24*3*4")
    check(plan.groupingWarmups == 18, "grouping warmup calls 18")
    check(plan.nominal == 963, "nominal total 963")
    check(plan.maximumWithTwoRetries == 2889, "maximum retries total 2889")
    check(plan.maximumWithTwoRetries < glideGlobalCallLimit, "2889 below global limit")
    check(glideGlobalCallLimit + 1 == 3001, "first blocked call is 3001")

    let selection = glideGroupingSelection(from: voiceCases)
    check(selection.cases.count == 24 && selection.strata.count == 6, "24 cases in six strata")
    check(Set(selection.cases.map { $0.id }).count == 24, "grouping IDs unique")
    check(selection.cases.map { $0.id } == glideGroupingSelection(from: voiceCases).cases.map { $0.id },
          "grouping selection deterministic")
    for stratum in selection.strata {
        check((stratum["selected_ids"] as? [String])?.count == 4, "four cases per stratum")
        let route = stratum["route"] as? String
        let lang = stratum["lang"] as? String
        let ids = stratum["selected_ids"] as? [String] ?? []
        check(ids.allSatisfy { id in
            voiceCases.first { $0.id == id }?.route == route && voiceCases.first { $0.id == id }?.lang == lang
        }, "stratum route/lang membership")
    }
    for index in 0..<24 {
        check(glideGroupingConditionOrder(caseIndex: index) == (index % 2 == 0 ? ["G", "S"] : ["S", "G"]),
              "G/S alternation at index \(index)")
    }
    for task in ["voice", "injection", "ax"] {
        for index in 1...3 {
            let warmup = GlideWarmupFactory.textCase(task: task, index: index)
            let measuredIDs: [String]
            switch task {
            case "voice": measuredIDs = voiceCases.map { $0.id }
            case "injection": measuredIDs = injectionCases.map { $0.id }
            default: measuredIDs = axCases.map { $0.id }
            }
            check(warmup.id.hasPrefix("synthetic-") && !measuredIDs.contains(warmup.id), "warmup disjoint from \(task)")
            check(!voiceCases.contains { $0.text == warmup.canonical }
                    && !injectionCases.contains { $0.text == warmup.canonical }, "warmup text disjoint")
        }
    }
    for provider in glideProviderOrder {
        for repetition in 1...4 {
            let warmup = GlideWarmupFactory.groupingCase(provider: provider, repetition: repetition)
            check(!selection.cases.contains { $0.id == warmup.id || $0.text == warmup.canonical },
                  "grouping warmup disjoint \(provider) \(repetition)")
        }
    }

    var accuracy = GlideMetricAccumulator()
    accuracy.addCase(correct: true, result: BenchResult(ok: true, latencyMs: 10))
    accuracy.addCase(correct: false, result: BenchResult(ok: true, latencyMs: 20))
    accuracy.addCase(correct: false, result: BenchResult(error: "http_500", httpStatus: 500, failureKind: "api"))
    accuracy.addCase(correct: false, result: BenchResult(error: "transport_timeout", failureKind: "transport"))
    accuracy.addCase(correct: false, result: BenchResult(error: "invalid_json", failureKind: "response"))
    accuracy.addCase(correct: false, result: BenchResult(error: "local", failureKind: "local"))
    accuracy.addCase(correct: false, result: BenchResult(error: "budget", failureKind: "budget"))
    accuracy.addUsage(input: 100, output: 20)
    accuracy.addUsage(input: 50, output: 10)
    let summary = accuracy.summary(inputPricePerMillion: 1_000_000, outputPricePerMillion: 1_000_000)
    check(summary["cases"] as? Int == 7, "operational denominator includes every case")
    check(summary["valid_answers"] as? Int == 2, "accuracy denominator only valid answers")
    check(summary["accuracy"] as? Double == 0.5, "accuracy correct/valid")
    check(summary["operational_success_rate"] as? Double == 1.0 / 7.0, "operational correct/all")
    check(summary["terminal_http_api_error_cases"] as? Int == 1, "HTTP API failures separate")
    check(summary["terminal_api_error_cases"] as? Int == 2, "combined API and transport failures")
    check(summary["transport_error_cases"] as? Int == 1, "transport failures separate")
    check(summary["terminal_response_error_cases"] as? Int == 1, "response failures separate")
    check(summary["local_error_cases"] as? Int == 1, "local failures separate")
    check(summary["budget_blocked_cases"] as? Int == 1, "budget failures separate")
    check(summary["latency_sample_count"] as? Int == 2, "latency only valid responses")
    check(summary["latency_p50_ms"] as? Double == 10, "valid latency nearest rank")
    check(summary["input_tokens"] as? Int == 150 && summary["output_tokens"] as? Int == 30,
          "usage includes measured retries")
    check(summary["estimated_cost_usd"] as? Double == 180, "input and output cost")

    failures.append(contentsOf: runGlideSelfTestRetriesAndValidation())
    return failures
}
