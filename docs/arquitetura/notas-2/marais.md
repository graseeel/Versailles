# Notas da Fase 2 — Marais (testes de voz e roteamento instáveis no CI, PR #39 / issue #13)

**Data:** 20/12/2026 · **Peças:** `Sources/VersaillesRuntime/Routing/TurnRouterEngine.swift`, `Tests/VersaillesRuntimeTests/Routing/TurnRouterDecisionTests.swift`, `Tests/VersaillesRuntimeTests/Voice/VoicePipelineTests.swift`

## Resumo

- **Reprodução confirmada sob carga simulada** (32 processos de CPU em paralelo + `nice -n 20` + `swift test --parallel`, 13 rodadas concluídas em 240 s antes do `timeout`):
  - `eachTurnPublishesItsOwnUserSpeechStart`: **10/13 falhas** (`VoicePipelineTests.swift:309` e `:311`).
  - `withTheMinimumDisabledTheSameClickStartsAndEndsATurn`: **4/13 falhas** (`VoicePipelineTests.swift:286`).
  - `decisionTimeoutAbandonsStubbornProviderThatIgnoresCancellation`: **8/13 falhas** (`TurnRouterDecisionTests.swift:627`).
  - `aNoiseBurstRaisesNeitherSpeechStartNorEndpoint`: 0/13 nas rodadas capturadas, mas usava o mesmo padrão frágil (`eventsWithin`).
- **Causa raiz:** os três testes falhavam por **dependência de tempo de parede**, não por defeito no tempo mínimo de fala nem no cancelamento do roteador:
  1. Em `VoicePipelineTests.swift`, `withTheMinimumDisabledTheSameClickStartsAndEndsATurn`, `eachTurnPublishesItsOwnUserSpeechStart` e `aNoiseBurstRaisesNeitherSpeechStartNorEndpoint` usavam `eventsWithin(pipeline.events, .milliseconds(400/600))`. Como `FakeSpeechToText(script: [])` mantém `transcripts` aberto até `cancel()`, cada `.endpointReached` espera os 50 ms inteiros de `finalDrainTimeout`. Sob contenção de CPU, o pipeline ultrapassa a janela fixa ou o coletor é cancelado antes de drenar o `AsyncStream`.
  2. Em `TurnRouterDecisionTests.swift`, `decisionTimeoutAbandonsStubbornProviderThatIgnoresCancellation` não tinha relógio injetável em `TurnRouterEngine`: usava `Task.sleep(for: .milliseconds(50))` real contra um provedor dormindo 2 s reais e exigia `metrics.decisionDuration < stubbornDuration / 4` (500 ms). Sob contenção, o próprio `Task.sleep` + escalonamento da corrida passa de 500 ms mesmo quando o roteador abandona o provedor antes do fim.
- **Correções (sem aumentar tempo limite e sem desligar testes):**
  - `VoicePipelineTests.swift`:
    - `withTheMinimumDisabledTheSameClickStartsAndEndsATurn` passa a iniciar `collectEvents(from: pipeline.events, until: { $0 == .endpointReached })` antes de `pipeline.start`.
    - `eachTurnPublishesItsOwnUserSpeechStart` passa a usar `collectEvents(from:untilCount:of:)` esperando 2 eventos `.endpointReached`, preservando as mesmas asserções de contagem e ordem.
    - `aNoiseBurstRaisesNeitherSpeechStartNorEndpoint` passa a anexar um turno sentinela de fala real após o clique + silêncio e usar um `actor RecordingFinishSession` que registra `appended.count` em cada `finishInput()`. Esperar o primeiro `.endpointReached` do sentinela garante, por ordem causal (sem `sleep`), que o clique inteiro foi processado sem disparar `.userSpeechStarted` nem `.endpointReached`.
    - Os helpers `eventsWithin` e `EventBox` (sem uso restante) foram removidos.
  - `TurnRouterEngine.swift`: adicionada a costura interna `RouterClock` (`internal`, com padrão `.continuous` usando `ContinuousClock`, sem mudar nenhuma API pública). `decisionDecision` e `withDecisionTimeout` usam `decisionClock.now()` e `decisionClock.sleep(budget)`.
  - `TurnRouterDecisionTests.swift`: `ManualDecisionClock` (portátil, protegido por `NSLock` e com tratamento de cancelamento via `withTaskCancellationHandler`) e `StubbornDecisionProvider` baseado em gate (`CheckedContinuation`, ignorando cancelamento até `release()`). O teste aguarda o provedor entrar em `decide`, confirma que o timer pediu exatamente o orçamento configurado (50 ms), avança o relógio injetado em 50 ms e verifica que `route` retornou imediatamente com `hasFinished() == false`, `metrics.decisionDuration == 50 ms`, `decisionTimedOut == true` e `usedPlannerFallback == true`; em seguida libera o gate (inclusive no caminho de erro) para evitar vazamento de tarefa/continuação.
