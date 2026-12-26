import Foundation
import Testing
import VersaillesCore
@testable import VersaillesRuntime

/// Everything the model is told, in the words of this system: on Windows no hint names the Mac's keys or apps, and
/// renaming is never told with Return (there it opens the file). On the Mac not one letter changes.
@Suite("Model texts by system")
struct ModelTextsBySystemTests {
    private static let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/Sao_Paulo") ?? .gmt
        return calendar
    }()
    private static let now = Date(timeIntervalSince1970: 1_798_131_900)

    /// Words of the other system that no Windows text may carry.
    private static let forbidden: [String] = [
        #"\\bcmd\\b"#, #"\\boption\\b"#, #"finder"#, #"\\bnotes\\b"#, #"reminders"#, #"spotlight"#, #"\\bdock\\b"#,
        #"maps\\.apple\\.com"#, #"\\bmac\\b"#, #"⌘"#,
    ]

    private func foundForbidden(in text: String) -> String? {
        let lowered = text.lowercased()
        return Self.forbidden.first { lowered.range(of: $0, options: .regularExpression) != nil }
    }

    private func note(_ request: String, isWindows: Bool, isInAField: Bool = true) -> String? {
        RequestHints.note(for: request, isInAField: isInAField, on: isWindows ? .windows : .mac, now: Self.now, calendar: Self.calendar)
    }

    private func prompt(_ request: String, isWindows: Bool, goesOn: GoingOn? = nil) -> String {
        var transcript = PlannerTestFixtures.transcript(request)
        transcript.goesOn = goesOn
        return PlannerPromptBuilder(configuration: PlannerPromptConfiguration(isWindows: isWindows, isLinux: false))
            .makeRequest(transcript: transcript, snapshot: PlannerTestFixtures.snapshot())
            .messages.flatMap(\.content).compactMap { if case let .text(text) = $0 { text } else { nil } }.joined()
    }

    /// One request per hint the model can be given, in both languages.
    private static let corpus: [String] = [
        "copia o título", "copy the headline", "salva o link nas notas", "Save the link in my notes.",
        "escreve um e-mail pro Rafael", "write an email to Sam", "convida a Luísa", "invite Sam to it",
        "me lembra de pagar o aluguel amanhã", "remind me to call the bank tomorrow",
        "me lembra de comprar pão", "remind me to buy bread", "me lembra daqui a vinte minutos", "wake me up at seven",
        "marca dentista na sexta às três", "procura o e-mail da Ana", "find the email from Sam",
        "Como eu chego na rodoviária?", "how do I get to the station?",
        "renomeia o contrato pra contrato assinado", "rename the file to final report",
        "põe um título no começo", "add a title at the top",
        "anota quanto custa a obra e quem escreveu", "jot down when it starts",
        "escreve oi, tudo bem?", "write the total",
        "escreve um aviso pros moradores dizendo que a água vai faltar na quinta", "que horas são",
    ]

    @Test("No Windows hint speaks of the Mac's keys, apps or maps")
    func windowsHintsAreClean() {
        for request in Self.corpus {
            for inField in [true, false] {
                let hint = note(request, isWindows: true, isInAField: inField)
                if let hint, let found = foundForbidden(in: hint) {
                    Issue.record("Windows hint for \"\(request)\" (in a field: \(inField)) contains \"\(found)\": \(hint)")
                }
            }
        }
    }

    @Test("No Windows prompt speaks of them either, the fixed text and the way out included")
    func windowsPromptsAreClean() {
        for request in Self.corpus {
            let told = prompt(request, isWindows: true)
            if let found = foundForbidden(in: told) {
                Issue.record("Windows prompt for \"\(request)\" contains \"\(found)\"")
            }
            let perhaps = prompt(request, isWindows: true, goesOn: .perhaps)
            if let found = foundForbidden(in: perhaps) {
                Issue.record("Windows prompt (words with no name) for \"\(request)\" contains \"\(found)\"")
            }
        }
    }

    @Test("Renaming on Windows is F2, the name with no extension, then Enter")
    func renamingOnWindows() {
        for request in ["renomeia o contrato pra contrato assinado", "rename the file to final report"] {
            let hint = note(request, isWindows: true)
            #expect(hint == "To rename a file: click it, press f2, type only the new name, with no extension (File Explorer keeps it), press enter.",
                    "\(hint ?? "")")
        }
    }

    @Test("A reminder on Windows is made in Microsoft To Do, waking up in the Clock")
    func remindersOnWindows() {
        let timed = note("me lembra de pagar o aluguel amanhã", isWindows: true)
        #expect(timed?.contains("made in the Microsoft To Do app: open it, never a site.") == true, "\(timed ?? "")")
        #expect(timed?.contains("do not press enter") == true, "\(timed ?? "")")
        let untimed = note("me lembra de comprar pão", isWindows: true)
        #expect(untimed == "This is a reminder, made in the Microsoft To Do app: open it, never a site. Never say you cannot.", "\(untimed ?? "")")
        #expect(note("me lembra daqui a vinte minutos", isWindows: true)?.contains("timer of the Clock app") == true)
        #expect(note("wake me up at seven", isWindows: true)?.contains("alarm of the Clock app") == true)
    }

    @Test("The way on Windows is Google Maps, and one's own things are looked for in Windows apps")
    func placesOnWindows() {
        let way = note("Como eu chego na rodoviária?", isWindows: true)
        #expect(way == "Google Maps shows the way to a place, from where the user is: open-url https://www.google.com/maps/dir/?api=1&destination=NAME+OF+PLACE (&origin=FROM only if they say from where). Never ask where they are, never search the web.",
                "\(way ?? "")")
        let theirs = note("procura o e-mail da Ana", isWindows: true)
        #expect(theirs?.contains("(or Mail, Microsoft To Do, Photos, File Explorer: the app that keeps it)") == true, "\(theirs ?? "")")
    }

    @Test("A new note on Windows opens Notepad, or the note app already open, with ctrl+n")
    func newNoteOnWindows() {
        for inField in [true, false] {
            let hint = note("anota quanto custa a obra e quem escreveu", isWindows: true, isInAField: inField)
            #expect(hint?.contains("open Notepad (or the note app already open, such as OneNote) and press ctrl+n") == true,
                    "\(hint ?? "") (in a field: \(inField))")
        }
        let nowhere = note("escreve oi, tudo bem?", isWindows: true, isInAField: false)
        #expect(nowhere?.contains("open Notepad (or the note app already open, such as OneNote) and press ctrl+n, then type") == true,
                "\(nowhere ?? "")")
    }

    @Test("The top of a text on Windows is ctrl+home, and taking back is ctrl+z")
    func keysOnWindows() {
        #expect(note("põe um título no começo", isWindows: true)?.contains("press ctrl+home, then type") == true)
        #expect(prompt("e amanhã?", isWindows: true, goesOn: .perhaps).contains("press ctrl+z") == true)
        #expect(prompt("e amanhã?", isWindows: false, goesOn: .perhaps).contains("press cmd+z") == true)
    }

    @Test("In both systems the model answers in the language the person asked in")
    func answerLanguageOnBoth() {
        for windows in [true, false] {
            #expect(prompt("what time is it", isWindows: windows).contains("Ask in the user's language."))
            #expect(prompt("que horas são", isWindows: windows).contains("Ask in the user's language."))
        }
    }

    @Test("What is told after a step names this system's keys")
    func afterStepNotes() {
        #expect(EndCheck.Doubt.nothingCopied.note(on: .windows).contains("(or ctrl+a in its field), press ctrl+c, then go on."))
        #expect(EndCheck.Doubt.nothingCopied.note(on: .mac) == "Nothing was copied: the clipboard is as it was, because one click or two select no whole text. x3 may be written too, and does: click @eN x3 on the text (or cmd+a in its field), press cmd+c, then go on.")
        #expect(EndCheck.Doubt.nothingWritten(pasted: true).note(on: .windows).hasPrefix("ctrl+v went to the app in front"))
        #expect(EndCheck.Doubt.nothingWritten(pasted: true).note(on: .windows).contains("then press ctrl+v."))
        #expect(EndCheck.Doubt.nothingWritten(pasted: true).note(on: .mac).hasPrefix("cmd+v went to the app in front"))
        for doubt in [EndCheck.Doubt.nothingCopied, .nothingWritten(pasted: true), .nothingWritten(pasted: false), .saveStillAsked,
                      .nothingChanged, .noTimeOnReminder, .unseen, .offered("Quer?"), .offeredMore("Quer?")] {
            if let found = foundForbidden(in: doubt.note(on: .windows)) {
                Issue.record("Windows after-step note contains \"\(found)\": \(doubt.note(on: .windows))")
            }
        }
        #expect(NewItemPlace.pageMayNote(kind: .note, maker: "Notas", on: .windows).contains("make a new one there with ctrl+n"))
        #expect(NewItemPlace.pageMayNote(kind: .note, maker: "Notas", on: .mac).contains("make a new one there with cmd+n"))
        #expect(PlannerRoundPolicy.newItemFirstNote(kind: .note, refusedVerb: "type", on: .windows).contains("usually press ctrl+n"))
        #expect(PlannerRoundPolicy.newItemFirstNote(kind: .note, refusedVerb: "type", on: .mac).contains("usually press cmd+n"))
        #expect(SessionCoordinator.missingItemNote(application: "Ardia", kind: .note, maker: "Notas", on: .windows).contains("make a new one there with ctrl+n"))
        #expect(SessionCoordinator.missingItemNote(application: "Ardia", kind: .note, maker: "Notas", on: .mac).contains("make a new one there with cmd+n"))
    }

    @Test("On the Mac not one letter changes")
    func macUnchanged() {
        #expect(note("copia o título", isWindows: false) == "cmd+c copies only what is selected, and one click or two select no whole text. x3 may be written too, and does: click @eN x3 on the text, then press cmd+c. For the address of the page: press cmd+l, then press cmd+c.")
        #expect(note("salva o link nas notas", isWindows: false)?.contains("first press cmd+l and press cmd+c, then open the app to keep it in and stop without done") == true)
        #expect(note("escreve um e-mail pro Rafael", isWindows: false)?.contains("type it there, the Mac completes it.") == true)
        #expect(note("me lembra de comprar pão", isWindows: false) == "This is a reminder, made in the Reminders app: open it, never a site. Never say you cannot.")
        #expect(note("Como eu chego na rodoviária?", isWindows: false) == "Maps shows the way to a place, from where the user is: open-url https://maps.apple.com/?daddr=NAME+OF+PLACE (&saddr=FROM only if they say from where). Never ask where they are, never search the web.")
        #expect(note("renomeia o contrato pra contrato assinado", isWindows: false) == "To rename a file: click it, press return, type only the new name, with no extension (the Finder keeps it), press return.")
        #expect(note("põe um título no começo", isWindows: false)?.contains("press cmd+up, then type") == true)
        #expect(note("procura o e-mail da Ana", isWindows: false)?.contains("open \"Calendar\" (or Mail, Messages, Reminders, Notes, Photos, Finder: the app that keeps it)") == true)
        #expect(note("anota quanto custa a obra e quem escreveu", isWindows: false)?.hasSuffix("open the notes app and press cmd+n.") == true)
    }
}
