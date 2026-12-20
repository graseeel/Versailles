import Observation
import VersaillesRuntime

/// Observable state and commands for the unified invocation panel.
@MainActor @Observable public final class InvocationPanelModel {
    public enum Phase: Equatable { case hidden, ready, listening, typing, submitting }

    public private(set) var phase: Phase = .hidden
    public private(set) var mode: InvocationMode = .unified
    public private(set) var announcement: String? = nil
    public private(set) var audioLevel: Double = 0
    public var draft: String = "" {
        didSet { draftChanged?(draft) }
    }

    @ObservationIgnored var draftChanged: ((String) -> Void)?
    @ObservationIgnored private var submitAction: () -> Void = {}
    @ObservationIgnored private var cancelAction: () -> Void = {}

    public init() {}

    public func submit() { submitAction() }
    public func cancel() { cancelAction() }

    func configure(
        draftChanged: @escaping (String) -> Void,
        submit: @escaping () -> Void,
        cancel: @escaping () -> Void
    ) {
        self.draftChanged = draftChanged
        submitAction = submit
        cancelAction = cancel
    }

    func update(
        phase: Phase,
        mode: InvocationMode,
        announcement: String?,
        audioLevel: Double
    ) {
        self.phase = phase
        self.mode = mode
        self.announcement = announcement
        self.audioLevel = audioLevel
    }
}
