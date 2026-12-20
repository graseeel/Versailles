# Notas da Fase 2 — Lully (pipeline de voz)

**Data:** 19/12/2026 · **Peça:** pipeline de voz (`Sources/VersaillesRuntime/Voice/`)

## O que foi entregue

### 0. Arrumação (absorção dos adapters)

- `VersaillesMac` passou a depender de `VersaillesProviders` no `Package.swift`
  (feito pelo orquestrador antes desta fase).
- `AppleSpeechProvider` conforma agora diretamente a `SpeechToTextProvider`
  (`id`/`kind`/`capabilities` + `makeSession`); `AppleSpeechSession` conforma a
  `SpeechToTextSession`; `AppleTextToSpeechProvider` conforma a
  `TextToSpeechProvider`. Os três mantêm o alias `rawID` para compatibilidade.
- `Sources/VersaillesProviders/Speech/AppleSpeechAdapters.swift` foi **removido**.
- A guarda de disponibilidade macOS 26 ficou dentro de `makeSession`
  (`guard #available(macOS 26, *)`), porque o protocolo congelado é do target
  macOS 14 e uma assinatura `@available` não satisfaz a conformidade.

### 1. `VoicePipeline` (portátil)

Arquivos em `Sources/VersaillesRuntime/Voice/`:

- `VoicePipeline.swift` — actor com `start`/`stop`/`cancel` idempotentes,
  escuta (microfone → sessão STT), publicação de transcripts e do nível RMS,
  `speak(_:)` cancelável com modo silencioso, barge-in com supressão de eco.
- `VoiceEndpointing.swift` — `VoiceEndpointingConfiguration` (limiar RMS 0,02 —
  cerca de −34 dBFS; janela de silêncio padrão **700 ms**, dentro da faixa
  600–800 ms do brief; limiar de fala 0,08; janela de supressão de eco 300 ms;
  cauda de eco 200 ms), `ChunkRMSLevel` (RMS PCM16/PCM32 sem framework de
  plataforma) e `VoiceEndpointingDetector` (puro, dirigido pelos
  `hostTimeNanos` dos chunks — determinístico em teste e independente do
  escalonador de tasks).

#### Endpointing e latência

- O detector dispara quando fala (acima do limiar) é seguida de pelo menos
  `silenceDuration` de silêncio; aí o pipeline chama `finishInput()` na sessão
  e emite `.endpointReached` **depois** de encaminhar o transcript final.
- O transcript final do provedor, sozinho, **não** encerra o turno enquanto o
  usuário ainda fizer som — só o silêncio medido encerra.
- **Impacto na latência:** cada milissegundo de `silenceDuration` entra direto
  no intervalo "fim da fala → primeira ação". Com 700 ms, o piso desse caminho
  é ~700 ms + o tempo do `finishInput()`/primeiro passo, acima das metas do
  `ciclo.md` (110/290 ms medem do fim da **detecção** à ação). A faixa
  600–800 ms é o equilíbrio pedido: abaixo de ~600 ms, pausas naturais no meio
  da frase viram cortes; acima de 800 ms, a conversa fica "lenta" sem ganho
  de precisão proporcional. **Recomendação:** manter 700 ms como padrão e
  expor a configuração para ajuste fino por ambiente (microfone perto/longe).

#### Barge-in e eco

- Enquanto o TTS toca, o microfone continua aberto (full-duplex precisa ser
  ligado pela implementação concreta de `AudioInput`).
- Energia acima de `speechThreshold` (0,08) **depois** da janela de supressão
  (300 ms do início do playback + 200 ms de cauda) para a fala na hora
  (`AudioOutput.stop()`) e emite `.bargeInDetected`.
- **Escolha documentada:** supressão **temporal**, não comparativa com o nível
  de saída. O contrato de plataforma não expõe nível de saída, então comparar
  exigiria estender o contrato; a janela temporal cobre o eco do início da
  frase da assistente (o caso comum de auto-disparo) sem mudar contratos.
  Limite conhecido: se o usuário falar nos primeiros 300 ms da resposta, essa
  fala é ignorada como eco — trocar a janela para perto de 150–200 ms em
  ambientes com voice processing ligado.
- Os chunks de microfone **não** são descartados durante a supressão: eles
  continuam alimentando a sessão STT (só a detecção de barge-in é suprimida),
  então a fala que motivou a interrupção já está transcrevendo quando a
  interrupção dispara. A supressão por cauda (`echoTailDuration`) existe na
  configuração, mas a implementação atual só usa a janela a partir do início
  do playback — a cauda fica para quando houver nível de saída no contrato.

#### Ordem dos eventos

- Os transcripts do provedor chegam numa task própria (a sessão é dona do
  stream), mas são **emitidos** pelo pump de áudio: drenados antes de cada
  chunk e novamente logo após `finishInput()` (com uma espera curta de 20 ms
  para o final que alguns provedores entregam a partir do `finishInput()`),
  sempre **antes** de `.endpointReached`. Resultado: `partial…, final,
  endpointReached` é garantido; os testes fixam essa ordem.

#### Ciclo de vida

- `start`/`stop`/`cancel` idempotentes e seguros entre tasks (actor;
  chamadas repetidas são no-op; `stop` fecha o microfone e cancela a sessão
  uma única vez). Depois do `stop()`, nenhum chunk chega à sessão e o
  microfone está fechado — fixado por teste.
