import CWinNative
import Foundation
import VersaillesRuntime
import WinSDK

/// What the rule asks of Windows.
@MainActor
enum UpdateHost {
    static func leave() {
        NotificationCenter.default.post(name: Notification.Name("Versailles.updates.leave"), object: nil)
    }

    static func open(_ page: URL) {
        Task { try? await WindowsApplicationController().open(url: page) }
    }

    static func whenTheSystemLeaves(_ tell: @escaping @MainActor () -> Void) -> AnyObject? { nil }
}

extension UpdateModel {
    /// The one of the app. `arguments` may bring a local feed, and a public key, to try an update before publishing it.
    public static func live(arguments: [String] = CommandLine.arguments) -> UpdateModel {
        var source: UpdateSource? = .gitHub
        #if DEBUG
        if let index = arguments.firstIndex(of: "--update-feed") {
            source = arguments.indices.contains(index + 1) ? UpdateSource(localFeed: arguments[index + 1]) : nil
        }
        #endif
        var key = UpdateReleaseSignature.publicKey
        guard let folder = try? WindowsUpdateFolder.standard() else {
            return UpdateModel(current: nil, canReplace: false, settings: UpdateSettings(), work: .unavailable)
        }
        #if DEBUG
        if source?.isLocal == true, let index = arguments.firstIndex(of: "--update-key"),
           arguments.indices.contains(index + 1),
           let text = try? String(contentsOfFile: arguments[index + 1], encoding: .utf8),
           let read = UpdateReleaseSignature.key(from: text) {
            key = read
            try? folder.prepare()
            try? folder.writePublicKey(text)
        } else if source?.isLocal == true, let read = folder.publicKey() {
            key = read
        }
        #endif
        let current = source == nil ? nil : WindowsSettings.installedVersion().flatMap(AppVersionNumber.init)
        let app = Bundle.main.executableURL?.deletingLastPathComponent()
            ?? URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
        if let current {
            let install = WindowsUpdateInstall(folder: folder, current: current, publicKey: key, app: app)
            if let exchange = install.pending(), WindowsUpdateHandoff.begin(exchange, current: current, install: install) {
                exit(0)
            }
        }
        return UpdateModel(
            current: current, canReplace: current != nil && WindowsUpdateInstall.canReplace(app, publicKey: key), settings: UpdateSettings(),
            work: .live(app: app, current: current, source: source ?? .gitHub, folder: folder, publicKey: key))
    }
}

extension UpdateModel.Work {
    static func live(app: URL, current: AppVersionNumber?, source: UpdateSource, folder: WindowsUpdateFolder,
                     publicKey: [UInt8]) -> Self {
        var bringing = UpdateTransfer(source: source)
        bringing.publicKey = publicKey
        let transfer = bringing
        let installer = current.map {
            WindowsUpdateInstall(folder: folder, current: $0, publicKey: publicKey, app: app)
        }
        return Self(
            offer: { try await transfer.offer() },
            bring: { offer in
                guard let installer, let image = offer.image, case let .signed(listURL, signatureURL) = image.digest
                else { throw UpdateRefusal.unreadable }
                try folder.clean()
                let temporary = try folder.temporary()
                defer { try? WindowsUpdateFolder.remove(temporary) }
                let file = temporary.appending(path: image.name)
                let list = try await transfer.data(from: listURL)
                let signature = try await transfer.data(from: signatureURL)
                do { try await transfer.download(image, to: file) } catch let error as UpdateTransferError {
                    throw UpdateRefusal(error) ?? error
                }
                try installer.prepare(file, version: offer.version, size: image.size,
                                      digest: UpdateFeed.digest(of: image.name, in: list) ?? "",
                                      list: list, signature: signature)
            },
            ready: { try installer?.readyVersion() },
            discard: { try folder.discardReady() },
            refused: { folder.refused },
            install: { version, opensAgain in
                guard let installer else { throw UpdateRefusal.unreadable }
                try installer.install(version, reopen: opensAgain)
            },
            follow: { true },
            confirm: { installer.flatMap(WindowsUpdateHandoff.confirmIfOpen) },
            hasPower: { UpdatePower.isEnough() })
    }
}
extension UpdateRefusal {
    /// What came is not what was published. Taken for an ordinary failure, the person would be told to get it from the page.
    init?(_ error: UpdateTransferError) {
        switch error {
        case .brokenSignature: self = .brokenSignature
        case .wrongDigest: self = .wrongDigest
        case .wrongSize: self = .wrongSize
        case .foreignAddress, .refusedByServer, .networkNotForThis: return nil
        }
    }
}

extension WindowsLaunch {
    static func placeIsTaken() -> Bool {
        place.withCString(encodedAs: UTF16.self) { name in
            let handle = CreateMutexW(nil, false, name)
            let taken = GetLastError() == DWORD(ERROR_ALREADY_EXISTS)
            if let handle { CloseHandle(handle) }
            return taken
        }
    }
}
