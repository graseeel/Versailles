# Nota do Quinault — máquina de estados da invocação (issue #9, lógica portátil)

**Data:** 19/12/2026  
**Alvo:** `VersaillesRuntime` (portátil, só `Foundation`)  
**Arquivos entregues:**
- `Sources/VersaillesRuntime/Invocation/InvocationSession.swift`
- `Tests/VersaillesRuntimeTests/Invocation/InvocationSessionTests.swift`
- `docs/arquitetura/notas-2/quinault.md`

## Objetivo

Implementar a lógica portátil da invocação pelo atalho único (issue #9), já prevendo os modos `voiceOnly` e `textOnly` para a issue #10, sem tocar na interface, no `MenuController` ou em `Runtime/Voice/`.

## Contrato confirmado com o orquestrador (`msg_e07730e68c80`)

- **Lalande (`Runtime/Voice/`):** cria `VoiceActivityEvent` e adiciona `VoiceEvent.userSpeechStarted`, separado de `VoiceEvent.speechStarted(String)` (que continua exclusivo do TTS do assistente).
- **Quinault (`Runtime/Invocation/`):** recebe `InvocationEvent.userSpeechStarted` **sem payload**, usando o tempo do relógio injetado (`InvocationClock`). Não importa nem depende de nenhum tipo de `Runtime/Voice/`. A tradução entre `VoiceEvent` e `InvocationEvent` fica para a ligação no app.
- Além de `userSpeechStarted`, a máquina expõe `endpointReached` (alinhado ao vocabulário já existente em `VoiceEvent`) e `submissionFinished` para fechar o ciclo completo de envio e encerramento.

## Diagrama de estados

```text
                                 start()
                             ┌────────────┐
                             │    idle    │
                             └─────┬──────┘
                    ┌──────────────┴──────────────┐
                    │                             │
      unified / voiceOnly              textOnly ou voz pulada
      (voz não pulada)                 no onboarding
      + openMicrophone                 (microfone nunca pedido)
      + announce(...)                  + announce("Pronto. Digite.")
                    │                             │
                    ▼                             │
             ┌─────────────┐                      │
      ┌──────┤    ready    │◄── idle 10 s ──►┐    │
      │      └──┬───────┬──┘    (closed)     │    │
      │         │       │                    │    ▼
userSpeech      │   keyPressed /         ┌────────────┐
Started         │   textChanged != ""    │    text    │◄─┐
(unified/       │   (só unified)         └──┬──┬───┬──┘  │
voiceOnly)      │   + discardAudio          │  │   └─────┘
      │         │   + closeMicrophone       │  │   keyPressed /
      ▼         │       │                   │  │   textChanged
┌───────────┐   │       └───────────────────┘  │   (reseta 10 s)
│   voice   │◄──┘                              │
└──┬─────┬──┘                                  │
   │     │                                     │
   │  keyPressed / textChanged != ""           │ submitPressed
   │  (só unified)                             │ (texto trimado
   │  + discardAudio + closeMicrophone         │  não vazio)
   │     │                                     │
   │     └─────────────────────────────────────┘ (vai para text)
   │
endpointReached                                │
+ closeMicrophone                              │ + submitText(trimmed)
+ submitVoice                                  ▼
   │                                   ┌───────────────────┐
   └──────────────────────────────────►│ submitting(kind)  │
                                       └─────────┬─────────┘
                                                 │
                                     submissionFinished
                                     + closePanel
                                                 │
                                                 ▼
                                       ┌───────────────────┐
                                       │  closed(reason)   │
                                       └───────────────────┘

Saídas diretas para closed(reason) a partir de qualquer estado aberto:
- escapePressed   → reason = .escaped
  - de ready/voice:      discardAudio, closeMicrophone, closePanel
  - de text:             closePanel
  - de submitting(.voice): cancelSubmission, discardAudio, closePanel
  - de submitting(.text):  cancelSubmission, closePanel
- shortcutPressed → reason = .interrupted (mesmos efeitos de limpeza acima)
- timeoutElapsed / checkTimeout() (quando clock.now >= timeoutDeadline):
  - somente em ready/text; reason = .timedOut
  - de ready (mic aberto): discardAudio, closeMicrophone, closePanel
  - de text (mic fechado): closePanel
- Em closed(_), todo evento é ignorado (preserva o primeiro motivo).
```

## Regras e decisões

1. **Digitar sempre vence (`unified`):** qualquer `keyPressed` ou `textChanged` diferente de `draftText` em `ready` ou `voice` troca imediatamente para `text`, fecha o microfone e emite `discardAudio` + `closeMicrophone`. Eventos `userSpeechStarted` e `endpointReached` posteriores são ignorados.
2. **Proteção contra `onChange("")` inicial:** um `textChanged("")` quando `draftText` já é `""` é ignorado em `ready`, evitando que a montagem da caixa de texto mate o microfone. Se o usuário digitar e depois apagar até `""`, a sessão continua em `text` (microfone já fechado).
3. **Voz pulada no onboarding e `textOnly`:** o efeito `openMicrophone` nunca é emitido e a sessão começa direto em `text` com anúncio `"Pronto. Digite."`. No caso extremo de `mode == .voiceOnly` com `voiceSkippedInOnboarding == true`, há fallback para `text` sem pedir microfone, evitando um estado sem entrada válida (decisão a confirmar se a issue #10 preferir fechar imediatamente).
4. **`voiceOnly` (com voz ativa):** abre em `ready` com microfone ligado e anúncio `"Pronto. Fale."`; ignora `keyPressed`, `textChanged` e `submitPressed`.
5. **Enter envia texto:** `submitPressed` só atua em `text` quando `draftText` (após `trimmingCharacters(in: .whitespacesAndNewlines)`) não é vazio. Em `ready` ou `voice`, Enter é ignorado para não enviar voz por engano.
6. **Tempo limite de 10 s sem entrada:** armado ao abrir em `ready` ou `text` e renovado em `keyPressed` ou `textChanged` efetivo. Em `voice`, o timer ocioso é desarmado (`timeoutDeadline = nil`), pois a fala já está confirmada e o fim de turno pertence ao endpointing. Em `submitting` e `closed`, o timeout também é ignorado.
7. **Timer obsoleto seguro:** tanto `handle(.timeoutElapsed)` quanto `checkTimeout()` validam `clock.now >= timeoutDeadline` usando o relógio injetado; se uma tecla reiniciou o prazo antes do disparo antigo ser cancelado, o evento atrasado é ignorado.
8. **Anúncio para leitor de tela:** em `unified` (com voz ativa), emite `announce("Pronto. Fale ou digite.")`, conforme a issue #9.
9. **Efeito `cancelSubmission`:** adicionado explicitamente quando `escapePressed` ou `shortcutPressed` chega durante `submitting`, para que o app cancele o trabalho em voo antes de fechar o painel.
10. **Tipo de valor puro e síncrono:** `InvocationSession` é uma `struct` `Sendable` com métodos `mutating`, sem `actor` nem `Task.sleep`. Isso elimina reentrância em corridas de mesmo instante (`userSpeechStarted` e `keyPressed` convergem sempre para `text`, independentemente da ordem).

## Referências oficiais do Swift consultadas

- **`Clock`, `Instant` e `Duration` (Swift Standard Library / Swift Concurrency, SE-0329):** [https://docs.swift.org/latest/documentation/swift/clock](https://docs.swift.org/latest/documentation/swift/clock) e [https://docs.swift.org/latest/documentation/swift/duration](https://docs.swift.org/latest/documentation/swift/duration) — base para usar `ContinuousClock.Instant` e `Duration` (`.seconds(10)`, `.duration(to:)`, `.advanced(by:)`) em vez de inteiros crus em nanosegundos ou `Task.sleep`.
- **`Sendable` em tipos de valor (Swift 6):** [https://docs.swift.org/latest/documentation/swift/sendable](https://docs.swift.org/latest/documentation/swift/sendable) — base para modelar estado, eventos, efeitos e configuração como `struct`/`enum` `Sendable` e `Hashable`, com conformidade explícita nos tipos públicos e `InvocationClock: Sendable`.

## Como o app vai ligar (próxima etapa, fora desta rodada)

- Ao acionar o atalho global: criar `InvocationSession` com o `InvocationMode` configurado e `voiceSkippedInOnboarding` vindo de `OnboardingState.skippedSteps.contains(.voice) || selectedSpeechEngine == nil` (como `MenuController.swift` já faz hoje).
- Chamar `start()` e executar os efeitos em ordem; agendar o timer ocioso usando `timeoutDeadline` (ou `remainingTimeout`).
- Mapear `VoiceEvent.userSpeechStarted` → `.userSpeechStarted` e `VoiceEvent.endpointReached` → `.endpointReached`.
- A cada `keyPressed`/`textChanged` que resetar o prazo, reagendar o timer até o novo `timeoutDeadline`.
- Encaminhar `submitText`/`submitVoice` ao mesmo pipeline e às mesmas travas de segurança (`SafetyGate`).

## Verificação e revisão

- **TDD:** suíte `InvocationSessionTests` escrita antes da implementação (fase vermelha confirmada com erro de símbolo ausente `InvocationClock`).
- **Testes:** 32 testes em `InvocationSessionTests` sem nenhum `Task.sleep`, cobrindo modos, transições, corridas (`userSpeechStarted` × `keyPressed` no mesmo instante, `Esc` durante envio de texto e de voz, atalho durante fala e durante envio, `Esc` × timeout) e timer obsoleto.
- **Revisão manual nos dois eixos:**
  - *Corretude e bordas:* validados `textChanged("")` inicial, deleção até `""`, `idleTimeout` negativo/zero (limitado em `.zero`), idempotência de `start()` e `closed(_)`, ausência de efeitos duplicados de microfone em `text`, proteção contra timer obsoleto e `timeoutElapsed` em `voice`/`submitting`. Adicionados testes extras para `escapePressed` em `voice`, `shortcutPressed` em `ready`/`text`/`submitting(.voice)`, `timeoutElapsed` em `submitting` e corrida `Esc` × timeout.
  - *Portabilidade e Swift 6:* só `import Foundation`, nenhum `precondition`/`fatalError`, nenhum tipo de `Runtime/Voice`, todos os tipos públicos com doc comment em inglês e `Sendable`.
- **Gate:** `scripts/check-portable.sh` verde, `swift build -Xswiftc -warnings-as-errors` sem avisos e suíte completa verde (`VersaillesRuntimeTests`: 533/33 suítes, `VersaillesProvidersTests`: 162/19, `VersaillesPlatformTests`: 22, `VersaillesMacTests`: 300/37, `VersaillesCoreTests`: 106/1 — total 1.123 testes sem falhas).
