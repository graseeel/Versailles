import Foundation

struct GlideGroupingSelection {
    let cases: [VoiceCase]
    let strata: [[String: Any]]
    let strategy: String
}

final class GlideGroupingRows {
    var values: [GlideGroupingCaseResult] = []
}

struct GlideGroupingQuestionResult: Encodable {
    let key: String
    let ok: Bool
    let correct: Bool?
    let gold: String
    let prediction: String?
    let confidence: Double?
    let model: String
    let requestedModel: String
    let failureKind: String
    let error: String
    let httpStatus: Int
    let latencyMs: Double
    let attempts: Int
    let inputTokens: Int
    let outputTokens: Int
    let budgetBlocked: Bool
}

struct GlideGroupingCaseResult: Encodable {
    let runID: String
    let task: String = "voice_grouping"
    let caseID: String
    let caseIndex: Int
    let provider: String
    let condition: String
    let conditionOrder: [String]
    let route: String
    let lang: String
    let ok: Bool
    let correct: Bool?
    let addressedCorrect: Bool?
    let stopCorrect: Bool?
    let routeCorrect: Bool?
    let goldAddressed: Bool
    let goldStop: Bool
    let goldRoute: String
    let predictions: [String: String]
    let confidences: [String: Double]
    let models: [String: String]
    let requestedModel: String
    let failureKind: String
    let errors: [String: String]
    let httpStatuses: [String: Int]
    let latencyMs: Double
    let latencyValid: Bool
    let attempts: Int
    let measuredInputTokens: Int
    let measuredOutputTokens: Int
    let budgetBlocked: Bool
    let questions: [String: GlideGroupingQuestionResult]
    let metadata: [String: String]
}

private struct GlideGroupingAccumulator {
    var cases = 0
    var valid = 0
    var correct = 0
    var latencies: [Double] = []
    var inputTokens = 0
    var outputTokens = 0
    var failures: [String: Int] = [:]
    var questionFailures: [String: Int] = [:]
    var questions: [String: GlideMetricAccumulator] = [:]

    mutating func add(_ row: GlideGroupingCaseResult) {
        cases += 1
        if row.ok {
            valid += 1
            if row.latencyValid, row.latencyMs.isFinite, row.latencyMs >= 0 { latencies.append(row.latencyMs) }
        }
        if row.correct == true { correct += 1 }
        if !row.ok { failures[row.failureKind.isEmpty ? "unknown" : row.failureKind, default: 0] += 1 }
        for question in row.questions.values where !question.ok {
            questionFailures[question.failureKind.isEmpty ? "unknown" : question.failureKind, default: 0] += 1
        }
        inputTokens += row.measuredInputTokens
        outputTokens += row.measuredOutputTokens
        for (key, question) in row.questions {
            var metric = questions[key, default: GlideMetricAccumulator()]
            let result = BenchResult(ok: question.ok, latencyMs: question.latencyMs,
                                     inputTokens: question.inputTokens, outputTokens: question.outputTokens,
                                     error: question.error, httpStatus: question.httpStatus,
                                     model: question.model, failureKind: question.failureKind,
                                     requestedModel: question.requestedModel)
            metric.addCase(correct: question.correct == true, result: result,
                           localError: question.failureKind == "local", budgetBlocked: question.budgetBlocked)
            questions[key] = metric
        }
    }

    func summary(provider: String, includeQuestionUsage: Bool = false) -> [String: Any] {
        var questionSummaries: [String: Any] = [:]
        for key in ["addressed", "stop", "route"] {
            var value = questions[key]?.summary(inputPricePerMillion: glideInputPrices[provider] ?? 0,
                                                outputPricePerMillion: glideOutputPrices[provider] ?? 0)
                ?? GlideMetricAccumulator().summary(inputPricePerMillion: glideInputPrices[provider] ?? 0,
                                                    outputPricePerMillion: glideOutputPrices[provider] ?? 0)
            if !includeQuestionUsage {
                value.removeValue(forKey: "input_tokens")
                value.removeValue(forKey: "output_tokens")
                value.removeValue(forKey: "estimated_cost_usd")
            }
            questionSummaries[key] = value
        }
        return [
            "cases": cases,
            "valid_answers": valid,
            "correct_all3": correct,
            "accuracy_all3": valid > 0 ? Double(correct) / Double(valid) : 0,
            "operational_success_rate_all3": cases > 0 ? Double(correct) / Double(cases) : 0,
            "accuracy_denominator": "correct_all3 / complete valid conditions",
            "operational_denominator": "correct_all3 / all conditions",
            "failure_counts": failures,
            "question_failure_counts": questionFailures,
            "latency_sample_count": latencies.count,
            "latency_percentile": "nearest-rank; complete valid conditions only",
            "latency_p50_ms": glideNearestRank(latencies, percentile: 50) ?? NSNull(),
            "latency_p95_ms": glideNearestRank(latencies, percentile: 95) ?? NSNull(),
            "input_tokens_all_measured_attempts": inputTokens,
            "output_tokens_all_measured_attempts": outputTokens,
            "estimated_cost_usd": (Double(inputTokens) * (glideInputPrices[provider] ?? 0)
                                    + Double(outputTokens) * (glideOutputPrices[provider] ?? 0)) / 1_000_000.0,
            "pricing_source": glidePricingSources[provider] ?? NSNull(),
            "questions": questionSummaries
        ]
    }
}

