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
