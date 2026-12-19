# Notas do Vauban — desempenho do `PrivacyRedactor`, clipboard público, SecurityAgent, point-hit e paste

**Âmbito:** `Sources/VersaillesCore/Safety/` (`PrivacyRedactor`, `SecretPatternMatcher`,
`SafetyTextAnalysis`, `AbsoluteBlockDetector`, `RiskClassifier`, novo `ClipboardClassifier`),
`Sources/VersaillesRuntime/Safety/` (`SurfaceClassifier`, `SafetyStepGate`), testes de Safety
Core/Runtime, estas notas. Resposta ao briefing `vauban-redactor-perf.md`, ao achado 2 da
Sévigné (API de clipboard), ao achado lateral do Le Brun (SecurityAgent), à re-revisão 3 da
Sévigné (`SafetyStepGate` descarta os fatos de hit-test) e ao item de paste (`AXPaste`/menu).

## Desempenho do `PrivacyRedactor` (antes/depois, debug, perfprobe do Le Vau, imac2)

Cópia do perfprobe em `~/versailles-data/vauban/perfprobe` apontando para esta cópia de trabalho.

| Medição (debug) | Antes | Depois |
|---|---|---|
| `PlannerPromptBuilder`, 100 elementos (mediana) | 51,4 ms | 8,4 ms |
| `PlannerPromptBuilder`, 500 elementos (mediana) | 234,4 ms | 31,1 ms |
| `PlannerPromptBuilder`, 2000 elementos (mediana) | 924,5 ms | 117,1 ms |
| `redactAccessibilitySnapshot` ×500 | 207,7 ms | 5,5 ms |
| `redactText` ×500 rótulos | 124,7 ms | 3,1 ms |
| `redactText("AXPress")` ×500 | 123,0 ms | 1,6 ms |
| `redactText("")` ×500 | — | 0,9 ms |

### O que mudou

1. **Regex compiladas uma vez.** Os 14 padrões do redator e as 5 variantes de `containsSecret`
   viraram `static let` em `SecretPatternMatcher` (`NSRegularExpression` é imutável e seguro
   para uso concorrente; sem estado global mutável, Swift 6 estrito, só Foundation/Linux).
   Os chamadores com padrão dinâmico (`RiskClassifier`, `SafetyTextAnalysis`) usam um cache
   limitado (256 entradas, limpa inteiro ao encher, com lock) em `containsMatch(pattern:)`/
   `replacingMatches(pattern:)` — padrão inválido continua sem casamento, como antes.
2. **Atalho barato antes das regex.** `RedactionPrefilter` (em `PrivacyRedactor.swift`) calcula
   em uma passada sobre os bytes UTF-8 as condições necessárias de cada categoria: presença de
   dígito (inclusive dígitos Unicode, contados numa segunda passada só quando há não-ASCII),
   `@`, `:`/`=`, `$`, maiúscula, e os literais que todo casamento precisa conter (`begin`,
   `eyj`, `bearer`/`token`, `basic`, `session`/`sid`/`cookie`, prefixos de chave `sk-`, `gh`,
   `glpat-`, …, palavras de `api_key=`/`secret`/`password`, `otp`/`2fa`/`código`, `://`).
   As categorias resolvidas são calculadas uma vez por valor de `configuration`
   (`EnabledCategoriesCache`, chaveado pela configuração inteira — mutar `configuration`
   recalcula). Sem segredos conhecidos, sem termos do usuário e sem nenhuma categoria
   possível, o texto volta intacto sem rodar regex alguma. Quando o pré-filtro diz
   “possível”, a regex original decide: **o resultado é idêntico** (176 vetores e toda a
   suíte de Safety/Planner passam sem alteração). Caracteres que dobram para ASCII por
   case-fold simples (ſ U+017F, K U+212A) mantêm as categorias de palavra elegíveis.
3. **Caminho do snapshot.** Em `redactAccessibilitySnapshot`, o detector de campo seguro só é
   consultado quando há `value` (sem valor, os dois ramos produzem o mesmo elemento; a
   classificação não muda mais nada). Em `SafetyTextAnalysis`: o mapa de confusáveis virou
   `static let`, `containsTerm` ganhou guarda de condição necessária (primeira palavra ausente
   ⇒ sem casamento) e cache dos termos normalizados, e `normalized()` ganhou um fast-path
   ASCII byte-a-byte equivalente (verificado contra a implementação geral num corpus).