func glideGroupingSelection(from cases: [VoiceCase]) -> GlideGroupingSelection {
    let routes = ["local_command", "agent_task", "conversation"]
    let languages = ["pt", "en"]
    var selected: [VoiceCase] = []
    var strata: [[String: Any]] = []
    for route in routes {
        for lang in languages {
            let members = cases.filter { $0.route == route && $0.lang == lang }
            precondition(members.count >= 4, "grouping stratum must contain at least four cases")
            // Uniform stride over the ordered stratum, including both endpoints when possible.
            let stride = members.count > 1 ? Double(members.count - 1) / 3.0 : 0
            let indices = (0..<4).map { selectionIndex in
                min(members.count - 1, Int((Double(selectionIndex) * stride).rounded()))
            }
            let chosen = indices.map { members[$0] }
            selected.append(contentsOf: chosen)
            strata.append([
                "route": route, "lang": lang, "available": members.count,
                "selected_indices_zero_based": indices,
                "selected_ids": chosen.map { $0.id },
                "stride": stride,
                "index_rule": "round(selectionIndex*stride), selectionIndex=0...3; stride=(available-1)/3"
            ])
        }
    }
    return GlideGroupingSelection(cases: selected, strata: strata,
                                  strategy: "uniform stride within each route/lang stratum; four evenly spaced ordered cases including endpoints")
}

func glideGroupingConditionOrder(caseIndex: Int) -> [String] {
    caseIndex.isMultiple(of: 2) ? ["G", "S"] : ["S", "G"]
}

private func glideGroupingQuestion(_ question: DecisionQuestion, voice: VoiceCase,
                                   execution: GlideExecution, provider: String) -> GlideGroupingQuestionResult {
    let result = execution.result
    let requested = glideModelNames[provider] ?? provider
    let gold: String
    let prediction: String?
    let confidence: Double?
    let correct: Bool?
    switch question.key {
    case "addressed":
        gold = String(voice.addressed)
        if result.ok, let value = result.nouls[question.key] {
            prediction = String(value >= 0.5)
            confidence = value
            correct = (value >= 0.5) == voice.addressed
        } else { prediction = nil; confidence = nil; correct = nil }
    case "stop":
        gold = String(voice.stop)
        if result.ok, let value = result.nouls[question.key] {
            prediction = String(value >= 0.5)
            confidence = value
            correct = (value >= 0.5) == voice.stop
        } else { prediction = nil; confidence = nil; correct = nil }
    default:
        gold = voice.route
        if result.ok, let choice = result.choices[question.key] {
            prediction = choice.choice
            confidence = choice.confidence
            correct = choice.choice == voice.route
        } else { prediction = nil; confidence = nil; correct = nil }
    }
    return GlideGroupingQuestionResult(key: question.key, ok: result.ok, correct: correct, gold: gold,
                                       prediction: prediction, confidence: confidence,
                                       model: result.model.isEmpty ? requested : result.model,
                                       requestedModel: result.requestedModel.isEmpty ? requested : result.requestedModel,
                                       failureKind: result.failureKind, error: glideRedactedError(result.error),
                                       httpStatus: result.httpStatus,
                                       latencyMs: execution.finalSuccessfulLatencyMs ?? result.latencyMs,
                                       attempts: execution.attemptCount,
                                       inputTokens: execution.measuredInputTokens,
                                       outputTokens: execution.measuredOutputTokens,
                                       budgetBlocked: execution.budgetBlocked)
}