- `speak` em modo silencioso é no-op imediato (sem síntese, sem playback, sem
  eventos); ligar o silencioso no meio da fala cancela o playback na hora.

### 2. Testes

`Tests/VersaillesRuntimeTests/Voice/VoicePipelineTests.swift` — 14 testes,
todos com fakes (`FakeAudioInput`, `FakeSpeechToText`, `FakeTextToSpeech`,
`FakeAudioOutput`), sem hardware nem TCC:

- endpointing por silêncio (detector puro + pipeline: `finishInput()` chamado
  e `.endpointReached` emitido);
- ordem partial → final → endpoint;
- barge-in durante o TTS (playback parado + `.bargeInDetected`);
- eco dentro da janela de supressão **não** interrompe;
- cancelamento no meio da fala (TTS lento de stream aberto);
- modo silencioso não sintetiza nem toca;
- `start`/`stop`/`cancel` idempotentes, microfone fechado, nenhum chunk após
  o `stop()`;
- nível RMS publicado para o overlay.

Suítes: `VoicePipeline` (10 testes) e `VoiceEndpointingDetector` (4 testes).

#### Teste opcional com áudio de arquivo + STT da Apple

Não incluído nesta fase: o caminho de arquivo já está coberto pelos testes da
Fase 1b (`RequiresTCCTests.fileTranscription`, `AppleSpeechTypesTests`) no
`VersaillesMacTests`, atrás da guarda de TCC. Um teste de pipeline com
`EngineAudioInput` real exigiria microfone/TCC e um WAV de fala em
`~/versailles-data/lully/`; fica para a rodada do TestHost.

## Validação

- `swift build --target VersaillesRuntime -Xswiftc -warnings-as-errors` ✅
- `swift build --target VersaillesMac -Xswiftc -warnings-as-errors` ✅ (após a absorção)
- `swift test --filter VoicePipelineTests` / `--filter VoiceEndpointingDetectorTests` ✅ 14/14
- `scripts/check-portable.sh` ✅ (ver relatório da entrega)
- Regressão 1b: suítes de Speech/Audio do `VersaillesMacTests` reexecutadas
  (ver relatório da entrega).

## Limites conhecidos

1. **Cauda de eco não implementada** — `echoTailDuration` está na configuração,
   mas só a janela inicial suprime hoje (ver "Barge-in e eco").
2. **Espera fixa de 20 ms** após `finishInput()` para drenar o transcript
   final: provedores mais lentos podem entregar o final depois do
   `.endpointReached`. Se o coordenador precisar de garantia forte, o caminho
   é um sinal explícito no contrato (ver pedidos).
3. **Erros de stream são engolidos** (`emitFailure` é no-op): o pipeline não
   tem evento de falha tipado; o coordenador observa o fechamento dos streams.
4. **Full-duplex depende da implementação** de `AudioInput` (voice processing);
   com `FakeAudioInput` e com `EngineAudioInput` sem voice processing, o eco
   acústico real pode ser maior que o modelado nos testes.

## Pedidos de contrato

1. **Evento de falha do pipeline / do STT** — um caso em `AgentEvent` (ou no
   `VoiceEvent` do Runtime) para erro de provider/stream, em vez de engolir o
   erro. Hoje o coordenador só percebe pelo fechamento do stream.
2. **Sinal de "transcript final entregue"** na sessão STT (ou garantia
   documentada de que `finishInput()` retorna só após emitir o final) — elimina
   a espera heurística de 20 ms e a corrida partial/final/endpoint.
3. **Nível de saída** em `AudioOutput` (RMS do playback) — permitiria supressão
   de eco comparativa (entrada vs. saída) em vez de só temporal, e a cauda de
   eco real. Opcional; a janela temporal cobre o caso hoje.

---

## Rodada de correções da Fase 2

**Data:** 19/12/2026 · **Base:** `revisao-f2-voz.md` (B1–B10), seção
"Re-revisão (Dangeau)" de `revisao-1b-lully.md` (A2) e adendo
`lully-voz-r2-adendo.md`.

### Divisão de escopo com Couperin

Conforme o adendo, `Sources/VersaillesMac/Audio/`,
`Sources/VersaillesProviders/Speech/WAVEncoder.swift`,
`Tests/VersaillesMacTests/Speech/RequiresTCCTests.swift` e os testes de
áudio/WAV passaram para o **Couperin** (A1, A3, A4, A5 e Tarefa 2). Um patch
inicial feito antes do adendo em `EngineAudioInput.swift`,
`PCMBufferAccess.swift` e `WAVEncoder.swift` foi salvo em
`~/versailles-data/lully-audio-patch.diff` e **não** foi entregue; os três
arquivos (mais `RequiresTCCTests.swift` e os testes de WAV em
`Tests/VersaillesProvidersTests/Speech/DangeauRegressionTests.swift`) foram
restaurados na cópia de trabalho.

### Causa raiz do travamento (B1, crítico)

Em `VoicePipelineTests.bargeInDuringTTSSStopsPlaybackAndEmitsEvent`:

1. `FakeAudioInput` entregava todos os chunks (`silentChunk`, `loudChunk`)
   imediatamente no `start()`, sem cadência, e `FakeTextToSpeech` entregava
   os 3 chunks sincronamente.
2. Quando o chunk alto era processado antes de `speak()` marcar
   `isSpeaking = true` (ou depois de `FakeAudioOutput.play` já ter terminado),
   `noteLevel(_:)` via `isSpeaking == false` e nunca emitia `.bargeInDetected`.
