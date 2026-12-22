import Foundation
import Testing
@testable import VersaillesMac

@Suite("Personal words")
struct PersonalWordsTests {
    @Test func cleansSpacesEmptyEntriesAndRepetitions() {
        let list = PersonalWords(["  GitHub ", "", "   ", "github", "Go \n Easy", "Müller", "muller", "…"])
        #expect(list.words == ["GitHub", "Go Easy", "Müller"])
    }

    @Test func keepsTheFirstHundredAndNoSentences() {
        let list = PersonalWords([String(repeating: "a", count: 61)] + (1...150).map { "Nome\($0)" })
        #expect(list.words.count == 100)
        #expect(list.words.first == "Nome1")
        #expect(list.words.last == "Nome100")
    }

    @Test func staysInTheDefaultsGiven() throws {
        let name = "PersonalWordsTests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        #expect(PersonalWords.load(from: defaults).isEmpty)
        PersonalWords(["GitHub", "Slack"]).save(in: defaults)
        #expect(PersonalWords.load(from: defaults).words == ["GitHub", "Slack"])
        PersonalWords().save(in: defaults)
        #expect(defaults.object(forKey: PersonalWords.defaultsKey) == nil)
    }

    @Test func printingTheListNeverShowsAWord() {
        let list = PersonalWords(["Kowalski"])
        var dumped = ""
        dump(list, to: &dumped)
        for text in ["\(list)", String(reflecting: list), String(describing: Optional(list)), dumped] {
            #expect(!text.contains("Kowalski"))
        }
    }
}