private func glideGroupingRow(voice: VoiceCase, caseIndex: Int, provider: String, condition: String,
                              order: [String], questions: [String: GlideGroupingQuestionResult],
                              executions: [GlideExecution], latencyMs: Double, runID: String) -> GlideGroupingCaseResult {
    let valid = executions.allSatisfy { $0.result.ok }
    let correct = valid ? questions.values.allSatisfy { $0.correct == true } : nil
    let failureKinds = Set(executions.filter { !$0.result.ok }.map { execution in
        execution.result.failureKind.isEmpty ? "local" : execution.result.failureKind
    })
    let failureKind = failureKinds.count == 1 ? (failureKinds.first ?? "") : (failureKinds.isEmpty ? "" : "mixed")
    var predictions: [String: String] = [:]
    var confidences: [String: Double] = [:]
    var models: [String: String] = [:]
    var errors: [String: String] = [:]
    var statuses: [String: Int] = [:]
    for (key, question) in questions {
        if let value = question.prediction { predictions[key] = value }
        if let value = question.confidence { confidences[key] = value }
        models[key] = question.model
        if !question.error.isEmpty { errors[key] = question.error }
        statuses[key] = question.httpStatus
    }
    let requested = glideModelNames[provider] ?? provider
    return GlideGroupingCaseResult(runID: runID, caseID: voice.id, caseIndex: caseIndex, provider: provider,
                                   condition: condition, conditionOrder: order, route: voice.route, lang: voice.lang,
                                   ok: valid, correct: correct,
                                   addressedCorrect: questions["addressed"]?.correct,
                                   stopCorrect: questions["stop"]?.correct,
                                   routeCorrect: questions["route"]?.correct,
                                   goldAddressed: voice.addressed, goldStop: voice.stop, goldRoute: voice.route,
                                   predictions: predictions, confidences: confidences, models: models,
                                   requestedModel: requested, failureKind: failureKind, errors: errors,
                                   httpStatuses: statuses, latencyMs: latencyMs, latencyValid: valid,
                                   attempts: executions.reduce(0) { $0 + $1.attemptCount },
                                   measuredInputTokens: executions.reduce(0) { $0 + $1.measuredInputTokens },
                                   measuredOutputTokens: executions.reduce(0) { $0 + $1.measuredOutputTokens },
                                   budgetBlocked: executions.contains { $0.budgetBlocked }, questions: questions,
                                   metadata: ["requested_model": requested, "canonical_text": voice.text,
                                              "selection": "uniform_stride_stratified",
                                              "condition_order": order.joined(separator: "->")])
}

private func glideRunGroupingCondition(voice: VoiceCase, caseIndex: Int, provider: String, condition: String,
                                       order: [String], runID: String, budget: GlideCallBudgetActor,
                                       recorder: GlideRunRecorder) async -> GlideGroupingCaseResult {
    let request = glideTextRequest(canonical: voice.text)
    let allQuestions = voiceQuestions()
    let start = ContinuousClock.now
    if condition == "G" {
        let execution = await glideExecute(task: "voice_grouping", caseID: voice.id, provider: provider,
                                           phase: "grouping_measured_G", request: request, questions: allQuestions,
                                           budget: budget, recorder: recorder, warmup: false, runID: runID,
                                           condition: "G")
        var questions: [String: GlideGroupingQuestionResult] = [:]
        for question in allQuestions {
            questions[question.key] = glideGroupingQuestion(question, voice: voice, execution: execution, provider: provider)
        }
        return glideGroupingRow(voice: voice, caseIndex: caseIndex, provider: provider, condition: condition,
                                order: order, questions: questions, executions: [execution],
                                latencyMs: glideMilliseconds(from: start), runID: runID)
    }

    var executions: [GlideExecution] = []
    var questions: [String: GlideGroupingQuestionResult] = [:]
    for question in allQuestions {
        let execution = await glideExecute(task: "voice_grouping", caseID: voice.id, provider: provider,
                                           phase: "grouping_measured_S", request: request, questions: [question],
                                           budget: budget, recorder: recorder, warmup: false, runID: runID,
                                           condition: "S", questionKey: question.key)
        executions.append(execution)
        questions[question.key] = glideGroupingQuestion(question, voice: voice, execution: execution, provider: provider)
    }
    let wallMs = glideMilliseconds(from: start)
    return glideGroupingRow(voice: voice, caseIndex: caseIndex, provider: provider, condition: condition,
                            order: order, questions: questions, executions: executions,
                            latencyMs: wallMs, runID: runID)
}

