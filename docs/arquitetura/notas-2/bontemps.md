# Notas da Fase 2 — Bontemps (coordenador do ciclo)

**Data:** 19/12/2026 · **Peça:** coordenador do ciclo em tempo real (`Sources/VersaillesRuntime/Loop/`)

## Rodada 7 — fechamento de CI (L-R6-1/2/3 + erro de voz)

Brief `bontemps-loop-r7.md` + conferência `revisao-f2-loop-rr2.md` (§152+) + item extra do orquestrador (erro de voz em `.listening`, Dangeau R6, médio — meu).

- **L-R6-1 (código):** novo helper `launchDetachedTeardownIfActive(generation:)` — só lança o teardown detached quando `activeTurnGeneration == generation` e a geração não está expirada; aplicado aos caminhos abandonáveis: catches de cancelamento em `performTurn` (2), `executePlannerLoop` (2), catch do `continuePlanner` (1) e `.stopTurnInterrupted` de batch/planner (2). Complemento necessário: o `defer` de `executeTurn` mantém a geração expirada enquanto ela ainda é a ativa (filtra as demais); removê-la ali reabria `.listening` pós-expiração para o corpo abandonado. Teste novo `abandonedTurnDoesNotTeardownInsideNextTurn` (suíte R7): router estacionado em latch → watchdog expira → turn 2 abre em `.listening` → libera o corpo (lança `CancellationError`) → `endCount` não cresce. Mutação M1 (guarda → `true`) derruba o teste (2 issues).
- **Extra (código) — fio de erro da voz:** `VoiceIO.errors: AsyncStream<VersaillesError>` com default vazio na extensão do protocolo (conformers sem fonte de erro seguem compilando); `VoicePipeline` satisfaz pela sua `let errors` própria (nada a repassar na extensão — o repasse explícito colidiria com a propriedade). `SessionCoordinator.start()` assina uma única vez `voice.errors` → `voiceErrorMonitorTask` → `handleVoiceFailure` → `publishFailure` existente (fence de geração/expiração). `FakeVoiceIO` ganha stream próprio + `emitError`. Teste novo `voiceFailureDuringListeningPublishesError`: falha emitida em `.listening` → `.failure` publicado e estado `.error`. Mutação M2 (assinatura silenciada) derruba o teste.
- **L-R6-2 (testes → latches determinísticos):** novo `LoopLatch` em `LoopTestFakes.swift` (estaciona ignorando cancelamento; `waitUntilEntered`/`open`). Convertidos: R5 `nonCooperativeVoice/ObserverCannotDelayWatchdogCleanup` (prova por ordem: `turn.value` completa com o latch fechado), R6 `watchdogNoticeNotDelayedBySlowTeardown` + `delayedWatchdogCleanupDoesNotSpeakIntoNextTurn` (barreira `waitUntilEntered` do teardown antes de `beginListening`; fim dos sleeps de 300/500 ms) + `batchTerminalDoesNotAwaitSlowTeardown`, R4 `watchdogForcesFinalStatePastNonCooperativeGate`, correções `nonCooperativeOverlayDoesNotBlockExpiry` (latch no overlay), `plannerStreamStallHitsWatchdog` (rede de segurança generosa 5 s + drenagem do timing por poll) e `cancellationTurnFinishedIsSingleAndReal` (poll até o `turnFinished`). Código: `Task.isCancelled` antes de `voice.speak` dentro do grupo de cleanup (mutação M3 sem efeito mensurável — o fence de token já barrava; o teste canônico do aviso cai com M3′ desligando o ramo `speak` compilável).
- **L-R6-3 (código):** force-unwrap de `preferredPointHit(...)!` removido (captura única `if let preferred`); `continuePlanner` captura `currentObservation` UMA vez antes do `await journal.entries()` e usa só essa captura em snapshot/imagem/geração/frame/metadados; `stop()` chama `invalidateTerminalCleanups()` antes de cancelar os monitores.
- **Prova de estabilidade:** `SessionCoordinator` 20/20 solo + 10/10 paralelo; build `--build-tests -warnings-as-errors` + `check-portable.sh` OK. Suíte completa: 3 falhas alheias pré-existentes fora deste caminho — `StreamingPlanParserTests.longLineInSingleCharacterDeltasParsesInLinearTime` (deadline absoluto de 100 ms do planner) e 2× `RequiresTCCTests` (TCC, fora do sandbox); nenhuma falha `SessionCoordinator`.

## Rodada r4 — re-revisão do Saint-Simon (`bontemps-loop-r4.md`)

Brief `bontemps-loop-r4.md` + re-revisão em `revisao-f2-loop.md` (linhas 277+, sondas S1–S13).

- **Item 1 (importante) — teto e progresso no replanejamento:** `executePlannerLoop`
  conta as chamadas a `continuePlanner` por turno com teto `maxStepsPerTurn + 1` (12+1);
  o replan por falha continua sendo um só. Detecção de falta de progresso: stream sem
  nenhuma ação executável (e sem controle terminal) conta como sem progresso; duas
  respostas seguidas assim encerram o turno falando "Não fiz nada dessa vez." (detalhe
  `nothing-done`). O teto de 90 s continua valendo pelo watchdog/detalhe `limit`. A sonda
  S5 (277.826 chamadas em ~700 ms) virou teste
  (`SessionCoordinatorR4Tests.emptyContinuationStreamsTerminatePromptly` ≤ 3 chamadas,
  mais `continuePlannerCeilingIsBounded` e `twoEmptyPlannerResponsesEndNothingDone`).
- **Item 2 — F6 residual fechado:** interrupção dupla concorrente publica exatamente um
  `.interrupted`. Causa: o primeiro `interrupt()` fazia `await emitTiming` antes de
  publicar/transicionar, e o segundo entrava nesse `await` passando no guarda
  (`activeTurnTask` já `nil`). Correção: marcador síncrono `lastInterruptedGeneration`
  gravado no mesmo segmento que bumpa a geração (antes de qualquer `await`); duplicata
  concorrente retorna na guarda. O teste do autor `concurrentDoubleInterruptIsIdempotent`
  (falhava 3/3) agora passa sem alteração — corrigido o código, não o teste.
- **Item 3a — rota de decisão:** `executeBatchRoute` recebe `screenTextInPrompt` derivado
  da observação (`containsScreenReadText || image != nil`) só na rota `.decision`
  (a local segue `false` por desenho, como o teste do autor espera).
- **Item 3b — proveniência `nil` fail-closed:** passo com referência de elemento e
  `provenance == nil` é rejeitado em `validateElementReferenceGeneration` (journal
  `failed`, sem executar). Passos sem referência (ponto/tecla/espera) não são afetados.
  Teste: `nilProvenanceStepIsRejected` + `matchingProvenanceStepExecutes`.
- **Item 3c — `PreparedRoute`:** reúso só com transcrição final **idêntica** à parcial
  (normalizadas iguais); removido o `hasPrefix` frouxo (S7: parcial "apaga" + final
  "apaga tudo" agora re-roteia). Alinhado ao pedido de identidade exata do brief R4.
