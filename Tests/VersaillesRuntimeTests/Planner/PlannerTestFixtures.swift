import Foundation
import VersaillesCore
import VersaillesProviders
import VersaillesRuntime

enum PlannerTestFixtures {
    static func transcript(_ text: String = "Envie a mensagem") -> Transcript {
        let date = Date(timeIntervalSince1970: 1_000)
        return Transcript(
            id: UUID(uuidString: "00000000-0000-0000-0000-000000000101")!,
            text: text,
            isFinal: true,
            locale: "pt-BR",
            confidence: 0.98,
            startedAt: date,
            updatedAt: date,
            providerID: "test-stt"
        )
    }

    static func element(
        _ rawID: String,
        role: ElementRole = .button,
        title: String? = nil,
        label: String? = nil,
        value: String? = nil,
        subrole: String? = nil,
        placeholder: String? = nil,
        help: String? = nil,
        actions: [String] = ["AXPress"],
        enabled: Bool = true,
        focused: Bool = false,
        selected: Bool = false,
        frame: Rect? = Rect(x: 10, y: 20, width: 100, height: 30),
        depth: Int = 2
    ) -> ScreenElement {
        ScreenElement(
            id: ElementID(rawValue: rawID),
            role: role,
            rawRole: "AX\(role.rawValue.prefix(1).uppercased())\(role.rawValue.dropFirst())",
            subrole: subrole,
            title: title,
            label: label,
            value: value,
            placeholder: placeholder,
            help: help,
            frame: frame,
            isEnabled: enabled,
            isFocused: focused,
            isSelected: selected,
            actions: actions,
            depth: depth
        )
    }

    static func snapshot(elements: [ScreenElement]? = nil) -> AccessibilitySnapshot {
        let defaultElements = [
            element("e1", role: .button, title: "Enviar"),
            element("e2", role: .textField, label: "Mensagem", value: "", actions: ["AXConfirm"], focused: true),
            element("e12", role: .button, title: "Salvar"),
        ]
        let allElements = elements ?? defaultElements
        return AccessibilitySnapshot(
            app: AppRef(bundleID: "com.example.App", name: "Example", pid: 42),
            windowTitle: "Janela",
            elements: allElements,
            capturedAt: Date(timeIntervalSince1970: 1_000),
            focusedElement: allElements.first(where: \.isFocused)?.id
        )
    }

    static func usage() -> GenerationUsage {
        GenerationUsage(model: "planner-test-model", inputTokens: 10, outputTokens: 5, total: .zero)
    }

    static func throwingGenerationStream(
        _ events: [GenerationEvent]
    ) -> AsyncThrowingStream<GenerationEvent, Error> {
        AsyncThrowingStream { continuation in
            for event in events {
                continuation.yield(event)
            }
            continuation.finish()
        }
    }

    static func generationStream(
        _ events: [GenerationEvent]
    ) -> AsyncStream<GenerationEvent> {
        AsyncStream { continuation in
            for event in events {
                continuation.yield(event)
            }
            continuation.finish()
        }
    }

    static func collect(
        _ stream: AsyncThrowingStream<PlannedStep, Error>
    ) async throws -> [PlannedStep] {
        var steps: [PlannedStep] = []
        for try await step in stream {
            steps.append(step)
        }
        return steps
    }

    static func actions(from steps: [PlannedStep]) -> [ActionStep] {
        steps.compactMap { step in
            guard case let .action(actionStep) = step else { return nil }
            return actionStep
        }
    }

    static func lineErrors(from steps: [PlannedStep]) -> [PlannerLineError] {
        steps.compactMap { step in
            guard case let .lineError(error) = step else { return nil }
            return error
        }
    }

    static func controls(from steps: [PlannedStep]) -> [PlannerControl] {
        steps.compactMap { step in
            guard case let .control(control) = step else { return nil }
            return control
        }
    }
}

enum PlannerTestTimeoutError: Error {
    case timedOut
}

private enum PlannerTestRace<T: Sendable>: Sendable {
    case value(T)
    case timeout
}

func withPlannerTestTimeout<T: Sendable>(
    // Deadlock guard only: generous so scheduling stalls under parallel test
    // load cannot turn a live parser into a spurious timeout failure. A truly
    // wedged operation still fails, just later.
    _ duration: Duration = SignalWait.limit,
    operation: @escaping @Sendable () async throws -> T
) async throws -> T {
    try await withThrowingTaskGroup(of: PlannerTestRace<T>.self) { group in
        group.addTask {
            .value(try await operation())
        }
        group.addTask {
            do {
                try await Task.sleep(for: duration)
                return .timeout
            } catch {
                return .timeout
            }
        }

        guard let first = try await group.next() else {
            throw PlannerTestTimeoutError.timedOut
        }
        group.cancelAll()
        switch first {
        case let .value(value):
            return value
        case .timeout:
            throw PlannerTestTimeoutError.timedOut
        }
    }
}
