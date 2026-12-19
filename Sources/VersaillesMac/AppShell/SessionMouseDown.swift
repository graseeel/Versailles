import VersaillesCore
import VersaillesPlatform

private extension MacUserInputEvent {
    /// The location belongs to this event, including on displays with negative origins.
    var mouseDownPoint: Point? {
        guard case let .mouseClicked(point) = self else { return nil }
        return point
    }
}

extension SessionAssembly {
    /// Consume a single subscription on demand. The driver owns the tap and its run-loop source.
    @MainActor
    func filteredActivity() throws -> AsyncStream<UserInputEvent> {
        if let driver = input as? CGEventInputDriver {
            let activity = driver.userActivityWithMouseDownPoint
            guard driver.isMonitoringActive else {
                throw VersaillesError.permissionDenied(.inputMonitoring)
            }
            return filteredMacActivity(activity)
        }
        return filtered(input.userActivity) { ($0, nil) }
    }

    func filteredMacActivity(_ activity: AsyncStream<MacUserInputEvent>) -> AsyncStream<UserInputEvent> {
        filtered(activity) { ($0.portable, $0.mouseDownPoint) }
    }

    private func filtered<Event: Sendable>(
        _ activity: AsyncStream<Event>,
        unpack: @escaping @Sendable (Event) -> (UserInputEvent, Point?)
    ) -> AsyncStream<UserInputEvent> {
        AsyncStream(unfolding: { [acceptsInput] in
            for await input in activity {
                guard !Task.isCancelled else { return nil }
                let (event, point) = unpack(input)
                if await acceptsInput(event, point) { return event }
            }
            return nil
        })
    }
}
