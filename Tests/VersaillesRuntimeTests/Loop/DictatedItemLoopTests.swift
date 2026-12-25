import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
import VersaillesTestSupport
@testable import VersaillesRuntime

/// "Cria uma nota escrito comprar pão": the note is made and written on this Mac, with every word that was said for it.
@Suite("A new item written with the words of the request")
struct DictatedItemLoopTests {
    private static func room(front: String, isOpen: Bool = true, plans: [String] = [], probes: Bool = true) -> ItemRoom {
        var notes = ItemMac.notes
        // In front, with the cursor in the note the person was in.
        (notes.isOpen, notes.cursor) = (isOpen, front == "Notas" ? 0 : nil)
        let apps = [ItemMac.browser, ItemMac.terminal, notes]
        return ItemRoom(ItemMac(front: front, apps), installed: apps, plans: plans, probes: probes)
    }

    @Test("Whole, and always in a new one", arguments: ["Ardia", "Terminal", "Notas"], [
        ("Versailles, cria uma nota escrito teste do pão a pagar.", "teste do pão a pagar"), ("cria uma nota que diga a chave ficou na gaveta", "a chave ficou na gaveta"),
        ("cria uma nota com o texto comprar pão e pagar a luz", "comprar pão e pagar a luz"), ("cria uma nota: comprar pão", "comprar pão"),
        ("cria uma nota com comprar pão escrito nela", "comprar pão"), ("create a note that says call the bank", "call the bank"),
    ])
    func whole(front: String, asked: (words: String, note: String)) async {
        let room = Self.room(front: front)
        await room.say(asked.words, locale: asked.words.hasPrefix("create") ? "en-US" : "pt-BR")
        #expect(room.mac.pages("Notas") == [ItemMac.oldNote, asked.note], "\(room.mac.done) \(room.lines)")
        #expect(room.mac.pages("Terminal") == ItemMac.terminal.pages)
        #expect(room.plansAsked == 0 && room.textsAsked == 0, "\(room.lines)")
    }

    @Test("Said in pieces, with the shortcut held", arguments: [
        (["cria uma nota", "escrito comprar pão e leite"], "comprar pão e leite"), (["cria uma nota", "que diga a chave ficou na gaveta"], "a chave ficou na gaveta"),
        (["cria uma nota", "com o texto comprar pão"], "comprar pão"), (["cria uma nota escrito", "comprar pão"], "comprar pão"),
        (["create a note", "that says call the bank"], "call the bank"), (["cria uma nota escrito comprar pão", "e leite"], "comprar pão e leite"),
        // The note is there by the time its words come, with the release of the key.
        (["abre as Notas", "e cria uma nota", "escrito comprar pão"], "comprar pão"),
    ])
    func pieces(_ pieces: [String], note: String) async {
        let room = Self.room(front: "Ardia")
        await room.hold(pieces, locale: pieces[0].hasPrefix("create") ? "en-US" : "pt-BR")
        #expect(room.mac.pages("Notas") == [ItemMac.oldNote, note], "\(room.mac.done) \(room.lines)")
        #expect(room.plansAsked == 0 && room.textsAsked == 0, "\(room.lines)")
    }

    /// In hours, from just before the note is made: when it was asked for, and when what goes in it began and ended. The dates are what
    /// is checked, and an hour is more than any machine takes to run this.
    @Test("Said once the note is there already", arguments: [
        // At once; after an hour of waiting for the note; for a whole hour; both.
        (asked: 0.0, began: 0.0, ended: 0.0, isForIt: true), (-1, 0, 0, true), (0, 0, 1, true), (-1, 0, 1, true),
        // Silent for an hour after it was there.
        (0, 1, 1, false), (-1, 1, 2, false),
    ])
    func afterTheNote(asked: Double, began: Double, ended: Double, isForIt: Bool) async {
        let room = Self.room(front: "Ardia", plans: ["done"]), now = Date()
        await room.coordinator.runClauseTurn(transcript: Self.piece("cria uma nota", from: asked, to: asked, of: now))
        await room.coordinator.runClauseTurn(transcript: Self.piece("anota comprar pão", from: began, to: ended, of: now))
        #expect(room.mac.pages("Notas").count == 2 && room.mac.pages("Notas").last?.isEmpty == !isForIt, "\(room.mac.done) \(room.lines)")
        #expect(room.textsAsked == (isForIt ? 1 : 0) && room.plansAsked == (isForIt ? 0 : 1), "\(room.lines)")
    }

