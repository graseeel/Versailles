import Foundation
import Testing
import VersaillesRuntime
@testable import VersaillesMac

@Suite("Personal words editor") @MainActor
struct PersonalWordsEditorTests {
    private final class Store {
        let name = "Versailles.PersonalWordsEditorTests." + UUID().uuidString
        let defaults: UserDefaults
        var saved: [String] { PersonalWords.load(from: defaults).words }

        init(_ words: [String] = []) throws {
            defaults = try #require(UserDefaults(suiteName: name))
            PersonalWords(words).save(in: defaults)
        }

        deinit { UserDefaults.standard.removePersistentDomain(forName: name) }
    }

    private static let hundred = (1...100).map { "Nome\($0)" }

    @Test func eachWordIsSavedAsSoonAsItGoesIn() throws {
        let store = try Store()
        var editor = PersonalWordsEditor(store: store.defaults)
        editor.draft = "  GitHub "
        #expect(store.saved.isEmpty)
        #expect(editor.add().added == ["GitHub"])
        #expect(editor.draft.isEmpty)
        #expect(store.saved == ["GitHub"])
        editor.draft = "Go   Easy"
        editor.add()
        #expect(store.saved == ["GitHub", "Go Easy"])
        #expect(editor.shown == ["Go Easy", "GitHub"], "the newest is beside the field")
        #expect(PersonalWordsEditor(store: store.defaults).list == editor.list)
    }

    @Test(arguments: ["a, b,c", "a\nb\r\nc\n", ",a,, b ,\n c,"])
    func commasAndLinesSeparateWords(pasted: String) throws {
        let store = try Store()
        var editor = PersonalWordsEditor(store: store.defaults)
        editor.draft = pasted
        #expect(editor.draftHasSeparator)
        #expect(editor.add() == .init(added: ["a", "b", "c"]))
        #expect(store.saved == ["a", "b", "c"])
    }

    @Test func anEmptyFieldAddsNothingAndSaysNothing() throws {
        let store = try Store()
        var editor = PersonalWordsEditor(store: store.defaults)
        for blank in ["", "   ", ",", " , \n "] {
            editor.draft = blank
            #expect(editor.add() == .init())
            #expect(editor.draft.isEmpty && editor.refusal == nil)
        }
        #expect(store.defaults.object(forKey: PersonalWords.defaultsKey) == nil)
    }

    @Test func aRepeatedWordLightsTheOneAlreadyThereUntilTheNextIsWritten() throws {
        let store = try Store(["Müller", "Slack"])
        var editor = PersonalWordsEditor(store: store.defaults)
        editor.draft = "MULLER"
        #expect(editor.add() == .init(repeated: ["Müller"]))
        #expect(editor.repeated == ["Müller"])
        #expect(editor.draft.isEmpty && editor.refusal == nil)
        #expect(store.saved == ["Müller", "Slack"])
        editor.draft = "Z"
        #expect(editor.repeated.isEmpty)
        // Twice in one paste is not a word that was already there.
        editor.draft = "Zoë, zoe"
        #expect(editor.add() == .init(added: ["Zoë"]))
    }

    @Test func aWordThatCannotGoInStaysInTheFieldWithTheReason() throws {
        let store = try Store()
        var editor = PersonalWordsEditor(store: store.defaults)
        let long = String(repeating: "a", count: 61)
        editor.draft = long
        editor.add()
        #expect(editor.refusal == .init(problem: .tooLong, count: 1))
        #expect(editor.draft == long)
        editor.draft = String(long.dropLast())
        #expect(editor.refusal == nil)
        editor.add()
        #expect(store.saved == [String(long.dropLast())])

        editor.draft = "…, Slack, \(long)"
        #expect(editor.add() == .init(added: ["Slack"], refusal: .init(problem: .noLetter, count: 2)))
        #expect(editor.draft == "…")
    }

    @Test func atTheLimitTheListStopsAndSaysHowManyWereLeftOut() throws {
        let store = try Store(Array(Self.hundred.dropLast()))
        var editor = PersonalWordsEditor(store: store.defaults)
        #expect(!editor.isFull)
        editor.draft = "Zoë, Slack, GitHub"
        #expect(editor.add() == .init(added: ["Zoë"], refusal: .init(problem: .full, count: 2)))
        #expect(editor.isFull && editor.draft.isEmpty)
        #expect(store.saved.count == 100)
        editor.remove("Zoë")
        #expect(!editor.isFull && editor.refusal == nil)
    }