3. `collectEvents` não tinha prazo e `VoicePipeline.events` nunca era
   finalizado (agora também fecha em `deinit`), então o `for await` ficava
   suspenso para sempre (0% de CPU, thread principal ociosa).

**Decisão sobre latch de energia pré-TTS:** optamos por **não** latchar
energia alta recebida antes de `speak()` para não disparar falso barge-in com
o final da própria pergunta do usuário que precede a resposta falada. O teste
foi reescrito com `ControlledAudioInput` + `SlowTextToSpeech` (o chunk alto só
é emitido depois de `output.isPlaying == true`), todo `collectEvents`/
`collectLevels` tem prazo explícito com `Issue.record`, todos os testes
assíncronos têm `@Test(.timeLimit(.minutes(1)))`, e os testes de barge-in e
`stop()` cancelam o `speakTask`/pipeline antes de aguardar `speakTask.value`
para nunca pendurar nem sob mutação.

### Correções aplicadas

- **B1 (`VoicePipeline.swift`, `VoicePipelineTests.swift`):** correção da
  corrida de reentrância em `stopSpeakingInternal` (limpa `isSpeaking`,
  `speechStartedAt`, `speechTask` e avança `speechGeneration` **antes** do
  `await output.stop()`), relógio monotônico (`ContinuousClock`) para a
  janela de eco, `deinit` fechando `eventsContinuation`/`levelContinuation`,
  emissão única de `.bargeInDetected` seguida de `.speechFinished`.
- **B2 (`VoicePipeline.swift`):** `startingListenToken` + `listenGeneration`
  antes do primeiro `await` em `start()`: chamadas concorrentes não abrem
  duas sessões e `stop()`/`cancel()` durante `start()` abortam a sessão/mic
  antes de publicar `isListening = true`.
- **B3 (contrato nº 2 aprovado — sem espera fixa de 20 ms):**
  - `AppleSpeechSession.finishInput()` agora drena `analysisTask` e
    `resultsTask` (sob `finalizeTimeout`) **antes** de retornar.
  - `OpenAISpeechToTextSession.finishInput()` já aguarda o HTTP e emite o
    final antes de retornar (contrato documentado).
  - Fakes de STT em `Sources/VersaillesTestSupport/`: apenas comentários de
    contrato adicionados (nenhuma lógica alterada):
    - `Fakes/Providers/FakeSpeech.swift` linhas 71–72
    - `Fakes/Speech/FakeSpeechProviders.swift` linhas 139–140
  - `VoicePipeline`: removida a espera fixa de 20 ms; `PendingTranscripts`
    acorda imediatamente via `CheckedContinuation` quando o final chega (com
    teto `finalDrainTimeout = 500 ms` caso o provedor atrase ou não emita
    final) e drena a fila restante antes de encerrar o loop.
- **B4 (`VoicePipeline.swift`, decisão do `ciclo.md` §3):**
  - `stop()` encerra tudo (chama `stopSpeaking()` e fecha escuta/sessão).
  - `stopSpeaking()` para apenas a fala.
  - `speak()` usa `withTaskCancellationHandler` e checa `isMuted`/
    `Task.isCancelled` após `stopSpeaking()`: cancelar a `Task` chamadora para
    o playback imediatamente. `setMuted(true)` também para o `AudioOutput`
    respeitando `speechGeneration`.
  - `.speechFinished` sai **exatamente uma vez** por fala encerrada (natural,
    barge-in, `stop`, `stopSpeaking`, `cancel`, `setMuted(true)` ou erro).
- **A2 (`AppleSpeechSession.swift`):** `withTimeout` reescrito como corrida
  não estruturada com `TimeoutResumeOnce` (fora da função genérica) e
  `withCheckedThrowingContinuation` + `withTaskCancellationHandler`;
  `cancel()` também aplica `withTimeout(.seconds(2))` ao `resultsTask`.
- **B5 (`VoiceEndpointing.swift`):** documentado que `hostTimeNanos` precisa
  ser monotônico crescente (timestamps constantes/zero não avançam a janela).
- **B6:** conforme `ciclo.md` §2 passo 2, a voz **não** emite fração do
  enunciado; nenhum comentário em `Voice/` promete fração.
- **B7 (`VoiceEndpointing.swift`, `VoicePipeline.swift`,
  `VoicePipelineTests.swift`):** removida a configuração morta
  `echoTailDuration` e o comentário que a prometia; `echoDuringSuppressionWindowDoesNotBargeIn`
  reescrito com `ControlledAudioInput` + `SlowTextToSpeech` (não-vazio).
- **B8 (`VoicePipeline.swift`):** falha em `audioInput.start` cancela a
  sessão STT recém-criada; `tearDownListening` aguarda as tasks canceladas
  com teto de 500 ms.
- **B9 (`VoicePipeline.swift`):** erro no stream de transcrições não gera
  mais um `Transcript` vazio falso e sinaliza `markStreamFinished()` para não
  segurar `waitForFinal`. Mantido `.bufferingNewest(64)` no `events` como
  limite conhecido (eventual perda em consumidor muito lento).
- **B10 (`VoicePipelineTests.swift`):** prazos explícitos em todas as
  esperas, `@Test(.timeLimit(.minutes(1)))` nos testes assíncronos e
  eliminados os `sleep`s frágeis de barge-in/eco.

### Mutações reais executadas

