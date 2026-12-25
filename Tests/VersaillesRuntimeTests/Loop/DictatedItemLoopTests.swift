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
    ])
    func pieces(_ pieces: [String], note: String) async {
        let room = Self.room(front: "Ardia")
        await room.hold(pieces, locale: pieces[0].hasPrefix("create") ? "en-US" : "pt-BR")
        #expect(room.mac.pages("Notas") == [ItemMac.oldNote, note], "\(room.mac.done) \(room.lines)")
        #expect(room.plansAsked == 0 && room.textsAsked == 0, "\(room.lines)")
    }

    @Test("Said once the note is there already")
    func afterTheNote() async {
        let room = Self.room(front: "Ardia", plans: ["done"])
        for piece in ["cria uma nota", "escrito comprar pão"] {
            await room.coordinator.runClauseTurn(transcript: ItemRoom.heard(piece, provider: LiveSpeechCoordinator.clauseProviderID))
        }
        #expect(room.mac.pages("Notas") == [ItemMac.oldNote, "comprar pão"] && room.plansAsked == 0, "\(room.mac.done) \(room.lines)")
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
        // It wrote all of them, its own way, or something else: that stays.
        ("cria uma nota escrito comprar pão e leite", "Comprar pão e leite.", "Comprar pão e leite."), ("cria uma nota escrito comprar pão por favor", "Comprar pão", "Comprar pão"),
    ])
    func leftOut(asked: String, typed: String, note: String) async {
        let room = Self.room(front: "Ardia", plans: ["open \"Notas\"\npress cmd+n\ntype \"\(typed)\" focused\ndone", "done", "done"], probes: false)
        await room.say(asked, locale: asked.hasPrefix("create") ? "en-US" : "pt-BR")
        #expect(room.mac.pages("Notas") == [ItemMac.oldNote, note], "\(room.mac.done) \(room.lines)")
        #expect(room.plansAsked > 0)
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