- **Provas:**
  - **Sob a mesma carga pesada** (32 processos de CPU + `nice -n 20` + `--parallel`, **25/25** rodadas): **0/25 falhas** em todos os quatro testes (`eachTurnPublishesItsOwnUserSpeechStart`, `withTheMinimumDisabledTheSameClickStartsAndEndsATurn`, `aNoiseBurstRaisesNeitherSpeechStartNorEndpoint`, `decisionTimeoutAbandonsStubbornProviderThatIgnoresCancellation`).
  - **Mutação:** remover a verificação `candidateSpeechNanos >= Self.nanos(of: configuration.minimumSpeechDuration)` em `VoiceEndpointing.swift` derrubou `aNoiseBurstRaisesNeitherSpeechStartNorEndpoint` em 0,058 s (`appendedChunkCount()` e `chunkCountsAtFinish()` falharam porque o clique encerrou o turno prematuramente). O arquivo foi restaurado e conferido via `diff -q`.

## Achados fora do escopo (não editados)

Durante as 13 rodadas de reprodução sob carga pesada (`VersaillesRuntimeTests` inteiro), também apareceram falhas em testes fora desta entrega, registradas aqui para seus donos:

- `VoicePipelineTests.swift:1403` (`stopReturnsPromptlyWhenFinishInputIsStuck`): `elapsed < .seconds(1.5)` falhou sob contenção extrema (usa o timeout real de 500 ms de `tearDownListening` em `VoicePipeline.swift`). Não foi aumentado para respeitar a regra de não inflar limites de tempo; fica como melhoria futura se o CI acusar esse teste.
- `JevRealCallTests.swift:136-137` (`timeoutIsTransient`), `ScreenObserverTests.swift:546-548` e `1602-1605`, e `AgentTestDriverTests.swift:383` (`timeoutFinishesPromptlyWhenTurnCaptureAndJournalNeverRespond`): fora do meu escopo (pertencem a outros donos).

## Gate

Executado na cópia isolada (`~/work/versailles-marais`) com `--scratch-path ~/.versailles-build/marais` e `--jobs 2`:

| Passo | Resultado |
|---|---|
| Build estrito (`swift build --build-tests --jobs 2 -Xswiftc -warnings-as-errors`) | verde, zero avisos |
| Suíte inteira, passagem 1 (`swift test --skip-build`) | verde: 625 (`VersaillesRuntimeTests`, 47 suítes) · 166 (`VersaillesProvidersTests`, 19 suítes) · 23 (`VersaillesPlatformTests`) · 328 (`VersaillesMacTests`, 41 suítes) · 116 (`VersaillesCoreTests`, 3 suítes) |
| Suíte inteira, passagem 2 (`swift test --skip-build`) | verde, mesmos totais: 625 · 166 · 23 · 328 · 116 |
| `scripts/check-portable.sh` | verde (`portable targets have no forbidden imports or unallowlisted traps`) |
| Job Linux (`swift:6.4` no Docker) | **não executado** (`docker not found` neste Mac). Nada novo usa API exclusiva da Apple; `RouterClock` e `ManualDecisionClock` usam apenas `Foundation`, `ContinuousClock`, `Duration` e `NSLock`. |
| Revisão (`diff -u` linha a linha nos 3 arquivos) | limpa: nenhuma mudança de API pública; `RecordingFinishSession` convertido para `actor` (evita `NSLock.lock()`/`unlock()` em contexto `async` no Swift 6); `ManualDecisionClock` garante retomada única da continuação em corrida entre `advance(by:)` e `onCancel`; zero código morto (`eventsWithin` e `EventBox` removidos). |

Os 5 testes de AX pré-existentes documentados em `lalande.md` foram pulados nas rodadas de `VersaillesMacTests` (`ownWindowHitPolicyFollowsWindowServerOrder`, `accessibilityReaderHitTestsTopLeftGlobalPoints`, `onboardingDemoTurnSendsNoAccessibilityRequestToTheOwnProcess`, `inProcessAccessibilityRequestRunsAppKitOnTheCallingThread`, `readerNeverEntersOwnWindowsOffTheMainThread`), pois abortam em sessão Aqua neste Mac independentemente destas mudanças.

## Documentação oficial do Swift consultada

- `ContinuousClock` / `Clock` / `Duration` (`https://docs.swift.org/latest/documentation/` e documentação oficial Swift Concurrency): `ContinuousClock.Instant.duration(to:)`, `Duration` como `AdditiveArithmetic` e `ContinuousClock.sleep(for:)` como base portátil para a costura `RouterClock`.
- `withCheckedThrowingContinuation` e `AsyncStream` (Swift Concurrency): regra de retomada exata uma vez na continuação e tratamento de cancelamento via `withTaskCancellationHandler`.
- `NSLock` no SDK do macOS 27.2 (`NSLock.h`): `lock()`/`unlock()` marcados como `NS_SWIFT_UNAVAILABLE_FROM_ASYNC`, o que confirmou a escolha de `actor` para `RecordingFinishSession` em `VoicePipelineTests.swift`.
- `Package.swift` declara `// swift-tools-version: 6.0` e `.macOS(.v14)`: por isso `await` em `defer` (Swift 6.4) e `Synchronization.Mutex` (macOS 15+) não foram usados.