Cada mutação foi aplicada temporariamente em `~/work/versailles-lully` e
revertida em seguida:

| Achado | Mutação | Teste | Resultado |
| --- | --- | --- | --- |
| B1 | Desabilitar `stopSpeakingInternal(emitBargeIn: true)` em `noteLevel` | `bargeInDuringTTSSStopsPlaybackAndEmitsEvent` | **Morta** (5,241 s, timeout + 4 issues, sem travar) |
| B2 | Remover `startingListenToken == nil` em `start()` | `concurrentStartOpensOneSessionAndStopDuringStartAborts` | **Morta** (0,021 s, `makeSessionCalls == 1`) |
| B3 | Trocar `waitForFinal` por `Task.sleep(20 ms)` | `delayedFinalTranscriptArrivesBeforeEndpoint` (300 ms) | **Morta** (0,026 s, `finals == []`) |
| B4 | Remover `await stopSpeaking()` de `stop()` | `stopDuringSpeechStopsPlaybackAndEmitsSpeechFinishedOnce` | **Morta** (0,013 s, `stopCountAfterStop == 0`) |
| A2 | Reverter `withTimeout` para `withThrowingTaskGroup` | `WithTimeoutRegressionTests.returnsPromptlyOnStuckOperation` | **Morta** (`elapsed == 2,116 s` > 1,0 s) |

As mutações B1 e B2 também revelaram fragilidades nos próprios testes sob
falha (`speakTask.value` sem cancelar playback antes; `SlowSTT` guardando só
1 `CheckedContinuation`); ambas foram corrigidas antes do build final.

### Validação final

- `swift build --build-tests --scratch-path ~/.versailles-build/lully --jobs 2 -Xswiftc -warnings-as-errors`: **limpo** (61,82 s).
- `sh scripts/check-portable.sh`: **verde**.
- `VoicePipeline` + `VoiceEndpointingDetector`: **20/20** (0,323 s).
- `OpenAI-compatible speech providers` + fakes STT: **13/13** (0,002 s).
- `VersaillesMacTests` (`Apple|Speech|PCM|WithTimeout`, sem TCC): **11/11** (0,551 s, incluindo P5 2 enunciados em 0,551 s e A2 `withTimeout` em 0,110 s).
- Laço `bargeInDuringTTSSStopsPlaybackAndEmitsEvent` (30× seguidas): **30/30 verde, 0 falhas** (47 s, sem travar).

---

## Rodada 3

**Data:** 19/12/2026 · **Base:** seção "Re-revisão 2 (Dangeau)" de
`revisao-f2-voz.md` (R1–R4) e briefing `lully-voz-r3.md`.

### Correções e decisões

- **R1 [ALTO] — corrigido (`VoicePipeline.swift`, `VoicePipelineTests.swift`):**
  - `tearDownListening(cancelSession:)` agora limpa `startingListenToken = nil`
    sincronamente logo após avançar `listenGeneration`, antes de qualquer
    `await`. Assim, um `start()` chamado imediatamente após `stop()` enquanto
    o `start()` anterior ainda está estacionado em `makeSession` ou
    `audioInput.start` não é mais perdido em silêncio (e um `makeSession`
    travado não prende o slot para sempre).
  - Na segunda janela de suspensão (`audioInput.start`), se o starter antigo
    retornar com `listenGeneration` desatualizada, ele agora só chama
    `audioInput.stop()` quando `!isListening && startingListenToken == nil`,
    garantindo que não derrube o microfone de um `start()` novo. Em ambos os
    casos, o starter antigo cancela apenas a própria sessão STT local, e seu
    `defer` preserva o token do dono atual.
  - Novos testes em `VoicePipelineTests`:
    - `restartAfterStopWhileStartInFlightSucceeds` (sonda do Dangeau:
      `makeSession` estacionado → `stop()` → segundo `start()` antes de
      liberar o gate → verifica escuta ativa, 2 chamadas a `makeSession`, 1
      configuração de mic e cancelamento apenas da primeira sessão após
      liberar o gate).
    - `restartAfterStopWhileAudioInputStartInFlightDoesNotStopNewMic` (caso
      irmão na janela de `audioInput.start`).
- **R2 [BAIXO] — mantido como limite conhecido e documentado (`VoiceEndpointing.swift`):**
  - `finalDrainTimeout` permanece limitado (padrão 500 ms, configurável)
    porque o contrato nº 2 mantém `transcripts` aberto entre enunciados; uma
    drenagem sem teto travaria indefinidamente caso um provedor fora do
    contrato não emitisse final nem fechasse o stream. Para provedores que
    cumprem o contrato nº 2, o teto cobre apenas o salto
    `transcriptTask → PendingTranscripts`.
- **R3 [BAIXO] — corrigido (`AppleSpeechSession.swift`):**
  - Adicionado `analysisEpoch` em `State`, incrementado em `startAnalysis()`,
    em `cancel()` e nos caminhos de timeout/erro de `finishInput()`.
    `resultsTask`, `makeTranscript(from:epoch:)` e o tratamento de erro de
    `analysisTask`/`resultsTask` checam `analysisEpoch == epoch && !cancelled`,
    impedindo que uma task abandonada emita final tardio ou rotacione o
    `utteranceID` do enunciado seguinte.
  - Os timeouts e erros na drenagem de `analysisTask` e `resultsTask` em
    `finishInput()` não são mais engolidos (`_ = try?`): agora cancelam as
    tasks pendentes, avançam `analysisEpoch` e lançam
    `VersaillesError.providerUnavailable(...)` (retornando em silêncio apenas
    quando `cancel()` foi chamado concorrentemente). No caminho de erro ou
    timeout da etapa 2 (`finalizeAndFinishThroughEndOfInput`), as tasks
    também são canceladas e o epoch avançado.
  - Limite conhecido de teste: o caminho de timeout real da `resultsTask` não
    tem teste unitário dedicado (exigiria dublar `SpeechAnalyzer` da Apple).