### Meta de 25 ms e pedido ao Le Vau

A meta “`PlannerPromptBuilder` com 500 elementos < 25 ms em debug” **não foi atingida só com
o redator**: o total é 31,1 ms, dos quais ~5,5 ms são a passagem de redação do snapshot.
Os ~25 ms restantes são o trabalho do próprio builder (serialização por elemento,
`normalizedForMatching` próprio por elemento, `escapedBlockContent` por elemento para contar
bytes, contabilidade de orçamento). **Pedido ao Le Vau** (caminho dele, nenhuma mudança de
API): aplicar ao `normalizedForMatching` do builder o mesmo tipo de cache/fast-path e contar
bytes escapados sem alocar a string escapada; com isso o total cai para perto de 10 ms.
Não alterei a API pública do redator, então nada aqui bloqueia o builder.

### Teste de desempenho novo

`PrivacyRedactorPerformanceTests.redactingLargeSnapshotStaysFast`: snapshot realista de 500
elementos, mediana de 5 redações < 100 ms em debug (medido ~5,5 ms nesta máquina; a regressão
antiga era ~208 ms — folga ampla sem perder o sinal).

## API pública única de classificação de clipboard (achado 2 da Sévigné)

Novo `ClipboardClassifier.classify(_:) -> ClipboardClassification` em `VersaillesCore/Safety`
(sem texto bruto no resultado: `isEmpty`, `textLength`, `containsSecret`,
`containsPaymentCard` e o derivado `containsSensitiveData`). Reaproveita os matchers internos:

- **Segredo:** `SafetyTextAnalysis.containsSecretRespectingEvasion` — confere o texto cru e o
  normalizado (zero-width U+200B, confusáveis, formas de compatibilidade), então
  `sk<U+200B>-ant-…` é reconhecido.
- **Cartão:** `SecretPatternMatcher.paymentCardMatches` (grupos separados por espaço, `.` ou
  `-`, com Luhn). Como o padrão ancora com `(?<!\d)…(?!\d)`, um cartão colado após outro
  número (`123 4111 1111 1111 1111`, ou grudado `1234111…`) seria engolido pelos vizinhos;
  o classificador roda o mesmo matcher também em candidatos que começam em cada grupo de
  dígitos do trecho (e, em trechos curtos, em cada dígito), truncados a 40 caracteres (mais
  que os 37 de um casamento máximo), e também sobre o texto normalizado.

**Para o Le Brun** (`SessionGateEnrichment.assess`): trocar o detector local de dígitos por
`ClipboardClassifier.classify(text)` — `containsSecret` e `containsSensitiveData` (ou só
`containsPaymentCard`, se quiser manter a semântica atual de “sensível = cartão”),
`isEmpty`/`textLength` da classificação; os marcadores de sintaxe de shell continuam locais
(são do chamador, não do clipboard). Não editei `VersaillesMac/AppShell` (caminho dele).

Testes (`ClipboardClassifierTests`): `4111.1111.1111.1111`, espaço e hífen, `123 4111 …`,
grudado, `sk<U+200B>-ant-…`, segredo comum, valor comum (`123.45`) e texto vazio.

## SecurityAgent pelo bundle exato (achado do Le Brun, confirmado pela Sévigné)

`SurfaceClassifier`: removido o prefixo `com.apple.security` (o casamento por limite de ponto
nunca casava `com.apple.securityagent`); agora o dono é diálogo de segurança incondicional
quando o bundle é **exatamente** `com.apple.securityagent`, case-insensitive, sem olhar o
nome — nome vazio ou localizado (“Agente de Segurança”) não muda o resultado.

Teste (`securityAgentByExactBundleRegardlessOfName`): nome `""` e `"Agente de Segurança"` com
o bundle exato (inclusive caixa alta) → `true`; `com.apple.securityagent.helper` e
`com.apple.security` → `false`. **Mutação verificada:** remover a checagem exata faz o teste
falhar nas três expectativas positivas.

