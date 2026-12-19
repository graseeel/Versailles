# Notas da Fase 2 — Colbert (roteador de turno)

Roteador em `Sources/VersaillesRuntime/Routing/`: `RouteDecision.swift`
(porta + tipos), `DecisionBatchBuilder.swift` (montagem/interpretação do
lote) e `TurnRouterEngine.swift` (fluxo). Depende só de `VersaillesCore`,
`VersaillesProviders` e do planner já existente no alvo — sem tocar em
contratos congelados.

## Porta do Bontemps (`Loop/LoopPorts.swift`) — conformance entregue

O Bontemps publicou a porta oficial: `TurnRouter` com
`warmUp()`/`speculate(transcript:context:)`/`route(transcript:context:) -> TurnRoute`
(`.local`, `.decision`, `.planner(stream:)`, `.ignore`) e
`continuePlanner(transcript:context:)`, + `RoutingContext` (snapshot,
screenImage, history, iteration, remainingSteps/Time, isConfirmationPending).
Meus tipos colidiam por nome; renomeei **só os meus** — `RouterRouteKind`
(era `TurnRoute`), `RouterSessionContext` (era `RoutingContext`: `sessionOpen`,
`lastActionLine`, `actionHistory`) e `ColbertTurnRouter` (era `TurnRouter`) —
e `TurnRouterEngine` agora conforma ao port dele via extensão no fim de
`TurnRouterEngine.swift`, mapeando `RouteDecision` → `TurnRoute`
(`.steps(.local/.decision)` → `.local/.decision`, `.planned` → `.planner`,
`.ignored`/`.unableToDecide` → `.ignore`; o port não tem caso de falha
falada — registrado aqui para o Bontemps).

`context.screenImage` agora é repassado integralmente ao `TurnRouterEngine`
(RT1), tanto em `speculate` quanto em `route`. Como `RoutingContext` ainda
não traz `sessionOpen` nem canal de retorno para `PreparedRoute`, a
conformance usa fallback conservador (`sessionOpen = false` e
`speculated = nil`); o pedido exato ao Bontemps está em "Pedidos de
contrato" abaixo. `continuePlanner` fica na implementação padrão (`nil`):
sem replanejamento multi-iteração aqui.

- `RouteDecision`: `.steps([ActionStep], metrics, route)` (passos prontos,
  origem `.fastPath`; vêm do FastPath ou da decisão),
  `.planned(stream, metrics)` (fluxo de `PlannedStep` via
  `PlannerPromptBuilder` + gerador + `StreamingPlanParser`),
  `.ignored(metrics)` e `.unableToDecide(message, metrics)` — o
  coordenador fala a mensagem e encerra (passo 3 do ciclo).
- `Speculation`: `.pending`, `.addressed(probability, isAddressed)`,
  `.probableRoute(PreparedRoute)`, `.ignore`. `PreparedRoute` carrega o
  payload pré-montado: `.local([Action])`, `.decision(DecisionRequest)`
  ou `.planner(GenerationRequest)`.
- `RoutingMetrics`: durações por etapa (`fastPathDuration`,
  `decisionDuration`, `plannerPromptDuration`, `firstPlannedStepDuration`)
  e flags (`decisionTimedOut`, `usedPlannerFallback`, `totalDuration`),
  para o `bench/LoopLatency` (ciclo §5).
- `TurnRouterConfiguration`: `decisionTimeout` (600 ms padrão),
  `addressedProbabilityThreshold` (0,5), `addressedFraction` (0,5),
  `routeSpeculationFraction` (0,75).

## Fluxo (ciclo §2, passos 2–3)

1. FastPath decide sobre o final: `local` → passos; `ignore` → nada.
2. `decision` → um único `DecisionRequest` em lote (o *state* define todas
   as perguntas, como medido na 1b); a resposta vira passos, planejador
   ou ignore conforme o *route* do *state*.
3. `planner` → streaming via planejador existente.

## Decisão

O lote agrupa as quatro perguntas do *state* numa chamada só — nunca uma
por pergunta. A extração do alvo (`target_box`) é o caminho principal:
caixa normalizada → centro → `click @ponto`; sem caixa confiável e sem
alvo no snapshot, o roteador cai para o planejador em vez de chutar um
clique. Perguntas de *route/addressed* têm prioridade sobre a caixa.

## Falha / orçamento (600 ms)