- **R4 [BAIXO] — corrigido (`VoicePipeline.swift`, `VoicePipelineTests.swift`):**
  - `awaitTasksWithTimeout` foi reescrito com corrida não estruturada
    (`TimeoutGate` com `NSLock` + `CheckedContinuation`, no mesmo padrão do
    `withTimeout` de `AppleSpeechSession`). Uma `listenTask` não cooperativa
    (por exemplo, presa em `finishInput()`) não segura mais `stop()` além do
    teto de 500 ms.
  - Novo teste `stopReturnsPromptlyWhenFinishInputIsStuck` (ignora
    cancelamento por 3 s; `stop()` retorna em ~0,52–0,55 s).
- **Correção acessória de estabilidade de teste (`VoicePipelineTests.swift`):**
  - Durante a execução de `Voice|Speech`, `levelStreamPublishesInputLevels`
    falhou uma vez porque `count: 2` podia capturar duas amostras altas
    emitidas por `levelTask` e `listenTask` antes da amostra silenciosa. O
    teste agora aguarda explicitamente até observar tanto um nível `> 0.1`
    quanto um nível `== 0` (com prazo de 5 s). O helper `collectLevels`, que
    ficou sem uso, foi removido.

### Mutação real (R1)

| Achado | Mutação | Teste | Resultado |
| --- | --- | --- | --- |
| R1 | Remover `startingListenToken = nil` de `tearDownListening` | `restartAfterStopWhileStartInFlightSucceeds` | **Morta** (0,014 s, 7 issues, sem travar) |

Arquivo restaurado do backup limpo e conferido por `diff`.

### Validação final (Rodada 3)

- `sh scripts/check-portable.sh`: **verde**.
- `swift build --build-tests --scratch-path ~/.versailles-build/lully --jobs 2 -Xswiftc -warnings-as-errors`: **limpo** (4,53 s após correção do teste; 25,59 s no build completo).
- `swift test --skip-build --scratch-path ~/.versailles-build/lully --no-parallel --filter "Voice|Speech" --skip RequiresTCC`:
  - `VersaillesRuntimeTests`: **30/30** (1,587 s; inclui `VoicePipeline` 19/19 e `VoiceEndpointingDetector` 4/4).
  - `VersaillesProvidersTests`: **13/13** (0,007 s).
  - `VersaillesMacTests`: **8/8** (0,156 s).
  - `VersaillesCoreTests`: **2/2** (0,006 s).
- `VersaillesMacTests` (`WithTimeout|AppleConformance|fileTranscription|Two utterances`): **5/5** (0,681 s, incluindo P5 2 enunciados em 0,155 s e A2 em 0,108 s).
- Laço `bargeInDuringTTSSStopsPlaybackAndEmitsEvent` (30× seguidas): **30/30 verde, 0 falhas**.

---

## Rodada 4

**Data:** 19/12/2026 · **Base:** seção "Conferência da rodada 3 (Dangeau)" de
`revisao-f2-voz.md` (residuais baixos R3b e R5) e briefing `lully-voz-r4.md`.

### Correções aplicadas

- **R3b [BAIXO] — corrigido nos dois lados (`AppleSpeechSession.swift`, `VoicePipeline.swift`, `VoicePipelineTests.swift`):**
  - **Sessão Apple (`AppleSpeechSession.swift`):** adicionado `failed` e
    `failureError` em `State` e o auxiliar único `failSession(_:analysis:results:)`,
    chamado em todos os caminhos de erro/timeout de `finishInput()` (etapas 2,
    3a, 3b e 4) e nas falhas de `analysisTask`/`resultsTask`. Em vez de deixar
    uma sessão zumbi com `inputContinuation == nil` e stream de transcrições
    aberto, a sessão se declara encerrada: marca `failed = true`, registra
    `failureError`, avança `analysisEpoch`, libera `analyzer`/`transcriber`,
    cancela as tasks pendentes e fecha `continuation` lançando o
    `VersaillesError`. Chamadas subsequentes a `append(_:)` ou `finishInput()`
    lançam imediatamente esse erro. Se `cancel()` correu em paralelo, os
    blocos `catch` retornam em silêncio e não sobrescrevem o cancelamento.
  - **Pipeline (`VoicePipeline.swift`):**
    - Removido o `try? await session.finishInput()` que engolia o erro. Erros
      em `session.finishInput()`, `session.append(_:)` ou no stream de áudio
      agora passam por `handleListeningFailure(_:session:generation:)`, que
      verifica `listenGeneration == generation && isListening`, avança
      `listenGeneration`, zera `startingListenToken`, marca
      `isListening = false`, limpa `listenTask`/`levelTask`/`session`, cancela
      `levelTask`, fecha o microfone (`audioInput.stop()`), cancela a sessão
      falha (`failedSession.cancel()`) e só então publica o erro normalizado —
      tudo sem aguardar a própria `listenTask` (sem deadlock de 500 ms). Nenhum
      `.endpointReached` é emitido após erro em `finishInput()`, e um novo
      `start()` em seguida funciona de forma limpa.
    - Adicionado `public let errors: AsyncStream<VersaillesError>` (com
      `.bufferingNewest(64)`, finalizado em `deinit`) em vez de criar um novo
      caso em `VoiceEvent`, porque adicionar um caso a `VoiceEvent` quebraria o
      `switch` exaustivo em `SessionCoordinator.swift` (dono: Bontemps, fora do
      escopo de escrita do Lully). Para integrar ao barramento de eventos do
      ciclo, o Bontemps/orquestrador pode consumir `pipeline.errors` em
      `VoiceIO`/`SessionCoordinator` ou aprovar `VoiceEvent.failure(VersaillesError)`
      junto com o braço correspondente no coordenador.
    - Falhas no stream de transcrições (`transcriptTask`) também publicam em
      `pipeline.errors` via `emitFailure(_:forGeneration:)` (ignorando
      cancelamento e mantendo o comportamento de não inventar transcrição vazia
      do B9).
  - **Testes (`VoicePipelineTests.swift`):**
    - Novo teste `finishInputFailureEmitsErrorAndStopsListening`: confirma que
      o erro sai em `pipeline.errors`, `isListeningNow == false`, a sessão foi
      cancelada, nenhum `.endpointReached` foi emitido, nenhum chunk posterior
      chega à sessão morta e um novo `start()` recupera a escuta.
    - `transcriptStreamErrorDoesNotEmitFakeEmptyTranscript` agora também
      verifica a emissão de `.network("dropped")` em `pipeline.errors`.
