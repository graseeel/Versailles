import AppKit
import VersaillesRuntime

/// What the rule asks of the Mac.
@MainActor
enum UpdateHost {
    static func leave() { AppReopening.quit() }
    static func open(_ page: URL) { NSWorkspace.shared.open(page) }

    static func whenTheSystemLeaves(_ tell: @escaping @MainActor () -> Void) -> AnyObject? {
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.willPowerOffNotification, object: nil, queue: .main) { _ in MainActor.assumeIsolated(tell) } as AnyObject
    }
}

extension UpdateModel {
    static func source(for arguments: [String]) -> UpdateSource? {
        guard let index = arguments.firstIndex(of: "--update-feed") else { return .gitHub }
        return arguments.indices.contains(index + 1) ? UpdateSource(localFeed: arguments[index + 1]) : nil
    }

    /// The one of the app. `arguments` may bring a feed of this Mac, to try an update before publishing it.
    public static func live(arguments: [String] = CommandLine.arguments) -> UpdateModel {
        let source = source(for: arguments)
        let app = Bundle.main.bundleURL
        let identity = AppIdentity.running()
        let current = source == nil ? nil : AppVersionNumber(AppVersion.current)
        return UpdateModel(
            current: current, canReplace: identity?.team != nil && UpdateInstaller.canReplace(app), settings: UpdateSettings(),
            work: .live(app: app, current: current, identity: identity, source: source ?? .gitHub, folder: .standard))
    }
}

extension UpdateModel.Work {
    static func live(app: URL, current: AppVersionNumber?, identity: AppIdentity?, source: UpdateSource,
                     folder: UpdateFolder) -> Self {
        let transfer = UpdateTransfer(source: source)
        let signature = identity.map(AppSignature.init)
        let installer = signature.flatMap { signature in
            current.map { UpdateInstaller(folder: folder, signature: signature, current: $0) }
        }
        return Self(
            offer: { try await transfer.offer() },
            bring: { offer in
                guard let installer, let signature, let image = offer.image else { throw UpdateRefusal.unreadable }
                folder.clean()
                let temporary = try folder.temporary()
                defer { UpdateFolder.remove(temporary) }
                let file = temporary.appending(path: "image.dmg")
                try await transfer.download(image, to: file)
                try await detached {
                    try signature.checkImage(file)
                    try installer.prepare(file, version: offer.version)
                }
            },
            ready: { try await detached { installer?.readyVersion() } },
            discard: { try await detached { folder.discardReady() } },
            refused: { folder.refused },
            install: { version, _ in
                guard let installer, let current else { throw UpdateRefusal.unreadable }
                try await detached(.userInitiated) { try installer.install(version, over: app, from: current) }
            },
            follow: { folder.exchange.map(UpdateHandoff.startFollowing) ?? false },
            confirm: {
                try? await detached { () -> AppVersionNumber? in
                    guard let exchange = folder.exchange, let installer, exchange.to == current?.description else { return nil }
                    installer.confirm(exchange)
                    return current
                }
            },
            hasPower: { UpdatePower.isEnough() })
    }

    /// Files and signatures, away from the main thread.
    private static func detached<T: Sendable>(_ priority: TaskPriority = .background,
                                              _ work: @escaping @Sendable () throws -> T) async throws -> T {
        try await Task.detached(priority: priority, operation: work).value
    }
}