- Provedor de decisão estoura o orçamento: a chamada é abandonada via
  `DecisionRaceGate` (corrida com continuação única protegida por
  `Foundation.NSLock`, sem aguardar tarefa que ignore cancelamento). Cai
  para o planejador se houver gerador (`decisionTimedOut = true`,
  `usedPlannerFallback = true`).
- Provedor de decisão falha ou não existe: `decisionTimedOut = false`;
  cai para o planejador se houver gerador (`usedPlannerFallback = true`).
- Sem gerador: `.unableToDecide` com mensagem falada pelo coordenador
  (`usedPlannerFallback = false`).
- Sem nenhuma chave (sem provedor de decisão **e** sem gerador): modo
  só-local — o veredito do FastPath é final; `.decision`/`.planner`
  retornam `.unableToDecide` (mapeado para `.ignore` na porta
  `TurnRouter`; `turnRoute == .ignore`), nunca executam local por
  promoção (RT7).
- Cancelamento do chamador cancela ambas as tarefas da corrida, propaga
  `CancellationError` e não cai para o fallback.

## Especulação (passo 2)

`speculate(partial:)` roda só o FastPath, é síncrona/barata e nunca
executa:

- ~50%: parcial ignorado mas ainda endereçado (sessão aberta / marcado
  endereçado) → `.addressed` com a probabilidade estimada. Parcial de
  conversa paralela (não endereçado, sessão fechada) → `.ignore` direto.
- ~75%: rota local já fechada, lote de decisão pré-montado ou prompt do
  planejador pré-montado → `.probableRoute` com o payload.
- Na final, `route` **recomputa** sobre a transcrição final; payload
  especulado só é reaproveitado quando o veredito final bate com a rota
  especulada. Divergiu → descarta silenciosamente.

Nota de correção: um veredito `.decision` do FastPath é turno endereçado
certo com alvo indefinido — vai direto para o lote pré-montado; não é
incerteza de endereçamento. Incerteza de endereçamento é parcial
ignorado que pode virar endereçado ao completar.

## Testes (11 na suíte Routing)

- Corpus: os 262 enunciados (254 originais + 8 de parada da revisão F1) passam pelo roteador em modo só-local;
  `local` confere as linhas canônicas (mesmo mapa de drift da 1b,
  incluído o drift de volume documentado nas notas-1b) e
  `decision`/`planner` nunca viram execução local sem provedor.
- Decisão em lote com `FakeDecisionProvider`: uma chamada só, evidências
  (transcrição + snapshot) presentes; caixa vira `click @ponto`.
- Timeout de decisão (5 ms vs. provedor de 50 ms) → fallback planejador
  com stream; falha de rede sem gerador → `unableToDecide`.
- Modo só-local degrada planner/decisão para ignore.
- Especulação: acerta local, pré-monta lote e prompt do planejador,
  gate de endereçamento e descarte em conversa paralela.
- Cancelamento no meio propaga.

## Limites conhecidos

- `firstPlannedStepDuration` é horário zero até o coordenador medir o
  primeiro passo do stream; as durações de decisão já são medidas aqui.
- A probabilidade do gate de ~50% é heurística do FastPath (sessão
  aberta / endereçado); sem provedor de decisão ela não é calibrada.
- O `route` no modo só-local para `decision`/`planner` aparece como
  `.ignore` em `turnRoute` de propósito: nada executa.

## Correções da revisão 1b (Saint-Simon) — aplicadas antes desta entrega

- **D1 `score`:** `criteria` vira lista plana de níveis (2–255) no wire;
  a string do contrato é dividida por linha/`;` no pré-voo
  (`invalidInput` antes da rede quando não forma ≥2 níveis).
- **D2 `box` Jev:** com assets, `state` é sempre objeto
  evidência→asset (forma do bench), inclusive com 1 texto; pré-voo
  valida evidência de imagem referenciada e dimensões 16–4096 px.
- **D3 Gemini:** sem `.decisionBox` nas capabilities; pergunta `box`
  falha em pré-voo como `unsupported`, sem gastar chamada.
- **D4 chave literal:** preview de erro (HTTP e rede) substitui a chave
  configurada e sua forma base64 antes da redação por padrões.
- **D5 validação de respostas:** `noul`/`score`/scores/coordenadas em
  [0,1] finitos, `Bool` rejeitado (sem bridging de `NSNumber`);
  `choice` ∈ opções (ou `none` só com `allowNone`); chave ausente ou
  `none` sem permissão → `decoding`; box fora de [0,1] ou invertido →
  `decoding`, nunca clamp. Scores derivados de `confidence` são
  convenção documentada, não medida do servidor.