## `SafetyStepGate`: fatos de hit-test nunca mais descartados (re-revisão 3 da Sévigné)

`SafetyStepGateInput` ganhou `pointHitIsSecure`/`pointHitIsOwnVersaillesUI` (parâmetros no fim
do `init`, compatíveis com os chamadores) e `evaluate(step:context:)` os encaminha do
`StepGateContext` (preenchidos pelo coordenador do Bontemps via hit-test para `click(.point)`,
`scroll(.point)` e os dois extremos do `drag`). Combinação por OR:

- `pointHitIsSecure` → `isSecureTextField` do alvo — no `drag`, cobre origem **e destino** e
  alimenta a regra N4 do `AbsoluteBlockDetector` (destino seguro bloqueia);
- `pointHitIsOwnVersaillesUI` → `isOwnConfirmationUI` — drag/clique para a UI própria bloqueia
  como `selfApproval` (antes a sonda executou o drag 12 vezes).

Testes (`SafetyStepGateTests`): drag para destino seguro e drag para destino UI-própria via
`context`, com controles sem o fato (não bloqueia); `typeText` digitando num ponto seguro e
clique-ponto na UI própria via `input`. **Mutação verificada:** forçar os dois fatos a `false`
no adapter faz os dois testes de drag falharem.

## Paste por qualquer rota (`AXPaste`, menu Colar/Paste)

`SafetyTextAnalysis.isPasteInvocation` reconhece as três rotas: `press` Cmd+V, ação
`AXPaste`/`AXPasteAndMatchStyle`, e invocação de item de menu Paste/Colar (clique ou
`AXPress`). `AbsoluteBlockDetector` e `RiskClassifier` passaram a usá-la no lugar de checar
só o `press`: segredo no clipboard pastado por qualquer rota bloqueia
(`clipboardSecret`+`secretPayload`); dado sensível vira `high` via `classifyPaste`.

Teste (`clipboardSecretBlocksEveryPasteRoute`): as duas ações AX e os itens “Colar”/“Paste”
via clique e `AXPress` bloqueiam com `clipboardSecret`; clipboard limpo segue `medium` e
sensível segue `high` pela rota `AXPaste`.

## Validação

- `swift build --target VersaillesCore --target VersaillesRuntime -Xswiftc -warnings-as-errors`
  (scratch `~/.versailles-build/vauban`, `--jobs 2`): passa.
- Testes filtrados (`Safety|Privacy|Redactor|Gate|Clipboard|SurfaceClassifier|AbsoluteBlock|Risk|Planner`,
  bundles Core/Runtime recém-construídos): **99 + 2 + 59 testes passam**, incluindo os 176
  vetores, Planner, e todos os testes novos acima. A suíte inteira **não** foi rodada por
  instrução do orquestrador (travamento conhecido no teste de voz, já corrigido pelo Lully na
  pasta sincronizada; esta cópia de trabalho é anterior a essa correção).
- `scripts/check-portable.sh`: passa.
- Perfprobe (acima): `PlannerPromptBuilder` 500 elementos 234 ms → 31 ms em debug.

## Entrega e dependências

- Arquivos: `Core/Safety/{PrivacyRedactor,SecretPatternMatcher,SafetyTextAnalysis,AbsoluteBlockDetector,RiskClassifier,ClipboardClassifier}.swift`,
  `Runtime/Safety/{SurfaceClassifier,SafetyStepGate}.swift`, testes em
  `Tests/VersaillesCoreTests/Safety/` e `Tests/VersaillesRuntimeTests/Safety/`, estas notas.
  (O `LoopPorts.swift` atualizado do BontempsPar foi só sincronizado para esta cópia como
  pré-requisito dos campos `pointHit*`; já está na pasta sincronizada, não vai na entrega.)
- Pedidos pendentes: Le Vau (otimizar o restante do builder, acima); Le Brun (trocar o
  detector local pela `ClipboardClassifier`, mapeamento acima).
- Nenhuma dependência do Gabriel.

## Falso positivo de cartão no `ClipboardClassifier` (Luhn em sufixo de ID)

