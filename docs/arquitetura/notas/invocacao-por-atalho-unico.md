# Invocação pelo atalho único

O atalho (ou "Digitar comando…") abre um painel onde a pessoa fala ou digita. A lógica é a `InvocationSession` (`Sources/VersaillesRuntime/Invocation/`), uma `struct` pura e síncrona: recebe eventos e devolve efeitos. Sem actor nem `sleep`, não há reentrância em corridas do mesmo instante.

## Estados

`idle → ready → voice | text → submitting → closed(motivo)`

- Abre em `ready` com o microfone ligado; com voz pulada no onboarding ou modo só texto, abre direto em `text` sem nunca pedir o microfone.
- `voice`: começou a fala; o fim de turno envia.
- **Digitar sempre vence:** tecla ou mudança no texto descarta o áudio, fecha o microfone e passa a `text`. Um `textChanged("")` inicial é ignorado, para a montagem do campo não desligar o microfone.
- Enter só envia texto não vazio, já sem espaços nas pontas.
- Esc ou o atalho fecham de qualquer estado e cancelam o envio em andamento.
- Sem entrada, fecha: em `ready`, com o microfone aberto, em 10 s; em `text`, com o campo vazio, em 2 min enquanto ele tem o teclado e em 10 s contados de quando o perde. Voltou o teclado, 2 min de novo. Com texto no campo não há prazo. O prazo é conferido contra o relógio injetado, então um timer atrasado não fecha a sessão.
- **O campo vazio dá lugar à voz:** com "Acionar pela voz" ligado, a escuta pelo nome volta enquanto o campo está aberto. "Versailles, abre o Safari" fecha o campo e roda; só o nome abre o microfone. Com texto escrito a chamada é recusada, e o texto fica. Sobre uma pergunta do app, só passa a resposta a "Qual deles?".

## Ligação no app

- `InvocationPanelController` traduz os eventos de voz, executa os efeitos e agenda o timeout só com o painel aberto.
- É o único consumidor da voz nesse modo (`start(monitorVoice: false)`), para a transcrição final ser entregue uma única vez.
- Voz e texto seguem pelo mesmo `SessionCoordinator` e pelas mesmas travas de segurança.
- A janela aceita virar `key`; clique fora fecha e o foco volta ao app anterior.

Falta validação manual com microfone e VoiceOver reais, e da volta do foco entre vários apps e monitores.