- **D6 `none`:** opção de usuário com chave `none` + `allowNone` →
  `invalidInput` em pré-voo (o sentinela não sobrescreve mais).
- **D7 pré-voo mínimo:** ≥1 pergunta, chaves de evidência únicas e não
  vazias, `model` sem espaços periféricos. `contextTokens` segue
  declarativo (sem aproximação imposta) — registrado como limite.
- **F1 parada:** lead-ins de polidez antes do verbo (`por favor para`,
  `please stop`, `pode parar por favor`, infinitivo `parar`),
  `nao faz isso` sozinho para, e `para` + pronome/artigo é preposição
  (`para mim abre o Safari` executa; `para o café fica longe?` ignora).
  8 casos novos no corpus (262 no total).
- **F3 volume:** o harness asserta explicitamente ações vazias + razão
  de volume + linha legada reconstruída igual à do corpus — nunca pula
  a comparação em silêncio.
- **F4:** `best!` do fuzzy alias substituído por guarda local sem
  força; fixtures do harness alinhadas às do desenho quando divergiram.
- Validação ao vivo (`VERSAILLES_LIVE=1`, chaves só do ambiente):
  batch Jev com score, box Jev fala+imagem 300×300, batch Gemini com
  score e rejeição de box sem rede — 4/4 verdes.

## Correções da revisão da Fase 2 (RT1–RT8) e residuais 1b (C-R1..C-R4, F-R1)

- **RT1 (`target_box` e imagem):** `ColbertTurnRouter.route`/`speculate`
  recebem `screenImage: ImagePayload?` e a conformance à porta repassa
  `context.screenImage`. Com imagem presente, o lote envia `screen_img`
  e inclui `target_box` na mesma chamada única. Um `local_command` sem
  caixa localizada retorna `.planner` (nunca `.local([])` como sucesso
  vazio). Teste usa `FaithfulDecisionProvider` (só responde perguntas
  efetivamente pedidas).
- **RT2 (timeout real):** `withDecisionTimeout` substitui
  `withThrowingTaskGroup` por `DecisionRaceGate` (`NSLock` portátil +
  duas `Task`s não-estruturadas): quando o orçamento vence ou o chamador
  cancela, a continuação é resumida na hora sem aguardar provedor que
  ignore cancelamento. Teste com provedor teimoso (2 s) e orçamento de
  50 ms retorna em ~62 ms (< 100 ms).
- **RT3 (reaproveitamento da especulação e frações):** `PreparedRoute`
  agora carrega `route`, `partialTranscript`, `stop`,
  `includesScreenImage` e `payload`. `speculate` lê
  `configuration.addressedFraction` e
  `configuration.routeSpeculationFraction` quando `utteranceFraction` é
  informado. `route(..., speculated:)` reaproveita o payload quando
  rota, `stop`, presença de imagem (em decisão) e texto normalizado
  (exato ou conclusão do último token parcial) batem; caso contrário
  descarta e recomputa. `RoutingMetrics.reusedSpeculation` registra o
  acerto.
- **RT4 (`sessionOpen` na porta):** fallback conservador
  `sessionOpen = false` mantido até o Bontemps publicar o campo em
  `RoutingContext` (`Loop/LoopPorts.swift`); pedido exato abaixo.
- **RT5 (limiar configurável):** `TurnRouterEngine` passa
  `configuration.addressedProbabilityThreshold` ao
  `DecisionBatchBuilder.steps(...)`.
- **RT6 (métricas honestas):** ausência de provedor não marca
  `decisionTimedOut = true`; retorno `.unableToDecide` sem gerador não
  marca `usedPlannerFallback = true`.
- **RT7 (alinhamento doc × código):** modo só-local documentado como
  `.unableToDecide` (mapeado para `.ignore` na porta; `turnRoute == .ignore`).
- **RT8 (especulação de parada):** `fast.stop == true` especula
  imediatamente `.probableRoute(PreparedRoute(route: .local, ..., stop: true, payload: .local([])))`,
  mesmo abaixo de `addressedFraction`.
- **Teste `TurnRouterSpeculationTests`:** sem `try!`, usando
  `try #require(Action(line: ...))` (compatível com `-warnings-as-errors`).