**Âmbito:** só `Sources/VersaillesCore/Safety/ClipboardClassifier.swift`, seus testes e esta
seção. Achado da La Bruyère (pendência baixa no `docs/PLANO.md`): o classificador marcava
como cartão sufixos de IDs arbitrários que passam no Luhn. Não abria brecha (pede
confirmação a mais), mas atrapalhava o uso com IDs de pedido, rastreio e timestamps.

### Reprodução (antes)

Com a tabela de casos abaixo escrita como teste **antes** da correção, o filtro `Clipboard`
falhou com **18 issues**: os 17 casos negativos estavam todos marcados como cartão, mais o
caso pontuado (`4111.1111.1111.1111`). Causas, em duas camadas:

1. o matcher compartilhado (`SecretPatternMatcher.paymentCardMatches`) ancora só com
   `(?<!\d)…(?!\d)` — **letra colada não bloqueia** (`PEDIDO4111…` casava);
2. o classificador ainda rodava o matcher em candidatos começando em cada grupo (e, em
   trechos curtos, em cada dígito) de uma sequência maior — o resgate deliberado de
   “cartão colado após outro número” é exatamente o sufixo de Luhn dos IDs longos.

### A regra nova (só no classificador)

Uma sequência de dígitos só é cartão para o `ClipboardClassifier` se for um **token
próprio** e um cartão plausível por inteiro; fatias de sequências maiores nunca casam:

- **Token próprio (fronteira):** julga-se a sequência maximamente separada por espaço ou
  hífen simples uma única vez, nunca um trecho dela. Letra, dígito ou `_` colado em
  qualquer ponta reprova; hífen ou ponto colado a letra/dígito do outro lado também
  (`pedido-4111-…`, `4111-…-BR` reprovam). Espaço é fronteira de frase, por isso o cartão
  no meio de texto em português continua casando.
- **Comprimento e bandeira (IIN):** 13–19 dígitos, com prefixo de bandeira plausível para
  o comprimento — Visa `4` (13/16/19), Amex `34`/`37` (15), Diners `36`/`38`/`300–305`
  (14), Mastercard `51–55` e `2221–2720` (16), Discover `6011`/`65`/`644–649` (16–19),
  JCB `35` (16–19), UnionPay `62` (16–19). É o IIN que derruba timestamps
  (`1700000000004` passa no Luhn, mas começa com `17`) e seriais `1/9…` mesmo quando o
  Luhn passa.
- **Separadores em padrão de cartão:** sem separador, ou grupos `4-4-…-4` (último grupo
  com 1–4), ou `4-6-5` (Amex) e `4-6-4` (Diners), sempre com **um único** separador repetido
  (espaço **ou** hífen, nunca misturados). O ponto saiu do classificador: decimais, versões,
  hosts e nomes de arquivo o usam o tempo todo, e cartão pontuado é raro; o redator (abaixo)
  continua escondendo essa forma.
- **Luhn mantido** sobre os dígitos da sequência inteira.

Decisões deliberadas e seus custos: sai o resgate `123 4111 …` e `1234111…` (tratados como
número maior do qual o cartão seria trecho — não dá para distinguir de um ID espaçado);
sai o cartão de 12 dígitos do matcher antigo; números fictícios com IIN fora das faixas
(de teste interno, p. ex.) não são mais “cartão” para o classificador. Tudo isso é aceitável
**aqui** porque o classificador só decide pedir confirmação sobre o clipboard; esconder dado
continua sendo papel do redator conservador, que não mudou.

### Tabela de casos (teste `ClipboardClassifierTests`)

Positivos: `4111 1111 1111 1111`, `4111-1111-1111-1111`, `4111111111111111`,
`cartao 4111 1111 1111 1111 fim`, `meu cartão é 5555 5555 5555 4444, vence 12/29`,
`(4111 1111 1111 1111)`, Amex `378282246310005` e `3782 822463 10005`/`3782-822463-10005`,
Diners `30569309025904` e `3056 930902 5904`, Visa 13 `4222222222222`, Discover
`6011111111111117`.

