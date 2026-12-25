import Foundation
import Testing
import VersaillesCore

@Suite("What the words ask to delete")
struct AskedDeletionTests {
    private let listed = ["Compras do mês", "Reunião de equipe", "Pão e leite", "Ana"]

    @Test("some of the text the person is in", arguments: [
        "Apaga a última estrofe.", "Não, espera, apaga isso.", "apaga", "apaga tudo", "apaga o que eu escrevi na nota", "limpa o campo", "tira a última frase da nota",
        "apaga o último item da lista", "apaga o rascunho", "abre a nota e apaga o segundo verso", "Delete the last stanza.", "No, wait, delete that.", "erase everything",
        "clear the text", "take out the last line of the note", "delete the draft", "remove the title",
    ])
    func text(_ said: String) {
        #expect(AskedDeletion.isOfText(said, besides: listed))
        #expect(!AskedDeletion.isOfAnItem(said, among: listed))
    }

    @Test("a thing that is kept on its own is no text", arguments: [
        "apaga a nota Receita", "apaga esse e-mail", "apaga este email", "deleta a conversa", "remove o arquivo", "apaga todas as notas", "exclui a última mensagem",
        "apaga o contato", "apaga a primeira tarefa", "apaga o evento de amanhã cedo", "delete the note", "delete this email", "remove the budget file",
        "erase my last message", "apaga esse parágrafo e apaga a nota",
        // By a name that is in a list on the screen.
        "apaga a Compras do mês", "apaga Reunião de equipe", "apaga a Ana", "delete Compras do mês",
    ])
    func item(_ said: String) {
        #expect(!AskedDeletion.isOfText(said, besides: listed))
        let isOneBeingWritten = ["exclui a última mensagem", "erase my last message"].contains(said)
        #expect(AskedDeletion.isOfAnItem(said, among: listed) != isOneBeingWritten)
    }

    @Test("nothing to delete, or not now", arguments: [
        nil, "Não, melhor amanhã cedo.", "seleciona tudo", "não apaga isso", "apaga isso amanhã", "como apagar um texto?", "apaga isso. Deixa pra lá.",
        "No, tomorrow morning is better.", "don't delete it", "tira um print",
    ] as [String?])
    func nothing(_ said: String?) {
        #expect(!AskedDeletion.isOfText(said, besides: []))
        #expect(!AskedDeletion.isOfAnItem(said, among: []))
        #expect(!AskedDeletion.isOfSelectedItem(said, named: "Contrato.pdf", among: []))
    }

    @Test("the item that is selected, pointed at", arguments: [
        "apaga isso", "Joga isso no lixo.", "joga fora esse arquivo", "manda esse e-mail pro lixo", "apaga esse aqui", "exclui esta nota", "apaga ele", "apaga o arquivo selecionado",
        "Put it in the trash.", "delete this one", "delete this file", "trash that", "throw this away", "delete the selected note", "apaga esse arquivo da pasta Fotos",
    ])
    func pointed(_ said: String) {
        #expect(AskedDeletion.isOfSelectedItem(said, named: "Contrato.pdf", among: listed))
        #expect(AskedDeletion.isOfSelectedItem(said, named: nil, among: []))
    }

    @Test("the item that is selected, by its name", arguments: [
        ("apaga o Contrato", "Contrato.pdf"), ("apaga o arquivo contrato por favor", "Contrato.pdf"), ("joga o relatório final no lixo", "Relatório final.pdf"),
        ("apaga a nota pão e leite", "Pão e leite"), ("apaga a nota chamada Compras do mês", "Compras do mês"), ("exclui a conversa da Ana", "Ana"),
        ("delete the budget file", "Budget.xlsx"), ("put the budget in the trash", "Budget.xlsx"), ("delete the note called Trip to Rome", "Trip to Rome"),
    ])
    func named(_ said: String, _ name: String) {
        #expect(AskedDeletion.isOfSelectedItem(said, named: name, among: []))
        #expect(!AskedDeletion.isOfSelectedItem(said, named: "Outra coisa", among: []))
        #expect(!AskedDeletion.isOfSelectedItem(said, named: nil, among: []))
    }