- **C-R1 (`none` sem `allowNone`):** em `DecisionSupport.decodeChoice`,
  quando o usuário declara opção literal `"none"` com `allowNone == false`,
  ela é decodificada como `.choice(key: "none", ...)` (e aceita em
  `scores`), não mais rejeitada como sentinela.
- **C-R2 (opções duplicadas):** `validatePreflight` rejeita chaves de
  opção vazias ou duplicadas em `.choice` antes da rede.
- **C-R3 (`modelOverride` com espaços):** os provedores aparam espaços
  nas bordas antes de validar; vazio após aparar falha em pré-voo com
  `invalidInput` (alinhado entre doc, código e teste).
- **C-R4 (`confidence` de box inválida e notas de borda):**
  `confidence` presente (não-nulo) fora de `[0,1]` ou `Bool` agora
  gera `.decoding`, em vez de virar `nil` em silêncio. Limite conhecido:
  o piso de 16 px para imagens do Jev é conservador; o bench mediu
  280–1568 px/lado (16–279 px ainda pode receber 400). Dicionários
  `scores` parciais vindos do servidor são aceitos como vierem.
- **F-R1 (polidez repetida na parada):** `StopPhrases.isStop` remove
  múltiplos lead-ins consecutivos (`please please stop`,
  `por favor por favor para`).

## Validação desta rodada

- Build `--target VersaillesCore --target VersaillesProviders --target VersaillesRuntime -Xswiftc -warnings-as-errors`: limpo.
- Testes: `TurnRouter` **21/21** (incl. corpus 262/262, RT1–RT8),
  `Decision` (`JevDecisionProvider` + `GeminiDecisionProvider`) **23/23**
  (incl. C-R1..C-R4), `FastPath` **6/6** (262/262 em 0,030 s,
  0,088 ms/fala, incl. F-R1).
- `sh scripts/check-portable.sh`: aprovado.

## Pedidos de contrato

- **Bontemps (`Runtime/Loop/LoopPorts.swift`):**
  1. Adicionar `public var sessionOpen: Bool` (padrão `false`) a
     `RoutingContext`, para que follow-ups sem wake word funcionem pela
     porta no `SessionCoordinator` (RT4).
  2. Evoluir `TurnRouter.speculate` para devolver o `PreparedRoute?`
     (ou passar um `speculated: PreparedRoute?` de volta ao
     `TurnRouter.route`) e informar `utteranceFraction: Double?` para
     que o coordenador aproveite a especulação de 50%/75% em produção
     (RT3).
  3. Opcional: caso de falha falada (`unableToDecide`) em `TurnRoute`
     para o coordenador falar a mensagem quando decidir/planejar falhar
     sem gerador.
- **Le Vau (`Core`):**
  - Proveniência dos passos: `ActionStep.provenance: StepProvenance?`
    (`referencedElementIDs`, `textFromScreen`, `snapshotGeneration`),
    padrão `nil`. `PlannedStep.action(ActionStep)` **não** muda. Este
    módulo não cria tipo paralelo; enquanto o novo campo não chega à
    pasta sincronizada, `provenance` fica como `nil`.
  - Drift de volume das notas-1b (chaves de volume sem `KeyName`)
    continua aberto e não afeta o roteador.
- **Representação de níveis de `score`:** hoje o contrato carrega
  `criteria: String?` e o provider divide por linha/`;`. Se o Le Vau
  preferir lista tipada no contrato, a troca é local ao
  `DecisionSupport.scoreLevels`.

## Re-revisão r2 (RT-diretor) — aplicada

- **RT4b:** `RoutingContext.sessionOpen`/`snapshotGeneration` publicados pelo
  Bontemps; a conformance encaminha ambos (fim do fallback `false`).
  `speculate` devolve `PreparedRoute?` e `route(preparedRoute:)` existe.
  O frame da imagem chegou depois: os dois `TODO(port)` foram resolvidos —
  `sessionContext(from:)` e `route(preparedRoute:)` repassam
  `context.screenImageFrameInPoints` fielmente. Teste ponta a ponta pela
  porta (`loopPortWithContextFrameClicksGlobalPoint`): contexto com frame
  de display secundário (-1920,0,1920,1080) → clique global (-960,540);
  caso sem frame (`localCommandWithoutFrameNeverClicksAndFallsBackToPlanner`,
  frame nil → planner) permanece.
- **RT3b:** reaproveitamento só com igualdade exata do texto normalizado.
  Divergente → descarta o payload e reconstrói do final (dicas independentes
  de texto — rota/stop/imagem — não preventem recomputação do FastPath).
  Testes: 3 sondas de conclusão de último token (local `hello wor`,
  planner `de entra`, decisão `de envi`) + idêntico reusado. 0% de vazamento.