- **Item 3d — `declined` no barge-in:** no caminho `bargeIn` (frase composta), o registro
  `skipped(confirmation declined)` no diário é gravado **antes** do bump de geração que
  abre o turno novo; antes, o turno antigo retomava e o guarda devolvia
  `.stopTurnInterrupted` antes do registro (S9).
- **Item 3e — watchdog não cooperativo:** o corpo do turno (`performTurn`) corre contra o
  prazo por tarefas não estruturadas alimentando um stream; o primeiro a terminar vence e
  o perdedor é abandonado (cancelado, nunca aguardado). Ao expirar, a raiz é cancelada e
  estado final (`.idle`) + `turnFinished/limit` + fala são forçados pelo pai, mesmo com um
  filho que ignora cancelamento (S12: gate de 600 ms com teto de 120 ms → limpeza < 300 ms,
  nada executou, detalhe `limit` uma única vez).
- **Item 3f — entrada Mac:** o filtro sintético completo (tag do agente + fonte não-HID +
  PID próprio, `CGUserInputClassifier.isSynthetic`) vale agora nos **três** sinais
  (mouse-down, `mouseMoved`, teclado) e no stream portátil, não só nos cliques da variante
  Mac; uma única classificação por evento (remove a dupla chamada a `classify`). Testes
  diretos novos de `isSynthetic`/`classify` com os campos de fonte (antes: grep vazio).
- **Item 4 — integração (não mexi):** enrichment provider nunca instanciado e
  `ShellObserver` padrão (`SessionAssembly:187,236`) seguem com o Le Brun.
- **Fixtures de teste:** `LoopTestFixtures.step` anexa proveniência geração 1 a passos com
  referência e o `FakeObserver` padrão passou a ter geração 1 (testes que exercem o
  fail-closed constroem o passo sem proveniência explicitamente); o teste de metadados do
  gate usa proveniência geração 7 explícita.
- **Validação (imac):** `swift build --target VersaillesRuntime --target
  VersaillesRuntimeTests --target VersaillesMac --scratch-path ~/.versailles-build/bontemps
  --jobs 2 -Xswiftc -warnings-as-errors` ✅ (0 avisos);
  `swift test --filter SessionCoordinator` ✅ **55/55** (suítes SessionCoordinator,
  correções e R4); entrada Mac em Background 12✅/2 pulados (TCC) e **em Aqua pelo
  TestHost 13✅/1 pulado** (`executeReportsAccessibilityPermissionDeniedWhenUntrusted`,
  condicional por desenho); `sh scripts/check-portable.sh` ✅.

## Rodada r3 — geometria da imagem, variante Mac do `userActivity`, limpeza e `DetailedObserver`

Brief `bontemps-portas-r3.md` + pedido aprovado do Le Nôtre (`notas-2/lenotre.md`).

- **Item 1 (urgente) — geometria da imagem na porta:** `ObservationUpdate` ganhou
  `imageFrameInPoints: Rect?` (padrão `nil`, pontos globais do display capturado, mesma
  convenção do `ScreenFrame.frameInPoints` do Core) e `RoutingContext` ganhou
  `screenImageFrameInPoints: Rect?` (padrão `nil`). Os três `RoutingContext` montados pelo
  coordenador (especulação, turno inicial, `continuePlanner`) copiam a geometria da **mesma**
  observação que produziu `screenImage` — nunca geometria de outro quadro. O Le Nôtre preenche
  no `ScreenObserver` (o campo já existe na porta; o TODO(OBS-frame) não está na cópia
  sincronizada atual) e o Colbert converte a caixa normalizada 0–1.
- **Item 2 — variante Mac do `userActivity`:** `CGEventInputDriver` expõe
  `userActivityWithMouseDownPoint: AsyncStream<MacUserInputEvent>`, onde
  `mouseClicked(point:)` carrega o `Point` global do próprio `CGEvent` de mouse-down (sem
  parear streams por ordem de chegada). O tap é o **mesmo** listen-only já existente:
  nasce preguiçoso no primeiro assinante (`startMonitoring`) e é removido por inteiro
  (fonte de runloop incluída) no `stopMonitoring` quando o último assinante sai; os dois
  hubs compartilham o par start/stop idempotente. Filtro de sintéticos nos mouse-downs:
  tag `0x5645_5253_0000_0001`, fonte não-HID (`eventSourceStateID != hidSystemState`) e PID
  do próprio processo (`CGUserInputClassifier.isSynthetic`). API documentada no `//` do
  driver para o Le Brun substituir a ponte `SessionMouseDown` (`AppShell/`): assinar a
  variante, mapear com `event.portable` e descartar a duplicata/monitor adicional.
- **Item 3 — limpeza:** removido o `SafetyGateAdapter` provisório (e o `LoopSurfaceClassifier`
  local) de `Loop/LoopPorts.swift`. Testes do Loop agora usam o `SafetyStepGate` oficial do
  Vauban. **⚠ Composição do Le Brun quebrada pela remoção (esperado pelo brief, só aviso):**
  `Sources/VersaillesMac/AppShell/SessionAssembly.swift:198` —
  `SafetyGateAdapter(taintTracker: TaintTracker())` não compila mais; trocar por
  `SafetyStepGate(taintTracker: TaintTracker())` (mesma assinatura de tracker). Não editei
  o arquivo dele. Para o `SafetyStepGate` oficial compilar contra o `StepGateContext` atual
  (F1), a porta ganhou de volta os seis campos legados (`isSecureTextField` etc., padrão
  `false`, antes de `now` na ordem do init) que o gate ORa conservadoramente com a própria
  derivação — o coordenador nunca os seta; remover quando `Runtime/Safety` largar o caminho
  legado.
- **Extra Le Nôtre (aprovado):** removido o protocolo local `DetailedObservationProvider` de
  `Loop/LoopPorts.swift`; o coordenador consome diretamente o `DetailedObserver`
  (`Runtime/Observation/`) para observação detalhada e, **antes do gate**, para cada passo
  com referências de elemento, chama `validateElementReferences(in:generation:)` fail-closed
  (geração de `step.provenance?.snapshotGeneration`, senão a da observação vigente) — throw
  aborta o passo com journal `failed`, sem executar.
- **Validação:** `swift build --target VersaillesRuntime --target VersaillesRuntimeTests`
  ✅ compila (resta só o warning pré-existente do Colbert
  `TurnRouterEngine.swift:639`, `speculate` quase-casa, que vira erro com
  `-warnings-as-errors` — arquivo dele, não editei); `VersaillesMac` ❌ só no erro da
  composição acima; `sh scripts/check-portable.sh` ✅. `swift test` não roda até o Le Brun
  atualizar a composição (o pacote inteiro precisa compilar). A parte viva do tap segue
  dependendo do TestHost/Aqua do imac (receita `notas-1b/lebrun.md`).

## Retomada 19/12/2026 — correções F1–F9 + decisões R1/R2/roteador/Le Nôtre