    @Test("something else than the item that is selected", arguments: [
        "apaga o arquivo", "apaga a nota", "apaga", "apaga esses arquivos", "apaga tudo isso", "apaga o próximo", "apaga esse outro", "apaga este parágrafo", "apaga a última linha",
        "apaga o contrato antigo", "apaga o contrato e o recibo", "esvazia o lixo", "delete the file", "delete these", "delete them all", "delete the other one", "delete this word",
        "delete the old contrato", "put them in the trash",
    ])
    func somethingElse(_ said: String) {
        #expect(!AskedDeletion.isOfSelectedItem(said, named: "Contrato.pdf", among: listed))
    }

    @Test("pointed at, but by the name of another one in the list", arguments: ["apaga essa Compras do mês", "apaga essa Ana", "delete this Reunião de equipe"])
    func another(_ said: String) {
        #expect(!AskedDeletion.isOfSelectedItem(said, named: "Contrato.pdf", among: listed))
        #expect(AskedDeletion.isOfSelectedItem(said, named: "Contrato.pdf", among: []))
    }
}

@Suite("One thing to delete, and nothing else asked")
struct OneThingToDeleteTests {
    private func read(_ said: String) -> (kind: String?, name: [String])? { AskedDeletion.thing(in: said).map { ($0.kind?.english, $0.name) } }

    @Test("the one that is chosen or open, said in many ways", arguments: [
        ("Apaga essa nota.", "note"), ("exclui essa mensagem", "message"), ("joga fora esse lembrete", "reminder"), ("remove esse arquivo", "file"), ("Delete this note", "note"),
        ("apague esta nota por favor", "note"), ("pode apagar essa nota pra mim?", "note"), ("deleta essa nota aí", "note"), ("quero apagar essa nota", "note"),
        ("joga essa nota no lixo", "note"), ("manda esse e-mail pro lixo", "message"), ("bota esse documento na lixeira", "file"), ("ei, apaga aí essa anotação rapidinho", "note"),
        ("essa nota aqui, apaga ela", "note"), ("e aí, apaga essa foto", "photo"), ("exclua esse compromisso agora", "event"), ("elimina essa tarefa", "reminder"),
        ("apaga a nota", "note"), ("apaga minha nota aberta", "note"), ("apaga a nota que está aberta", "note"), ("apaga o arquivo selecionado", "file"), ("vai, apaga essa nota, obrigado", "note"),
        ("please delete this email", "message"), ("can you trash this file", "file"), ("throw this photo away", "photo"), ("put this document in the trash", "file"),
        ("apaga essa nota toda", "note"), ("apaga a nota inteira", "note"), ("exclui esse arquivo completo", "file"), ("delete this whole note", "note"),
        ("delete the selected message", "message"), ("erase this note for me please", "note"), ("delete my note", "note"),
    ])
    func pointed(_ said: String, _ kind: String) {
        #expect(read(said)?.kind == kind, "\(said)")
        #expect(read(said)?.name == [], "\(said)")
    }

    @Test("without saying what it is", arguments: ["apaga isso", "Joga isso no lixo.", "apaga ele", "exclui esse aqui", "delete it", "throw it away", "delete this one"])
    func pointedAlone(_ said: String) {
        #expect(read(said).map { $0.kind == nil && $0.name.isEmpty } == true, "\(said)")
    }

