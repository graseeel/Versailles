# Notas da Fase 2 — Bontemps (coordenador do ciclo)

**Data:** 19/12/2026 · **Peça:** coordenador do ciclo em tempo real (`Sources/VersaillesRuntime/Loop/`)

## Rodada verify — modo de teste por agente e a skill `/verify` (19/12/2026)

Brief `bontemps-verify.md`. Objetivo: todo agente prova a mudança no app real, na bancada imac2, antes de entregar.

### Como usar

1. `zsh scripts/package-app.sh` (sem `--install`).
2. `sh scripts/verify-app.sh imac2 "abre a Calculadora" [--provider <roteiro.json>] [--app <.app>] [--launcher auto|testhost|open] [--timeout <s>]`.
3. Conferir `before.png` e `after.png` em `~/versailles-data/verify/<data-hora>-<slug>/` e anexar o caminho na entrega. Saída: 0 `succeeded`, 3 `awaitingConfirmation`, 1 outro resultado, 2 uso, 4 bancada ocupada.

A skill para os agentes está em `~/versailles-briefs/skills/verify/SKILL.md` (fora do repositório; a instalação é com o orquestrador).

### Desenho

- **Modo de teste no app (execução única, sem porta nem socket).** Só liga com `VERSAILLES_AGENT_TEST=1` **e** os dois argumentos `--agent-test-command` e `--agent-test-report`; sem os três, o app não muda (`AgentTestOptions.parse`). Com a variável e os dois argumentos mas um valor inválido (comando vazio, caminho relativo, flag repetida, teto fora de 1–600 s), o app grava um `result.json` de erro e sai. O `main.swift` redireciona stdout e stderr para a pasta do relatório antes de qualquer log. O `MenuController` pula onboarding e demos e entrega a execução ao `AgentTestRunner`, que chama `AppComposition.run(.text(comando))` — o mesmo caminho do "Digitar comando…", sem o diálogo e sem a trava de onboarding concluído. Ao fim, escreve o relatório e chama `NSApp.terminate`.
- **Relatório:** `before.png` e `after.png` da tela inteira com o `ScreenCaptureKitSource` do app (PNG, janelas próprias incluídas, para a confirmação aparecer); `log.txt` (stdout+stderr redigidos); `result.json` (`AgentTestReport`, versão 1: comando, provedor, resultado, erro, estados com ms, etapas do `LoopTimingBus`, ações do diário, confirmação, interrupções, capturas). As ações vêm das linhas saneadas do `ActionJournal`, nunca de `stepFinished` (que traz o texto digitado). Fala e transcrições não entram. Todo texto passa por `Redactor.redact` + `PrivacyRedactor` padrão (chaves, tokens, cartões, campos seguros). O `result.json` é gravado por último e marca relatório completo.
- **Provedor roteirizado** (`VERSAILLES_AGENT_TEST_PROVIDER`): `ScriptedDecisionProvider` e `ScriptedPlannerProvider` em `Sources/VersaillesRuntime/AgentTest/`. Os fakes do `VersaillesTestSupport` não entram no alvo do app (mudaria o `Package.swift` e levaria fakes ao produto), então criei dois provedores pequenos, instanciados só nesse modo. Eles respondem só às perguntas feitas, sem imagem, com custo zero. O roteiro é validado ao carregar: chaves desconhecidas, versão, uma única espécie por resposta, `noul` em 0–1 e linhas de plano canônicas. Esgotado o roteiro: decisão `agent_task`/endereçado e plano `done`. Sem a variável, vale a configuração real (`model.load()`); no imac2, sem chaves, só o FastPath age.
- **Portões de segurança intactos.** O roteiro passa pelo roteador e pelo `SafetyStepGate` reais (teste `AgentTestScriptRoutingTests`: `press cmd+w` → `.confirm`). Em `.confirmationRequested`, o runner espera 600 ms para o painel aparecer, captura `after.png` e chama `app.stop()` (interrupção `.ui`, que cancela a confirmação). O resultado fica `awaitingConfirmation` com `approved: false`. O modo de teste força silêncio (sem TTS) e não abre microfone, então não há confirmação por voz.
- **Teto de tempo:** `VERSAILLES_AGENT_TEST_TIMEOUT` (padrão 60 s, máximo 600). Estourado o teto, captura, `stop()`, até 10 s de espera e relatório `timedOut`. A corrida roda em tarefas não estruturadas alimentando um stream, e a perdedora é abandonada: `Task.value` ignora cancelamento, então um task group esperaria o turno travado.
- **Sem pedido de permissão vindo do app:** antes de cada captura, só `CGPreflightScreenCaptureAccess()`. Sem a permissão, o relatório registra o erro e segue. No modo roteirizado, o app não chama `model.load()`, então não lê o Keychain.
- **Concorrência:** o planejador roteirizado precisa de `generate` síncrono e guarda o cursor com `NSLock`. O `Mutex` do módulo Synchronization seria o recurso atual, mas exige macOS 15 (`@available(macOS 15.0, …)` no `Synchronization.swiftinterface` do SDK 27.2; SE-0433, https://github.com/swiftlang/swift-evolution/blob/main/proposals/0433-mutex.md), e o pacote mira macOS 14.

### Script `verify-app.sh`

- **Lock:** `mkdir ~/.versailles-build/verify/lock` no host (atômico), com o dono gravado. Uma segunda verificação sai com código 4 e uma mensagem clara. Um lock com mais de 20 min é considerado abandonado e assumido com aviso. A saída do script sempre remove o lock e a pasta da execução no host.
- **Cópia só quando muda:** compara um sha256 de todos os arquivos do bundle (recursos e assinatura incluídos) com o `app.sha256` do host. A cópia usa `ditto -c -k` + `scp` + `ditto -x`, depois `codesign --verify --deep --strict` no host. O app vai para `~/.versailles-build/verify/Versailles.app`, porque o TestHost só executa o que está na lista dele (o repositório e `~/.versailles-build/`). O `~/Applications/Versailles.app` instalado não é tocado.
- **Lançamento:**
  - `testhost` (padrão quando o `status` responde em Aqua): o TestHost não repassa ambiente, então o script grava um `launch.sh` com os `export` e um `exec` do app. O `exec` mantém o app filho direto do TestHost, que assim responde pelas permissões (Acessibilidade e Gravação de Tela dele).
  - `open`: `open -n -W --env … --args …` pelo LaunchServices na sessão gráfica. Aí o app responde pelas próprias permissões. O bundle assinado no macmini tem outro certificado que o do imac2, logo outra requisição designada, e as concessões do `Versailles.app` instalado não valem. **Ainda não testado na bancada** (ver Limites).
- **Volta:** `scp -r` do relatório para `~/versailles-data/verify/<AAAAmmdd-HHMMSS>-<slug>/` e resumo de 5 linhas (comando, resultado, ações, estados, pasta).

### Prova real (19/12/2026)

- Pacote montado no macmini (`zsh scripts/package-app.sh`).
- **Caso 1** (`verify-app.sh imac2 "abre a Calculadora" --launcher testhost`): `succeeded`, provedor configurado (FastPath), 1,6 s, `open "com.apple.calculator" → success`, estados `thinking → acting → idle`. O `after.png` mostra a Calculadora aberta. Relatório no macmini: `~/versailles-data/verify/20261219-225852-abre-a-calculadora/`.
- **Pedido de permissão no imac2 (parei, AB-02):** durante o caso 1, o macOS 27 abriu "“VersaillesTestHost” deseja ignorar o seletor de janelas privadas do sistema para acessar diretamente a tela e o áudio" [Permitir / Abrir Ajustes do Sistema]. Aparece no `after.png`, não no `before.png`. Parece a reconfirmação periódica da Gravação de Tela do ScreenCaptureKit, atribuída ao TestHost. Não cliquei. Avisei o orquestrador, que levou a decisão ao Gabriel.
- **Caso 2** (depois que o Gabriel aprovou a janela; `verify-app.sh imac2 "Versailles, organiza a Calculadora" --provider ~/versailles-data/bontemps/verify/roteiro-confirmacao.json`, roteiro `open "com.apple.calculator"`, `press cmd+w`, `done`): saída 3, `awaitingConfirmation`, `approved: false`, interrupção `ui`, nenhuma ação executada. O `after.png` mostra a cápsula de confirmação e nenhuma janela de permissão, e a Calculadora não abriu. Relatório no macmini: `~/versailles-data/verify/20261219-230648-versailles-organiza-a-calculadora/`. Achado: no app real, o portão já pediu confirmação no `open` ("Confirmar ação de risco baixo: abrir o app com.apple.calculator em Finder"), e não só no `cmd+w` como no teste de unidade. É o portão completo do ciclo, com o contexto real da sessão (Finder em foco, passo do planejador). Isso merece um olhar do Vauban, porque pedir confirmação para abrir um app pode ser zelo demais. No `result.json`, o risco sai como número (`RiskLevel` codifica como inteiro: 1 = baixo).
- **Teste local sem permissão** (macmini): relatório `error` com "screen recording is not granted", sem nenhuma janela de permissão.

### Limites

- O lançador `open` ainda não foi exercitado na bancada. Por desenho, ele exige concessões próprias do bundle copiado, que o imac2 não tem. Use `testhost`, que o `auto` já escolhe.
- A reconfirmação periódica de captura do macOS 27 pode aparecer em qualquer verificação. A captura do app só faz preflight, mas o pedido vem do sistema. Se aparecer, pare e avise.
- Um app que trava sem gravar o relatório deixa `.log.raw` sem redação no host. O script descarta esse arquivo na volta e remove a pasta da execução no host.
- O redator padrão não mascara e-mail, telefone nem nome (só o modo estrito do `PrivacyRedactor`). Os comandos de teste não devem levar dados pessoais.
- O modo de teste ignora a trava de onboarding concluído do "Digitar comando…", mas não a de permissões (`hasAccess`).
- Um `invoke` real com voz continua fora do escopo: o comando é sempre digitado.

### Revisão (`/code-review` medium nos meus arquivos)

Quatro achados, todos corrigidos:
1. O teto não interrompia um turno travado: o `withTaskGroup` esperava `turn.value`. Agora é a corrida não estruturada descrita acima.
2. Um lançamento inválido com `--agent-test-report` relativo deixava o app aberto. Agora `reportInvalid` devolve se agendou a saída; se não agendou, o controller encerra o app.
3. No `open`, o teto do script só matava o ssh local. Agora há `pkill -f` remoto pelo caminho do relatório, antes de soltar o lock, também no `cleanup`.
4. O hash da cópia ignorava recursos. Agora cobre o bundle inteiro.

Conferido localmente: um relatório relativo e um teto inválido fazem o app sair na hora, o segundo com `result.json` de erro.

### Gate

Build estrito (`--build-tests -Xswiftc -warnings-as-errors`) ok. Suíte inteira verde: cerca de 1.088 testes e 0 falhas, com os de TCC pulados fora de Aqua. `check-portable.sh` ok. TDD: 38 testes novos em `Tests/VersaillesRuntimeTests/AgentTest/` (parser, roteiro, relatório e roteamento até o portão).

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

## Revisão e chaves (Girardon)

**Data:** 20/12/2026 · **Brief:** `~/versailles-briefs/girardon-modoteste.md` · **Revisão base:** `~/versailles-briefs/revisao-modo-teste.md` (Rameau).

### Parte 1 — correções da revisão (R1–R4) e isolamento de caminho do `verify-app.sh`

- **R1 (alta) — lógica de decisão testável e mutação morta:** extraídos `AgentTestExitCode`, `AgentTestEventAction`, `AgentTestDecisionPolicy`, `AgentTestClock`, `AgentTestHost` e `actor AgentTestDriver` para `Sources/VersaillesRuntime/AgentTest/AgentTestDriver.swift` (portátil, apenas `Foundation`, `VersaillesCore` e `VersaillesProviders`). `AgentTestHost` não expõe aprovação de confirmação — só `stop()`. O `AgentTestRunner` em `Sources/VersaillesApp/` ficou apenas como adaptador `@MainActor` para `AppComposition`, `ScreenCaptureKitSource`, `CGPreflightScreenCaptureAccess` e `NSApp.terminate(nil)`. Novos testes em `AgentTestDriverTests.swift`: política pura, ordem `capture:after.png` → `stop` com fake host, e sessão real (`SessionCoordinator` + `SafetyStepGate` real + `RecordingStepExecutor` provando que o passo nunca executa quando há confirmação). **Mutação real** na cópia (omitir `await host.stop()` em `AgentTestDriver.observe`) morreu com exit 1: `driverCapturesAfterAndStopsOnConfirmation` (2 issues) e `realSessionNeverExecutesStepWhenConfirmationIsRequested` (1 issue); arquivo restaurado.
- **R2 (alta) — tempo limite ponta a ponta:** `captureBounded`, `stop` e `journalEntriesBounded` no `AgentTestDriver` agora rodam na mesma corrida não estruturada (`first(of:within:)`) com prazos configuráveis em `AgentTestHostConfig`. Teste `timeoutFinishesPromptlyWhenTurnCaptureAndJournalNeverRespond` (`.timeLimit(.minutes(1))`) com fakes de turno, captura, `stop` e diário que nunca respondem: conclui em ~0,5 s, grava `timedOut` e devolve código de saída `1`.
- **R3 (média) — testes de `scripts/verify-app.sh`:** escolhida suíte em **shell** (`scripts/tests/verify-app-test.sh`) porque não exige compilação, roda em poucos segundos e exercita diretamente o `sh` POSIX usado pelos agentes, com stubs em `PATH` (`ssh`, `scp`, `codesign`, `open`, `pkill`). Cobre: argumentos com aspas simples/duplas e `;` intactos (sem execução injetada), `codesign --verify --deep --strict` antes de `open`, liberação de lock e pasta da execução em erro/sucesso/`SIGINT` (código 130 via processo com `SIGINT` padrão em Python, evitando a regra POSIX de `&` ignorar `SIGINT`), `pkill -f` no fim/erro/`SIGINT`, códigos de saída `0`, `1`, `2`, `3` e `4`, encaminhamento de `--keys` e **44/44** asserções verdes.
- **Complemento (isolamento contra o Elyra Sync):** `scripts/verify-app.sh` deixou de usar caminho relativo `.versailles-build/verify` e passou a resolver `HOME_R` absoluto primeiro (`$HOME_R/.versailles-build/verify/`), validando `/*` tanto para `HOME` quanto para `HOME_R` e citando todos os caminhos com `q()`. Teste 7 força o `ssh` stub a operar dentro de um diretório de repositório falso e confirma zero arquivos criados lá.
- **Bug real corrigido no `verify-app.sh`:** na prova com app em cache (`ZIP` não definido), `[ -n "${ZIP:-}" ] && rm -f "$ZIP"` no fim do `cleanup()` retornava `1` e derrubava o código de saída de `succeeded` (`0` → `1`). Trocado por `if [ -n "${ZIP:-}" ]; then rm -f "$ZIP"; fi`; coberto pelo Teste 9 (reproduziu falha `1` antes da correção, verde depois).
- **Configuração mínima de teste (`testConfig` × `userConfig`):** quando `--agent-test-keys` está ativo **e** o onboarding não está concluído (`currentStep != .completed`), `AgentTestProviderConfigSelector` (`AgentTestKeys.swift`) monta uma `ProvidersConfiguration` fixa só em memória — Jev (`jev-1.16.0`) com `VERSAILLES_TYPESAFE_API_KEY`; na falta dela, Gemini Decision com `VERSAILLES_GEMINI_API_KEY`; sem gerador extra — e `AppComposition` constrói o registry via `ProviderFactory` sem tocar em `AppShell/*`, disco ou Keychain. Com onboarding concluído (ou sem `--agent-test-keys`), vale `userConfig` (configuração real da máquina). `result.json` registra `providerConfigSource` (`"testConfig"` ou `"userConfig"`), exibido no resumo do `verify-app.sh`.
- **R4 (baixa) — caminho do relatório:** adicionados `AgentTestOptions.validateReportPath(_:)` (sintático: absoluto, sem NUL, sem raiz `/`, sem componentes `..`) e `AgentTestOptions.validateReportDestination(_:fileManager:)` (recusa symlink vivo ou quebrado e não-diretório via `attributesOfItem(atPath:)` após remover `/` finais, e compara destino canonicalizado ao pai canonicalizado preservando sufixo inexistente — permitindo `/tmp` e `/var` no macOS). Aplicado em `AgentTestOptions.parse`, `AgentTestRunner.prepare` e `AgentTestRunner.reportInvalid`; `.log.raw` aberto com `O_NOFOLLOW`.

### Parte 2 — chaves só no modo de teste

- **`--agent-test-keys`** (`AgentTestOptions.keysFlag`): só vale com `VERSAILLES_AGENT_TEST=1`, `--agent-test-command` e `--agent-test-report`; sozinho devolve `.disabled`; repetido devolve `.invalid`.
- **Leitura segura em `Sources/VersaillesRuntime/AgentTest/AgentTestKeys.swift`:** `AgentTestKeys.loadEnvironment(from:expectedOwnerID:)` exige arquivo regular (recusa symlink), permissão `0600` e dono igual ao usuário atual (`UInt64(getuid())` no app), aceita linhas com e sem `export` (aspas simples/duplas, ignora comentários/vazios) e mantém apenas nomes `VERSAILLES_*`. Em erro, o `AgentTestRunner.reportError` grava `result.json` com `outcome: "error"` e mensagem clara, sem vazar valores e sem tocar no Keychain.
- **Camada só em memória:** `LayeredSecretStore` coloca `EnvironmentSecretStore(environment:)` (já atualizado pelo Coysevox com `VERSAILLES_*`) por cima de `KeychainSecretStore()`, recusando `setSecret` e `removeSecret` (`VersaillesError.unsupported`).
- **Teto de 3 chamadas pagas:** `PaidCallLimitedTransport` envolve `URLSessionTransport` no `AppComposition` quando `--agent-test-keys` está ativo, contando `send` e `stream`. Na 4ª tentativa, recusa localmente com `PaidCallLimitError` sem chamar o transporte real, dispara `app.stop()` uma única vez e fecha o relatório com `outcome: "paidCallLimit"`, `paidCalls: 3` e código de saída `1`. `AgentTestReport` ganhou `paidCalls: Int` (decodificação retrocompatível com default `0`).
- **`scripts/verify-app.sh --keys`:** repassa `--agent-test-keys` nos lançadores `testhost` e `open` e exibe `chamadas pagas` no resumo. Sem `--keys`, nada muda.
- **Concorrência / Swift 6.4:** sem novos usos de `Mutex` (pacote mira macOS 14; `NSLock` mantido em `PaidCallLimitedTransport` porque `HTTPTransport.stream` é síncrono). Os erros de captura em `Task` foram resolvidos capturando `onEvent`/`onTiming` antes do `Task`, alinhado ao diagnóstico oficial `#SendableClosureCaptures` / `#ImplicitStrongCapture` (https://docs.swift.org/compiler/documentation/diagnostics/sendable-closure-captures).

### Gate (cópia `~/work/versailles-girardon`, após entrega do Coysevox)

- `swift test --scratch-path ~/.versailles-build/girardon --jobs 2 -Xswiftc -warnings-as-errors`: **1.204 testes passando, 0 falhas** (`VersaillesCoreTests` 585, `VersaillesProvidersTests` 166, `VersaillesPlatformTests` 23, `VersaillesRuntimeTests` 324 incluindo 64 testes em `AgentTest`, `VersaillesMacTests` 106; testes TCC/Aqua/live pulados por desenho).
- `sh scripts/check-portable.sh`: verde.
- `sh -n scripts/verify-app.sh`: verde.
- `sh scripts/tests/verify-app-test.sh`: **44 passaram, 0 falharam**.
- Revisão manual dos dois eixos nos arquivos próprios: nenhum segredo logado/gravado, `O_NOFOLLOW` no `.log.raw`, caminhos absolutos no host, camada de segredos somente leitura, mutação R1 morta, bug de `cleanup()` em app em cache corrigido com regressão.

### Prova real no imac2 (20/12/2026)

1. `zsh scripts/package-app.sh` (sem `--install`): build release e assinatura `Versailles Local TestHost Signing` ok.
2. Sem chave (`verify-app.sh imac2 "abre a Calculadora"`): saída **0**, `succeeded`, 1,3 s, `paidCalls: 0`, `open "com.apple.calculator" → success`, sem janela de permissão. Relatório: `~/versailles-data/verify/20261220-001051-abre-a-calculadora/`.
3. Com `--keys` (`verify-app.sh imac2 "abre o Safari" --keys`): `keys.env` validado sem erro (não lido/impresso), `paidCalls: 0` (atendido pelo FastPath, 0 chamadas pagas), Safari aberto sem janela de permissão. Na primeira tentativa revelou o bug de `cleanup()` com app em cache (saída 1 em `~/versailles-data/verify/20261220-001130-abre-o-safari/`); após a correção e Teste 9, a repetição saiu **0** em `~/versailles-data/verify/20261220-001254-abre-o-safari/`.
4. Com `--keys` exercitando o modelo de decisão real (`verify-app.sh imac2 "Versailles, acha o botão inexistente" --keys`): `providerConfigSource: "testConfig"`, **`paidCalls: 1`** (chamada HTTPS real entre 118 ms e 539 ms = 421 ms, sem erro HTTP), `outcome: "failed"` (`turnFinished: ignored`, nenhuma ação executada), sem janela de permissão no `after.png`, **0 padrões de chave** (`API_KEY`, `Bearer `, `sk-`, `AIza`, `VERSAILLES_*_KEY`, `jev_`, `ts_`, `key=`) em `log.txt` e `result.json`, e `~/Library/Application Support/Versailles/` no `imac2` continuou vazio (só `testhost.sock`). Relatório: `~/versailles-data/verify/20261220-001947-versailles-acha-o-bot-ao-inexistente/`. (Tentativa anterior com `"Versailles, o que tem na minha tela agora?"` foi ignorada pelo FastPath em 1 ms com `paidCalls: 0` em `~/versailles-data/verify/20261220-001832-versailles-o-que-tem-na-minha-tela-agora/`.)

### Arquivos desta rodada

- `Sources/VersaillesRuntime/AgentTest/AgentTestDriver.swift` (novo)
- `Sources/VersaillesRuntime/AgentTest/AgentTestKeys.swift` (novo)
- `Sources/VersaillesRuntime/AgentTest/AgentTestOptions.swift`
- `Sources/VersaillesRuntime/AgentTest/AgentTestReport.swift`
- `Sources/VersaillesApp/AgentTestRunner.swift`
- `Sources/VersaillesApp/AppComposition.swift`
- `Sources/VersaillesApp/MenuController.swift`
- `scripts/verify-app.sh`
- `scripts/tests/verify-app-test.sh` (novo)
- `Tests/VersaillesRuntimeTests/AgentTest/AgentTestDriverTests.swift` (novo)
- `Tests/VersaillesRuntimeTests/AgentTest/AgentTestKeysTests.swift` (novo)
- `Tests/VersaillesRuntimeTests/AgentTest/AgentTestOptionsTests.swift`
- `Tests/VersaillesRuntimeTests/AgentTest/AgentTestReportTests.swift`
- `docs/arquitetura/notas-2/bontemps.md` (esta nota)