    @Test func backspaceTakesTheNewestOnlyWithTheFieldEmpty() throws {
        let store = try Store(["GitHub", "Slack"])
        var editor = PersonalWordsEditor(store: store.defaults)
        editor.draft = "x"
        #expect(editor.removeNewest() == nil)
        editor.draft = ""
        #expect(editor.removeNewest() == "Slack")
        #expect(editor.removeNewest() == "GitHub")
        #expect(editor.removeNewest() == nil)
        #expect(store.defaults.object(forKey: PersonalWords.defaultsKey) == nil)
    }

    @Test func deletingTheSelectedWordSelectsTheOneInItsPlace() throws {
        let store = try Store(["a", "b", "c"])
        var editor = PersonalWordsEditor(store: store.defaults)
        #expect(editor.removeSelected() == nil)
        editor.selectSomething()
        #expect(editor.selected == "c")
        editor.moveSelection(-1)
        #expect(editor.selected == "c")
        editor.moveSelection(1)
        #expect(editor.removeSelected() == "b")
        #expect(editor.selected == "a")
        #expect(editor.removeSelected() == "a")
        #expect(editor.selected == "c")
        #expect(editor.removeSelected() == "c")
        #expect(editor.selected == nil)
        #expect(store.saved.isEmpty)
    }

    @Test func aLongListShowsTheNewestAndBringsAHiddenRepeatedOneForward() throws {
        let store = try Store(Self.hundred)
        var editor = PersonalWordsEditor(store: store.defaults)
        #expect(editor.hasMore)
        #expect(editor.shown.count == PersonalWordsEditor.shownAtFirst)
        #expect(editor.shown.first == "Nome100")
        editor.remove("Nome100")
        editor.draft = "nome1"
        editor.add()
        #expect(editor.shown.first == "Nome1")
        #expect(editor.shown.count == PersonalWordsEditor.shownAtFirst + 1)
        editor.showsAll = true
        #expect(editor.shown.count == 99)
        #expect(editor.shown.last == "Nome1")
    }

    @Test func copyFollowsTheSystemLanguage() {
        let pt = PersonalWordsCopy(preferredLanguages: ["pt-BR"]), en = PersonalWordsCopy(preferredLanguages: ["en-US"])
        #expect(pt.title == "Palavras que você usa")
        #expect(en.title == "Words you use")
        #expect(pt.detail == "Nomes que o Versailles costuma ouvir errado, como GitHub ou um sobrenome. Ficam só neste Mac.")
        #expect(en.detail == "Names Versailles tends to mishear, like GitHub or a surname. They stay on this Mac.")
        #expect(pt.chip("GitHub") == "GitHub, remover")
        #expect(en.chip("GitHub") == "GitHub, remove")
        #expect(pt.message(.init(problem: .tooLong, count: 1)) == "Comprida demais: use até 60 letras.")
        #expect(pt.message(.init(problem: .full, count: 1)) == "Uma não entrou. São até 100 palavras. Tire uma para escrever outra.")
        #expect(en.message(.init(problem: .noLetter, count: 3)) == "3 were left out. It needs a letter or a number.")
        #expect(pt.announcement(.init()) == nil)
        #expect(pt.announcement(.init(added: ["Zoë"], repeated: ["Slack"])) == "Zoë, adicionada. Slack já está na lista.")
    }

    /// The words say who the person knows. The report is made with the log on and everything attached.
    @Test func theFailureReportAndItsLogNeverCarryTheWords() async throws {
        let store = try Store()
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let failures = FailureReportingModel(directory: directory, defaults: store.defaults, version: "1")
        await failures.update(enabled: true)
        var editor = PersonalWordsEditor(store: store.defaults)
        editor.draft = "Kowalski, Zoraide"
        editor.add()
        await failures.recordSettingsFailure(code: "settings.save")

        var draft = FailureDraft(environment: failures.environment)
        draft.comment = "It stopped listening"
        draft.includeLog = true
        draft.snapshot = try await FailureReportBuilder(store: failures.store, environment: failures.environment).makePackage()
        let report = try draft.prepare()
        #expect(report.package.errors.count == 1 && report.package.logAttachment != nil)
        var texts = [report.preview(), String(decoding: report.body, as: UTF8.self)]
        let logs = await failures.store.existingLogFileURLs()
        #expect(!logs.isEmpty)
        for url in logs { texts.append(try String(contentsOf: url, encoding: .utf8)) }
        #expect(store.saved == ["Kowalski", "Zoraide"])
        for text in texts {
            for secret in ["Kowalski", "Zoraide", PersonalWords.defaultsKey, "personalWords"] {
                #expect(!text.localizedCaseInsensitiveContains(secret))
            }
        }
    }
}
