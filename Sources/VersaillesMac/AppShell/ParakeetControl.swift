import Foundation
import Observation
import VersaillesCore
import VersaillesProviders
import protocol VersaillesRuntime.ParakeetModelAvailabilityProvider
import enum VersaillesRuntime.ParakeetModelState

/// The model belongs to the application, so leaving the voice page never
/// restarts a transfer. Only the explicit download button starts a request.
@MainActor @Observable
final class ParakeetControl {
    typealias Status = ParakeetCard.Status
    let service: ParakeetService
    private(set) var status: Status = .unavailable
    private var transfer: Task<Void, Never>?
    private(set) var pendingRemoval = false
    enum PreparationError: Error { case timedOut }
    private var cancelWarmup: (() -> Void)?
    var preparing: Bool { cancelWarmup != nil }

    init(service: ParakeetService) { self.service = service }

    func observe() async {
        // The manager stream yields its cached value first. Validate the
        // files before subscribing so a previous installation starts ready.
        let verified = await service.current()
        guard !Task.isCancelled else { return }
        status = verified
        let changes = await service.changes()
        for await change in changes {
            guard !Task.isCancelled else { return }
            status = change
        }
    }

    func prepare(timeout: Duration = .seconds(60)) async throws {
        guard !pendingRemoval, !preparing, status == .ready else {
            throw VersaillesError.providerUnavailable("Model is not ready")
        }
        // Never join an overdue Core ML load on the UI path. Only the first
        // result can authorize selection, even if a cancelled load finishes later.
        let (results, sink) = AsyncStream<Result<Void, Error>>.makeStream(bufferingPolicy: .bufferingOldest(1))
        cancelWarmup = { sink.yield(.failure(CancellationError())) }
        let work = Task { [service] in
            do {
                try Task.checkCancellation()
                try await service.warmUp()
                sink.yield(.success(()))
            } catch { sink.yield(.failure(error)) }
        }
        let timer = Task {
            do { try await Task.sleep(for: timeout) } catch { return }
            sink.yield(.failure(PreparationError.timedOut))
        }
        defer {
            sink.finish()
            cancelWarmup = nil
            timer.cancel()
            work.cancel()
        }
        var iterator = results.makeAsyncIterator()
        guard let result = await iterator.next() else { throw CancellationError() }
        try Task.checkCancellation()
        try result.get()
    }

    func cancelPreparation() { cancelWarmup?() }

    func download() {
        guard transfer == nil && !pendingRemoval else { return }
        switch status {
        case .missing, .failed: break
        default: return
        }
        status = .downloading(nil)
        transfer = Task {
            defer { transfer = nil }
            do {
                try Task.checkCancellation()
                try await service.download()
                status = await service.current()
            } catch {
                if Task.isCancelled { status = await service.current() }
                else if case .failed = status { return }
                else { status = .failed("O download foi interrompido. Tente novamente.") }
            }
        }
    }

    func cancel() {
        guard case .downloading = status else { return }
        transfer?.cancel()
        Task { await service.cancel() }
    }

    func remove() {
        guard status == .ready, !pendingRemoval, !preparing else { return }
        pendingRemoval = true
        Task {
            defer { pendingRemoval = false }
            do {
                try await service.remove()
                status = await service.current()
            } catch {
                status = .failed("Não foi possível remover o modelo.")
            }
        }
    }
}

struct ParakeetService: Sendable {
    typealias Status = ParakeetCard.Status
    let attribution: String
    let size: Int64
    let current: @Sendable () async -> Status
    let changes: @Sendable () async -> AsyncStream<Status>
    let download: @Sendable () async throws -> Void
    let cancel: @Sendable () async -> Void
    let remove: @Sendable () async throws -> Void
    let warmUp: @Sendable () async throws -> Void
    let readyProvider: @Sendable () async -> (any SpeechToTextProvider)?
}

extension ParakeetService: ParakeetModelAvailabilityProvider {
    func parakeetModelState() async -> VersaillesRuntime.ParakeetModelState {
        switch await current() {
        case .ready: .ready
        case .downloading: .downloading
        case .failed: .error
        case .missing, .unavailable: .notDownloaded
        }
    }
}
