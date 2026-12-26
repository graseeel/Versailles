import Foundation
import VersaillesCore

/// Where new versions come from, and the only addresses anything of them may come from.
public struct UpdateSource: Hashable, Sendable {
    // The project is moving to the second address; GitHub keeps the first for requests and sends files to either.
    private static let projects = ["graseeel/Versailles", "Grasel-Labs/Versailles"]
    public static let gitHub = UpdateSource(
        feed: URL(string: "https://api.github.com/repos/\(Self.projects[0])/releases/latest")!, isLocal: false)

    public let feed: URL
    public let isLocal: Bool

    private init(feed: URL, isLocal: Bool) {
        self.feed = feed
        self.isLocal = isLocal
    }

    /// To try an update before publishing it: a file, or a server on this computer. Nothing else.
    public init?(localFeed address: String) {
        // URL(string:) reads the drive letter of a local Windows file as a URL scheme.
        let drivePath = HostSystem.current == .windows && address.range(of: #"^[A-Za-z]:[\\/]"#, options: .regularExpression) != nil
        let url = address.hasPrefix("/") || drivePath ? URL(fileURLWithPath: address) : URL(string: address)
        guard let url, Self.isLocal(url) else { return nil }
        self.init(feed: url, isLocal: true)
    }

    /// Asked for every address, also the ones a server redirects to.
    public func allows(_ url: URL) -> Bool {
        if isLocal { return Self.isLocal(url) }
        guard url.scheme?.lowercased() == "https", url.user == nil, url.password == nil,
              url.port == nil || url.port == 443, let host = url.host?.lowercased() else { return false }
        return host == "api.github.com" || host == "github.com" || host.hasSuffix(".githubusercontent.com")
    }

    /// A redirect stays at the same local origin; the published source keeps its allowlist and never goes down to http.
    public func allowsRedirect(from previous: URL, to next: URL) -> Bool {
        guard allows(next) else { return false }
        if isLocal {
            func origin(_ url: URL) -> (String?, String?, Int?) {
                let scheme = url.scheme?.lowercased()
                let port = url.port ?? (scheme == "https" ? 443 : scheme == "http" ? 80 : nil)
                return (scheme, url.host?.lowercased(), port)
            }
            return origin(previous) == origin(next)
        }
        return previous.scheme?.lowercased() != "https" || next.scheme?.lowercased() == "https"
    }

    /// A file of a release of this project, as the feed names it.
    func allowsFile(_ url: URL, version: AppVersionNumber, name: String) -> Bool {
        guard allows(url), url.lastPathComponent == name else { return false }
        return isLocal || (url.host?.lowercased() == "github.com"
            && Self.projects.contains { url.path == "/\($0)/releases/download/v\(version)/\(name)" })
    }

    /// Every version, for the person to see.
    public static let releases = URL(string: "https://github.com/\(Self.projects[0])/releases")!

    /// What changed in a version, for the person to read.
    public static func page(of version: AppVersionNumber) -> URL {
        URL(string: "https://github.com/\(Self.projects[0])/releases/tag/v\(version)")!
    }

    private static func isLocal(_ url: URL) -> Bool {
        if url.isFileURL { return url.host == nil || url.host == "" || url.host == "localhost" }
        guard ["http", "https"].contains(url.scheme?.lowercased()), url.user == nil, url.password == nil else { return false }
        return ["127.0.0.1", "localhost", "::1", "[::1]"].contains(url.host?.lowercased())
    }
}

/// The latest published version. Without `image` it can only be downloaded by hand.
public struct UpdateOffer: Hashable, Sendable {
    public struct Image: Hashable, Sendable {
        public enum Digest: Hashable, Sendable {
            case sha256(String)
            /// A file with the digest, as `shasum` writes it.
            case listed(at: URL)
            /// That file and the signature of who publishes. Windows does not say who made a program, so the app asks for both.
            case signed(at: URL, signature: URL)
        }

        public let name: String
        public let url: URL
        public let size: Int
        public let digest: Digest

        package init(name: String, url: URL, size: Int, digest: Digest) {
            (self.name, self.url, self.size, self.digest) = (name, url, size, digest)
        }
    }

    public let version: AppVersionNumber
    public let image: Image?

    public init(version: AppVersionNumber, image: Image?) {
        self.version = version
        self.image = image
    }
}

public enum UpdateFeed {
    public static let maximumBytes = 2 * 1_024 * 1_024
    static let maximumImageBytes = 1_024 * 1_024 * 1_024

    private struct Release: Decodable {
        struct Asset: Decodable {
            let name: String
            let size: Int
            let digest: String?
            let browser_download_url: String
        }

        let tag_name: String
        let draft: Bool?
        let prerelease: Bool?
        let assets: [Asset]?
    }

    /// What a version is published as for each system.
    public static func fileName(of version: AppVersionNumber, on system: HostSystem) -> String {
        switch system {
        case .mac: "Versailles-\(version).dmg"
        case .windows: "Versailles-Setup-\(version).exe"
        }
    }

    /// Nil when the latest is not a version to update to: a draft, a preview or, on Windows, one published without its installer.
    public static func offer(from data: Data, source: UpdateSource, on system: HostSystem = .current) throws -> UpdateOffer? {
        let release = try JSONDecoder().decode(Release.self, from: data)
        guard release.draft != true, release.prerelease != true, let version = AppVersionNumber(release.tag_name)
        else { return nil }
        let name = fileName(of: version, on: system)
        // Both systems read the same latest release, and some are only for the Mac.
        if system == .windows, release.assets?.contains(where: { $0.name == name }) != true { return nil }
        func file(_ name: String) -> (Release.Asset, URL)? {
            guard let asset = release.assets?.first(where: { $0.name == name }),
                  let url = URL(string: asset.browser_download_url),
                  source.allowsFile(url, version: version, name: name) else { return nil }
            return (asset, url)
        }
        guard let (asset, url) = file(name), (1...maximumImageBytes).contains(asset.size) else {
            return UpdateOffer(version: version, image: nil)
        }
        let digest: UpdateOffer.Image.Digest
        if system == .windows {
            guard let (_, list) = file(name + ".sha256"), let (_, signature) = file(name + ".sha256.sig") else {
                return UpdateOffer(version: version, image: nil)
            }
            digest = .signed(at: list, signature: signature)
        } else if let written = asset.digest {
            guard written.hasPrefix("sha256:"), let value = sha256(String(written.dropFirst(7))) else {
                return UpdateOffer(version: version, image: nil)
            }
            digest = .sha256(value)
        } else if let (_, list) = file(name + ".sha256") {
            digest = .listed(at: list)
        } else {
            return UpdateOffer(version: version, image: nil)
        }
        return UpdateOffer(version: version, image: .init(name: name, url: url, size: asset.size, digest: digest))
    }

    /// The digest of `name` in what `shasum -a 256` writes: "<digest>  <name>".
    public static func digest(of name: String, in list: Data) -> String? {
        for line in String(decoding: list, as: UTF8.self).split(whereSeparator: \.isNewline) {
            let words = line.split(separator: " ", maxSplits: 1, omittingEmptySubsequences: true)
            guard words.count == 2, words[1].trimmingCharacters(in: CharacterSet(charactersIn: " *")) == name else { continue }
            return sha256(String(words[0]))
        }
        return nil
    }

    private static func sha256(_ text: String) -> String? {
        let text = text.lowercased()
        return text.utf8.count == 64 && text.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) } ? text : nil
    }
}