Negativos: sufixo de número >19 (`99994111111111111111`), de 19 dígitos (`1234111…`),
ID/rastreio longo (`1234567890123454111…`, também em frase), timestamps (`1700000000004`,
`202412191200004111…`), dentro de token alfanumérico (`PEDIDO4111…`, `4111…BR`,
`BR4111…X999`, `id_4111…`, `pedido-4111-…`), cauda de número espaçado maior
(`123 4111 1111 1111 1111`), pontuado (`4111.1111.1111.1111`), 16 dígitos Visa-shaped que
**não** passam no Luhn (`4111111111111112`), agrupamento não-cartão
(`41111 1111 1111 111`), separadores misturados e 12 dígitos Luhn-válidos (`400000000002`).

### Mutações verificadas

- Remover a fronteira de token: **5 issues** nos negativos colados
  (`PEDIDO…`, `…BR`, `BR…X999`, `id_…`, `pedido-…`).
- Remover o Luhn (aceitar qualquer checksum): **1 issue**, exatamente o caso `4111111111111112`.
- Ambas revertidas; o arquivo restaurado é byte a byte o entregue.

### Mesma detecção em outros lugares (não alterados — decisão do orquestrador)

| Onde | O que faz hoje | Conduta |
|---|---|---|
| `SecretPatternMatcher.swift:18,136-168` | Padrão 12–19 dígitos com espaço/ponto/hífen, âncora só contra dígito, Luhn | Fonte compartilhada; **conservadora, fica** |
| `PrivacyRedactor.swift:409` (`redactPaymentCards`) | Esconde o que o matcher acha, inclusive pontuado e 12 dígitos | **Fica**: na dúvida, esconde — inclusive o `4111.1111…` que o classificador agora ignora (testado) |
| `RiskClassifier.swift:143` | Usa o mesmo matcher sobre payload de ação digitada | Não é clipboard; alinhar com o orquestrador se quiserem a mesma regra estrita |
| `ObservationValuePolicy.swift` (Runtime) | **Sem** matcher de cartão/Luhn: sinais são frases/tokens de rótulo (`cartao`, “numero do cartao”) e valores não-editáveis passam pelo `PrivacyRedactor` | Nada a alinhar; registrar apenas |
| `Logging.swift:43` (`Redactor`), usado pelo diário (`ActionJournal.swift:62,270`) | Redacta chaves/JWT/credenciais, mas **não tem padrão de cartão** | Lacuna preexistente fora deste escopo; pedido ao orquestrador |
| `SessionGateEnrichment.swift:115` (Mac) | Consome o `ClipboardClassifier` — comportamento muda junto | Testes do Le Brun a atualizar (abaixo) |

**Efeito colateral conhecido (caminho do Le Brun, não editei):**
`Tests/VersaillesMacTests/AppShell/AppShellTests.swift:491-492` espera
`containsSensitiveData == true` (risco `.high`) para `4111.1111.1111.1111` (“card-dot”) e
`123 4111 1111 1111 1111` (“card-prefix-digits”) na colagem. Com a regra nova, os dois
deixam de ser cartão no classificador e as duas expectativas invertem (paste cai para o
risco que o campo focado produzir sem cartão). Precisa do aval do orquestrador para eu
tocar esse arquivo; fora isso, nenhum outro teste do repositório depende das formas removidas
(busca por `4111`/cartão nos testes conferida).

### Desempenho

O resgate antigo rodava a regex uma vez por posição candidata; a regra nova é varredura
linear única: monta `Array(text)`, julga cada sequência maximal uma vez e sempre avança
além dela, guardando no máximo 19 dígitos (sequências maiores são descartadas pelo
comprimento sem acumular). Filtro `Clipboard` roda em ~2–5 ms por invocação.

### Validação (cópia de trabalho, scratch `~/.versailles-build/vauban`)

- `swift build --target VersaillesCoreTests -Xswiftc -warnings-as-errors`: passa.
- Bundle `VersaillesCoreTests` inteiro pelo helper do `swift test` (o `swift test` comum
  tenta compilar `VersaillesMacTests`, o que o Command Line Tools não faz por falta do
  plugin SwiftUI): **106 testes passam** (7 de clipboard, incluídos os 17 negativos).
- Filtro `Clipboard` rodado **10 vezes**: 7 testes passam nas 10.
- `sh scripts/check-portable.sh`: passa.
- Sem dependências novas, sem git (entrega é do Mansart), sem arquivos fora dos três caminhos.

