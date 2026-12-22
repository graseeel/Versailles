import Testing
@testable import VersaillesMac

@Suite("Calls and games are not music")
struct CallsAndGamesAreNotMusicTests {
    private func counts(_ bundle: String?, category: String? = nil, path: String? = nil, capturing: Bool = false) -> Bool {
        CoreAudioPlaybackProbe.countsAsMedia(bundleID: bundle, category: category, path: path, capturing: capturing)
    }

    @Test func onlyPlayersCount() {
        #expect(counts("com.spotify.client", category: "public.app-category.music"))
        #expect(counts("com.google.Chrome.helper"))
        #expect(counts(nil))
        #expect(!counts("us.zoom.xos"))
        #expect(!counts("com.microsoft.teams2.modulehost"))
        #expect(!counts("com.google.Chrome.helper", capturing: true))
        #expect(!counts("com.example.chess", category: "public.app-category.board-games"))
        #expect(!counts(nil, path: "/Users/x/Library/Application Support/Steam/steamapps/common/G/G.app"))
    }
}