- **RT1b:** `DecisionBatchBuilder.globalPoint` valida a caixa (finita,
  não-invertida, dentro de [0,1]); inválida → planner, nunca clique.
- **RT2b:** só cancelamento do chamador (`Task.isCancelled`) propaga;
  `.cancelled` espontâneo do provedor cai como falha comum. Teste dedicado.
- **RT6b:** `plannerDecision` sem snapshot zera `usedPlannerFallback`;
  teste com provedor falho + gerador + snapshot nil.
- **Caixa normalizada → ponto global (urgente, Le Brun):** ponto único
  `DecisionBatchBuilder.globalPoint(fromNormalizedBox:frameInPoints:)` —
  `x = frame.minX + nx*frame.width`, `y = frame.minY + ny*frame.height`
  (mesma convenção de `ScreenFrame.frameInPoints`). Frame nil, ponto fora
  do frame ou caixa inválida → planner/ask, nunca clique. Testes: display
  secundário deslocado (-1920,0 → centro (-960,540)), escala 2x
  (1440×900 pt → (360,450)), frame nil.
- **Imagem no planejador (Le Brun):** `plannerDecision` e a especulação do
  planejador anexam a imagem quando o gerador anuncia `.imageInput`
  (`plannerScreenImage`); filtro por capacidade também em
  `speculate`/`decisionDecision` (imagem só com `.imageInput`, `target_box`
  só com `.decisionBox`), sem perdê-la no fallback ao planejador compatível.
  Testes: imagem presente/ausente por capacidade + filtrada na decisão e
  preservada no fallback.
- **snapshotGeneration no parser (Le Brun):** `makePlanned` passa
  `context.snapshotGeneration` ao `StreamingPlanParser.parse`; ausente →
  marcador explícito `0` (generation-unaware, fail-closed no coordenador),
  nunca geração fabricada. Teste: 42 propagado, nil → 0.
- **Proveniência (Le Vau):** `StepProvenance` chegou ao Core. Steps locais
  do FastPath preenchem proveniência num ponto único
  (`TurnRouterEngine.provenance(for:snapshot:snapshotGeneration:)`);
  steps de decisão preenchem no `DecisionBatchBuilder` (sem referências de
  elemento — o clique é por ponto). Teste de geração propagada nos locais.
- **Validação r2:** build Core+Providers+Runtime `-warnings-as-errors`
  limpo; `TurnRouter|Decision|FastPath` 37/37 (`--skip-build` pelo bundle
  pré-construído; `swift test` completo constrói `VersaillesMac`, quebrado
  no CLT por macro SwiftUI — fora dos meus caminhos); `check-portable` ok.
- **Fecha-frame (rodada final):** suítes `TurnRouter|Decision|FastPath`
  **38/38** (novo teste ponta-a-ponta com frame). O teste de timeout teimoso
  (RT2) mede o race em ~54 ms, mas o `route()` total ficava ~130–240 ms por
  causa do `plannerPromptDuration` (~101 ms em debug, busca binária de
  `fits()` do `PlannerPromptBuilder` — caminho da Lenôtre, fora do meu
  escopo); teto da janela total relaxado para 1 s com asserção estrita
  preservada em `metrics.decisionDuration < 150 ms` + `decisionTimedOut`.
  Qualquer otimização do prompt builder é pedido para a Lenôtre.

## Redação no `DecisionBatchBuilder` (R6, achado 3 da Sévigné) — 19/12/2026

A sonda da Sévigné (`revisao-f2-app.md`, achado 3) mostrava
`@e1 textField "TOP_SECRET_PLACEHOLDER" focused` chegando ao provedor de
decisão: `serializeSnapshot` emitia `label ?? title ?? placeholder` sem
redação e sem exceção para campo seguro. Correção em
`Sources/VersaillesRuntime/Routing/DecisionBatchBuilder.swift`, com a
mesma regra do `PlannerPromptBuilder` (R2):