Briefs: `~/versailles-briefs/bontemps-loop-correcoes.md` (F1–F9) e `revisao-f2-loop.md`
(sondas L1–L10). Estado verificado na cópia de trabalho:

- **F1 (anti-starvation):** `StepGateContext` agora carrega só fatos brutos
  (`snapshot`, `focusedApp`, `elementOwner(s)`, `focusedElement`, `secureElementIDs`,
  `focusedElementIsSecure`, `ownVersaillesElementIDs`, `containsScreenReadText`,
  `screenTextSource`, `screenTextInPrompt`, `now`) + enrichment opcional
  (`injectionProbability`, `clipboard`, `effectiveInput`, `sensitiveFlows`,
  `expectedConfirmationTerms`, `url`) + `resolvedElement` e `stepProvenance`. As flags
  semânticas (`isSecureTextField`, `isOwnConfirmationUI`, `isShellSurface`,
  `isSystemSettingsSurface`, `isPasswordManagerSurface`, `isSystemSecurityDialog`)
  saíram do contexto: o `SafetyGateAdapter` local (`LoopPorts.swift`) as deriva de
  `TargetContext`/`SurfaceClassifier` a partir dos fatos brutos. **Divergência aberta
  com o Vauban:** a cópia sincronizada dele (`Runtime/Safety/SafetyStepGate.swift`)
  ainda lê flags do contexto (`context.isShellSurface` etc.) e não compila contra este
  `StepGateContext` — precisa migrar para derivação a partir dos fatos brutos (ou
  remover o caminho legado). Não mexi em `Runtime/Safety/` (área dele).
- **F2/L1:** após `.allow`, o highlight roda em `Task` separada disputando com o
  `TaskGroup` do executor; interrupção cancela o executor e nunca marca sucesso —
  teste dedicado (`interruptDuringHighlightNeverCallsExecutor`).
- **F3/L9:** `runTurn` segurando um semáforo serializa turnos concorrentes (sem
  execução paralela); os testes de turno isolam o estado (`@Suite(..., .serialized)`).
- **F4/L3:** watchdog de tempo do turno por `ContinuousClock` também durante o stream
  do planejador (stall → limite de tempo, fim limpo).
- **F5/L4–L5:** interrupção em `idle` é silenciosa; `interrupt()` idempotente sob
  concorrência (uma única emissão).
- **F6/L6:** `ConfirmationMatcher` só aceita frases curtas exatas de sim/não após
  normalização; frase composta recusa a ação pendente e vira turno novo.
- **F7:** contexto do roteador carrega `sessionOpen` (novo campo em `RoutingContext`,
  default `false` conservador) e `snapshotGeneration` da `ObservationUpdate`
  (preenchida a partir de `MessagingObservationMetadata.snapshotGeneration`,
  0 = produtor sem noção de geração).
- **F8:** `SafetyGateAdapter` recebe `TaintTracker` opcional; com tracker, registra
  `screenTextInPrompt` antes de ler o estado e deriva a contaminação por passo de
  `step.provenance.textFromScreen` sem persistir (transcrição sobrevive via confirmação
  física).
- **F9:** elementos inválidos após uma ação forçam replanejamento (uma vez por
  invalidação); falha do executor aborta o restante do lote e alimenta o replanejo;
  falha de reobservação aborta e replaneja/falha fechado.
- **Proveniência (aviso do orquestrador):** removido o tipo paralelo
  `PlannerStepProvenance`. O Loop lê `ActionStep.provenance: StepProvenance?` do Core
  (Le Vau: `referencedElementIDs: [ElementID]`, `textFromScreen: Bool`,
  `snapshotGeneration: UInt64 = 0`). `nil` = produtor sem evidência de snapshot:
  validação de frescor é ignorada e o passo segue para o gate com proveniência
  desconhecida (fail-closed no gate), nunca inventada.
- **R1:** `typeText(into: nil)` e `press` resolvem o elemento focado (inclusive
  sintetizado dos metadados brutos do Le Nôtre) antes do gate — digitar num campo
  seguro focado bloqueia mesmo com overlay aprovando.
- **R2:** `screenTextInPrompt` é derivado no coordenador da observação
  (`containsScreenReadText || image != nil`) por iteração do planejador e registrado
  no `TaintTracker` pelo adaptador antes da avaliação.
- **Roteador (RT3/RT4):** `TurnRouter.speculate` passa a devolver `PreparedRoute?`
  (tipo estrutural do Colbert em `Routing/RouteDecision.swift`:
  `route`, `partialTranscript`, `stop`, `includesScreenImage`,
  `payload: .local([Action])/.decision/.planner`) e `route` ganha sobrecarga com
  `preparedRoute:` (default `nil`); o coordenador guarda a última especulação do turno
  e só a reutiliza quando o final continua o parcial (mesmo texto normalizado ou
  completa o último token, mesma disponibilidade de imagem), descartando em divergência.
  **Pendências do Colbert:** (a) o engine sincronizado ainda tem
  `speculate(...) async` (Void) e `sessionOpen: false` fixo — glue local aplicado só
  na cópia de trabalho, **não entregue**; (b) `TurnRouterSpeculationTests.swift`
  sincronizado ainda usa o enum antigo (`.local/.planner` como `PreparedRoute`) e não
  compila contra o tipo estrutural — excluir localmente para validar o Loop, sem
  entregar testes dele.
- **Testes:** `SessionCoordinatorCorrectionTests` (novo, `.serialized`) cobre L1–L10,
  R1, R2, AB-03 (UI própria de confirmação bloqueada), RT3/RT4, F4–F9 e endorses de
  tempo. Resultado: **45/45** (`SessionCoordinator` + correções) com
  `-warnings-as-errors`; `scripts/check-portable.sh` verde. Ressalva de ambiente:
  `swift test` completo quebra em `VersaillesMac`/SwiftUI no CLT (mesma ressalva da
  revisão) — validei com build só dos targets portáteis + suíte filtrada.

## O que foi entregue

Arquivos em `Sources/VersaillesRuntime/Loop/`:

- `SessionCoordinator.swift` — actor que coordena o ciclo:
  - máquina de estados `AgentState` (`idle`, `listening`, `thinking`, `acting`, `awaitingConfirmation`, `interrupted`, `error`), publicando `stateChanged` no `EventBus` e atualizando o `Overlay`;
  - cada turno roda em **uma `Task` raiz** com filhas estruturadas (observação/roteamento, stream do planejador, confirmação com overlay/voz/timeout e execução);
  - interrupção cancela a raiz a partir de Esc×2, mouse/teclado real do usuário (reaproveitando `ExecutionInterruptDetector` da Fase 1b), voz (`VoiceEvent.bargeInDetected` ou frase de parada), UI e `SafetyGate`;
  - depois de interromper: `interrupted` por `interruptedDisplayDuration` (padrão 1,5 s) e depois `idle` (cancelado automaticamente se um novo turno começar antes);
  - barge-in: um enunciado final novo cancela o turno anterior (aguardando o término antes de iniciar o próximo, mantendo a execução serial), **exceto** `"sim"`/`"não"` quando há confirmação pendente;
  - ciclo observar → agir do planejador com limite padrão de **12 passos** e **90 s** por turno (configurável), suporte a `done`, `ask` (fala a pergunta e reabre a escuta), erro de linha não fatal e re-planejamento quando `elementsInvalidated == true` ou quando o stream termina sem controle terminal;
  - pipeline por passo: valida `Action.validate()` e referências `@eN` contra o snapshot vigente → avalia no `StepGate` → confirmação (overlay + voz + timeout; expirar = "não") ou bloqueio (fala o motivo, registra `skipped`, publica `.interrupted(.safety)` e encerra) → executa serialmente em `acting` com realce no `Overlay` → registra no `ActionJournal` → re-observa via `Observer`.