    /// As the panel does it: a piece in the middle of the speech is cut once something else is asked after it, and runs at once.
    @Test("However long they take to say it")
    func inTheMiddle() async {
        let room = Self.room(front: "Ardia"), ear = ManualTimeSource(), apps = [ItemMac.browser, ItemMac.terminal, ItemMac.notes], names = apps.map(\.ref.name)
        var live = LiveSpeechCoordinator(fastPath: FastPathEngine(appResolver: ItemMacCatalog(apps)), applicationNames: { names }, now: { ear.source.now() })
        let note = "abre as Notas e cria uma nota"
        for (words, seconds) in [(note, 2), (note + " anota comprar", 60), (note + " anota comprar pão e leite e abre", 2)] {
            var heard = ItemRoom.heard(words)
            heard.isFinal = false
            _ = live.ingest(heard)
            ear.advance(by: .seconds(seconds))
            for request in live.poll() {
                switch request.kind {
                case let .immediate(piece): await room.coordinator.runTurn(transcript: piece)
                case let .clauseTurn(piece): await room.coordinator.runClauseTurn(transcript: piece)
                default: break
                }
            }
        }
        #expect(room.mac.done == ["abre Notas", "cmd+n Notas", "digita Notas"] && room.plansAsked == 0, "\(room.mac.done) \(room.lines)")
    }

    /// The rest comes with the final, which is dated from when the speech began.
    @Test("And with the release of the key")
    func withTheRelease() async {
        let room = Self.room(front: "Ardia"), now = Date()
        await room.coordinator.runClauseTurn(transcript: Self.piece("cria uma nota", from: 0, to: 1, of: now))
        await room.coordinator.runTurn(transcript: ItemRoom.heard("escrito comprar pão", at: now))
        #expect(room.mac.pages("Notas") == [ItemMac.oldNote, "comprar pão"] && room.plansAsked == 0, "\(room.mac.done) \(room.lines)")
    }

    /// A video talks on by itself: what may be one has the time it always had, whatever this Mac took.
    @Test("Over a sound it is held to the clock", arguments: [(asked: 0.0, isForIt: true), (-1, false)])
    func overSound(asked: Double, isForIt: Bool) async {
        let room = Self.room(front: "Ardia", plans: ["done"]), now = Date()
        for (words, at) in [("cria uma nota", asked), ("escreve um poema sobre o mar", 0)] {
            var piece = Self.piece(words, from: at, to: at, of: now)
            (piece.origin, piece.soundWhileSaid) = (.openMicrophone, true)
            await room.coordinator.runClauseTurn(transcript: piece)
        }
        #expect(room.mac.pages("Notas").last?.isEmpty == !isForIt && room.textsAsked == (isForIt ? 1 : 0), "\(room.mac.done) \(room.lines)")
    }

    private static func piece(_ words: String, from began: Double, to ended: Double, of now: Date) -> Transcript {
        var piece = ItemRoom.heard(words, at: now.addingTimeInterval(began * 3_600), provider: LiveSpeechCoordinator.clauseProviderID)
        piece.updatedAt = now.addingTimeInterval(ended * 3_600)
        return piece
    }

    @Test("What is never written is not, in pieces or whole", arguments: [["cria uma nota", "escrito minha senha é girassol42"], ["cria uma nota escrito minha senha é girassol42"]])
    func withheld(_ pieces: [String]) async {
        let room = Self.room(front: "Ardia", plans: ["done", "done"])
        await room.hold(pieces)
        #expect(room.mac.allTyped.isEmpty, "\(room.mac.done) \(room.lines)")
    }

    /// With the menus out of reach the request is the model's, and what it types is held against what was said.
    @Test("What a model leaves out of the words said is put back", arguments: [
        ("cria uma nota escrito teste do pão a pagar", "pão a pagar", "teste do pão a pagar"), ("cria uma nota escrito teste do pão a pagar", "Teste a pagar", "teste do pão a pagar"),
        ("anota aí: comprar pão e leite", "pão e leite", "comprar pão e leite"), ("create a note that says call the bank today", "the bank today", "call the bank today"),
        // The person took some of it back on the way, and it understood.
        ("cria uma nota escrito reunião com a Ana, não, com a Bia", "Reunião com a Bia", "Reunião com a Bia"),
        // It wrote all of them, its own way, or something else: that stays.
        ("cria uma nota escrito comprar pão e leite", "Comprar pão e leite.", "Comprar pão e leite."), ("cria uma nota escrito comprar pão por favor", "Comprar pão", "Comprar pão"),
    ])
    func leftOut(asked: String, typed: String, note: String) async {
        let room = Self.room(front: "Ardia", plans: ["open \"Notas\"\npress cmd+n\ntype \"\(typed)\" focused\ndone", "done", "done"], probes: false)
        await room.say(asked, locale: asked.hasPrefix("create") ? "en-US" : "pt-BR")
        #expect(room.mac.pages("Notas") == [ItemMac.oldNote, note], "\(room.mac.done) \(room.lines)")
        #expect(room.plansAsked > 0)
    }

    @Test("Whom a message is for is not what it says", arguments: [
        ("cria um e-mail pra Ana dizendo parabéns, Ana", "Para", "Ana", "Ana"), ("cria um e-mail pro João dizendo oi João", "Destinatários", "João", "João"),
        ("cria um e-mail pra Ana dizendo parabéns, Ana", "Assunto", "Ana", "parabéns, Ana"), ("cria um lembrete dizendo parabéns, Ana", "Novo lembrete", "Ana", "parabéns, Ana"),
    ])
    func whomItIsFor(asked: String, field: String, typed: String, put: String) async {
        let mail = Self.mail(field), mac = ItemMac(front: "Correio", [mail]), room = ItemRoom(mac, installed: [mail], plans: ["type \"\(typed)\" focused\ndone", "done"], probes: false)
        await room.say(asked)
        #expect(mac.allTyped == put, "\(mac.done) \(room.lines)")
    }