- **Campo seguro/oculto** — união de sinais, fail-closed:
  `ObservationMetadata.secureElementIDs` + `hiddenValueElementIDs` +
  flag de foco seguro (quando o chamador fornece metadata), a política
  de valor do observador (`ObservationValuePolicy.classify`, a mesma
  classificação que alimenta os conjuntos do metadata, incluindo
  contexto de irmãos/ancestrais), o `SurfaceClassifier`, a heurística
  de campo seguro do planejador (replicada — é privada lá) e o campo
  cujo valor o `PrivacyRedactor` mascarou para `nil`. Nesses campos:
  `placeholder` omitido por inteiro, `help` nunca serializado (como
  antes), `value` nunca emitido (como antes), e rótulo/título restantes
  passam pelo `PrivacyRedactor`.
- **Todos os campos** — todo texto que vai ao provedor de decisão passa
  pelo `PrivacyRedactor`: a serialização parte do snapshot já redigido
  (`redactAccessibilitySnapshot`), o nome do app ganha a linha de
  cabeçalho `app "…"` redigida, e o enunciado (`utterance`) e o hint de
  intenção do FastPath também são redigidos em `makeRequest`. Não há
  blocos de dados nessa evidência (ao contrário do `<screen>` do
  planejador), então a neutralização de delimitadores de bloco não se
  aplica; em vez disso, aspas e controles de quebra de linha do texto
  exibido são escapados (`\"`, `\n`, `\t`, `\r`, `\\`), para um rótulo
  não forjar uma linha de elemento.

### Encaminhamento do metadata

- `RouterSessionContext` (meu arquivo) ganhou `observationMetadata`
  (opcional, padrão `nil`); `TurnRouterEngine` o repassa ao
  `makeRequest` na decisão final e na especulação.
- **Limite/pedido ao Bontemps:** a porta `RoutingContext`
  (`Loop/LoopPorts.swift`) não carrega `ObservationMetadata` — o campo
  `metadata` existente é do `ObservationUpdate`, não do contexto de
  roteamento. Enquanto a porta não expuser o metadata, a conformance
  `sessionContext(from:)` não tem o que encaminhar; a proteção não
  depende disso porque o builder re-deriva os mesmos conjuntos via
  `ObservationValuePolicy.classify(snapshot)`. Pedido exato: adicionar
  `metadata: ObservationMetadata?` ao `RoutingContext` e preenchê-lo a
  partir de `ObservationUpdate.metadata` no coordenador; meu lado já
  está pronto para consumi-lo.
- **Limite/pedido ao Le Brun:** `InvokedRouter.externalSnapshot`
  (`SessionAssembly.swift`, fora dos meus caminhos) ainda limpa só o
  `value` de campos seguros. A evidência ao provedor agora está
  protegida na fronteira do `DecisionBatchBuilder`, mas o snapshot que
  circula no app ainda carrega `placeholder`/`help` de campo seguro;
  omiti-los ali também é defesa em profundidade recomendada.

### Testes

Nova suíte `DecisionRedaction` (9 testes, `TurnRouter|Decision`):
a sonda da Sévigné verbatim (`AXSecureTextField` com
`TOP_SECRET_PLACEHOLDER`/`TOP_SECRET_VALUE`, focado → sai
`@e1 textField focused`, sem placeholder, valor nem help); campo
seguro só pelo metadata (`secureElementIDs` e, separadamente,
`hiddenValueElementIDs`); campo seguro só pela política do observador
(rótulo "Senha"); rótulo com `sk-…` em campo comum → `<redacted:api-key>`;
título com `sk-…` em campo seguro → redigido e placeholder omitido;
placeholder comum mantido e nome do app redigido no cabeçalho;
`utterance` redigido no `DecisionRequest` montado; evidências do
request sem placeholder/valor; rótulo com aspas/quebra de linha não
forja linha de elemento.

Validação: build `--target VersaillesRuntime -Xswiftc
-warnings-as-errors` limpo; `swift test --filter 'TurnRouter|Decision'`
81/81 nos bundles executados (incl. os 9 novos); `check-portable` ok.

## Rodada 3

Briefing `colbert-router-r3.md` (imac2, só CLT). Esta seção **supera** o
parágrafo “Limite/pedido ao Bontemps” acima: a porta passou a carregar o
metadata e a conformance o repassa.

- **L-R5-2 (achado da Sévigné) — repasse do `observationMetadata` pela
  porta.** `sessionContext(from:)` em `TurnRouterEngine.swift` agora passa
  `observationMetadata: context.observationMetadata` ao
  `RouterSessionContext`, e o comentário antigo (“a porta não carrega
  `ObservationMetadata`”) foi corrigido: o campo existe em
  `Loop/LoopPorts.swift:89` (Bontemps, rodada 5) e o coordenador o
  preenche nos três pontos (`SessionCoordinator.swift`, a partir do
  `ObservationUpdate.metadata` da mesma observação). A re-derivação local
  no `DecisionBatchBuilder` (`ObservationValuePolicy.classify`) continua
  como defesa em profundidade, nunca como substituta do repasse.