- **R5 [BAIXO] — corrigido (`VoicePipelineTests.swift`):**
  - Promovida a sonda B do Dangeau a teste permanente:
    `restartAfterStopWhileSecondStartParkedInAudioInputDoesNotStopNewMic`. O
    fake `GateBothStartsAudioInput` estaciona tanto a primeira quanto a segunda
    chamada de `audioInput.start`; a primeira é liberada enquanto a segunda
    ainda está estacionada (`isListening == false`,
    `startingListenToken != nil`), exercitando diretamente o ramo do token na
    guarda de `VoicePipeline.swift:165`.

### Mutações reais executadas

Backup limpo salvo em scratch, cada mutação aplicada isoladamente, teste
executado, arquivo restaurado e conferido por `diff -u` (limpo):

| Achado | Mutação | Teste | Resultado |
| --- | --- | --- | --- |
| R3b | Reverter `do { try await session.finishInput() } catch { ... }` para `try? await session.finishInput()` | `finishInputFailureEmitsErrorAndStopsListening` | **Morta** (5,149 s, 6 issues, sem travar; `emittedError == nil`, sessão não cancelada, chunk posterior entregue) |
| R5 (M2) | Remover `, startingListenToken == nil` de `if !isListening, startingListenToken == nil` | `restartAfterStopWhileSecondStartParkedInAudioInputDoesNotStopNewMic` | **Morta** (0,028 s, 3 issues, sem travar; `input.stopCount() == 1` em vez de `0`) |

### Limites conhecidos (atualizados)

- O caminho de timeout real da `resultsTask` em `AppleSpeechSession` continua
  sem teste unitário dedicado (exigiria dublar `SpeechAnalyzer` da Apple).
- `VoicePipeline.errors` foi exposto como stream separado para não quebrar o
  `switch` exaustivo de `SessionCoordinator.swift` (Bontemps).

### Validação final (Rodada 4)

- `sh scripts/check-portable.sh`: **verde**.
- `swift build --build-tests --scratch-path ~/.versailles-build/lully --jobs 2 -Xswiftc -warnings-as-errors`: **limpo** (2,68 s incremental; 35,12 s no build anterior).
- `swift test --skip-build --scratch-path ~/.versailles-build/lully --no-parallel --filter "Voice|Speech" --skip RequiresTCC`:
  - `VersaillesRuntimeTests`: **32/32** (1,923 s; `VoicePipeline` 1,544 s, incluindo `finishInputFailureEmitsErrorAndStopsListening` em 0,370 s e `restartAfterStopWhileSecondStartParkedInAudioInputDoesNotStopNewMic` em 0,020 s).
  - `VersaillesProvidersTests`: **13/13** (0,005 s).
  - `VersaillesMacTests`: **8/8** (0,180 s).
  - `VersaillesCoreTests`: **2/2** (0,005 s).
- `swift test --skip-build --scratch-path ~/.versailles-build/lully --no-parallel --filter "WithTimeout|AppleConformance|fileTranscription" --skip RequiresTCC`: **3/3** (0,441 s; A2 `withTimeout` em 0,100 s).
- Laço `bargeInDuringTTSSStopsPlaybackAndEmitsEvent` (30× seguidas): **30/30 verde, 0 falhas**.

---

## Rodada 5

**Data:** 20/12/2026 · **Base:** briefing `lully-voz-r5.md` (R7, guarda de
idioma no CI e padrão Sendable do SDK 26).

### Correções aplicadas

- **R7 — publicação única de falha terminal (`VoicePipeline.swift`,
  `VoicePipelineTests.swift`):** o erro do `transcriptTask` agora passa por
  `handleListeningFailure(_:session:generation:)`, a mesma fonte única usada
  pelas falhas de áudio, `append` e `finishInput`. A guarda de geração invalida
  a escuta antes do teardown e da publicação; uma segunda chegada da mesma
  falha é suprimida. O auxiliar `emitFailure` e o `forwardTranscript` sem uso
  foram removidos. O teste existente de erro no stream agora também confirma
  que a escuta foi encerrada, em vez de esperar um endpoint após falha terminal.