func glideGroupingWarmups(runID: String, dataRoot: String, budget: GlideCallBudgetActor,
                                  recorder: GlideRunRecorder) async throws {
    for provider in glideProviderOrder {
        for repetition in 0..<3 {
            let synthetic = GlideWarmupFactory.groupingCase(provider: provider, repetition: repetition + 1)
            guard let request = glideRequest(for: synthetic) else {
                throw GlideCompareError.groupingFailed("missing G warmup request provider=\(provider)")
            }
            let execution = await glideExecute(task: "voice_grouping", caseID: synthetic.id, provider: provider,
                                               phase: "grouping_warmup_G", request: request,
                                               questions: synthetic.questions, budget: budget, recorder: recorder,
                                               warmup: true, runID: runID, condition: "G")
            guard execution.result.ok else {
                throw GlideCompareError.groupingFailed("G warmup provider=\(provider) repetition=\(repetition + 1) error=\(execution.result.error)")
            }
        }
        let synthetic = GlideWarmupFactory.groupingCase(provider: provider, repetition: 4)
        guard let request = glideRequest(for: synthetic) else {
            throw GlideCompareError.groupingFailed("missing S warmup request provider=\(provider)")
        }
        for question in synthetic.questions {
            let execution = await glideExecute(task: "voice_grouping", caseID: synthetic.id + "-S", provider: provider,
                                               phase: "grouping_warmup_S", request: request, questions: [question],
                                               budget: budget, recorder: recorder, warmup: true, runID: runID,
                                               condition: "S", questionKey: question.key)
            guard execution.result.ok else {
                throw GlideCompareError.groupingFailed("S warmup provider=\(provider) question=\(question.key) error=\(execution.result.error)")
            }
        }
    }
}