- **Teste pela porta, com mutação real.** Dois testes novos na suíte
  `DecisionRedaction` (`portForwardsSecureMetadata`,
  `portForwardsHiddenMetadata`) dirigem a conformance `TurnRouter`
  (`any TurnRouter`), nunca a API direta nem `serializeSnapshot`. O
  elemento é neutro de propósito: `AXTextField` comum, sem título nem
  rótulo, com `value`/`placeholder`/`help` marcados por códigos sem
  termos que os classificadores locais tratem como sensíveis (nada de
  “secret”/“password”/“senha” nos marcadores) — assim só o metadata o
  marca seguro (`secureElementIDs`) ou oculto (`hiddenValueElementIDs`),
  um teste para cada conjunto. Sem título/rótulo, o placeholder é o
  candidato que o builder serializaria para um campo não seguro; com o
  metadata repassado, o lote de decisão sai sem `value`, sem placeholder
  e sem `help` (asserções sobre as evidências gravadas pelo fake fiel).
  **Mutação:** remover a linha do repasse em `sessionContext(from:)` faz
  os dois testes falharem exatamente no marcador do placeholder
  (`DecisionRedactionTests.swift:309`); restaurada a linha, voltam a
  passar. Conferido em execução nesta rodada, não só por leitura.
- **Fração do enunciado (B6 do Dangeau, `ciclo.md` §2 passo 2) — só
  documentação, sem mudança de comportamento.** A fração não é medida e
  nenhum produtor preenche `utteranceFraction` hoje (fica opcional, para
  testes e bench). Atualizei os doc-comments de `RouteDecision.swift`
  (campos `addressedFraction`/`routeSpeculationFraction` da
  configuração, o `speculate` do protocolo, os casos de `Speculation` e o
  `PreparedRoute`) e de `TurnRouterEngine.swift` (cabeçalho de
  especulação e comentários inline dos portões): nada mais promete
  portões vivos de 50%/75%; os campos de fração só são consultados quando
  um chamador fornece a fração, o que produção não faz. No mesmo passe,
  o doc-comment do `PreparedRoute` foi alinhado ao RT3b já vigente no
  código (reaproveitamento só com igualdade exata do texto normalizado;
  a “completação do último token” não é segura para payloads que embutem
  texto parcial).
- **Data errada nas notas.** O título da seção R6 acima estava
  “20/12/2026”; corrigido para **19/12/2026**.
- **Achados do Saint-Simon (Tarefa 4).** Nenhuma mensagem separada com
  achados novos chegou a esta sessão; conferi a re-revisão 3 local
  (`~/versailles-briefs/revisao-f2-router.md`): RT3b/RT4b/RT1b/RT2b/RT6b
  já estavam aplicados na árvore sincronizada (rodada r2, código e
  testes), e o único resíduo era documental (o doc-comment do
  `PreparedRoute` citado acima), corrigido nesta rodada. Se o
  orquestrador encaminhar achados adicionais, eles entram como
  continuação desta mesma rodada.
- **Validação.** Build `--target VersaillesRuntimeTests` e
  `--target VersaillesProvidersTests` com `-Xswiftc -warnings-as-errors`
  limpos (nesta toolchain, `--target` e `--build-tests` se excluem; os
  alvos de teste foram construídos diretamente); `check-portable.sh`
  ok. Testes pelo bundle do Runtime com filtro
  `TurnRouter|Decision|FastPath|Routing`: **49/49** em 4 suítes (inclui
  corpus 262/262 e os 2 testes novos da L-R5-2; a suíte
  `DecisionRedaction` isolada ficou 11/11); Decision nos Providers:
  **31/31**. Suíte inteira do Runtime não rodada, conforme o briefing
  (teste de voz que trava no imac2).
- **Teto do timeout (ajuste curto, re-revisão 3):** `decisionTimeoutAbandonsStubbornProviderThatIgnoresCancellation` trocou `elapsed < .seconds(1)` por `elapsed < .milliseconds(250)` mantendo a asserção estrita de `decisionDuration`; 20/20 verdes (64–79 ms) e filtro `TurnRouter|Routing` verde (35/35 + 1) no Mac local.

