import Testing
@testable import VersaillesCore

@Suite("The button that takes out what was attached")
struct AttachmentButtonTests {
    private static func button(_ name: String, _ role: ElementRole = .button) -> ScreenElement {
        ScreenElement(id: ElementID(rawValue: "b"), role: role, rawRole: "AXButton", label: name)
    }

    @Test("it says that something was", arguments: [
        "Remover foto", "Remover a foto", "Remover mídia", "Remover GIF", "Remover anexo", "Descartar gravação", "Descartar mensagem de voz", "Excluir imagem",
        "Trocar imagem", "Substituir vídeo", "Remover enquete", "Remover prévia do link", "Remover foto 1 de 3", "Remover orçamento.pdf", "Cancelar gravação",
        "Remove photo", "Remove media", "Remove attached image", "Remove attachment", "Discard recording", "Discard voice message", "Delete image", "Replace image",
        "Change photo", "Remove poll", "Remove link preview", "Remove budget.xlsx", "Clear attachment",
    ])
    func takesOut(name: String) {
        #expect(AttachmentButton.takesOut(Self.button(name)))
        var explained = Self.button("×")
        explained.help = name
        #expect(AttachmentButton.takesOut(explained), "only the hint says it")
        #expect(!AttachmentButton.takesOut(Self.button(name, .staticText)), "a text is content")
    }

    @Test("another button does not", arguments: [
        "Adicionar foto", "Tirar foto", "Anexar arquivo", "Ver foto", "Baixar anexo", "Trocar foto do perfil", "Alterar foto de capa", "Remover dos salvos",
        "Remover vídeo da playlist", "Remover curtida desta foto", "Remover comentário", "Remover Ana Lima", "Excluir publicação", "Remover", "Cancelar", "Foto",
        "Add photo", "Take photo", "Attach file", "View photo", "Download attachment", "Change profile photo", "Remove from saved", "Remove video from list",
        "Remove like from photo", "Remove comment", "Remove Ana Lima", "Delete post", "Delete", "Cancel", "Photo", "",
    ])
    func other(name: String) { #expect(!AttachmentButton.takesOut(Self.button(name))) }

    @Test("a bare name is told apart")
    func bare() {
        for name in ["Remover", "Excluir", "Apagar", "Remove", "Delete"] { #expect(AttachmentButton.takesOutWithoutSayingWhat(Self.button(name)), "\(name)") }
        for name in ["Descartar", "Cancelar", "Limpar", "Excluir comentário", "Discard", "Cancel", "Clear", "Delete comment", ""] {
            #expect(!AttachmentButton.takesOutWithoutSayingWhat(Self.button(name)), "\(name)")
        }
    }
}