## Revisão do orquestrador: evasão volta a marcar, IIN sai

A seção acima registra a primeira versão da correção. O orquestrador devolveu o ajuste:
`pasteDetectsClipboardEvasionsThroughRealEnrichment`
(`Tests/VersaillesMacTests/AppShell/AppShellTests.swift:490`, **não alterado**) guarda casos
de **evasão de propósito** — um texto malicioso usaria exatamente esses disfarces. A regra
final do `ClipboardClassifier` passou a ser:

1. **Ponto volta** a valer como separador de agrupamento (espaço, ponto ou hífen, um único
   repetido na janela), ao lado de espaço e hífen.
2. **Janela dentro da sequência:** procura-se uma janela de 13–19 dígitos com agrupamento
   de cartão e Luhn que pode começar/terminar em fronteira de grupo dentro de uma sequência
   maior separada por espaços. `123 4111 1111 1111 1111` e `4111.1111.1111.1111` voltam a
   ser cartão — são os casos de evasão do `AppShellTests`, e a “cauda espaçada maior” virar
   positivo foi aceita explicitamente. As janelas nunca começam dentro de um grupo
   contíguo de dígitos.
3. **Sem filtro de IIN:** ele perderia cartões brasileiros Elo (5041, 5066, 5067, 509…) e
   Hipercard (606282, 3841). Sem IIN, timestamp de 13 dígitos Luhn-válido volta a pedir
   confirmação — aceito: na dúvida, pede confirmação.

O que fica negativo, e só isso além de Luhn/agrupamento/comprimento: dígitos colados a
letra ou underscore (identificadores alfanuméricos, inclusive hífen/ponto colado a letra) e
sequência **contínua** com mais de 19 dígitos (cauda de número maior nunca casa, porque a
janela não começa dentro do grupo contíguo).

Tabela atualizada nos testes: positivos ganham `4111.1111.1111.1111`,
`123 4111 1111 1111 1111`, `4111 1111 1111 1111 123`, Elo `5041756718458232`,
`5067111111111112` e agrupado `5041 7567 1845 8232`, Hipercard `6062823333333331` e
`3841444444444449`. Saem dos negativos a época de 13 dígitos (sem IIN, é positivo por
desenho), o pontuado e a cauda espaçada.

**Mutações refeitas sobre a implementação final:** remover as fronteiras (início e fim)
produz **5 issues** (`PEDIDO4111…`, `4111…BR`, `BR4111…X999`, `id_4111…`, `pedido-4111-…`);
remover o Luhn produz **2 issues** (`1234111111111111111`, sequência contínua de 19 cuja
cauda é válida mas o todo não passa, e o caso de propósito `4111111111111112`). Revertidas.

**`AppShellTests`:** tentei compilar `VersaillesMacTests` nesta máquina (só Command Line
Tools): a compilação falha em `VersaillesMac` antes de qualquer teste —
`external macro implementation type 'SwiftUIMacros.StateMacro' could not be found`
(`ProviderList.swift`, `ShellWindow.swift`, `DobraPill.swift`), isto é, falta o plugin de
macro do SwiftUI do Xcode; não é a mudança. Logicamente, os dois casos de evasão estão na
tabela de positivos do `ClipboardClassifierTests` e o `SessionGateEnrichment.assess`
repassa `containsSensitiveData` da classificação, então `card-dot` e `card-prefix-digits`
voltam a ser sensíveis como o teste espera, sem tocar nele. Falta rodar o bundle Mac numa
máquina com Xcode (imac/Mansart) para fechar.

Validação refeita na cópia: build `VersaillesCoreTests` warnings-as-errors OK, bundle Core
**106 testes OK**, filtro `Clipboard` **10× OK** (7 testes), `check-portable.sh` OK.
Custo segue linear: cada posição só tenta janelas limitadas a 19 dígitos a partir das
fronteiras de grupo.

## Terceira volta: volta à base antiga com só duas exclusões (revisão da La Bruyère)

