import Darwin
import Foundation
import TestHostProtocol
import os

/// Unix domain socket server with an immediate control path (`status`, `request_permissions`)
/// and a serialized FIFO queue for child test jobs (`run`).
final class TestHostServer: @unchecked Sendable {
    private let socketURL: URL
    private let logger: TestHostLogger
    private let runner: JobRunner

    private let listenerFDLock = OSAllocatedUnfairLock<Int32>(initialState: -1)
    private let runningLock = OSAllocatedUnfairLock(initialState: false)
    private let jobQueueState = OSAllocatedUnfairLock<(active: Int, queued: Int)>(initialState: (0, 0))
    private let jobQueue = DispatchQueue(label: "dev.versailles.testhost.job-queue", qos: .userInitiated)
    private let acceptQueue = DispatchQueue(label: "dev.versailles.testhost.accept", qos: .userInitiated)

    init(socketURL: URL = TestHostPaths.socketURL, logger: TestHostLogger) {
        self.socketURL = socketURL
        self.logger = logger
        self.runner = JobRunner(logger: logger)
    }

    func start() throws {
        let fd = try UnixSocket.createListener(at: socketURL)
        listenerFDLock.withLock { $0 = fd }
        runningLock.withLock { $0 = true }
        logger.log("INFO", "TestHost listening on \(socketURL.path) (pid=\(getpid()), bundle=\(Bundle.main.bundleIdentifier ?? "unknown"))")

        acceptQueue.async { [weak self] in
            self?.acceptLoop(listenerFD: fd)
        }
    }

    func stop() {
        let wasRunning = runningLock.withLock { state -> Bool in
            let prev = state
            state = false
            return prev
        }
        guard wasRunning else { return }

        let fd = listenerFDLock.withLock { state -> Int32 in
            let prev = state
            state = -1
            return prev
        }
        if fd >= 0 {
            Darwin.shutdown(fd, SHUT_RDWR)
            Darwin.close(fd)
        }
        Darwin.unlink(socketURL.path)
        logger.log("INFO", "TestHost stopped cleanly.")
    }

    private func acceptLoop(listenerFD: Int32) {
        while runningLock.withLock({ $0 }) {
            let clientFD = Darwin.accept(listenerFD, nil, nil)
            if clientFD < 0 {
                if errno == EINTR { continue }
                if !runningLock.withLock({ $0 }) { break }
                logger.log("ERROR", "accept() failed: errno=\(errno)")
                usleep(50_000)
                continue
            }

            var noSigPipe: Int32 = 1
            setsockopt(clientFD, SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe, socklen_t(MemoryLayout<Int32>.size))

            DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                self?.handleClient(fd: clientFD)
            }
        }
    }

    private func handleClient(fd: Int32) {
        do {
            try UnixSocket.verifyPeerUID(fd: fd, expectedUID: getuid())
        } catch {
            logger.log("WARN", "Rejected client connection: \(error)")
            Darwin.close(fd)
            return
        }

        let request: TestHostRequest
        do {
            let lineData = try UnixSocket.readLine(fd: fd)
            request = try JSONDecoder().decode(TestHostRequest.self, from: lineData)
        } catch {
            UnixSocket.writeJSONLine(TestHostMessage.error(code: 2, message: "Invalid request: \(error)"), to: fd)
            Darwin.close(fd)
            return
        }

        switch request.type {
        case .status:
            let counts = jobQueueState.withLock { $0 }
            let status = PermissionChecker.currentStatus(activeJobCount: counts.active, queuedJobCount: counts.queued)
            UnixSocket.writeJSONLine(TestHostMessage.status(status), to: fd)
            Darwin.close(fd)

        case .requestPermissions, .requestMicrophonePermission:
            let microphoneOnly = request.type == .requestMicrophonePermission
            logger.log("INFO", microphoneOnly
                ? "Explicit request_microphone_permission received; invoking the macOS Microphone prompt."
                : "Explicit request_permissions received; invoking macOS permission prompts.")
            DispatchQueue.main.async {
                if microphoneOnly {
                    PermissionChecker.requestMicrophonePermission()
                } else {
                    PermissionChecker.requestAllPermissions()
                }
            }
            // Give macOS a brief moment to register the prompt requests, then report status.
            usleep(250_000)
            let counts = jobQueueState.withLock { $0 }
            let status = PermissionChecker.currentStatus(activeJobCount: counts.active, queuedJobCount: counts.queued)
            UnixSocket.writeJSONLine(TestHostMessage.status(status), to: fd)
            Darwin.close(fd)

        case .run:
            jobQueueState.withLock { $0.queued += 1 }
            jobQueue.async { [weak self] in
                guard let self else {
                    Darwin.close(fd)
                    return
                }
                self.jobQueueState.withLock { state in
                    state.queued = max(0, state.queued - 1)
                    state.active += 1
                }
                defer {
                    self.jobQueueState.withLock { state in
                        state.active = max(0, state.active - 1)
                    }
                    Darwin.close(fd)
                }
                self.runner.execute(request: request, clientFD: fd)
            }
        }
    }
}
