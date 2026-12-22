# Nunca enviar pedido de Acessibilidade ao próprio processo

## O travamento (19/12/2026)

No "Teste final" do onboarding o app congelou, com CPU perto de 0%. Como a janela própria estava na frente, o observador pediu a árvore AX do **próprio pid** a partir de uma thread de fundo.

Um pedido AX ao próprio processo não passa por IPC: o HIServices o atende **na thread que chamou**. O AppKit e o SwiftUI rodaram fora da main, lançaram `NSInternalInconsistencyException`, o HIServices engoliu a exceção e um lock do grafo do SwiftUI ficou órfão. A main esperou por ele para sempre. Isso acontece **mesmo sem a permissão de Acessibilidade**; foi estabelecido por experimento, não por documentação.

## Regra

Quem decide se algo é do Versailles é a identidade do processo e a geometria do servidor de janelas, nunca a AX (`OwnProcessAccessibility`). O contrato por método está em [`contratos.md`](../contratos.md).

- Snapshot do próprio app é vazio, o que mantém o bloqueio de autoaprovação: `snapshot.app` continua sendo o Versailles. Informar o "último app externo" esconderia do gate que o foco está na UI própria.
- O observador de notificações AX filtra o próprio pid.
- **Hit test com app alvo** (`element(at:in:)`) vai só ao pid externo. Prefira sempre esta forma.
- **Sem app alvo**, se qualquer janela própria contém o ponto, a resposta é a superfície própria. Não vale a ordem z: o Dock mantém uma janela de tela inteira, que deixa o clique passar, à frente das janelas normais, e o hit test do `systemWide` a atravessava até a nossa. Resta uma corrida documentada entre ler a lista de janelas e fazer o hit test.
- Painéis próprios sobre um app externo não aparecem no hit-test por app.

`NSApplicationCrashOnExceptions` está ligado para que exceções capturadas pelo AppKit virem falha com pilha, em vez de estado inconsistente. Não teria coberto este caso, em que quem engoliu foi o HIServices.

Em testes, o processo precisa chamar `NSApplication.finishLaunching()`, senão não responde a AX.