- `LoopPorts.swift` — protocolos mínimos do Runtime e conformidades/adaptadores diretos.
- `LoopTiming.swift` — `LoopTimingStage`, `LoopTimingEvent` e `LoopTimingBus` (relógio monotônico `ContinuousClock`, sem texto bruto do usuário).
- `LoopConfirmation.swift` — `ConfirmationMatcher`, delegando as regras de aprovação/rejeição ao `ConfirmationResponseEvaluator` do Vauban e impedindo que um `"sim"` não autorizador (ex.: confirmação física ou risco alto sem termos) vire barge-in.

## Portas para os outros donos encaixarem

| Porta | Arquivo | Dono que implementa | Status / Encaixe |
|---|---|---|---|
| `TurnRouter` | `Loop/LoopPorts.swift` | Colbert (`Runtime/Routing/`) | Interface com `warmUp()`, `speculate(transcript:context:)`, `route(transcript:context:) -> TurnRoute` (`.local`, `.decision`, `.planner(stream:)`, `.ignore`) e `continuePlanner(transcript:context:) -> AsyncThrowingStream<PlannedStep, Error>?`. `warmUp`, `speculate` e `continuePlanner` têm implementação padrão. |
| `StepGate` | `Loop/LoopPorts.swift` | Vauban (`Core/Safety/`) | Já entregue `SafetyGateAdapter: StepGate`, que adapta diretamente `SafetyGate`, `TaintTracker` e `ConfirmationRequestFactory` para `StepGateDecision` (`.allow`, `.confirm`, `.block`). |
| `StepExecutor` | `Loop/LoopPorts.swift` | Bontemps (`Runtime/Execution/`) | **`ActionExecutor` já conforma diretamente** (`extension ActionExecutor: StepExecutor {}`). |
| `Observer` | `Loop/LoopPorts.swift` | Le Nôtre (`Runtime/Observation/`) | Interface com `beginActiveObservation()`, `endActiveObservation()`, `currentObservation() -> ObservationUpdate` e `reobserve(after:) -> ObservationUpdate`. `beginActiveObservation` e `endActiveObservation` têm implementação padrão. `ObservationUpdate` carrega `snapshot`, `image?`, `changeRatio?` e `elementsInvalidated: Bool`. |
| `VoiceIO` | `Loop/LoopPorts.swift` | Lully (`Runtime/Voice/`) | **`VoicePipeline` já conforma diretamente** (`extension VoicePipeline: VoiceIO {}`), reaproveitando `VoiceEvent`. |
| `Overlay` | `VersaillesPlatform/Overlay.swift` | Le Brun (`Mac/Overlay/`) | Usa o contrato existente diretamente (`show`, `highlight`, `showPointerIntent`, `requestConfirmation`, `hide`). |

## Eventos de tempo (`ciclo.md` §5)

O `SessionCoordinator` expõe `subscribeTiming() -> AsyncStream<LoopTimingEvent>` (multiassinante, buffer limitado descartando os mais antigos, mesmo modelo do `EventBus`). Etapas emitidas com `ContinuousClock.Instant`:

- `trigger`
- `firstPartial`
- `speculation`
- `speechEnded`
- `routeDecided`
- `firstPlannerLine`
- `gateEvaluated`
- `actionStarted`
- `actionFinished`
- `snapshotUpdated`
- `turnFinished`

Cada evento inclui `turnID`, `elapsedSinceTurnStart`, `elapsedSinceSpeechEnded` (quando já houve fim de fala) e `detail` apenas com tokens estruturais curtos (ex.: `"local"`, `"allow"`, `"success"`, `"interrupted:escapeKey"`), nunca texto do usuário.

## Decisões de concorrência e segurança

1. **Execução estritamente serial:** só existe uma `activeTurnTask` por vez. Antes de iniciar um novo turno (inclusive por barge-in), a task anterior é cancelada e aguardada (`await task.value`). Duas ações de entrada nunca executam em paralelo.
2. **Estado monotônico contra reentrância:** `state` e `stateSequence` são atualizados sincronamente antes de qualquer `await`. Um `overlay.show` atrasado nunca sobrescreve um estado mais novo.
3. **Confirmação sem corrida:** o canal de voz (`AsyncStream<ConfirmationOutcome>`) é instalado **antes** de publicar `.confirmationRequested` no `EventBus`. Overlay, voz e timeout disputam num `withTaskGroup`; o primeiro vencedor cancela os demais e para a fala da pergunta.
4. **Barge-in com confirmação pendente:**
   - palavras de parada explícitas (`"para"`, `"pare"`, `"interrompe"`, `"aborta"`, `"stop"`, `"halt"`, `"abort"`) têm precedência e interrompem imediatamente (`.interrupted(.voice)` → 1,5 s → `.idle`), mesmo durante confirmação pendente;
   - eventos de energia (`VoiceEvent.bargeInDetected`) durante confirmação pendente apenas param a fala da assistente e **não** cancelam a confirmação, aguardando a transcrição;
   - `"sim"` aprova quando permitido pela política;
   - `"não"` / `"cancela"` / `"para"` recusa a confirmação sem disparar barge-in;
   - um `"sim"` quando a política exige confirmação física ou termos obrigatórios (risco alto) é classificado como `.nonAuthorizingAffirmative` e não vira barge-in;
   - qualquer outro enunciado novo cancela a confirmação e o turno anterior e inicia o novo turno.
5. **Re-observação e `@eN`:** toda ação executada é registrada no `ActionJournal` e seguida por `reobserve(after:)`. Se `elementsInvalidated == true`, o coordenador encerra o stream atual do planejador e chama `continuePlanner` com o novo snapshot e histórico atualizado. Se o roteador não implementar `continuePlanner`, os passos restantes continuam sendo validados contra o snapshot mais recente antes do gate e do executor.

## Testes

Suíte `Tests/VersaillesRuntimeTests/Loop/SessionCoordinatorTests.swift` com fakes locais em `LoopTestFakes.swift` (sem hardware nem TCC):