## Timeout sem teto absoluto de tempo (CI) — 19/12/2026

O ajuste da re-revisão 3 acima não segurou no CI: com 150 ms
(`metrics.decisionDuration`) e 250 ms (`elapsed` total), os dois jobs
(Linux e macOS) falharam na linha 594 — os runners do GitHub são lentos e
variáveis demais para limites absolutos apertados. Reescrita da prova,
linha do PLANO (“trocar limites absolutos de tempo dos testes por razões
ou latches”).

### Escolha: margem relativa + ordem de eventos (sem porta nova em produção)

- **Saída preferível descartada com motivo:** o motor não tem relógio nem
  espera injetável para a corrida da decisão — `withDecisionTimeout` usa
  `ContinuousClock` e `Task.sleep(for: budget)` fixos no código, e
  `TurnRouterConfiguration` só expõe `decisionTimeout`. Criar essa porta
  em produção só para o teste exigia consulta ao orquestrador (briefing);
  não foi criada.
- **O que o teste prova agora**
  (`decisionTimeoutAbandonsStubbornProviderThatIgnoresCancellation`):
  1. **Razão:** `metrics.decisionDuration < stubbornDuration / 4` — a
     corrida ocupa menos de um quarto dos 2 s do provedor teimoso (10× o
     orçamento de 50 ms). `decisionDuration` mede só a corrida, sem o
     `plannerPromptDuration` do fallback, que era quem estourava o teto
     absoluto do `elapsed`.
  2. **Ordem de eventos:** `StubbornDecisionProvider` ganhou
     `hasFinished()`; o teste lê o flag no retorno imediato de `route()`
     e exige `false` — o roteador abandonou o provedor antes de ele
     terminar, qualquer que seja a velocidade do runner.
  3. **Flags:** `decisionTimedOut` e `usedPlannerFallback` mantidas.
- **Mutação conferida em execução** (só na cópia de trabalho): trocar
  `let budget = configuration.decisionTimeout` por `Duration.seconds(3600)`
  em `withDecisionTimeout` derruba o teste nas quatro asserções novas
  (provedor terminou, duração ~2 s, sem flag de timeout, sem flag de
  fallback) e também `decisionTimeoutFallsBackToPlanner`; restaurado,
  volta a passar. Um roteador que ignora o `decisionTimeout` e espera o
  provedor não passa despercebido.

### Varredura em `Tests/VersaillesRuntimeTests/Routing/`

- Suíte `TurnRouterDecision` (o caso do CI): acima.
- `decisionTimeoutFallsBackToPlanner`: provedor de 50 ms contra orçamento
  de 5 ms (razão 10×) → latência de 2 s (400×). O fake dorme de forma
  cancelável, então alargar não custa nada quando o timeout funciona (a
  corrida cancela em ~5 ms); sob mutação, o teste espera os 2 s e falha
  nas flags.
- `routeCancellationPropagatesToDecision`: latência 200 ms/orçamento 5 s
  com cancelamento aos ~20 ms → latência 10 s/orçamento 60 s. Um runner
  que dormisse além dos 200 ms deixaria o provedor terminar antes do
  cancelamento (flake); agora o cancelamento cai durante a chamada com
  margem de ~500× sobre a intenção, e no caminho feliz tudo é cancelado
  aos ~20 ms.
- Sem limite absoluto restante: `metrics.*Duration >= .zero` não é teto;
  o poll de 50 ms interno do provedor teimoso não é asserção;
  `TurnRouterCorpusTests`, `TurnRouterSpeculationTests` e
  `DecisionRedactionTests` não têm limite de tempo (conferido por busca).

### Validação desta rodada

- Cópia `~/work/versailles-colbert/`; build `--target
  VersaillesRuntimeTests --jobs 2 -Xswiftc -warnings-as-errors` com
  `--scratch-path ~/.versailles-build/colbert`: limpo;
  `scripts/check-portable.sh`: aprovado.
- Filtro `TurnRouter`: **20/20** sozinho (35 testes, 2 suítes, por rodada)
  e **10/10** rodadas em paralelo com `--filter StreamingPlanParser`
  (30 testes por rodada), logs em `~/versailles-data/colbert/`.
- Entrega arquivo por arquivo, sem `--delete`: só
  `Tests/VersaillesRuntimeTests/Routing/TurnRouterDecisionTests.swift`
  e esta seção. Nenhuma fonte de produção tocada.