**Âmbito:** os mesmos três caminhos (`ClipboardClassifier.swift`, seus testes e esta seção).
A La Bruyère aprovou a segunda versão com ressalvas: F1 (separadores mistos), F2
(agrupamento irregular e dígito a dígito) e F3 (invisível/tab/quebra de linha único dentro
do número) eram disfarces que a versão antiga pegava e a nova, não. Decisão do
orquestrador: não acertar o formato por agrupamento. A regra nova parte da detecção
antiga — juntar os dígitos ignorando separadores e invisíveis e procurar 13 a 19 dígitos
com Luhn — e acrescenta só as duas exclusões que motivaram a tarefa:

1. **Dígitos colados a letra ou underscore** (identificador alfanumérico), como na regra
   vigente (F4 fica como está, inclusive hífen/ponto colado a letra dos dois lados, e
   invisível entre o dígito e a letra não quebra a colagem);
2. **Sequência contínua sem separador com mais de 19 dígitos**: operacionalizada como
   sempre — a janela só começa e só termina em fronteira de grupo de dígitos, logo um
   grupo contínuo maior que 19 nunca contribui com a cauda, e um grupo contínuo de
   13 a 19 dígitos só conta por inteiro. É isso que mantém negativos os sufixos
   Luhn-válidos de sequências contínuas de 17 e 19 dígitos (`14111111111111111`,
   `1234111111111111111`, `41111111111111112`) e o `4111111111111112` de 16 dígitos que
   reprova no Luhn por inteiro (uma fatia interna de 13 passa, mas fatia interna nunca
   casa) — os falsos positivos do achado original continuam negativos.

Fora essas duas exclusões, tudo o que a antiga marcava volta a marcar:

- **F1:** separadores podem ser misturados livremente entre grupos (`-`, espaço, `.`,
  tab, quebra de linha, espaços Unicode, hífen de largura total);
- **F2:** qualquer agrupamento vale, inclusive irregular e dígito a dígito
  (`4 1 1 1 …`, `41111 1111 1111 111`, Amex 4-5-6, Diners 4-4-6);
- **F3:** invisível (U+200B–200F, U+202A–202E, U+2060–206F, U+FEFF, U+00AD), tab e
  quebra de linha **dentro** do número são tratados como separador na passada crua,
  nunca apagados — um único deles não funde mais dois grupos nem esconde o cartão. A
  passada sobre o texto normalizado continua existindo (espaço repetido, largura total,
  NBSP+espaço), mas já não é a única defesa contra invisível.

Sem filtro de IIN (Elo e Hipercard continuam positivos, agrupados ou não) e com custo
linear: de cada fronteira de grupo só se anda até 19 dígitos, com o Luhn mantido
incrementalmente em O(1) por fronteira (somas por paridade da posição na janela).

**F5 e F6 ficam como estão, registrados:** 12 dígitos Luhn-válidos continuam negativos
(piso de 13; cartões de 12 são raros/históricos), e as formas que nenhuma das duas
versões pegava continuam negativas — hífen/ponto dobrado, `4111 - 1111`, separadores
`/`, `,`, en-dash, `_` como separador, grupos entre parênteses, dígitos circulados
(residual preexistente, não é regressão; endurecimento futuro fora deste escopo).

### Prova: tabela de evasões da La Bruyère (antiga × nova, 114 casos)

Sonda `LabruyereProbe` da revisora, mesma lista nas duas versões; evidência bruta em
`~/versailles-data/labruyere/cases-old.txt` (antiga) e `~/versailles-data/vauban/luhn-r3/`
(nova). Antiga marcava 96/114; a nova marca 76/114. **Nenhum caso F1, F2 ou F3 regrediu.**
Os 21 casos em que a antiga marca e a nova não são exatamente as exclusões decididas,
um a um:

- **Exclusão 1 (F4, letra/underscore colado) — 12:** `x-prefix-contiguous`,
  `x-prefix-spaced`, `x-suffix-contiguous`, `x-suffix-spaced`, `hyphen-BR-suffix`,
  `pedido-hyphen-prefix`, `underscore-prefix-contig`, `underscore-suffix-contig`,
  `dot-letter-prefix`, `url-path-letter-glued`, `json-key-glued`,
  `supp-x-prefix-extra-group`;