    @Test("by its name", arguments: [
        ("apaga a nota do mercado", "note", ["mercado"]), ("Apaga a nota Teste Versailles", "note", ["teste", "versailles"]), ("exclui o lembrete de pagar o aluguel", "reminder", ["pagar", "aluguel"]),
        ("apaga a nota pão e leite", "note", ["pao", "leite"]), ("deleta a nota chamada Ideias soltas", "note", ["ideias", "soltas"]), ("joga fora o arquivo contrato final", "file", ["contrato", "final"]),
        ("remove a mensagem da Débora", "message", ["debora"]), ("delete the groceries note", "note", ["groceries"]), ("delete the note called Trip to Rome", "note", ["trip", "rome"]),
        ("trash the budget file", "file", ["budget"]), ("apaga essa nota do mercado", "note", ["mercado"]),
    ] as [(String, String, [String])])
    func named(_ said: String, _ kind: String, _ name: [String]) {
        #expect(read(said)?.kind == kind, "\(said)")
        #expect(read(said)?.name == name.filter { !AskedDeletion.telling($0).isEmpty }, "\(said)")
    }

    @Test("what is pointed at, and what is only named", arguments: [
        ("apaga essa nota do mercado", true), ("delete this groceries note", true), ("apaga essa nota", true), ("apaga isso", true), ("apaga essa nota aí do mercado", true),
        ("apaga a nota do mercado", false), ("apaga a nota", false), ("a nota do mercado, apaga ela", false), ("apaga aquela nota do mercado", false), ("delete the groceries note", false),
    ])
    func points(_ said: String, _ points: Bool) { #expect(AskedDeletion.thing(in: said)?.points == points, "\(said)") }

    @Test("two things in one order are not one", arguments: [
        "apaga essa nota e a do mercado", "apaga essa nota e mercado", "apaga a nota do mercado e a do dentista", "apaga a do mercado e essa nota", "delete this note and the groceries one",
        "apaga esse e-mail e o da Ana", "apaga essa nota, a do mercado", "deleta aí a nota do mercado e a do dentista",
    ])
    func two(_ said: String) { #expect(AskedDeletion.thing(in: said) == nil, "\(said) \(String(describing: read(said)))") }

    @Test("one thing in several parts is one", arguments: [
        ("apaga a nota pão e leite", ["pao", "leite"]), ("deleta aí a nota do mercado", ["mercado"]), ("delete the milk and eggs note", ["milk", "eggs"]), ("manda esse e-mail da Ana pro lixo", ["ana"]),
        ("essa nota do mercado, apaga ela", ["mercado"]), ("apaga essa nota do mercado, por favor", ["mercado"]), ("apaga o e-mail da Ana e da Bia", ["ana", "bia"]),
    ])
    func oneInParts(_ said: String, _ name: [String]) { #expect(read(said)?.name == name, "\(said) \(String(describing: read(said)))") }

    @Test("a file is what its ending says, when it has one", arguments: [
        ("apaga essa foto", "Gastos.xlsx", false), ("apaga essa foto", "praia.HEIC", true), ("apaga essa foto", "praia", true), ("apaga o áudio", "Gastos.xlsx", false), ("apaga esse áudio", "Aula 3.m4a", true),
        ("apaga essa gravação", "Tela.mov", true), ("apaga essa música", "Tela.mov", false), ("apaga esse vídeo", "Tela.mov", true), ("apaga esse vídeo", "praia.png", false),
        ("apaga esse PDF", "Contrato.docx", false), ("apaga esse PDF", "Contrato.pdf", true), ("apaga essa planilha", "Gastos.numbers", true), ("delete this spreadsheet", "Gastos.txt", false),
        ("apaga essa pasta", "Gastos.xlsx", false), ("apaga essa pasta", "Projeto 1.2", true), ("apaga essa pasta", "Contratos", true), ("apaga essa pasta", "Casa do Sr. Silva", true),
        // Any file is one, and what is only in its name says nothing.
        ("apaga esse arquivo", "praia.png", true), ("delete this document", "Gastos.xlsx", true), ("apaga o arquivo foto da praia", "foto da praia.txt", true), ("apaga essa nota", "Lista.txt", true), ("apaga isso", "Gastos.xlsx", true),
    ])
    func whatAFileIs(_ said: String, _ name: String, _ mayBe: Bool) throws {
        #expect(AskedDeletion.mayBe(try #require(AskedDeletion.thing(in: said)), name) == mayBe, "\(said) \(name)")
    }

    @Test("a line whose name is in the words, by one taken for a courtesy, may be the one they mean", arguments: [
        ("apaga a nota mãe", "Mãe", true), ("joga essa nota no lixo", "Lixo", true), ("apaga o arquivo relatório completo", "Relatório completo", true), ("delete the open note", "Open", true),
        ("apaga a nota beleza", "Dicas de beleza", true), ("apaga o arquivo completo", "Relatório completo", true), ("apaga essa nota", "Dicas de beleza", false), ("apaga essa nota agora", "Mercado", false), ("apaga a nota", "Nota", false), ("apaga a nota lista do mercado", "Mercado", false),
    ])
    func mayMean(_ said: String, _ other: String, _ may: Bool) {
        #expect(AskedDeletion.thing(in: said)?.mayMean(other) == may, "\(said)")
    }

    @Test("several, all, a piece of a text, another one, not now, or more than that", arguments: [
        "apaga tudo", "apaga todas as notas", "apaga as notas", "apaga essas mensagens", "apaga todos os lembretes", "apaga cada nota", "exclui os arquivos", "delete all notes", "delete these files",
        "delete everything", "delete both notes", "apaga a última nota", "apaga a outra nota", "apaga a primeira mensagem", "apaga a nota de ontem", "apaga a nota mais antiga", "delete the last note",
        "delete the other one", "delete the newest note", "apaga uma nota", "delete a note", "apaga a última linha", "apaga essa palavra", "apaga este parágrafo", "delete this word", "delete the last sentence",
        "não apaga essa nota", "apaga essa nota não", "apaga essa nota, depois", "delete this note, later", "delete this note, tonight", "apaga essa nota amanhã", "apaga essa nota quando eu terminar", "don't delete this note", "como apago essa nota?", "how do I delete this note",
        "apaga essa nota para sempre", "apaga essa nota permanentemente", "delete this note permanently", "esvazia o lixo", "empty the trash", "apaga essa nota e fecha o app", "apaga", "delete",
        "apaga aquela nota", "apaga aquilo", "apaga a nota do lixo", "delete the note from the trash", "delete the file in the bin", "desinstala esse item", "apaga essa nota depois",
        "apaga essa nota mais tarde", "delete this note later", "apaga essa nota daqui a pouco", "mãe, apaga essa foto", "apaga a outra foto", "remove o próximo lembrete", "apaga o lembrete anterior", "abre essa nota", "lê essa mensagem", "manda essa nota pra Ana", "copia essa nota", "apaga essa nota. Deixa pra lá.", "", "apaga a luz da sala e tranca a porta",
    ])
    func notOne(_ said: String) {
        // What is left has no kind and no line to be the name of, or nothing is left at all.
        #expect(read(said).map { $0.kind == nil && !$0.name.isEmpty } ?? true, "\(said) \(String(describing: read(said)))")
    }

    @Test("something else asked with it is no part of a name", arguments: [
        ("apaga essa nota e cria outra", "outra"), ("apaga essa nota e abre o Safari", "safari"), ("apaga essa nota que eu escrevi", "escrevi"), ("delete this note and open Mail", "open"), ("get rid of it, delete this reminder", "rid"),
    ])
    func more(_ said: String, _ word: String) {
        // It is then looked for as a name, and no line has it: the model reads the whole request.
        #expect(read(said).map { !$0.name.isEmpty } ?? true, "\(said)")
    }

    @Test("commands that delete the one item they are of", arguments: [
        "lixo", "Name:lixo\nTarget:0x0\nSelector:(null)", "Name:Lixo Target:0x0 Selector:(null)", "Apagar", "Excluir", "Delete", "Trash", "Move to Trash", "Mover para o Lixo", "Apagar Nota", "Delete Message",
        "Name:Delete\nTarget:0x600001\nSelector:(null)", "Excluir e-mail", "Move to Bin",
    ])
    func commands(_ name: String) { #expect(AskedDeletion.isCommand(name), "\(name)") }

    @Test("commands that do something else, or leave no way back", arguments: [
        "AXPress", "AXShowMenu", "Fixar", "Name:Fixar\nTarget:0x0\nSelector:(null)", "Mover", "Name:mover Target:0x0 Selector:(null)", "Remover dos favoritos", "Remove from Pinned", "Apagar Imediatamente",
        "Delete Immediately", "Apagar Pasta", "Delete Folder", "Excluir conta", "Esvaziar Lixo", "Lixo eletrônico", "Mover para Spam", "Arquivar", "", "Apagar tudo", "Delete All",
    ])
    func otherCommands(_ name: String) { #expect(!AskedDeletion.isCommand(name), "\(name)") }

    @Test("where deleted things stay", arguments: ["Apagadas Recentemente", "Apagadas", "Lixo", "Lixeira – iCloud", "Recently Deleted", "Trash", "Trash (12 messages)", "Bin", "Deleted Items", "Itens Excluídos", "Lixo — 3 mensagens", "Apagadas Recentemente, 4 notas"])
    func places(_ name: String) { #expect(AskedDeletion.isWhereDeletedThingsStay(name), "\(name)") }

    @Test("any other place", arguments: ["Notas", "Lixo Eletrônico", "Junk", "Todas no iCloud", "Entrada", "Notas do lixo reciclável", "Mercado", "", "Recentes", "Bin packing"])
    func otherPlaces(_ name: String) { #expect(!AskedDeletion.isWhereDeletedThingsStay(name), "\(name)") }

    @Test("when a message came, and nothing else", arguments: [
        "10:32", "23:59", "Ontem", "Ontem 10:32", "agora", "agora mesmo", "há 2 min", "há 1 hora", "2 min", "3h", "seg.", "segunda-feira", "qua., 3 de dez.", "24/12/2026", "Hoje às 14:50", "24 de dezembro de 2026",
        "Yesterday", "Yesterday at 9:41 AM", "just now", "2 minutes ago", "2d", "Tue", "Dec 3", "Dec 3, 2026", "Today",
    ])
    func when(_ text: String) { #expect(AskedDeletion.saysOnlyWhen(text), "\(text)") }

    @Test("what a message says, even about a day", arguments: [
        "Fatura", "Vence dia 5", "Não lida", "3 mensagens", "3", "12", "Reunião às 10:00", "Almoço amanhã", "Maria", "Dia das mães", "Pix de 10", "Mercado de sábado", "de", "", "Meeting at 10:00", "2 messages",
    ])
    func whatItSays(_ text: String) { #expect(!AskedDeletion.saysOnlyWhen(text), "\(text)") }

    @Test("several messages are of one person; a note, a file and a reminder have a name of their own")
    func whatTellsALine() {
        for (bundle, telling) in [("com.apple.mail", AskedDeletion.Telling.byAllButItsDate), ("com.apple.Notes", .byItsName), ("com.apple.finder", .byItsName), ("com.apple.reminders", .byItsName),
                                  ("com.example.mural", .byMostOfIt)] {
            #expect(AskedDeletion.lineIsTold(in: AppRef(bundleID: bundle, name: "Um", pid: 1)) == telling, "\(bundle)")
        }
        #expect(AskedDeletion.lineIsTold(in: nil) == .byMostOfIt)
    }
}

@Suite("An item's own way to be deleted, judged as the Delete key on it")
struct OwnDeletionRiskTests {
    private static let row = ScreenElement(id: ElementID(rawValue: "e1"), role: .row, rawRole: "AXRow", label: "Mercado")
    private static let notes = AppRef(bundleID: "com.apple.Notes", name: "Notas", pid: 7)
    private static let lixo = "Name:lixo\nTarget:0x0\nSelector:(null)"

    private func judge(_ action: Action, _ change: (inout TargetContext) -> Void = { _ in }) -> (RiskLevel, [SafetyReason]) {
        var target = TargetContext(app: Self.notes, element: Self.row)
        change(&target)
        return RiskClassifier.classify(step: ActionStep(id: UUID(), action: action, origin: .planner), context: SafetyContext(target: target, now: Date(timeIntervalSince1970: 0)))
    }

    @Test("it goes where deleted things stay")
    func recoverable() throws {
        for action in [Action.performElementAction(Self.row.id, name: Self.lixo), .press(try KeyCombo(key: "delete"))] {
            let (risk, reasons) = judge(action)
            #expect(risk == .medium && reasons == [.possibleDataLoss], "\(action) \(reasons)")
        }
        #expect(judge(.performElementAction(Self.row.id, name: "Name:Fixar\nTarget:0x0\nSelector:(null)")).1 == [.unknownTarget])
    }

    @Test("from there, or by a name that says so, nothing comes back")
    func forGood() throws {
        for action in [Action.performElementAction(Self.row.id, name: Self.lixo), .press(try KeyCombo(key: "delete")), .press(try KeyCombo(key: "delete", modifiers: [.command]))] {
            #expect(judge(action) { $0.surroundings.isAmongDeletedItems = true }.1 == [.permanentDelete], "\(action)")
        }
        #expect(judge(.performElementAction(Self.row.id, name: "Apagar Imediatamente")).1 == [.permanentDelete])
        // A whole conversation is kept nowhere.
        #expect(judge(.performElementAction(Self.row.id, name: "Apagar")) { target in
            target.app = AppRef(bundleID: "com.example.chat", name: "Papo", pid: 8)
            target.sensitiveFlows = [.messaging]
        }.1 == [.permanentDelete])
    }

    /// The Mac's own applications have a Trash, or "Apagadas Recentemente". Anywhere else only the window can say so.
    @Test("where nobody knows of a way back it is asked about like what has none")
    func mayKeepNothing() throws {
        let commands = [Action.performElementAction(Self.row.id, name: Self.lixo), .performElementAction(Self.row.id, name: "Menu:Delete note"), .press(try KeyCombo(key: "delete")),
                        .press(try KeyCombo(key: "forward-delete")), .press(try KeyCombo(key: "delete", modifiers: [.command]))]
        let unknown = AppRef(bundleID: "com.example.mural", name: "Mural", pid: 8)
        for action in commands {
            let (risk, reasons) = judge(action) { $0.app = unknown }
            #expect(risk == .high && reasons == [.permanentDelete], "\(action) \(reasons)")
            #expect(judge(action) { ($0.app, $0.surroundings.showsWhereDeletedThingsStay) = (unknown, true) }.1 == [.possibleDataLoss], "\(action)")
            for bundle in ["com.apple.mail", "com.apple.reminders", "com.apple.finder", "com.apple.Photos"] {
                #expect(judge(action) { $0.app = AppRef(bundleID: bundle, name: "Um", pid: 9) }.1 == [.possibleDataLoss], "\(bundle) \(action)")
            }
        }
        // What leaves the item where it is, and a letter of a text, are as they were.
        let text = ScreenElement(id: ElementID(rawValue: "e2"), role: .textArea, rawRole: "AXTextArea", value: "pão", isFocused: true)
        for (action, element) in [(Action.performElementAction(Self.row.id, name: "Remover dos favoritos"), Self.row), (.press(try KeyCombo(key: "delete")), text)] {
            let there = judge(action) { ($0.app, $0.element) = (unknown, element) }, inNotes = judge(action) { $0.element = element }
            #expect(there.0 == inNotes.0 && there.1 == inNotes.1 && !there.1.contains(.permanentDelete), "\(action)")
        }
    }

    @Test("a screen that is suspected does not say what is kept")
    func suspected() throws {
        let now = Date(timeIntervalSince1970: 0)
        var target = TargetContext(app: AppRef(bundleID: "com.example.mural", name: "Mural", pid: 8), element: Self.row)
        target.surroundings.showsWhereDeletedThingsStay = true
        for (taint, injection, isKept) in [(TaintState.clean, Double?.none, true), (.contaminated(since: now, reasons: [.injectionScore]), nil, false), (.clean, 0.9, false)] {
            let judged = SafetyGate().evaluate(
                step: ActionStep(id: UUID(), action: .press(try KeyCombo(key: "delete")), origin: .planner),
                context: SafetyContext(target: target, injectionProbability: injection, now: now), taint: taint, requestText: "apaga esse item")
            #expect(judged.reasons.contains(.permanentDelete) != isKept, "\(taint) \(judged.reasons)")
        }
    }

    @Test("what is in a cell of a spreadsheet goes with no question, and comes back with ⌘Z; a line, a sheet and a suspected screen ask")
    func cellOfASpreadsheet() throws {
        let cell = ScreenElement(id: ElementID(rawValue: "e3"), role: .cell, rawRole: "AXCell", value: "120"), now = Date(timeIntervalSince1970: 0)
        for (bundle, isACell, isAmongDeletedItems, taint, allows) in [
            ("com.apple.Numbers", true, false, TaintState.clean, true), ("com.apple.iWork.Numbers", true, false, .clean, true), ("com.microsoft.Excel", true, false, .clean, true),
            // A whole line, or a sheet.
            ("com.microsoft.Excel", false, false, .clean, false),
            // A list of an application that nobody knows.
            ("com.example.mural", true, false, .clean, false),
            ("com.apple.Numbers", true, true, .clean, false), ("com.apple.Numbers", true, false, .contaminated(since: now, reasons: [.injectionScore]), false),
        ] {
            for key in ["delete", "forward-delete"] {
                var target = TargetContext(app: AppRef(bundleID: bundle, name: "Um", pid: 8), element: cell)
                (target.surroundings.isACellOfATable, target.surroundings.isAmongDeletedItems) = (isACell, isAmongDeletedItems)
                let judged = SafetyGate().evaluate(
                    step: ActionStep(id: UUID(), action: .press(try KeyCombo(key: key)), origin: .user), context: SafetyContext(target: target, now: now), taint: taint,
                    asksBefore: [.deletePermanently, .passwordManagersAndInstallers], requestText: "aperta delete")
                #expect((judged.verdict == .allow) == allows, "\(bundle) \(key) \(isACell) \(judged.reasons)")
                #expect(judged.reasons.contains(.permanentDelete) != allows, "\(bundle) \(key) \(isACell) \(judged.reasons)")
            }
        }
    }

    @Test("all there is takes a yes, however it goes; what is pointed at does not", arguments: [
        ("apaga todas as notas", true), ("Apaga tudo.", true), ("deleta todas as minhas notas", true), ("joga tudo no lixo", true), ("delete all my notes", true), ("please delete every note", true),
        ("apaga essa nota", false), ("apaga a nota toda", false), ("apaga tudo isso", false), ("apaga essas notas", false), ("delete all of these", false),
    ])
    func all(_ said: String, _ asks: Bool) throws {
        func verdict(_ action: Action, on element: ScreenElement) -> SafetyVerdictKind {
            SafetyGate().evaluate(
                step: ActionStep(id: UUID(), action: action, origin: .planner),
                context: SafetyContext(target: TargetContext(app: Self.notes, element: element), now: Date(timeIntervalSince1970: 0)),
                taint: .clean, asksBefore: [.deletePermanently, .passwordManagersAndInstallers], requestText: said).verdict
        }
        let key = Action.press(try KeyCombo(key: "delete")), commandKey = Action.press(try KeyCombo(key: "delete", modifiers: [.command]))
        for action in [Action.performElementAction(Self.row.id, name: Self.lixo), key, commandKey] {
            #expect(verdict(action, on: Self.row) == (asks ? .confirm : .allow), "\(said) \(action)")
        }
        // In a text, all is the text.
        let text = ScreenElement(id: ElementID(rawValue: "e2"), role: .textArea, rawRole: "AXTextArea", value: "pão, leite", isFocused: true)
        for action in [key, commandKey] { #expect(verdict(action, on: text) == .allow, "\(said) \(action)") }
    }

    @Test("a voice alone does not approve it, as with the key")
    func voice() throws {
        for isAmongDeletedItems in [false, true] {
            for action in [Action.performElementAction(Self.row.id, name: Self.lixo), .press(try KeyCombo(key: "delete"))] {
                var target = TargetContext(app: Self.notes, element: Self.row)
                target.surroundings.isAmongDeletedItems = isAmongDeletedItems
                let asked = SafetyGate().evaluate(
                    step: ActionStep(id: UUID(), action: action, origin: .planner), context: SafetyContext(target: target, now: Date(timeIntervalSince1970: 0)),
                    taint: .clean, asksBefore: Set(ConfirmationCategory.allCases))
                #expect(asked.verdict == .confirm && asked.voiceApproval == .withTheShortcut, "\(action)")
            }
        }
    }

    @Test("the question says it")
    func question() {
        var context = SafetyContext(target: TargetContext(app: Self.notes, element: Self.row), now: Date(timeIntervalSince1970: 0))
        let delete = Action.performElementAction(Self.row.id, name: Self.lixo)
        #expect(ConfirmationQuestion.text(for: delete, context: context, preferredLanguages: ["pt-BR"]) == "Apagar a nota “Mercado”?")
        #expect(ConfirmationQuestion.text(for: .performElementAction(Self.row.id, name: "Name:Fixar\nTarget:0x0\nSelector:(null)"), context: context, preferredLanguages: ["pt-BR"])
            == "Usar “Fixar” na nota “Mercado”?")
        context.target.surroundings.isAmongDeletedItems = true
        #expect(ConfirmationQuestion.text(for: delete, context: context, preferredLanguages: ["pt-BR"]) == "Apagar para sempre a nota “Mercado”?")
        #expect(ConfirmationQuestion.text(for: delete, context: context, preferredLanguages: ["en-US"]) == "Delete the note “Mercado” forever?")
    }

    @Test("the question of a conversation says that all of it goes, and how much that is, by the action and by the key", arguments: [
        (3, false, "Apagar a conversa “Fatura”, com 3 mensagens?", "Delete the conversation “Fatura”, with 3 messages?"),
        (3, true, "Apagar para sempre a conversa “Fatura”, com 3 mensagens?", "Delete the conversation “Fatura”, with 3 messages, forever?"),
        (0, true, "Apagar para sempre a conversa “Fatura”, com todas as mensagens dela?", "Delete the conversation “Fatura”, with all of its messages, forever?"),
    ])
    func conversation(_ messages: Int, _ isForGood: Bool, _ pt: String, _ en: String) throws {
        let row = ScreenElement(id: ElementID(rawValue: "e1"), role: .row, rawRole: "AXRow", label: "Fatura"), mail = AppRef(bundleID: "com.apple.mail", name: "Mail", pid: 9)
        for action in [Action.performElementAction(row.id, name: "Apagar"), .press(try KeyCombo(key: "delete"))] {
            var context = SafetyContext(target: TargetContext(app: mail, element: row), now: Date(timeIntervalSince1970: 0))
            (context.target.surroundings.messages, context.target.surroundings.isAmongDeletedItems) = (messages, isForGood)
            if case .press = action { context.target.surroundings.selectedItems = .init(count: 1, firstName: "Fatura") }
            #expect(ConfirmationQuestion.text(for: action, context: context, preferredLanguages: ["pt-BR"]) == pt, "\(action)")
            #expect(ConfirmationQuestion.text(for: action, context: context, preferredLanguages: ["en-US"]) == en, "\(action)")
            // Of several lines the question says how many lines.
            guard case .press = action else { continue }
            context.target.surroundings.selectedItems = .init(count: 2, firstName: "Fatura")
            #expect(!ConfirmationQuestion.text(for: action, context: context, preferredLanguages: ["pt-BR"]).contains("conversa"))
        }
    }
}
