import Foundation
import Testing
import VersaillesCore
@testable import VersaillesRuntime

struct UpdateFeedTests {
    private static let digest = String(repeating: "ab", count: 32)
    private static let files = "https://github.com/graseeel/Versailles/releases/download"
    private static let newFiles = "https://github.com/Grasel-Labs/Versailles/releases/download"

    private func feed(tag: String = "v0.2.2", name: String = "Versailles-0.2.2.dmg", url: String? = nil, size: Int = 12,
                      digest: String? = "sha256:" + digest, extra: String = "", assets: String = "") -> Data {
        let url = url ?? "\(Self.files)/\(tag)/\(name)"
        let digest = digest.map { "\"\($0)\"" } ?? "null"
        return Data("""
        {"tag_name": "\(tag)", \(extra) "body": "x", "assets": [
          {"name": "\(name)", "size": \(size), "digest": \(digest), "browser_download_url": "\(url)"}\(assets)]}
        """.utf8)
    }

    @Test func versionsCompareAsNumbers() throws {
        let order = try ["0.1.9", "0.2.0", "0.2.9", "0.2.10", "0.10.0", "1.0.0"].map { try #require(AppVersionNumber($0)) }
        #expect(order == order.shuffled().sorted())
        #expect(AppVersionNumber("v0.2.10") == order[3])
        for odd in ["", "dev", "1.2", "1.2.3.4", "0.3.0-beta", "0.3.0-rc.1", "1..2", "-1.0.0", "+1.0.0", "1.0.٣", "vv1.0.0", "1.0.0 "] {
            #expect(AppVersionNumber(odd) == nil, "\(odd)")
        }
    }

    @Test func theLatestReleaseIsOffered() throws {
        let offer = try #require(try UpdateFeed.offer(from: feed(), source: .gitHub, on: .mac))
        #expect(offer.version.description == "0.2.2")
        #expect(offer.image?.size == 12 && offer.image?.digest == .sha256(Self.digest))
        #expect(UpdateSource.page(of: offer.version).absoluteString.hasSuffix("/Versailles/releases/tag/v0.2.2"))
    }

    @Test func previewsAndDraftsAreIgnored() throws {
        #expect(try UpdateFeed.offer(from: feed(tag: "v0.3.0-beta"), source: .gitHub, on: .mac) == nil)
        #expect(try UpdateFeed.offer(from: feed(extra: "\"prerelease\": true,"), source: .gitHub, on: .mac) == nil)
        #expect(try UpdateFeed.offer(from: feed(extra: "\"draft\": true,"), source: .gitHub, on: .mac) == nil)
        #expect(throws: (any Error).self) { try UpdateFeed.offer(from: Data("<html>".utf8), source: .gitHub, on: .mac) }
    }

    /// The version is told, and the person downloads it from the page.
    @Test func whatCannotBeTrustedIsOnlyMentioned() throws {
        let strange = [
            feed(url: "https://example.com/graseeel/Versailles/releases/download/v0.2.2/Versailles-0.2.2.dmg"),
            feed(url: "https://github.com/other/Versailles/releases/download/v0.2.2/Versailles-0.2.2.dmg"),
            feed(url: "https://github.com/graseeel/Versailles/releases/download/v0.2.1/Versailles-0.2.2.dmg"),
            feed(url: "http://github.com/graseeel/Versailles/releases/download/v0.2.2/Versailles-0.2.2.dmg"),
            feed(url: "file:///tmp/Versailles-0.2.2.dmg"),
            feed(name: "Other.dmg"), feed(size: 0), feed(size: 1 << 40), feed(digest: nil),
            feed(digest: "md5:abc"), feed(digest: "sha256:abc"),
        ]
        for data in strange {
            let offer = try #require(try UpdateFeed.offer(from: data, source: .gitHub, on: .mac))
            #expect(offer.version.description == "0.2.2" && offer.image == nil)
        }
    }

    @Test func theDigestMayComeInItsOwnFile() throws {
        let list = "\(Self.files)/v0.2.2/Versailles-0.2.2.dmg.sha256"
        let asset = ", {\"name\": \"Versailles-0.2.2.dmg.sha256\", \"size\": 90, \"browser_download_url\": \"\(list)\"}"
        let offer = try UpdateFeed.offer(from: feed(digest: nil, assets: asset), source: .gitHub, on: .mac)
        #expect(offer?.image?.digest == .listed(at: try #require(URL(string: list))))
        let written = Data("\(Self.digest)  Versailles-0.2.2.dmg\n".utf8)
        #expect(UpdateFeed.digest(of: "Versailles-0.2.2.dmg", in: written) == Self.digest)
        #expect(UpdateFeed.digest(of: "Versailles-0.2.3.dmg", in: written) == nil)
        #expect(UpdateFeed.digest(of: "Versailles-0.2.2.dmg", in: Data("abc  Versailles-0.2.2.dmg".utf8)) == nil)
    }

    @Test func onlyGitHubAddressesPass() throws {
        for good in ["https://api.github.com/repositories/1/releases/latest", "https://github.com/a/b",
                     "https://release-assets.githubusercontent.com/x?sig=1"] {
            #expect(UpdateSource.gitHub.allows(try #require(URL(string: good))), "\(good)")
        }
        for bad in ["http://api.github.com/x", "https://github.com.example.com/x", "https://evilgithubusercontent.com/x",
                    "https://user:pass@github.com/x", "https://github.com:8443/x", "https://127.0.0.1/x", "file:///etc/hosts",
                    "https://example.com/github.com"] {
            #expect(!UpdateSource.gitHub.allows(try #require(URL(string: bad))), "\(bad)")
        }
    }

    @Test func windowsLooksForItsOwnInstallerAndItsSignature() throws {
        let files = Self.files
        let name = "Versailles-Setup-0.2.2.exe"
        let setup = "\(files)/v0.2.2/\(name)"
        let list = setup + ".sha256", signature = list + ".sig"
        let data = Data("""
        {"tag_name": "v0.2.2", "assets": [
          {"name": "\(name)", "size": 12, "digest": null, "browser_download_url": "\(setup)"},
          {"name": "\(name).sha256", "size": 90, "browser_download_url": "\(list)"},
          {"name": "\(name).sha256.sig", "size": 70, "browser_download_url": "\(signature)"}]}
        """.utf8)
        let offer = try #require(try UpdateFeed.offer(from: data, source: .gitHub, on: .windows))
        #expect(offer.image?.name == name)
        #expect(offer.image?.digest == .signed(at: try #require(URL(string: list)), signature: try #require(URL(string: signature))))
        #expect(UpdateFeed.fileName(of: try #require(AppVersionNumber("0.2.2")), on: .mac) == "Versailles-0.2.2.dmg")
    }

    /// The Mac never sees a signed list, so the key of the Windows updates says nothing about it.
    @Test func eachSystemTakesItsOwnFromTheSameRelease() throws {
        let setup = "Versailles-Setup-0.2.2.exe"
        let others = ["Versailles-0.2.2.dmg.sha256", setup, setup + ".sha256", setup + ".sha256.sig"].map {
            #", {"name": "\#($0)", "size": 34, "browser_download_url": "\#(Self.files)/v0.2.2/\#($0)"}"#
        }.joined()
        for digest in ["sha256:" + Self.digest, nil] {
            let release = feed(digest: digest, assets: others)
            let mac = try #require(try UpdateFeed.offer(from: release, source: .gitHub, on: .mac)?.image)
            #expect(mac.name == "Versailles-0.2.2.dmg" && mac.size == 12)
            #expect(try mac.digest == (digest == nil ? .listed(at: #require(URL(string: mac.url.absoluteString + ".sha256")))
                                                    : .sha256(Self.digest)))
            let windows = try #require(try UpdateFeed.offer(from: release, source: .gitHub, on: .windows)?.image)
            #expect(windows.name == setup && windows.size == 34)
            guard case .signed = windows.digest else { Issue.record("not signed"); continue }
        }
    }

    /// The person was told of a new version and found nothing to install in it.
    @Test func aReleaseOnlyForTheMacIsNoVersionForWindows() throws {
        let noFiles = Data(#"{"tag_name": "v0.2.2"}"#.utf8), empty = Data(#"{"tag_name": "v0.2.2", "assets": []}"#.utf8)
        let olderSetup = feed(name: "Versailles-Setup-0.2.1.exe")
        for data in [feed(), noFiles, empty, olderSetup] {
            #expect(try UpdateFeed.offer(from: data, source: .gitHub, on: .windows) == nil)
        }
        #expect(try UpdateFeed.offer(from: feed(), source: .gitHub, on: .mac)?.image != nil)
        for data in [noFiles, empty, olderSetup] {
            let offer = try #require(try UpdateFeed.offer(from: data, source: .gitHub, on: .mac), "the Mac still tells it")
            #expect(offer.version.description == "0.2.2" && offer.image == nil)
        }
    }

    /// The person can still get it from the page.
    @Test func aWindowsInstallerThatCannotBeCheckedIsOnlyMentioned() throws {
        let name = "Versailles-Setup-0.2.2.exe", list = "\(Self.files)/v0.2.2/\(name).sha256"
        let listed = #", {"name": "\#(name).sha256", "size": 90, "browser_download_url": "\#(list)"}"#
        for data in [feed(name: name), feed(name: name, assets: listed), feed(name: name, size: 0),
                     feed(name: name, url: "https://example.com/\(name)")] {
            let offer = try #require(try UpdateFeed.offer(from: data, source: .gitHub, on: .windows))
            #expect(offer.version.description == "0.2.2" && offer.image == nil)
        }
    }

    @Test func aTestFeedIsOnlyOfThisMac() throws {
        for good in ["/tmp/feed.json", "file:///tmp/feed.json", "http://127.0.0.1:8000/feed.json", "http://localhost/feed.json"] {
            let source = try #require(UpdateSource(localFeed: good), "\(good)")
            #expect(source.isLocal)
            #expect(!source.allows(try #require(URL(string: "https://github.com/graseeel/Versailles"))))
        }
        for bad in ["https://example.com/feed.json", "http://192.168.0.2/feed.json", "feed.json", "", "ftp://localhost/x",
                    "http://localhost.example.com/x", "file://server/feed.json"] {
            #expect(UpdateSource(localFeed: bad) == nil, "\(bad)")
        }
        let source = try #require(UpdateSource(localFeed: "/tmp/feed.json"))
        let offer = try UpdateFeed.offer(from: feed(url: "file:///tmp/Versailles-0.2.2.dmg"), source: source, on: .mac)
        #expect(offer?.image?.url.isFileURL == true)
        #expect(try UpdateFeed.offer(from: feed(), source: source, on: .mac)?.image == nil, "a local feed brings nothing from outside")
    }

    @Test func looksOnceADay() throws {
        let suite = "Versailles.UpdateFeedTests." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = UpdateSettings(defaults: defaults), now = Date()
        #expect(settings.automatic && settings.isDue(at: now))
        settings.lastCheck = now
        #expect(!settings.isDue(at: now.addingTimeInterval(3_600)) && settings.isDue(at: now.addingTimeInterval(86_400)))
        #expect(settings.isDue(at: now.addingTimeInterval(-3_600)), "the clock went back")
        settings.automatic = false
        settings.announced = AppVersionNumber("0.2.2")
        settings.updatedTo = AppVersionNumber("0.2.2")
        #expect(!UpdateSettings(defaults: defaults).automatic && UpdateSettings(defaults: defaults).announced?.patch == 2)
        settings.updatedTo = nil
        #expect(UpdateSettings(defaults: defaults).updatedTo == nil)
    }

    @Test func theLatestReleaseAtTheNewProjectAddressIsOfferedOnMac() throws {
        let url = "\(Self.newFiles)/v0.2.2/Versailles-0.2.2.dmg"
        let offer = try #require(try UpdateFeed.offer(from: feed(url: url), source: .gitHub, on: .mac))
        #expect(offer.image?.url.absoluteString == url)
        #expect(offer.image?.digest == .sha256(Self.digest))
    }

    @Test func theLatestReleaseAtTheNewProjectAddressIsSignedOnWindows() throws {
        let name = "Versailles-Setup-0.2.2.exe"
        let setup = "\(Self.newFiles)/v0.2.2/\(name)"
        let list = setup + ".sha256", signature = list + ".sig"
        let assets = ", {\"name\": \"\(name).sha256\", \"size\": 90, \"browser_download_url\": \"\(list)\"}, {\"name\": \"\(name).sha256.sig\", \"size\": 70, \"browser_download_url\": \"\(signature)\"}"
        let data = feed(name: name, url: setup, digest: nil, assets: assets)
        let offer = try #require(try UpdateFeed.offer(from: data, source: .gitHub, on: .windows))
        #expect(offer.image?.name == name)
        #expect(offer.image?.digest == .signed(at: try #require(URL(string: list)), signature: try #require(URL(string: signature))))
    }

    @Test func releaseAssetsMayBeOnEitherProjectAddress() throws {
        let name = "Versailles-Setup-0.2.2.exe"
        let setup = "\(Self.files)/v0.2.2/\(name)"
        let list = "\(Self.newFiles)/v0.2.2/\(name).sha256"
        let signature = "\(Self.files)/v0.2.2/\(name).sha256.sig"
        let assets = ", {\"name\": \"\(name).sha256\", \"size\": 90, \"browser_download_url\": \"\(list)\"}, {\"name\": \"\(name).sha256.sig\", \"size\": 70, \"browser_download_url\": \"\(signature)\"}"
        let data = feed(name: name, url: setup, digest: nil, assets: assets)
        let offer = try #require(try UpdateFeed.offer(from: data, source: .gitHub, on: .windows))
        #expect(offer.image != nil)
    }

    @Test func onlyExactProjectReleaseFileAddressesAreAccepted() throws {
        let version = "v0.2.2", name = "Versailles-0.2.2.dmg"
        let rejected = [
            "https://github.com/Grasel-Labs/Versailles2/releases/download/\(version)/\(name)",
            "https://github.com/grasel-labs-x/Versailles/releases/download/\(version)/\(name)",
            "https://github.com/outro/Versailles/releases/download/\(version)/\(name)",
            "https://github.com/evil/Grasel-Labs/Versailles/releases/download/\(version)/\(name)",
            "http://github.com/Grasel-Labs/Versailles/releases/download/\(version)/\(name)",
            "https://example.com/Grasel-Labs/Versailles/releases/download/\(version)/\(name)",
            "https://github.com/Grasel-Labs/Versailles/releases/download/v0.2.1/\(name)",
            "https://github.com/Grasel-Labs/Versailles/releases/download/\(version)/Other.dmg",
            "https://github.com/Grasel-Labs/Versailles/releases/download/\(version)/../\(name)",
            "https://github.com/Grasel-Labs/Versailles/releases/download/\(version)/Versailles-0.2.2%2Fdmg"
        ]
        for url in rejected {
            let offer = try #require(try UpdateFeed.offer(from: feed(url: url), source: .gitHub, on: .mac))
            #expect(offer.image == nil)
        }
    }
}
