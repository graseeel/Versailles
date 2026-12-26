import Foundation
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

    /// The other question, whether a voice in the microphone may have come out of this Mac, leaves nothing out.
    @Test func everyOtherProcessIsHeard() {
        func hears(pid: pid_t?, running: Bool, as question: CoreAudioPlaybackProbe.Question) -> Bool {
            CoreAudioPlaybackProbe.counts(.init(pid: { pid }, isRunning: running), as: question, ownPID: 7) { _ in
                counts("us.zoom.xos", capturing: true)
            }
        }
        #expect(!hears(pid: 9, running: true, as: .media), "a call is nothing to pause")
        #expect(hears(pid: 9, running: true, as: .anySound))
        #expect(hears(pid: nil, running: true, as: .anySound))
        #expect(!hears(pid: 9, running: false, as: .anySound))
        #expect(!hears(pid: 7, running: true, as: .anySound), "the assistant's own voice")
    }

    /// It is asked of every process of the Mac, every second for as long as the app waits for its name: who a process is matters
    /// only while it plays.
    @Test func aProcessThatPlaysNothingIsNotAskedWhoItIs() {
        var asked = 0
        func hears(running: Bool) -> Bool {
            CoreAudioPlaybackProbe.counts(.init(pid: { asked += 1; return 9 }, isRunning: running), as: .anySound, ownPID: 7) { _ in true }
        }
        #expect(!hears(running: false))
        #expect(asked == 0)
        #expect(hears(running: true))
        #expect(asked == 1)
    }
}