- turno local, turno de decisão, especulação em transcrição parcial e validação de `@eN` inexistente;
- planejador com várias iterações, `done`, `ask`, limite de passos e limite de tempo;
- confirmação aceita (overlay e voz), recusada (voz), expirada e `"sim"` não autorizador sem barge-in;
- bloqueio via `SafetyGateAdapter` real com `SafetyGate` do Vauban;
- interrupção em `listening` (Esc×2), `thinking` (mouse), `awaitingConfirmation` (voz) e `acting` (UI), provando cancelamento real do gerador fake e que o próximo passo não executa;
- barge-in com e sem confirmação pendente, garantindo execução serial (`maxConcurrentExecutions == 1`);
- ordem exata dos `stateChanged` e presença dos eventos de tempo;
- conformidade direta de `ActionExecutor: StepExecutor` e `VoicePipeline: VoiceIO`.

## Validação

- `swift build --scratch-path ~/.versailles-build/bontemps --jobs 2 --target VersaillesRuntime -Xswiftc -warnings-as-errors` ✅ (zero avisos)
- `swift test --scratch-path ~/.versailles-build/bontemps --jobs 2 --filter SessionCoordinator -Xswiftc -warnings-as-errors` ✅ **21/21 testes passando**, 0 pulados (0,435 s)
- `sh scripts/check-portable.sh` ✅ `portable targets have no forbidden imports or unallowlisted traps`

## Limites conhecidos

1. **Mouse durante `awaitingConfirmation`:** por padrão `interruptOnMouseMove`/`interruptOnMouseClick` interrompem também em `awaitingConfirmation`, seguindo `ciclo.md` §3. Na integração com o painel físico de confirmação do Le Brun, pode ser útil adicionar uma opção ou filtrar eventos que atingem a própria janela do overlay.
2. **Transcrição de áudio real e TTS real:** não cobertos nesta suíte (portátil, apenas fakes). A integração com `EngineAudioInput`, `AppleSpeechProvider` e `CGEventInputDriver` fica para a composição do app (Le Brun) e o TestHost.
3. **`StepGateContext` mínimo no ciclo:** o coordenador hoje preenche `snapshot`, `resolvedElement` e `now`. Campos avançados (`clipboard`, `injectionProbability`, `sensitiveFlows`, `effectiveInput`) serão preenchidos quando o Observador do Le Nôtre e o classificador/decisão do Colbert expuserem esses metadados no ciclo.

## Pedidos de contrato

1. **Eventos de latência no `EventBus` (opcional):** adicionar um caso de métrica/tempo em `AgentEvent` caso o `bench/LoopLatency` do Colbert prefira assinar tudo num único barramento em vez de usar `SessionCoordinator.subscribeTiming()`.
2. **Metadados de segurança na observação (futuro):** quando o `Observer` e o detector de injeção estiverem ligados no ciclo, definir onde trafegam `injectionProbability`, `clipboard` e `sensitiveFlows` para o `SafetyGateAdapter` recebê-los sem acoplamento extra no coordenador.

## Rodada 5 do loop (L-R4-1, L-R4-2, itens A/B/C)

Data: 19/12/2026 · Briefing: `~/versailles-briefs/bontemps-loop-r5.md` (re-revisão 2 do Saint-Simon) + revisões do orquestrador (itens A/B/C da re-revisão do app pela Sévigné e pedido do Colbert).

### L-R4-1 (bloqueante) — geração desconhecida falha fechado

`validateElementReferenceGeneration` agora rejeita (mesmo `staleElementReference` do caso nil) quando a geração da proveniência OU a da observação é `0`/`nil`: sem geração conhecida, igualdade nunca prova frescor — um id pode já ter sido reciclado. Antes, `0`/`nil` pulava a guarda e a ação executava (matriz 2×5 do RR2: 10/10 executavam). Ações sem referência não são afetadas. Fixture do `plannerMultiIterationDone` ajustada para gerações `1` (proveniência gen 1), sem relaxar a regra.

### L-R4-2 (bloqueante) — watchdog conclui no prazo com cleanup não-cooperativo

No ramo de expiração do watchdog: evento `.assistantSpeech`, `turnFinished` e transição a `.idle` são publicados PRIMEIRO; `endActiveObservation` + fala terminal rodam concorrentes em `Task.detached` com orçamento `terminalCleanupTimeout` (padrão 100 ms, clampado a ≤100 ms), abandonando o perdedor sem aguardar. Token monotônico `terminalCleanupToken` cerca conclusões tardias: cleanup antigo nunca toca estado de turno novo (só afeta as portas injetadas). `speakTerminalReply` herdou o mesmo padrão (evento imediato, fala detached/bounded). Sondas com voz/observador de 600 ms não-cooperativos: turno conclui em <300 ms (limite 120 ms), zero passos executados após o cancelamento.

### Item A — hit-test de `.point`/`.drag` antes do gate

Ligado à API real do Le Nôtre: para `click(.point)`, `scroll(.point)` e ambos os endpoints de `drag`, o coordenador chama `DetailedObserver.hitTest(_:)` e popula `resolvedElement` (hit resolvido no snapshot do planejador; hit podado de UI própria fica `nil` mas o fato chega), `elementOwner` e os fatos novos `pointHitIsSecure`/`pointHitIsOwnVersaillesUI` do `StepGateContext` — antes da avaliação do gate. Sem `DetailedObserver` ou sem hit, comportamento inalterado; nada relaxa (os fatos só adicionam sinais conservadores). Testes: clique em campo seguro, drag com endpoint em UI própria (2 hit-tests), e sem superfície de hit.

### Item B — tap único no `CGEventInputDriver`

`TapSubscriptionGate` combinado: os dois hubs (`UserActivityHub`, `MacUserActivityHub`) reportam cada assinante; o tap inicia na transição combinada 0→1 e só para quando o último assinante de QUALQUER hub sai. `finishAll` de um hub zera só a sua fatia (`hubEmptied`, via `onFinishAll`), sem derrubar o tap sob o outro hub. Antes, cada hub chamava `stopMonitoring` no seu último assinante, matando o tap compartilhado. Teste `tapStaysAliveWhileEitherHubHasSubscribers` (sem TCC) cobre start único, esvaziar um hub sem parar, re-assinar sem reiniciar e parada única ao esvaziar ambos.

### Item C (pedido do Colbert) — `RoutingContext.observationMetadata`

Novo campo opcional (padrão `nil`) preenchido nos três pontos de construção — especulação, contexto inicial do turno e `continuePlanner` — sempre do metadata da MESMA observação que produziu snapshot/imagem/frame. O engine do Colbert repassa ao `RouterSessionContext` e o `DecisionBatchBuilder` usa para omitir placeholder/help de campo seguro/oculto.

### Testes promovidos das sondas RR2

`Tests/VersaillesRuntimeTests/Loop/SessionCoordinatorR5Tests.swift`: matriz de geração desconhecida (2 gerações × 5 ações), geração positiva divergente, 2 watchdogs não-cooperativos (voz e observador, 600 ms / limite 120 ms → conclusão <300 ms), item A (3 testes) e item C (contexto inicial). Dois testes antigos tornados determinísticos com `waitUntil` (`plannerTimeLimit`: fala terminal agora é detached/bounded; `gateBlockFlow`: dreno do coletor após o reset por timer).