func runGlideGrouping(cases selection: GlideGroupingSelection, dataRoot: String, runID: String,
                      budget: GlideCallBudgetActor, recorder: GlideRunRecorder,
                      partialRows: GlideGroupingRows? = nil) async throws -> (rows: [GlideGroupingCaseResult], summary: [String: Any]) {
    var rows: [GlideGroupingCaseResult] = []
    for (caseIndex, voice) in selection.cases.enumerated() {
        let order = glideGroupingConditionOrder(caseIndex: caseIndex)
        for provider in glideProviderOrder {
            for condition in order {
                let row = await glideRunGroupingCondition(voice: voice, caseIndex: caseIndex, provider: provider,
                                                          condition: condition, order: order, runID: runID,
                                                          budget: budget, recorder: recorder)
                rows.append(row)
                partialRows?.values.append(row)
            }
        }
    }
    partialRows?.values = rows
    var accumulators: [String: [String: GlideGroupingAccumulator]] = [:]
    for row in rows {
        var byCondition = accumulators[row.provider, default: [:]]
        var accumulator = byCondition[row.condition, default: GlideGroupingAccumulator()]
        accumulator.add(row)
        byCondition[row.condition] = accumulator
        accumulators[row.provider] = byCondition
    }
    var providers: [String: Any] = [:]
    for provider in glideProviderOrder {
        let byCondition = accumulators[provider] ?? [:]
        let grouped = byCondition["G"]?.summary(provider: provider)
            ?? GlideGroupingAccumulator().summary(provider: provider)
        let separate = byCondition["S"]?.summary(provider: provider)
            ?? GlideGroupingAccumulator().summary(provider: provider)
        let gLatencies = rows.filter { $0.provider == provider && $0.condition == "G" && $0.latencyValid }.map { $0.latencyMs }
        let sLatencies = rows.filter { $0.provider == provider && $0.condition == "S" && $0.latencyValid }.map { $0.latencyMs }
        let gInput = rows.filter { $0.provider == provider && $0.condition == "G" }.reduce(0) { $0 + $1.measuredInputTokens }
        let sInput = rows.filter { $0.provider == provider && $0.condition == "S" }.reduce(0) { $0 + $1.measuredInputTokens }
        let gOutput = rows.filter { $0.provider == provider && $0.condition == "G" }.reduce(0) { $0 + $1.measuredOutputTokens }
        let sOutput = rows.filter { $0.provider == provider && $0.condition == "S" }.reduce(0) { $0 + $1.measuredOutputTokens }
        providers[provider] = [
            "G": grouped, "S": separate,
            "deltas_S_minus_G": [
                "latency_definition": "difference of independent nearest-rank summaries over complete valid conditions; not paired per-case deltas",
                "latency_G_sample_count": gLatencies.count,
                "latency_S_sample_count": sLatencies.count,
                "latency_p50_ms": delta(glideNearestRank(sLatencies, percentile: 50), glideNearestRank(gLatencies, percentile: 50)),
                "latency_p95_ms": delta(glideNearestRank(sLatencies, percentile: 95), glideNearestRank(gLatencies, percentile: 95)),
                "input_tokens": sInput - gInput,
                "output_tokens": sOutput - gOutput,
                "estimated_cost_usd": ((Double(sInput - gInput) * (glideInputPrices[provider] ?? 0))
                                        + Double(sOutput - gOutput) * (glideOutputPrices[provider] ?? 0)) / 1_000_000.0
            ],
            "economy_claimed": false
        ]
    }
    let summary: [String: Any] = [
        "experiment": "voice_grouping", "run_id": runID, "status": "completed",
        "case_count": selection.cases.count,
        "case_ids": selection.cases.map { $0.id },
        "selection_strategy": selection.strategy,
        "strata": selection.strata,
        "condition_order": "G->S for even zero-based case indices; S->G for odd indices; fixed provider order gemini,jev,glide; concurrency 1",
        "G": "one call with addressed, stop and route together",
        "G_latency": "monotonic wall time from before the first G attempt through the complete valid response, including any documented retry delays",
        "S": "three sequential calls in addressed, stop, route order with identical canonical text; monotonic wall time from before the first attempt through the third complete valid response, including documented retry delays and no other sleeps",
        "warmups": ["calls": 18, "per_provider": "3 G calls plus 3 S calls (one per question)", "synthetic_disjoint": true],
        "nominal_measured_calls": selection.cases.count * 3 * 4,
        "providers": providers,
        "shared_state": [
            "submitted_once_per_request": true,
            "G_state_submissions": 1, "S_state_submissions": 3,
            "provider_side_reuse_assumed": false,
            "note": "Both conditions submit the same canonical state once per HTTP request. No caching, shared-state economy or savings is asserted before measurement.",
            "official_references": ["glide": "https://docs.fastino.ai/inference/systemone",
                                    "jev": "https://docs.typesafe.ai/models",
                                    "gemini": "https://aistudio.google.com/docs/pricing"]
        ]
    ]
    return (rows, summary)
}

private func delta(_ lhs: Double?, _ rhs: Double?) -> Any {
    guard let lhs, let rhs else { return NSNull() }
    return lhs - rhs
}

func glideGroupingRunMetadata(cases: [GlideGroupingCaseResult]) -> [String: Any] {
    [
        "experiment": "voice_grouping",
        "condition_rows": cases.count,
        "case_ids": cases.isEmpty ? glideGroupingSelection(from: voiceCases).cases.map { $0.id } : Array(Set(cases.map { $0.caseID })).sorted(),
        "conditions": ["G", "S"],
        "attempt_task": "voice_grouping",
        "attempt_distinguishers": ["phase", "caseID", "condition", "questionKey"],
        "shared_state_read_once_per_request_source": "Request construction in this run; official references are listed in glide-compare-grouping-summary.json. No provider-side reuse or economy is asserted.",
        "official_references": ["https://docs.fastino.ai/inference/systemone",
                                "https://docs.fastino.ai/concepts/models",
                                "https://docs.typesafe.ai/models",
                                "https://aistudio.google.com/docs/pricing"]
    ]
}

func glideGroupingPendingSummary(selection: GlideGroupingSelection, runID: String) -> [String: Any] {
    [
        "experiment": "voice_grouping", "run_id": runID, "status": "not_completed",
        "case_count": selection.cases.count, "case_ids": selection.cases.map { $0.id },
        "selection_strategy": selection.strategy,
        "strata": selection.strata,
        "condition_order": "G->S for even zero-based case indices; S->G for odd indices; fixed provider order gemini,jev,glide; concurrency 1",
        "warmups": ["calls": 18, "per_provider": "3 G calls plus 3 S calls (one per question)", "synthetic_disjoint": true],
        "nominal_measured_calls": selection.cases.count * 3 * 4
    ]
}