- **Teste de contagem determinístico:** `terminalTranscriptFailurePublishesExactlyOnce`
  usa uma sessão fake cujo primeiro `append` fecha o stream de transcrições com
  `.network("terminal")`, aguarda 100 ms e lança o mesmo erro. Essa ordem força
  a chegada do erro do stream antes da falha de `append`; um segundo chunk
  cobre a reentrada e o consumidor conta todas as publicações.
- **Guarda de pt-BR (`DangeauRegressionTests.swift`):**
  `providersConveyThroughProtocols` usa a sobrecarga assíncrona
  `.enabled(_:_:)` do swift-testing, consultando
  `AppleSpeechProvider.isSystemLocaleAvailable("pt-BR")` — o mesmo
  `SpeechTranscriber.supportedLocales` usado pelo provedor. Sem o idioma, o
  teste é reportado como **skipped** com o motivo declarado; não há retorno
  antecipado no corpo. O caminho de erro de idioma continua coberto por
  `AppleSpeechNoTCCTests.localeGate`, sem dependência do asset pt-BR.
- **SDK 26 (`AppleSpeechTypes.swift`):** `PCMBufferDecoder` agora reutiliza a
  `ConverterInputBox` já existente em `PCMBufferAccess.swift`, sem alterar a
  caixa nem os arquivos do Couperin. O bloco captura apenas a caixa Sendable;
  `take()` preserva a semântica one-shot e o resultado da conversão.

### Mutação real (R7)

Revertida temporariamente a chamada de `handleListeningFailure` para o antigo
`emitFailure` direto. O teste novo **falhou pela contagem esperada**, com
`errors == [.network("terminal"), .network("terminal")]` em vez de uma única
publicação. A correção foi restaurada antes do build e das dez rodadas finais.

### Validação final

- `swift build --scratch-path ~/.versailles-build/lully --jobs 2 -Xswiftc -warnings-as-errors --build-tests`: **limpo** (8,65 s no build final).
- `sh scripts/check-portable.sh`: **verde**.
- `swift test --skip-build --scratch-path ~/.versailles-build/lully --no-parallel --filter "VoicePipeline|AppleSpeech|DangeauRegression"`, **10/10 rodadas verdes**, cada uma com:
  - `VersaillesRuntimeTests`: **26/26**;
  - `VersaillesProvidersTests`: **7/7**;
  - `VersaillesMacTests`: **19 aprovados + 2 skips explícitos por fixture ausente**, total 21.
- `providersConveyThroughProtocols`: **executou e passou nas 10 rodadas** com
  pt-BR nesta máquina (não foi pulado). `localeGate`: **passou nas 10 rodadas**.
- Os dois skips em cada rodada são os testes de arquivo existentes, pela
  ausência de `~/versailles-data/lully/audio/pt01_v1.wav`; não pertencem a esta
  alteração e exibem o motivo no relatório.

### Arquivos desta entrega

- `Sources/VersaillesRuntime/Voice/VoicePipeline.swift`
- `Tests/VersaillesRuntimeTests/Voice/VoicePipelineTests.swift`
- `Sources/VersaillesMac/Speech/AppleSpeechTypes.swift`
- `Tests/VersaillesMacTests/Speech/DangeauRegressionTests.swift`
- `docs/arquitetura/notas-2/lully.md` (esta seção)
# Notas do Lully — Parakeet local

## Parakeet: interface para onboarding e UI

Implementação em `Sources/VersaillesMac/Speech/Parakeet/`. Não altera `Onboarding/` nem `AppShell/` e não baixa nada na inicialização, na consulta de estado nem na criação de sessão. Só `download()` inicia rede, sempre após ação explícita da pessoa.

```swift
let manager = ParakeetModelManager()
let estado = await manager.state
// .notDownloaded | .downloading(progress: Double) | .ready | .error(String)
let mudanças: AsyncStream<ParakeetModelState> = await manager.states
let tamanho: Int64 = manager.expectedDownloadSize // bytes; rótulo público: "630 MB"
let destino: URL = manager.modelDirectory
// ~/Library/Application Support/Versailles/Models/parakeet-ultra-coreml/

try await manager.download() // começa ou retoma o .partial; emite progresso
await manager.cancelDownload() // conserva bytes parciais para retomar
try await manager.remove() // remove somente o modelo desta variante
let provider = ParakeetSpeechToTextProvider(modelManager: manager)
// ParakeetSpeechToTextProvider: SpeechToTextProvider, id "parakeet-local".
// "Usar" = registrar provider após state == .ready; makeSession falha se não estiver pronto.
```

`ParakeetModelAttribution` expõe `displayText` para a interface:
"Parakeet Ultra · FluidInference / Moondream / NVIDIA · CC BY 4.0".

A consulta `state` confere todos os arquivos e seus SHA-256, não apenas a presença da pasta. Download usa requisições `Range` e `.partial`; arquivo com digest incorreto falha e não é aceito como pronto. Remover não está disponível durante um download ativo.

## Medição real em pt-BR (macmini)