### Validação (cópia `~/work/versailles-bontemps`, macmini)

> O sandbox bloqueia a compilação do manifesto do SwiftPM (`sandbox_apply: Operation not permitted`); builds/testes rodaram escalados, restritos a `swift build`/`swift test` neste pacote.

- `swift build --scratch-path ~/.versailles-build/bontemps --jobs 2 --target VersaillesRuntime --target VersaillesRuntimeTests --target VersaillesMac -Xswiftc -warnings-as-errors` → **limpo**
- `swift test --scratch-path ~/.versailles-build/bontemps --jobs 2 --filter SessionCoordinator -Xswiftc -warnings-as-errors` (2×) → **63/63, 0 pulados** nas 2 rodadas
- `swift test ... --filter tapStaysAliveWhileEitherHubHasSubscribers|userActivityHubBroadcastsAndTracksLifecycle` → **2/2**
- `sh scripts/check-portable.sh` → **passa**

### Arquivos desta rodada

- `Sources/VersaillesRuntime/Loop/LoopPorts.swift` (`RoutingContext.observationMetadata`, `StepGateContext.pointHit*`)
- `Sources/VersaillesRuntime/Loop/SessionCoordinator.swift` (L-R4-1, L-R4-2, itens A/C)
- `Sources/VersaillesMac/Input/CGEventInputDriver.swift` + `UserActivityHub.swift` (item B: `TapSubscriptionGate`)
- `Tests/VersaillesRuntimeTests/Loop/SessionCoordinatorR5Tests.swift` (novo), `SessionCoordinatorTests.swift` (fixture gen 1 + 2 determinismos)
- `Tests/VersaillesMacTests/Input/CGEventInputDriverTests.swift` (teste B)
- `docs/arquitetura/notas-2/bontemps.md` (esta nota)

## Rodada 6 — ressalvas da Re-revisão 3 (Sévigné): L-R5-1/3/4/5/6