- **Exclusão 2 (fatia de sequência contínua) — 7:** `over19-contiguous-suffix-card` (20),
  `long-id-31-suffix` (31), `date-time-contig-30` (30), `prefix1-contiguous-17` (17),
  `prefix3-contiguous-19` (19), `suffix1-contiguous-17` (17) e `standalone16-luhn-bad`
  (fatia interna de 13 de um número de 16 que reprova no Luhn inteiro);
- **F5 (12 dígitos, piso de 13) — 2:** `contiguous-12-luhn`, `grouped-12-luhn`.

Único ganho sobre a antiga: `card-then-extra-space-group`
(`4111 1111 1111 1111 123`, já era positivo na segunda versão — a janela de 16 termina
em fronteira de grupo antes do grupo vizinho). Os casos do `AppShellTests`
(`4111.1111.1111.1111` e `123 4111 1111 1111 1111`) continuam positivos na sonda; o bundle
Mac não foi rodado nesta máquina (só Command Line Tools, sem o plugin de macro do
SwiftUI — o mesmo bloqueio já registrado acima), mas `SessionGateEnrichment` repassa
`containsSensitiveData` da classificação, então as duas expectativas se sustentam.

### Mutações (na cópia, revertidas; arquivo restaurado idêntico)

- **Sem a exclusão 1** (fronteiras sempre aceitas): **5 issues**, exatamente os negativos
  colados (`PEDIDO4111…`, `4111…BR`, `BR4111…X999`, `id_4111…`, `pedido-4111-…`).
- **Sem a exclusão 2** (janela começando em qualquer dígito e terminando dentro do
  grupo): **6 issues** — `99994111111111111111` (20), o ID de 31 sozinho e em frase, o
  datetime de 30, `41111111111111112` (17) e, pela janela interna, `4111111111111111BR`.
  (`1234111111111111111`, de 19, continua bloqueado mesmo assim: começar no meio do
  grupo é começar colado a dígito, que a exclusão 1 já reprova.)
- **Sem Luhn:** **4 issues**, incluindo o caso de propósito `4111111111111112` de 16
  dígitos, mais `1234111111111111111`, `14111111111111111` e `41111111111111112` (todos
  reprovam no Luhn por inteiro e só passavam pela fatia).

### Desempenho (debug, `classify` inteiro, mediana)

| Entrada (1 MB) | Antiga | 2ª versão | Esta |
|---|---|---|---|
| grupos de 4 com espaço, sem match | 8.650 ms | 4.760 ms | 1.986 ms |
| um dígito por grupo | 14.857 ms | 17.825 ms | 4.357 ms |
| dígitos contíguos | 1.331 ms | 1.063 ms | 1.039 ms |
| grupos com ponto, sem match | 4.743 ms | 2.830 ms | 1.428 ms |
| near-miss Luhn agrupado | 8.766 ms | 4.872 ms | 1.987 ms |
| só letras | 1.557 ms | 1.557 ms | 1.775 ms |
| cartão só no fim | 0.818 ms | 2.654 ms | 0.993 ms |

Linearidade conferida dobrando o tamanho (125k → 1M): razão ≈2,0× por dobra nas duas
formas hostis (grupos de 4: 258 → 2.060 ms; por dígito: 558 → 4.464 ms). A constante
debug caiu abaixo da antiga e da segunda versão nas formas com dígitos espaçados
(pré-classificação caractere a caractere uma única vez por passada + Luhn incremental).

### Validação

- `swift build --target VersaillesCoreTests -Xswiftc -warnings-as-errors`
  (`--scratch-path ~/.versailles-build/vauban --jobs 2`): passa.
- Filtro `Clipboard` **10×**: 7/7 testes passam nas 10 (na cópia, com os alvos macOS
  desligados no `Package.swift` só da cópia — esta máquina tem só CLT; nenhum arquivo do
  projeto foi tocado por isso).
- Suíte `VersaillesCoreTests` inteira na cópia: **106 testes passam**.
- `sh scripts/check-portable.sh`: passa.
- Tabela antiga × nova acima (0 regressões fora das exclusões listadas), mutações acima,
  evidência em `~/versailles-data/vauban/luhn-r3/` (`cases-r3.txt`, `perf-r3.txt`,
  `scale-r3.txt`, `test-mut-excl1.txt`, `test-mut-excl2.txt`, `test-mut-luhn.txt`).