Modelo verificado em `~/Library/Application Support/Versailles/Models/parakeet-ultra-coreml`, fora do repositório. Áudios Luciana e Eddy via `say`, WAV mono 16 kHz. WER usa distância de Levenshtein por palavras, minúsculas e sem pontuação. `finishInput()` inclui inferência, mas não criação do provider. Primeira execução fria mediu 19,08 s de carregamento/inferência; otimização posterior reutiliza todos os backings do joint.

| Áudio | Ultra: WER / final | Apple Speech: WER / final |
|---|---|---|
| abre-safari | 33,3% / 0,404 s | 33,3% / 0,178 s |
| clica-enviar | 0% / 0,092 s | 33,3% / 0,071 s |
| para | 0% / 0,081 s | 0% / 0,057 s |
| versailles | 0% / 0,105 s | 20% / 0,105 s |
| frase Luciana | 16,7% / 0,115 s | 0% / 0,107 s |
| frase Eddy | 25% / 0,115 s | 91,7% / 0,111 s |
| longo 15,07 s, múltiplas janelas | 3,03% / 0,290 s | 9,09% / 0,233 s |

Nas seis frases do benchmark curto: Ultra 12,5% WER agregado simples; Apple 27,8%. `/usr/bin/time -l` na suíte completa otimizada: **743.342.080 bytes de RSS máximo** (~709 MiB); `peak memory footprint` reportado: 200.852.560 bytes. O teste real está atrás de `VERSAILLES_PARAKEET_REAL=1`, não roda no CI, grava `~/versailles-data/lully/parakeet/benchmark.tsv` e compara a Ultra com a Apple nos mesmos WAVs.

## Validação

- Build `--build-tests --jobs 2 -Xswiftc -warnings-as-errors`: verde.
- `VersaillesMacTests` sem TCC: **174 testes aprovados**, zero crashes; skips apenas por hardware/permissões. Suíte portátil completa sem TCC também verde.
- `scripts/check-portable.sh`: verde; nenhum import Apple foi acrescentado aos alvos portáteis.
- Dez testes locais: tokenizer, TDT (inclusive duração zero e último frame), SHA corrompido, partial completo corrompido com retry, Range/retomada, cancelamento e remoção; hardware permanece pulado por padrão. O servidor HTTP local é implementado no próprio teste, sem Python nem arquivos externos.
- Revisão independente: corrigidos emissões na borda do TDT, avanço prematuro com duração zero, retry após SHA inválido, hermeticidade dos testes, cancelamento da inferência/SHA e escrita de downloads em blocos de 64 KiB.
- Sem downloads automáticos; modelos nunca entram no repositório.

## Modelo, licença e atribuição

- Escolha: `FluidInference/parakeet-ultra-coreml`, revisão fixa `5656a47892b4a1f6fa2d4234d1f08abc4900a23a`.
- Deriva de `moondream/parakeet-ultra`, pós-treinamento de `nvidia/parakeet-tdt-0.6b-v3`.
- Português consta na lista oficial de 25 idiomas, assim como na v3; a Ultra melhora a média FLEURS publicada de 14,81% para 11,67% WER.
- Licença confirmada no cartão oficial: **CC-BY-4.0**. Atribuição também registrada no `NOTICE` e exposta pela API acima.
- O diretório publicado tem cerca de 630 MB; a API mostra o total exato de bytes dos artefatos necessários antes do download (632.163.378 bytes nesta revisão). O encoder sozinho tem 595 MB.
- Sem dependência externa: CoreML, CryptoKit e Foundation. Partes do pipeline são adaptações do FluidAudio, Apache-2.0; o histórico e a atribuição ficam no `NOTICE`.

## Estudo do Sotto

Código conferido em `Sotto/Core/ParakeetEngine.swift`, `ModelManager.swift`, `AudioCaptureService.swift` e `DictationCoordinator.swift`; licença MIT de Evert Junior. Nenhum trecho foi copiado.

- Usa `AsrModelVersion.ultra` (`parakeet-ultra`, ~630 MB), de `FluidInference/parakeet-ultra-coreml`, com os quatro `.mlmodelc` e `parakeet_vocab.json`; substituiu a v3 pela Ultra.
- Converte para Float32 mono 16 kHz, sem normalizar ganho nem VAD específico no caminho Parakeet. A ditagem é push-to-talk; áudio abaixo de 1 s é preenchido com zeros.
- Passa o idioma primário escolhido (`pt-BR` → `pt`) ao decoder. Não injeta prompt, contexto ou vocabulário e não altera a pontuação do Parakeet. O "polish" posterior é um serviço de IA independente e opcional, não parte do STT.
- Adotado: Ultra, idioma primário, PCM 16 kHz, preenchimento mínimo, sem pós-processamento que mude o comando do usuário. Não adotado: dependência FluidAudio, exclusão do cache ao cancelar (aqui retomamos com Range e SHA), nem IA posterior.
- A comparação abaixo usa exatamente a Ultra e o Apple Speech nos mesmos arquivos.

## Sessão e memória

O TDT é em lote. `append` acumula PCM mono 16 kHz; não há parciais nem retranscrição periódica. `finishInput()` executa o enunciado inteiro, emite exatamente um final no stream e só então retorna; o stream permanece aberto para o próximo enunciado. `cancel()` fecha a sessão. O provedor carrega os quatro modelos sob demanda e descarrega após 60 s ocioso, para conviver com máquinas de 8 GB. A preferência de compute é `.cpuAndNeuralEngine`, com fallback para `.all` quando o sistema rejeitar essa configuração.