Brief: `~/versailles-briefs/bontemps-loop-r6.md` (itens da seção "Re-revisão 3
(Sévigné)" em `revisao-f2-loop-rr2.md`). Entrega restrita aos meus caminhos.

- **L-R5-1 (especulação, snapshot único):** em `handlePartialTranscript`, a observação é
  capturada uma vez (`let observation = currentObservation`) **antes** do
  `await journal.entries()`; snapshot, imagem, frame, metadata e
  `snapshotGeneration: observation?.generation` saem todos dessa mesma captura — um
  update que chegue durante a suspensão não mistura pixels de um frame com a geometria
  de outro. Teste `speculationUsesSingleObservationCapture` (contexto com geração 7:
  metadata/imagem/frame/geração coerentes) + `FakeTurnRouter.speculatedContexts`.
  **Mutação M1** (omitir `snapshotGeneration` da especulação) derruba o teste; restaurado.
- **L-R5-3 (cleanup terminal):** o cleanup destacado do watchdog agora roda teardown e
  aviso terminal **concorrentes** num task group (nunca sequenciais: corrigida a nota
  da rodada 5 que dizia "concorrentes" sobre código sequencial), cada perna abandonável
  no teto de 100 ms e cercada por token + `Task.isCancelled` entre as etapas. Os cleanups
  em voo são rastreados (`pendingTerminalCleanups`): abrir turno novo
  (`beginListening`/`processIncomingTranscript`) e `interrupt` incrementam
  `terminalCleanupToken` e cancelam as tasks, para a fala atrasada nunca sair no turno
  seguinte. Todos os caminhos terminais que aguardavam `endActiveObservation()`
  (`executeBatchRoute`, `executePlannerLoop`, `handleTurnLimitReached`, `interrupt`,
  `stop` e demais saídas) passam a lançar o teardown destacado limitado
  (`launchDetachedObserverTeardown`): o turno conclui sem aguardá-lo. Testes:
  `watchdogNoticeNotDelayedBySlowTeardown` (aviso chega <400 ms com teardown de 600 ms),
  `delayedWatchdogCleanupDoesNotSpeakIntoNextTurn`,
  `batchTerminalDoesNotAwaitSlowTeardown`. **Mutação M2** (cleanup sequencial) derruba o
  primeiro; restaurado.
- **L-R5-4 (drag):** `preferredPointHit` escolhe o extremo mais restritivo (seguro >
  UI própria > livre; empate mantém o primeiro) e dele derivam `resolvedElement` e
  `elementOwner` — inclusive quando o elemento resolvido é o do hit restritivo, o owner
  reportado é o do hit, nunca o do elemento inofensivo. Gate não tocado (o Vauban
  consumirá `pointHitIsOwnVersaillesUI`/`pointHitIsSecure` na rodada dele). Testes
  `dragToOwnUIPrefersRestrictiveEndpoint` e `dragToSecurePrefersSecureEndpoint`.
  **Mutação M3** (`preferredPointHit` → `hits.first`) derruba os dois; restaurado.
- **L-R5-5 (hub):** nos dois hubs de `UserActivityHub.swift`, `tapGate?.hubBecameEmpty(...)`
  roda **fora** do `state.withLock` (só remoção/vazio são lidos sob o lock), como
  `onLastSubscriberRemoved` já fazia.
- **L-R5-6:** removido `speakTerminalReply` (sem chamadores); `interruptEscDuringListening`
  e `gateBlockFlow` estabilizados com `waitUntil` no dreno do coletor;
  `watchdogForcesFinalStatePastNonCooperativeGate` troca o `contains` sem espera por
  `waitUntil`; cobertura nova de `scroll(.point)` (`scrollPointHitFactsReachGateContext`)
  e de `observationMetadata` na especulação e no `continuePlanner`
  (`continuePlannerContextCarriesObservationMetadata`).

### Validação (cópia `~/work/versailles-bontemps`, macmini)

> O sandbox bloqueia o manifesto do SwiftPM e a escrita fora do workspace; builds/testes
> rodaram escalados, restritos a `swift build`/`swift test`/`cp` neste pacote/cópia.

- `swift build --build-tests --scratch-path ~/.versailles-build/bontemps --jobs 2 -Xswiftc -warnings-as-errors` → **limpo**
- `swift test --scratch-path ~/.versailles-build/bontemps --jobs 2 --filter 'SessionCoordinator|CGEventInputDriver|UserActivity' -Xswiftc -warnings-as-errors` (2 rodadas finais) → **71/71 + 15/15, 0 pulados** nas 2 rodadas. Uma rodada intermediária registrou intermitência no teste pré-existente `nonCooperativeObserverCannotDelayWatchdogCleanup` (R5, elapsed ≥300 ms sob carga do runner); isolado passou 6/6 em ~125 ms e as rodadas finais passaram limpas.
- Mutações reais M1/M2/M3 derrubaram seus testes e foram restauradas (build final pós-restauração limpo).
- `sh scripts/check-portable.sh` → **passa**

### Arquivos desta rodada

- `Sources/VersaillesRuntime/Loop/SessionCoordinator.swift` (L-R5-1, L-R5-3, L-R5-4, remoção de `speakTerminalReply`)
- `Sources/VersaillesMac/Input/UserActivityHub.swift` (L-R5-5, nos dois hubs)
- `Tests/VersaillesRuntimeTests/Loop/SessionCoordinatorR6Tests.swift` (novo), `SessionCoordinatorR4Tests.swift` (`waitUntil` watchdog), `SessionCoordinatorTests.swift` (dreno do coletor com `waitUntil`), `LoopTestFakes.swift` (`speculatedContexts`)
- `docs/arquitetura/notas-2/bontemps.md` (esta nota)

---

## Rodada 8 (revisão da Sévigné 7, brief `bontemps-loop-r8.md`) — 2026-12-19

Fecho das pendências L-R7-1..4 da conferência de 19/12/2026 (PROBEs 2/3/5/6
promovidos a testes reais). Arquitetura e contratos inalterados; só caminhos do
Loop. Falha de CI em `Execution/` (2 testes de tempo) está com o Le Vau nesta
rodada — **não toquei em `Execution/`**.

### L-R7-1 — janela nova de listening tem geração própria

`beginListening` incrementa `activeTurnGeneration` na abertura (antes de qualquer
`await`), então a janela nova é uma geração limpa: a geração expirada pelo watchdog
permanece cercada em `expiredTurnGenerations`, mas já não é a geração ativa — a
falha de voz da janela nova deixa de ser descartada como "da geração expirada" e
`transition(..., expectedGeneration:)` antigo não pousa na janela nova. As
transições de abertura/fechamento de `beginListening` passam a carregar a geração
capturada. Teste promovido do PROBE 5:
`voiceFailureAfterWatchdogExpiryIsNotDropped` (R8) — turno 1 expira parque no
router, turno 2 abre e a falha de voz publica `.failure` e sai de `.listening`.
**Mutação** (remover o bump): teste falha (10,1 s, 2 issues) — pré-R8 o turno
ficava preso em `.listening` para sempre. Restaurado.

### L-R7-2 — auditoria: todo `await` → efeito tem guarda de geração/expiry

Auditoria completa dos `await` de `SessionCoordinator.swift` (grep + leitura).
Regra aplicada: **todo efeito posterior a ponto de suspensão revalida**
(`!Task.isCancelled && activeTurnGeneration == generation &&
!expiredTurnGenerations.contains(generation)`) ou passa por
`launchDetachedTeardownIfActive`. Helper novo `canContinueGeneration(_:)`.
Tabela resumida (sítio → efeito → guarda):

| Sítio | Efeito pós-`await` | Guarda |
|---|---|---|
| `executeBatchRoute` fim (pós-`speakReply`) | teardown + `.idle` | `canContinueGeneration` + `launchDetachedTeardownIfActive` |
| `executeBatchRoute` `.failure` | teardown + `.idle` após `speakReply` | idem |
| `executeBatchRoute` `.stopTurnCleanly`/limit | teardown + timing + `.idle` | `launchDetachedTeardownIfActive`* |
| `executePlannerLoop` `.stopTurnCleanly`/limit, `.failure`, no-progress, ask, done, continue-limit, falha de replan | teardown/fala/timing/`.idle`/reopen listening | `canContinueGeneration` pós-cada `await` + `launchDetachedTeardownIfActive` |
| `handleTurnLimitReached` (pós-`speakReply`) | teardown + timing + `.idle` | `canContinueGeneration` + `launchDetachedTeardownIfActive` |
| `performTurn` `.ignore` e catch genérico | teardown + timing + `.idle`/falha | `canContinueGeneration` + `launchDetachedTeardownIfActive` |
| `runSingleStep` erro de resolução | jornal/evento stepFinished | revalidação de geração no catch |
| `runSingleStep` erro de reobservação | `currentObservation = nil` | só se a geração ainda é a ativa |
| `beginListening` catch de `startListening` | `.idle`/falha | `expectedGeneration` + `canContinueGeneration` |
| **Já guardados (sem mudança)** | `transition(expectedGeneration:)`, `launchDetachedTeardownIfActive` (catches de cancelamento), `speakReply` (guarda de geração pré-`publish`/`speak`), `expireTurnForTimeLimit`, token de cleanup | — |

\* Os `.stopTurn*` saem de `runSingleStep`, que já retorna `.stopTurnInterrupted`
quando a geração muda; troca-se o launch direto pelo helper cercado — mesma
classe de defeito, defesa em profundidade sem mudança de comportamento.

Restam apenas três lançamentos diretos, legítimos por construção: shutdown em
`stop()` (a instância está morrendo), o `else` do watchdog já sob a guarda de
expiry, e o interior do próprio `launchDetachedTeardownIfActive`.

Teste promovido do PROBE 2: `abandonedBatchSpeakReplyDoesNotLeakIntoNextTurn`
(R8) — turno 1 expira estacionado dentro do `speakReply` do fim de lote; ao
retomar, nem teardown nem `.idle` vazam para o turno 2 em `.listening`.
**Mutação forma pré-R8** (sem guarda + launch direto): teste falha (vazamento
de teardown). Restaurado.

### L-R7-3 — ciclo de vida single-use: erro tipado, sem trap

`SessionCoordinator` é single-use: `stop()` marca `hasStopped` (terminal);
`start()` posterior **recusa** registrando `SessionCoordinatorStartError.alreadyStopped`
em `startError` (propriedade pública observável) e retorna — sem trap, sem
reiniciar monitores mortos em streams single-consumer. A assinatura pública de
`start()` não mudou (único chamador de produção,
`VersaillesApp/AppComposition.swift:109`, continua compilando sem `try`; a
composição já cria coordinator+`VoicePipeline` novos por sessão via
`SessionAssembly.makeSession`). Se o orquestrador preferir `throws`, é troca de
uma chamada fora dos meus caminhos — registrado aqui, não aplicado.
Teste: `startAfterStopRecordsTypedErrorAndDoesNotRestart` (R8), incluindo
"nenhum `.failure` ressuscitado após `stop()`".
**Mutação** (remover a recusa): `startError` fica `nil` → teste falha.
Restaurado.

### L-R7-4 — fim dos dois testes vacuous da R6 (M4/M6/M8 morrem)

- `batchTerminalDoesNotAwaitSlowTeardown`: `"espera"` (stop phrase!) →
  `"executa lote"`; asserções por ordem — o passo executou exatamente 1 vez, o
  latch de teardown **entrou com o latch ainda fechado** quando `runTurn` já
  retornou, `endCount == 1`. **M4** (remover o launch): falha (2 issues).
  **M8** (teardown síncrono bloqueante): processo travado >15 s, morto por
  hang. Restauradas.
- `delayedWatchdogCleanupDoesNotSpeakIntoNextTurn`: voz nova
  `ParkBeforeRecordVoice` estaciona a fala **antes** de registrar e aborta se
  cancelada ao acordar; barreira determinística — teardown e fala estacionados
  com contagem 0 **antes** do `beginListening`, que só então abre o turno 2 e
  cerca o cleanup. **M6** (remover `invalidateTerminalCleanups()` do
  `beginListening`): a fala tardia registra → falha. Restaurado.
- Bônus (flake pré-existente exposto pela prova paralela):
  `interruptCancelsGeneratorAndSkipsNextStep` lia `collector.interrupts()`
  sem esperar o coletor anexar (1/10 em paralelo sob carga). Agora espera via
  `collector.waitFor` por ordem, mantida a igualdade exata `[.ui]`.

### Validação (cópia `~/work/versailles-bontemps`, macmini)

> O sandbox bloqueia o manifesto do SwiftPM e a escrita fora do workspace; builds/testes
> rodaram escalados, restritos a `swift build`/`swift test`/`cp` neste pacote/cópia.
> `Execution/` não foi tocado (com o Le Vau nesta rodada).

- `swift build --build-tests --scratch-path ~/.versailles-build/bontemps --jobs 2 -Xswiftc -warnings-as-errors` → **limpo**
- `swift test --filter SessionCoordinator` → **76/76 em 7 suítes, 0 pulados**
- Prova de estabilidade **30/30**: 20× solo `--filter SessionCoordinator` +
  10× `--filter 'SessionCoordinator|ScreenObserver'` (119 testes/corrida).
  Rodada paralela A registrou 1 flake pré-existente
  (`interruptCancelsGeneratorAndSkipsNextStep`, coletor sem dreno) — corrigido
  acima; repetição completa **20/20 + 10/10**.
- Mutações reais executadas e restauradas com `cmp`: M4, M6, M8 (hang),
  forma pré-R8 do PROBE 2, remoção do bump L-R7-1, remoção da recusa L-R7-3.
- `sh scripts/check-portable.sh` → **passa**

### Arquivos desta rodada

- `Sources/VersaillesRuntime/Loop/SessionCoordinator.swift` (L-R7-1, L-R7-2, L-R7-3)
- `Tests/VersaillesRuntimeTests/Loop/SessionCoordinatorR8Tests.swift` (novo: PROBE 5, PROBE 2, L-R7-3)
- `Tests/VersaillesRuntimeTests/Loop/SessionCoordinatorR6Tests.swift` (L-R7-4: os dois testes corrigidos + `ParkBeforeRecordVoice`)
- `Tests/VersaillesRuntimeTests/Loop/SessionCoordinatorTests.swift` (dreno do coletor no teste de interrupção)
- `docs/arquitetura/notas-2/bontemps.md` (esta nota)

---

## Rodada 9 (brief `bontemps-loop-r9.md`) — 2026-12-19

Rodada curta, só testes: falso positivo intermitente no CI Linux do teste do
diário + prazo explícito no teste R6 (ressalva A1 da Sévigné, §Ressalva A1).
**Nenhum código de produção tocado.**

### 1. Falso positivo no teste do diário — causa provada, sem vazamento

`ActionJournalTests.swift:313-314` falhou uma vez no CI Linux
(`!json.contains(secret)` e `!dumped.contains(secret)`, juntos) e não se
repetiu. Hipótese do orquestrador **confirmada por sonda direta**: a lista
`forbidden` incluía fragmentos curtos de dígitos (`"4111"`, `"4222"` — prefixos
dos dois cartões do teste) e `JournalEntry` carrega `id`/`stepID` (UUID
aleatório) e `recordedAt` (`Date()`), que o `JSONEncoder` grava como número com
muitas casas e o `dump` como `timeIntervalSinceReferenceDate`. Sonda com
UUID/data **fixos** contendo "4111"/"4222" (`41111111-…`, `…000000004222`,
`790411111.4222`):

```
JSON: [{"duration":[0,1000000000000000],"recordedAt":790411111.4222,
        "id":"41111111-2222-…","stepID":"…000000004222"}]
json contains 4111: true | 4222: true
dump contains 4111: true | 4222: true
```

Ou seja: por acaso, um UUID ou timestamp contém o fragmento e o JSON e o
`dump` falham **juntos** — exatamente o par de falhas observado. Não é
vazamento: com os valores reais o teste só compara fragmentos de 4 dígitos.

**Correção (sem enfraquecer a prova):** os fragmentos curtos são verificados
só depois de remover do texto os campos UUID e data/timestamp (regex sobre o
JSON e o `dump` já montados; também sobre `redactedSummary`/`description`).
Segredos completos (senha, cartão inteiro, CPF, bearer, `hunter2`) seguem
verificados no texto bruto. Se a redação deixar passar o número do cartão, os
fragmentos aparecem fora dos campos UUID/data e o teste falha — **mutação
real** (linha `set-value` incluindo o valor) derrubou o teste com 9 issues
(incluindo `fragment → "4111"`); restaurada byte a byte (`cmp`).

**Estabilidade:** teste isolado **200/200** sem falha (Swift 6.4.2).

### 2. Ressalva A1 — prazo explícito no `await turn.value` do R6

`SessionCoordinatorR6Tests.swift` (`batchTerminalDoesNotAwaitSlowTeardown`):
com a mutação M8 (teardown síncrono no fim do lote), o teste só morria por
travamento no vigia externo de 15 s. Agora a conclusão do turno é observada
por um sinalizador com lock (uma task destacada marca ao fim de `turn.value`,
que não pode ser disputado diretamente) sob `waitUntil(timeout: 5 s)` com
falha explícita — *"runTurn hung waiting for the observer teardown
(synchronous teardown? mutation M8)"* — mantendo o latch
`teardownLatch`/`endCount == 1` para a prova por ordem. **Mutação M8 real**
(`await endActiveObservation()` síncrono no fim de `executeBatchRoute`):
falha explícita com a mensagem acima (2 issues); restaurada byte a byte
(`cmp`).

### Validação (cópia `~/work/versailles-bontemps`, macmini)

> O sandbox-rw do harness não alcança a cópia de trabalho; builds/testes
> rodaram escalados, restritos a `swift build`/`swift test`/`sh
> scripts/check-portable.sh` neste pacote.

- `swift build --build-tests --scratch-path ~/.versailles-build/bontemps --jobs 2 -Xswiftc -warnings-as-errors` → **limpo**
- `swift test --filter sensitivePortugueseTextAndCardNeverAppearInSummaryDescriptionDumpOrJSON` ×200 → **200/200**
- `swift test --filter SessionCoordinator` ×10 → **10/10** (76 testes, 7 suítes, ~2,58 s cada)
- Mutações reais executadas e restauradas com `cmp`: redação deixa passar o
  cartão (9 issues) e M8 (falha explícita, sem travamento pelo vigia externo).
- `sh scripts/check-portable.sh` → **passa**

### Arquivos desta rodada

- `Tests/VersaillesCoreTests/Journal/ActionJournalTests.swift` (fragmentos curtos após remover UUID/data)
- `Tests/VersaillesRuntimeTests/Loop/SessionCoordinatorR6Tests.swift` (prazo explícito no `await turn.value`, A1)
- `docs/arquitetura/notas-2/bontemps.md` (esta nota)