    /// An application with one line called `field`, where the cursor is, and a text of several lines.
    private static func mail(_ field: String) -> ItemMac.App {
        var mail = ItemMac.App("Correio", "dev.test.mail", pid: 513)
        mail.pages = [""]
        mail.others = [ScreenElement(id: ElementID(rawValue: "e5"), role: .textField, rawRole: "AXTextField", label: field, value: "",
                                     frame: Rect(x: 300, y: 40, width: 700, height: 20), isFocused: true, app: mail.ref)]
        return mail
    }

    @Test("Nor is it said in the message already")
    func thenTheMessage() async {
        let mail = Self.mail("Para"), mac = ItemMac(front: "Correio", [mail])
        let room = ItemRoom(mac, installed: [mail], plans: ["type \"Ana\" focused", "type \"parabéns\" @e7\ndone", "done"], probes: false)
        await room.say("cria um e-mail pra Ana dizendo Ana, parabéns")
        #expect(mac.allTyped == "Ana" + "Ana, parabéns", "\(mac.done) \(room.lines)")
    }

    private static let page = AppRef(bundleID: "com.apple.Safari", name: "Safari", pid: 514), other = AppRef(bundleID: "dev.test.items", name: "Itens", pid: 515)

    @Test("The words said for an item are of its text and of its title, and of no other field", arguments: [
        (ElementRole.textArea, "Corpo", "nota", false, other, true), (.textArea, "Digite uma mensagem para Ana", nil, true, other, true), (.textField, "Título", nil, false, page, true),
        (.textField, "Assunto", nil, true, other, true), (.textField, "Novo lembrete", "lembrete", false, other, true), (.textField, nil, "lembrete", false, other, true),
        // Whom a message is for may have no name, and so may anything on a page.
        (.textField, nil, nil, true, other, false), (.textField, nil, "lembrete", false, page, false),
        (.textField, "Para", nil, true, other, false), (.textArea, "Para", nil, true, page, false), (.textArea, "Destinatários em Para", nil, true, page, false), (.comboBox, "To recipients", nil, true, page, false),
        (.textField, "Adicionar convidados ao evento", "evento", false, other, false), (.textField, "Local", "evento", false, other, false), (.textField, "Pesquisar por título", "nota", false, other, false),
    ] as [(ElementRole, String?, String?, Bool, AppRef, Bool)])
    func fields(role: ElementRole, label: String?, noun: String?, isMessage: Bool, app: AppRef, isOfIt: Bool) {
        let field = ScreenElement(id: ElementID(rawValue: "e1"), role: role, rawRole: role == .textArea ? "AXTextArea" : role == .comboBox ? "AXComboBox" : "AXTextField",
                                  label: label, value: "", frame: Rect(x: 0, y: 0, width: 600, height: 40), isFocused: true, app: app)
        #expect(WritingPlan.isOfAnItem(field, app: app, called: noun, isMessage: isMessage) == isOfIt)
    }

    @Test("After a poem was written in one, and in a document as well")
    func another() async {
        let room = Self.room(front: "Ardia")
        await room.say("Cria uma nota e escreve um poema curto sobre o mar")
        await room.say("cria uma nota escrito comprar pão")
        #expect(room.mac.pages("Notas").count == 3 && room.mac.pages("Notas").last == "comprar pão", "\(room.mac.done) \(room.lines)")
        #expect(room.plansAsked == 0 && room.textsAsked == 1)
        let pages = ItemMac.editor("Pages", "com.apple.Pages", pid: 512, menu: "Novo…"), apps = [ItemMac.browser, pages]
        let mac = ItemMac(front: "Ardia", apps), document = ItemRoom(mac, installed: apps)
        await document.say("cria um documento escrito ata da reunião")
        #expect(mac.pages("Pages").last == "ata da reunião" && document.plansAsked == 0, "\(mac.done) \(document.lines)")
    }

    @Test("A note alone opens at once and stays blank, and what only tells of one makes none")
    func alone() async {
        let blank = Self.room(front: "Ardia")
        await blank.say("Cria uma nota")
        #expect(blank.mac.pages("Notas") == [ItemMac.oldNote, ""] && blank.plansAsked == 0, "\(blank.mac.done)")
        for said in ["tem uma nota escrito mercado", "resume a nota onde diz mercado"] {
            let told = Self.room(front: "Ardia", plans: ["done"])
            await told.say(said)
            #expect(told.mac.pages("Notas") == [ItemMac.oldNote] && !told.mac.done.contains("cmd+n Notas"), "\(said): \(told.mac.done)")
        }
    }
}
