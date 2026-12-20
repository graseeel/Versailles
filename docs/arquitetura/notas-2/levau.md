# Notas do Le Vau — correções do planejador (F1–F13) e `StepProvenance`

**Data:** 20/12/2026 · **Âmbito:** `Sources/VersaillesRuntime/Planner/`, testes do Planner,
`Sources/VersaillesCore/Model/Actions.swift` (`StepProvenance`/`ActionStep.provenance`),
`docs/arquitetura/contratos.md` §3, `docs/arquitetura/planner.md`.

## Status por achado (revisão `revisao-f2-planner.md` do Dangeau)

| Achado | Status | Como |
|---|---|---|
| F1 (alta) valor cru ao provedor | **feito** | Builder aplica o `PrivacyRedactor` do Vauban ao snapshot, à transcrição e ao histórico antes de serializar. Campo seguro (detector local **ou** valor anulado pelo redator — união dos dois) sai só como `value="<secure>"`. Teste com as sondas do Dangeau (campo seguro, `sk-ant-…`, cartão, segredo na transcrição). |
| F2 proveniência/taint | **feito** | Decisão do orquestrador: `StepProvenance` no Core, carimbada em `ActionStep.provenance` para toda origem. O parser preenche referências explicitadas, `textFromScreen` (payload de `type`/`set-value` igual, após normalizar espaços, a texto do snapshot) e `snapshotGeneration`. Ver “Integração” abaixo. |
| F3 dados delimitados | **feito** | Blocos `<user>`, `<screen>`, `<history>` com escape de delimitadores internos; system diz que conteúdo de bloco é dado, nunca instrução. Teste: transcrição e rótulo AX com `</screen>`/`</user>` saem escapados e cada bloco abre/fecha uma vez. |
| F4 upstream após `done`/`ask`/abort | **feito** | O parser consome o gerador por uma tarefa de encaminhamento cancelável; ao sair por controle terminal, abort ou fim do consumo, cancela o upstream (`defer` + término explícito), não só no cancelamento do consumidor. Testes com provedor que nunca termina sozinho (`done`, `ask`, abort). |
| F5 parsing linear | **feito** | Buffer em bytes com cursor de varredura, contagem incremental e compactação preguiçosa. Teste de desempenho: linha de 20 mil caracteres em deltas de 1 caractere parseia em < 100 ms (medido ~15–50 ms na máquina). |
| F6 poda cega ao pedido | **feito** | Relevância ganha bônus lexical com a transcrição (rótulo/título/valor/ajuda, papel e “sem rótulo/ícone”); com orçamento folgado entram também os elementos de relevância baixa. Testes das sondas P11 (alvo sem rótulo com pedido “sem rótulo”; grupo inerte com orçamento 100 000). |
| F7 orçamento só dos elementos | **feito** | `promptTokenBudget` (4000) cobre sistema + transcrição (`transcriptTokenBudget`) + histórico (`historyTokenBudget`, também em bytes, não só entradas) + elementos; a seleção é conferida contra o prompt montado. A estimativa continua interna e não verificada contra tokenizer — redação ajustada no código e no `planner.md`. Teste que recalcula a estimativa por fora e confere o prompt inteiro em vários orçamentos, além do teste de uso do snapshot com estimativa independente. |
| F8 sem teto total de saída | **feito (barato)** | `maxOutputLines` (256) e `maxOutputBytes` (256 KiB) em `StreamingPlanParserConfiguration`. Testes dos dois tetos. |
| F9 caixa/`ask` | **feito** | `done`/`ask` insensíveis a caixa; pergunta aparada. `ask` continua exigindo espaço/tab antes das aspas (documentado). |
| F10 CR solitário e BOM | **feito** | CR isolado é quebra; BOM inicial descartado. Teste combinado, inclusive CR no fim sem LF. |
| F11 ruído e contador | **feito** | Linha de ruído (vazia, comentário, cerca) zera o contador de inválidas consecutivas; desenho e código alinhados. Teste espelhando a sonda P3 + fronteira exata do padrão (3 passam, a 4ª aborta emitindo o erro). |
| F12 ordem do histórico | **feito** | Filtra `nil` antes do `suffix`. Teste `[válida, nil, nil]` com limite 2. |
| F13 elemento desabilitado | **feito** | Referência explícita a elemento desabilitado vira `lineError` (“disabled element reference”). Validação continua contra o snapshot inteiro (inclusive elemento podado do prompt), agora documentado. Alvos implícitos (`.focused`) não são resolvidos pelo parser — ficam com coordenador/gate. |

## Decisão de formato (F2 + geração)

O `PlannedStep.action(ActionStep)` **não mudou** (decisão do orquestrador de 20/12/2026,
para não quebrar Loop/Routing/Mac). A proveniência mora no contrato:

- `StepProvenance` em `VersaillesCore/Model`: `referencedElementIDs` ordenados sem
  duplicatas (normalizado no `init`), `textFromScreen: Bool`, `snapshotGeneration: UInt64`
  (`0` = produtor sem geração).
- `ActionStep.provenance: StepProvenance?` com padrão `nil`; `Codable` sintetizado aceita
  JSON legado sem a chave (testado).
- `StreamingPlanParser.parse(_:snapshot:snapshotGeneration:)` recebe a geração da
  observação (padrão `0`, compatível com chamadas existentes); `PlannedStep.provenance` e
  `.snapshotGeneration` projetam o valor do passo.
- Registrado em `contratos.md` §3 e no `planner.md` §2/§5.

## Integração (o que falta nos outros — não editei essas áreas)

1. **Coordenador (Bontemps):** para cada passo do planejador, validar `(ElementID,
   snapshotGeneration)` de `step.provenance` contra a observação vigente **antes** do
   `StepGate`; derivar daí o `StepGateContext.plannerProvenance` do Vauban
   (`PlannerStepProvenance`: `Set(referencedElementIDs)` + `textFromScreen`). Passo sem
   proveniência (origens que não carimbam) segue o fluxo atual, sem validação de geração.
2. **Roteador local/decision (Colbert):** carimbar `provenance` nos `ActionStep` que
   derivam de snapshot (a decisão vale para toda origem). O contrato já aceita.
3. **Montagem (quem chama `parse`, p. ex. `SessionAssembly`):** passar a
   `snapshotGeneration` da observação ao parser; sem isso os passos saem com geração `0`
   e a validação de frescor não tem o que conferir. O observador do Le Nôtre já expõe a
   geração.

## Limites conhecidos

- `textFromScreen` é igualdade após normalizar espaços (caixa importa). Texto de tela que
  o usuário mandou copiar também marca `true` — intencional: o gate trata como
  desconfiança só naquela avaliação, com confirmação física como saída.
- O detector local de campo seguro do builder é heurístico (subrole/papel + rótulo de
  senha); a garantia de privacidade não depende dele, porque os valores serializados vêm
  sempre do snapshot redigido pelo `PrivacyRedactor`.
- Estimativa de tokens interna, não verificada contra tokenizer de provedor (F7).
- O budget inteiro é binário-busca sobre o prompt montado: correto, mas monta o prompt
  várias vezes por chamada (ordem de dezenas de montagens para snapshots grandes).

## Validação

- `swift build --target VersaillesRuntime -Xswiftc -warnings-as-errors` (scratch
  `~/.versailles-build/levau`): passa (só avisos de `ld` do CLT).
- Testes do Planner (`PlannerPromptBuilder` + `StreamingPlanParser`): **47/47 passam**,
  incluindo desempenho < 100 ms.
- Consumidores com o novo contrato: suítes `SessionCoordinator`/`TurnRouter*` **33/33**.
- Core: testes novos de `StepProvenance`/JSON legado **4/4** no filtro focado.
- `scripts/check-portable.sh`: passa.
- Ressalva de ambiente (já registrada pelo Dangeau): `swift test` completo não compila
  `VersaillesMac` neste toolchain CLT; rodei os alvos portáteis compilando seus alvos de
  teste e executando o bundle do Runtime/Core.

## Pedidos de contrato

Nenhum pendente. A única mudança de contrato foi a decidida pelo orquestrador e já
entregue no Core (`StepProvenance`), com registro em `contratos.md`.

## Dependência do Gabriel

Nenhuma.

---

# Residuais R1 e R2 da re-revisão do La Bruyère (19/12/2026)

**Data:** 20/12/2026 · **Âmbito:** `Sources/VersaillesRuntime/Planner/PlannerPromptBuilder.swift`, testes do `PlannerPromptBuilder`, `docs/arquitetura/planner.md` §2. Resposta às ressalvas R1/R2 da re-revisão (`revisao-f2-planner.md`, La Bruyère); R3/R4 eram INFO e não pediam mudança.

## R1 — delimitadores (decisão do orquestrador: regra simples e robusta)

`escapedBlockContent` não enumera mais grafias de delimitador. Dentro dos blocos `<user>`/`<screen>`/`<history>`, **todo** `<` e `>` vira marcador neutro `⟦`/`⟧`, então nenhuma variante fecha o bloco:

- espaços (`</screen >`, `< /screen>`), auto-fechamento (`</screen/>`), barra escapada (`<\/user>`) e caixa alta/baixa morrem na substituição do colchete;
- NFKC por caractere antes de testar: se a forma compatível do caractere contém colchete angular, emite-se a forma dobrada já substituída (fullwidth `＜/screen＞` → `⟦/screen⟧`); os demais caracteres passam intactos — dobrar a string inteira converteria `…` em `...` e ligaduras, sem ganho de segurança;
- entidades HTML do colchete (`&lt;`, `&#60;`, `&#x3c;`, `&gt;`, `&#62;`, `&#x3e;`, com ou sem `;`, qualquer caixa) dobram para o mesmo marcador;
- colchetes angulares não-ASCII residuais (`‹›`, `〈〉`, `《》`, `〈〉`) também viram `⟦`/`⟧`.

Efeito visível: máscaras de redação e o marcador de campo seguro aparecem dentro dos blocos como `⟦redacted:api-key⟧` e `value="⟦secure⟧"` (a instrução de sistema foi alinhada). Fora dos blocos, nada muda. `planner.md` §2 atualizado.

## R2 — canais fora do `value`

Tudo pelo `PrivacyRedactor` do builder, no ponto de serialização:

| Canal | Antes | Agora |
|---|---|---|
| nome do app (`app "…"`) | cru (`redactAccessibilitySnapshot` preserva `app`) | `privacyRedactor.redactText(snapshot.app.name)` |
| ações AX (`actions=[…]`) | cruas | cada nome redigido |
| `rawRole` (papel `.other`) | cru | redigido antes de truncar/citar |
| rótulo/título exibido | cru no builder (só o snapshot redigia) | redigido no `elementLine` |
| `placeholder` de campo seguro | podia virar o rótulo exibido | **omitido**; campo seguro só exibe `label`/`title` |

Para o placeholder, a classificação de campo seguro foi separada da máscara de valor: `secureClassifiedIDs` não exige valor (campo seguro sem valor continua com placeholder omitido), enquanto `secureElementIDs` (máscara `⟦secure⟧`) segue exigindo valor, para não emitir token de valor espúrio. A omissão usa a união dos detectores (heurística local ou máscara do redator), como antes.

Limite conhecido, inalterado: segredo arbitrário (sem padrão reconhecido) em campo **não** classificado como seguro, ou dentro do rótulo de um campo seguro, continua passando — a redação é por padrão de formato. É a decisão registrada na re-revisão; o placeholder de campo seguro, que era o canal arbitrário ao alcance, agora é omitido.

## Testes (as 4 sondas do La Bruyère viraram teste permanente)

- **L2** `delimiterVariantsInElementLabelsCannotCloseTheScreenBlock`: `</screen >`, `</ screen>`, `< /screen>`, `</screen/>`, `&lt;/screen&gt;`, fullwidth, zero-width interna e caixa alta em rótulo — nenhuma sobrevive verbatim; exatamente um abre/fecha `<screen>`.
- **L2b** `delimiterVariantsInTranscriptCannotCloseTheUserBlock`: idem na transcrição (`</user >`, `</user/>`, `<\/user>`, entidade, fullwidth, caixa alta).
- **L3b** `secretsOutsideTheValueChannelAreRedactedOrOmitted`: placeholder arbitrário de campo seguro sem rótulo (omitido), segredo-padrão no rótulo de campo seguro, ação AX e `rawRole` com `sk-ant-api03-…` — nada vazia; valores seguem mascarados.
- **L3c** `appNamePassesThroughThePrivacyRedactor`: nome de app com `sk-ant-api03-…` sai como `⟦redacted:api-key⟧`.
- Expectativas antigas ajustadas ao marcador neutro (`⟦secure⟧`, `⟦redacted:…⟧`, `⟦/screen⟧`) nos testes de campo seguro e de delimitadores.

## Validação

- `swift build --target VersaillesRuntime -Xswiftc -warnings-as-errors` (scratch `~/.versailles-build/levau`, `--jobs 2`): passa.
- Testes do Planner (`PlannerPromptBuilder` + `StreamingPlanParser`): **51/51** (47 anteriores + 4 sondas). Numa rodada sob carga paralela o teste de desempenho do parser estourou o teto de 100 ms uma vez (268 ms); isolado passa 3/3 a ~34 ms — arquivo não tocado nesta entrega.
- `scripts/check-portable.sh`: passa.

## Pedidos de contrato

Nenhum. Nenhuma dependência do Gabriel.

---

# Desempenho do `PlannerPromptBuilder`: contabilidade incremental (2026)

**Âmbito:** `Sources/VersaillesRuntime/Planner/PlannerPromptBuilder.swift`, teste de desempenho em `PlannerPromptBuilderTests`, `docs/arquitetura/planner.md` §2. Resposta à medição do Colbert (fallback ao planejador: montar o prompt levava ~101 ms no contexto dele) e ao desenho de `ciclo.md` (primeira ação do planejador o mais cedo possível).

## O que mudou

- Cada elemento é serializado **uma vez só**, guardando a linha, o tamanho em bytes, a estimativa de tokens e o tamanho já escapado (`⟦/⟧`). A seleção gulosa por relevância (mesma pontuação, mesmo desempate pela ordem original, mesmos bônus lexical e de elemento sem rótulo) opera só sobre esses números pré-computados.
- Os termos lexicais da transcrição e o sinal de “botão sem rótulo” são calculados **uma vez** para o snapshot inteiro (antes: por elemento, por montagem).
- O tamanho final do prompt é contabilizado por peças (`assembledByteCount`): o escape é aditivo entre pedaços separados por quebra de linha, então a soma dos tamanhos escapados é o tamanho do prompt montado. As buscas de orçamento (histórico, transcrição, elementos) mantêm o mesmo algoritmo de sondagem e o mesmo predicado da implementação anterior — só que agora o predicado é aritmética inteira, sem re-renderizar nada; o texto final é montado **uma vez**. Em debug, um `assert` confere que a contabilidade reproduz exatamente o `utf8.count` do prompt montado.
- A redação de strings repetidas (nomes de ações AX, `rawRole`) é cacheada dentro da montagem; o resultado é o mesmo `PrivacyRedactor` de antes. O rótulo exibido, que já vem do snapshot redigido, não passa por uma segunda redação quando não há termos sensíveis adicionais configurados (as máscaras `<redacted:...>` não casam com nenhum padrão numa segunda passagem); com termos adicionais configurados, a segunda passagem antiga é mantida.
- `escapedBlockContent` ganhou caminho rápido para ASCII (estável sob NFKC; só os colchetes já tratados importam) — não-ASCII segue com a verificação NFKC por caractere.
- `secureElementIDs` virou interseção de conjuntos (antes: varredura linear por elemento classificado).

Segurança **não mudou**: `PrivacyRedactor` aplicado ao snapshot, à transcrição, ao histórico, ao nome do app, às ações e ao `rawRole`; `⟦/⟧` em todo bloco de dados; `value="⟦secure⟧"` em campo seguro. As sondas L2, L2b, L3b e L3c passam inalteradas.

## Medição antes/depois

Snapshots realistas gerados (100/500/2000 elementos: papéis variados, título/rótulo, campos de texto com valor e placeholder, ajuda em 10%, um focado, transcrição em português com termos presentes na tela e histórico de 8 entradas; configuração padrão do builder). Mediana de 20–30 execuções (500) após aquecimento, nesta máquina (M1, imac2):

| Elementos | Antes (debug) | Antes (release) | Depois (debug) | Depois (release) |
|---|---|---|---|---|
| 100 | 781 ms | 727 ms | 52 ms | 43 ms |
| 500 | 3799 ms | 3525 ms | 241 ms | 194 ms |
| 2000 | 15146 ms | 14038 ms | 976 ms | 759 ms |

O “antes” aqui é bem maior que os ~101 ms do Colbert porque o fixture e a máquina são outros — e porque o custo dominante, medido, é a compilação de regex do `PrivacyRedactor`: cada `redactText` compila 11 `NSRegularExpression` (≈235 µs por chamada; 500 chamadas = 118–122 ms), e a implementação anterior chamava isso por elemento **a cada montagem** (rótulo + ações, ~14 montagens por prompt). Depois da mudança, restam ~21 ms de trabalho do builder para 500 elementos; o restante (~172 ms dos 194 ms em release) é a única passagem de redação do snapshot.

## Metas e limite conhecido

As metas do briefing (< 5 ms em release e < 25 ms em debug para 500 elementos) **não foram atingidas**, por um motivo fora dos caminhos do Le Vau: a passagem única de `redactAccessibilitySnapshot` custa ~172 ms para 500 elementos nesta máquina, porque o `PrivacyRedactor`/`SecretPatternMatcher` (Core/Safety, caminho do Vauban) recompila os padrões a cada chamada. Corrigir isso (cachear os `NSRegularExpression` compilados por padrão) é mudança de uma assinatura no redator, mas está fora da minha escrita, e mexer na segurança seria exatamente o que o briefing proibiu. Fica o pedido de contrato ao Vauban abaixo; com o cache, a passagem única cai para custo de *matching* sobre strings curtas e o total se aproxima do trabalho próprio do builder (~21 ms), ainda não dos 5 ms — para isso seria preciso também rever o custo do *matching* lexical por elemento.

O teste de desempenho entregue usa folga generosa coerente com essa realidade: mediana de 5 montagens de 500 elementos < 1500 ms em debug (a regressão para re-renderização medida aqui era > 3500 ms).

## Equivalência da saída

- Os 51 testes do Planner anteriores passam **sem alteração** (incluindo L2/L2b/L3b/L3c) e há 1 teste novo de desempenho (52 no total).
- Verificação adicional fora da suíte: despejo do prompt (sistema + usuário) de 27 cenários — orçamentos apertados de 0 a 100 000, orçamentos de snapshot de 0 a 1200, rótulos com delimitadores/entidades/fullwidth, segredos nos canais do R2, snapshot vazio, imagem anexada, redator customizado com termos adicionais e snapshots de 500/2000 elementos — comparado byte a byte entre a implementação antiga e a nova: **idêntico**.

## Validação

- `swift build --target VersaillesRuntime -Xswiftc -warnings-as-errors` (scratch `~/.versailles-build/levau`, `--jobs 2`): passa.
- Testes do Planner (`PlannerPromptBuilder` + `StreamingPlanParser`): **52/52** (51 anteriores sem alteração + teste de desempenho novo). Rodados com `swift build --target VersaillesRuntimeTests` + `swift test --skip-build` (toolchain CLT não compila `VersaillesMac`; bundles de outros alvos não construídos são ignorados nesta máquina, como já registrado nas notas anteriores).
- `scripts/check-portable.sh`: passa.

## Pedidos de contrato

Ao Vauban (Core/Safety, fora dos meus caminhos): cachear os `NSRegularExpression` compilados no `SecretPatternMatcher` (hoje `containsMatch`/`replacingMatches`/`paymentCardMatches` compilam por chamada). É o gargalo restante do prompt do planejador — e, imagino, de todo chamador de `redactText` em volume. Nenhuma mudança de comportamento: mesmo padrão, compilado uma vez.

Nenhuma dependência do Gabriel.

---

# Teste de linearidade do parser sem prazo absoluto (flaky < 100 ms)

**Âmbito:** só testes do Planner — `StreamingPlanParserTests`, `PlannerPromptBuilderTests`, `PlannerTestFixtures`. Nenhuma mudança em `Sources/`.

## O problema

`longLineInSingleCharacterDeltasParsesInLinearTime` exigia `elapsed < 100 ms` para uma linha de 20 mil caracteres em deltas de 1 caractere. Isolado passava em ~37–48 ms, mas a suíte inteira roda em paralelo e sob carga estourou o teto uma vez (268 ms já registrado nestas notas). No CI (macOS e Linux, máquinas compartilhadas) isso é vermelho por acaso. A linha de desempenho da tabela F5 acima (“< 100 ms”) está substituída por esta seção.

## A correção: razão entre dois tamanhos, não prazo absoluto

- **Parser:** payloads de 10 mil e 40 mil caracteres (4×), ambos em deltas de 1 caractere, com limites de linha/saída ampliados na configuração do teste. Warm-up sem cronômetro nos dois tamanhos; depois 3 medições intercaladas por tamanho e vale o **mínimo** de cada um (mínimo descarta pico de escalonamento; intercalar faz os dois tamanhos verem a mesma carga). Crescimento linear prevê ~4×; quadrático, ~16×. O teste exige **< 8×** (ponto entre as duas assinaturas) e confere que cada rodada produz exatamente 1 ação. Sob carga da máquina inteira, os dois lados inflam juntos e a razão se mantém — é isso que o prazo absoluto não tinha.
- **Prompt builder (mesmo problema, outro teste):** `promptAssemblyForLargeSnapshotStaysFast` exigia mediana < 1500 ms para 500 elementos. Virou razão: mediana de 5 montagens intercaladas para 125 e 500 elementos, exigindo **< 10×** (linear prevê ~4×; a regressão antiga de re-renderizar o prompt a cada sonda de orçamento crescia muito mais rápido e levava ~3,5 s). A conferência de correção (`@e43` presente) continua no prompt de 500.
- **Guardas de sincronização (não são asserções de desempenho):** os prazos de espera do `PlannerCancellationProbe` (100 × 5 ms) e o tempo-limite padrão de `withPlannerTestTimeout` (500 ms) viraram 10 s e 5 s. São travas contra deadlock: folga só atrasa a detecção de uma trava real, que continua falhando — e deixa de acusar um parser vivo só porque o escalonador atrasou sob carga paralela.

## Confirmação por mutação

Na cópia de trabalho, tornei o parse quadrático de propósito (revarrer o buffer inteiro a cada delta dentro de `append`, mantendo os resultados corretos) e o teste caiu exatamente na razão: **15,96×** (5,09 s para 10 mil × 81,24 s para 40 mil, em debug `-Onone`), ou seja, a assinatura de 16×. Mutante revertido; `StreamingPlanParser.swift` entregue é idêntico ao original — a mudança é só nos testes.

## Validação

- Build: `swift build --target VersaillesRuntimeTests --jobs 2 -Xswiftc -warnings-as-errors` (scratch `~/.versailles-build/levau`): passa. O comando do briefing combinava `--build-tests` com `--target` (o SwiftPM recusa a combinação) e o build completo quebra em `VersaillesMac` neste toolchain CLT (macro `SwiftUIMacros` não encontrada, ressalva já registrada nestas notas). Para rodar `swift test` na cópia de trabalho, removi os alvos macOS do `Package.swift` **localmente** — esse arquivo não faz parte da entrega (entregue só os 3 arquivos de teste do Planner e esta nota).
- Filtro `Planner|StreamingPlanParser`: **10/10 execuções verdes**, 66 testes por rodada (~2,1–2,3 s cada).
- Outros limites absolutos existem fora do meu âmbito (Execution, Routing, Loop, Observation — ex.: `elapsed < 300 ms`, `< 600 ms`); não toquei neles, ficam registrados para os respectivos donos.

---

# Testes do `ActionExecutor` que falhavam só no Linux: corrida de tempo, latch determinístico (2026-12-19)

**Âmbito:** um arquivo de teste, `Tests/VersaillesRuntimeTests/Execution/ActionExecutorTests.swift` (posse temporária, dono normal Bontemps). Nenhuma mudança em `Sources/` — em especial, `ActionExecutor.swift` entregue é idêntico ao original (conferido com `diff`).

## Diagnóstico

Os dois testes cancelavam a tarefa depois de um `sleep` absoluto (`40 ms` no arrasto, `30 ms` no `setValue`), supondo que nesse intervalo a tarefa já tinha chegado ao ponto de interesse. No macOS chegava; no Linux (`swift:6.4`, outro agendador, runner compartilhado), nem sempre: o cancelamento caía **antes** de o arrasto começar (`checkCancellation` no primeiro primitivo, sem `mouseDown` nem `mouseUp` de limpeza) ou **antes** de `setValue` ser chamado (nada aplicado, sem undo a preservar). O executor está correto nas duas ordens — o defeito era só dos testes, como suspeitava o briefing. É o mesmo padrão já registrado acima para o parser: prazo absoluto vira loteria de escalonamento.

## A correção: latches, não relógio

Reuso o `LoopLatch` que já mora no alvo de testes (`LoopTestFakes.swift`, padrão do Loop/R5) com dois fakes **locais ao arquivo de teste** (não toquei em `VersaillesTestSupport` nem nos fakes roteirizados):

- `MidDragParkingInputDriver`: estaciona ignorando cancelamento na chamada do move-to do arrasto (índice 2, depois do `mouseDown`) até o teste abrir o latch. O teste espera `waitUntilEntered()`, **cancela**, e só então abre — o cancelamento cai no meio do arrasto por construção, qualquer que seja o escalonador.
- `ParkingSetValueReader`: `setValue` estaciona ignorando cancelamento (como a chamada IPC não-cooperativa de antes) até o teste abrir o latch; o teste cancela com a chamada **em voo** e depois abre, e o valor é aplicado mesmo assim — exatamente a semântica original, sem depender de 30 ms < 120 ms no relógio.

As asserções são as mesmas, mais a sequência exata de primitivos no arrasto (`move, mouseDown, move, mouseUp`). Os nomes dos testes não mudaram. O `waitUntilEntered` (5 s) é só trava contra deadlock de regressão real, como no padrão do Loop.

## Confirmação por mutação (na cópia de trabalho, revertidas)

- Remover o `mouseUp` de limpeza do `performDrag` derruba `dragReleasesMouseButtonOnMidDragCancellationWithCancellationAwareDriver` exatamente nas asserções do último primitivo/sequência (2 issues) — e em mais nada.
- Remover o `markEffectApplied()` do caso `setValue` derruba `setValueCancelledAfterApplyingPreservesUndoAndMarksInterruptedAfterApply` em 6 asserções: `effectApplied`, `interruptedAfterApply`, `isUndoable`, o marcador no resumo e a ação de undo (o valor aplicado e o `previousValue` continuam passando, como deve ser: o que quebrou foi preservar o undo, não aplicar).

## Validação

- Build: `swift build --scratch-path ~/.versailles-build/levau --jobs 2 -Xswiftc -warnings-as-errors --target VersaillesRuntimeTests`: passa (só avisos de `ld` do CLT).
- Filtro `ActionExecutor`: **20/20 execuções verdes**, 23 testes por rodada.
- `scripts/check-portable.sh`: passa.
- Ressalva de ambiente (já conhecida nestas notas): nesta máquina o toolchain CLT não produz o bundle `VersaillesMacTests`, então o `swift test` acusa esse alvo à parte; a suíte `ActionExecutor` roda e passa inteira. **A prova final é o CI Linux** (`swift:6.4`, ramo `fase-2`) — não temos Linux local.

Nenhum pedido de contrato. Nenhuma dependência do Gabriel.

---

# HTTP instável no CI macOS: cancelamento determinístico do stream (2026-12-19)

**Âmbito:** só `Tests/VersaillesProvidersTests/Contracts/HTTPTransportTests.swift`. Nenhuma mudança em `Sources/` — `HTTP.swift` entregue é idêntico ao original (conferido com `diff` após a mutação).

## O problema

`urlSessionTransportStreamCancellationReachesLoopbackConnection` cancelava o consumidor depois de 50 ms fixos e consultava o servidor por até 500 ms. No runner do macOS (Xcode 27.3/Swift 6.4.4), o cancelamento podia chegar antes de a conexão começar a receber dados; sem escrita em curso, o servidor nunca observava a falha de escrita (`observedClose`).

## A correção: sinal, não relógio

- O consumidor sinaliza (`FirstChunkSignal`, actor local ao arquivo) ao receber o **primeiro chunk**. Receber um chunk prova que a conexão de loopback está estabelecida e que o servidor está dentro do laço de escrita infinita — só então o teste cancela.
- As duas consultas (primeiro chunk; `observedWriteFailures > 0`) usam `httpTransportWaitUntil` com prazo de **5 s** por `ContinuousClock`, sondando a cada 5 ms e parando assim que a condição vale. O prazo é rede de segurança contra travamento real, não espera esperada: no caminho feliz o teste passa em ~60 ms.
- Auditoria no mesmo arquivo: nenhum outro `sleep` fixo. Os `250 ms` restantes são valores de `timeout` de `HTTPRequest` em testes de `Codable`, não esperas.

## Mutação (na cópia de trabalho, revertida)

Remover o `task.cancel()` do `onTermination` em `URLSessionTransport.stream` derruba o teste exatamente em `observedClose` (1 issue, ~5,0 s) — o primeiro chunk continua chegando, então `receivedFirstChunk` passa; só a propagação ao servidor quebra. Mutante revertido; transporte entregue idêntico.

## Validação

- Build: `swift build --scratch-path ~/.versailles-build/levau --jobs 2 -Xswiftc -warnings-as-errors --target VersaillesProvidersTests`: passa (só avisos de `ld` do CLT).
- Filtro `HTTPTransport`: **20/20 execuções verdes**, 10 testes por rodada.
- `scripts/check-portable.sh`: passa.
- Ressalva de ambiente (já conhecida nestas notas): nesta máquina o toolchain CLT não produz o bundle `VersaillesMacTests`, então o `swift test` acusa esse alvo à parte; a suíte `HTTPTransport` roda e passa inteira via `--skip-build`. A prova final é o CI macOS.

Nenhum pedido de contrato. Nenhuma dependência do Gabriel.

---

# Desempenho do `PlannerPromptBuilder`: escape e normalização (2026-12-20)

**Âmbito:** `Sources/VersaillesRuntime/Planner/PlannerPromptBuilder.swift`, `Tests/VersaillesRuntimeTests/Planner/PlannerPromptBuilderTests.swift` (só o limite do teste de crescimento), esta seção. Responde à pendência de `docs/PLANO.md` ("ainda gasta cerca de 25 ms com 500 elementos em debug; a meta era 25 ms **no total**") e à meta de `docs/arquitetura/ciclo.md` §Metas. A otimização anterior (contabilidade incremental, sem re-renderizar o prompt por sonda) já estava na árvore; o gargalo restante era outro.

## Medição antes (nesta máquina, mediana de 21 execuções após aquecimento)

Snapshot sintético realista (mesmo formato do teste de desempenho: papéis variados, título/rótulo, campos de texto com valor e placeholder, ajuda em 10%, um focado, transcrição em português com termos presentes na tela, histórico de 8 entradas, configuração padrão):

| Elementos | Antes (debug) | Antes (release) |
|---|---|---|
| 100 | 7,90 ms | 5,31 ms |
| 500 | 31,16 ms | 18,93 ms |
| 2.000 | 118,51 ms | 70,81 ms |

Cronometrando as etapas dentro de `userPrompt` (debug, 500 elementos, medianas): escape/serialização ≈ 16,0 ms (do qual o `escapedBlockContent` por linha ≈ 13 ms), relevância+ordenação ≈ 5,4 ms, classificação de campo seguro ≈ 2,6 ms, `PrivacyRedactor` (transcrição+snapshot) ≈ 4,6 ms, buscas de orçamento ≈ 1,4 ms, montagem final ≈ 1,0 ms. Ou seja: o redator do Vauban não era mais o gargalo — ele já compila os regex uma vez e tem pré-filtro por categoria (medido à parte: 4,55 ms em debug e 0,87 ms em release para redactar o snapshot de 500; não toquei nesse caminho).

Causas encontradas no builder, por ordem de custo:

1. **`escapedBlockContent` fazia 8 `replacingOccurrences` case-insensitive por linha serializada** (500 linhas = 4.000 varreduras com alocação), mesmo quando a linha não tinha `&` — e todo padrão de entidade começa com `&`. Depois ainda construía a string escapada só para medir `utf8.count`.
2. **`normalizedForMatching` (folding ICU + `components` + `joined` + `lowercased`) rodava ~3× por elemento**: duas vezes em `isSecureElement` (evidência de papel e de rótulo) e uma na relevância, com alocações de `String` intermediárias.
3. **`firstUsefulText` alocava uma cópia aparada (`trimmingCharacters`) só para testar vazios.**
4. **Cada sonda de orçamento montava o `Set` de índices selecionados** (~13 sondas × 500 inserções).
5. `truncatedToEstimatedTokens` recomputava `result.utf8.count` a cada caractere (custo quadrático em linhas longas de histórico/transcrição) e alocava `String(character)` por caractere.
6. `shortened` contava grafemas (`text.count`) mesmo quando o comprimento em bytes já provava que não havia corte.

## O que mudou (só `PlannerPromptBuilder.swift`; formato do prompt intocado)

- **Escape**: sem `&` no conteúdo, os 8 `replacingOccurrences` são pulados (são no-ops: todos exigem `&`). Os marcadores de colchete viraram um `switch` escalar pelos mesmos 12 codepoints dos conjuntos antigos. O resultado NFKC por caractere não-ASCII é memoizado por construção do prompt (a transformação é função pura do caractere). Para as linhas serializadas, que só são **medidas**, nova contagem `escapedByteCountInBlock` soma as contagens escapadas por caractere sem construir a string (com `&`, cai para o caminho antigo completo).
- **Normalização para matching**: caminho rápido ASCII manual (minúsculas A–Z + colapso de espaços tab/LF/VT/FF/CR/espaço — para entrada só-ASCII é exatamente o pipeline ICU atual, sem a viagem ao ICU). Normalização por **campo** com memoização por construção: campo normalizado uma vez (`normalizedFieldsJoined`) e reusado entre classificação de campo seguro (que usa os campos do snapshot original) e relevância (snapshot redatado, campos em geral idênticos). Normalizar campo a campo e juntar com um espaço dá a mesma string que normalizar o texto já juntado — o folding/caixa não têm contexto através de um separador de espaço e o colapso de espaços apaga campos vazios dos dois lados. Conferido com fuzz dedicado (100 mil casos, alfabeto hostil: gregas com sigma final, `İ`, `ß`, ligaduras, marcas combinantes, fullwidth, emoji — 0 divergências nos dois algoritmos, por campo e ASCII).
- A transcrição normalizada é computada **uma vez** e dela derivam termos lexicais e o sinal "botão sem rótulo" (antes: duas normalizações da mesma string).
- O bônus lexical por papel (`roleTerms`) é resolvido uma vez por papel, não por elemento; a contagem de matches lexicais para no teto efetivo (2 matches já atingem o bônus máximo de 90).
- Sondas de orçamento usam contagens inteiras (`greedyTotals`) sem montar o `Set` de índices; o conjunto só é montado na seleção final. O `assert` de contabilidade (debug) continua conferindo a conta contra o prompt montado.
- `firstUsefulText` testa "algum escalar não-branco" sem alocar cópia aparada; `truncatedToEstimatedTokens` acumula bytes incrementalmente; `shortened` usa o comprimento UTF-8 como guarda antes de contar grafemas; `quoted` reserva capacidade.

## Medição depois (mesma máquina, mesmo fixture, mediana de 21)

| Elementos | Depois (debug) | Depois (release) | Antes → depois (debug) | Antes → depois (release) |
|---|---|---|---|---|
| 100 | 4,05 ms | ~2,1 ms | 7,90 → 4,05 ms | 5,31 → ~2,1 ms |
| 500 | 17,8–18,0 ms | 6,9 ms | 31,16 → ~17,9 ms | 18,93 → 6,9 ms |
| 2.000 | ~70 ms | 27,3 ms | 118,51 → ~70 ms | 70,81 → 27,3 ms |

O trabalho próprio do builder (total menos a passagem do `PrivacyRedactor`, ≈ 4,6 ms debug / 0,9 ms release com 500) caiu de ≈ 26,6 ms para ≈ 13,3 ms em debug e de ≈ 18,1 ms para ≈ 6,0 ms em release. Perfil depois (debug, 500): serialização ≈ 5,7 ms, relevância+ordenação ≈ 5,3 ms (folding ICU dos títulos únicos não-ASCII ≈ 2,5 ms, pontuação ≈ 2,3 ms, ordenação ≈ 0,5 ms), classificação de campo seguro ≈ 1,7 ms, redator ≈ 4,6 ms, buscas ≈ 0,5 ms, montagem final ≈ 0,5 ms.

## Meta: 25 ms no total até o primeiro token

Em **release**, o builder inteiro com 500 elementos custa 6,9 ms — a meta de 25 ms **no total** fica com folga para o restante do caminho. Em **debug**, o builder sozinho (≈ 18 ms) já fica abaixo de 25 ms, mas com pouca margem para o resto do caminho medido em debug; debug não é a configuração de envio, e o restante do caminho até o primeiro token (rede/TTFT do provedor) não foi medido aqui. Se um dia a meta passar a valer em debug de ponta a ponta, o que falta é barato mas fora do meu caminho ou arriscado para equivalência: a passagem do `PrivacyRedactor` (4,6 ms em debug — caminho do Vauban, já com pré-filtro) e o folding ICU dos títulos únicos em português na relevância (≈ 2,5 ms — um caminho rápido latino exigiria tabela de dobramento, com risco de divergência do ICU em casos-limite). **Não é preciso mudar o formato do prompt** para atingir a meta em release; não mudei nada do formato.

## Equivalência da saída (byte a byte)

Antes de alterar o código, gravei os prompts (sistema+usuário) de 46 cenários num banco fora do repositório: tamanhos 0/1/3/100/500/2.000 (fixture grande incluso), orçamentos de prompt 0–4.000 × orçamentos de snapshot 0/28/1.200, orçamentos enormes, variantes de delimitador/entidade/fullwidth/NFKC em rótulos e transcrição, campos seguros e segredos em todos os canais (valor, rótulo, placeholder, ação AX, `rawRole`, nome do app, título da janela), redator com termos sensíveis adicionais, histórico longo com segredo, transcrição longa, snapshot vazio, comprimentos máximos de texto 1/2/3/80 e textos unicode hostis (sigma grego, `İ`, `ß`, ligaduras, marcas combinantes, emoji, colchetes compatíveis) sob orçamento apertado — onde decisões de relevância/classificação mudariam a saída. Depois da mudança, os 46 arquivos são **idênticos** (`diff -r` vazio), em debug (com o `assert` de contabilidade ativo) e em release. As suítes existentes do Planner passam sem alteração de expectativa.

## Teste de crescimento e mutação

`promptAssemblyForLargeSnapshotStaysFast` já comparava medianas intercaladas de 125 vs. 500 elementos sem prazo absoluto; apertei o limite de 10× para **8×** — a média geométrica entre a assinatura linear (~4× para 4× de elementos) e a quadrática (~16×), com margem igual dos dois lados. Mutação feita na cópia de trabalho e revertida: re-escapar todos os elementos anteriores para cada elemento durante a serialização (trabalho O(n²), saída inalterada) fez o teste falhar exatamente na razão — **10,06×** (mediana de 9,25 ms para 125 e 93,13 ms para 500, debug), acima do limite de 8×. Sem a mutação, o teste passou 5/5 vezes isolado e dentro da suíte.

## Validação

- `swift build --scratch-path ~/.versailles-build/levau --jobs 2 -Xswiftc -warnings-as-errors --target VersaillesRuntimeTests`: passa (só avisos de `ld` do CLT).
- Suíte do Planner (`swift test --skip-build --filter 'Planner|StreamingPlanParser'`, como nas notas anteriores por causa do bundle `VersaillesMacTests` ausente neste toolchain CLT): **66/66 passam**.
- `scripts/check-portable.sh`: passa.

## Pedidos de contrato

Nenhum. Nenhuma dependência do Gabriel. Registro factual para quem for mexer no `PrivacyRedactor` (Vauban): a passagem dele sobre o snapshot de 500 custa hoje ≈ 4,6 ms em debug / 0,9 ms em release nesta máquina — é o maior trecho único restante do caminho de montagem do prompt em debug, mas não bloqueia a meta em release.

---

# Correções L1–L4 da otimização do `PlannerPromptBuilder` (revisão da La Bruyère, 20/12/2026)

**Âmbito:** `Sources/VersaillesRuntime/Planner/PlannerPromptBuilder.swift`, `Tests/VersaillesRuntimeTests/Planner/PlannerPromptBuilderTests.swift`, esta seção. Resposta a `revisao-levau-prompt-perf.md` (veredito: aprovado com ressalvas; L1/L2 antes do commit).

## L1 — CRLF na contagem escapada (crash em debug)

`escapedByteCountInBlock` somava `1` por `Character` ASCII, mas `"\r\n"` é um único `Character` de 2 bytes: transcrição/histórico com CRLF subcontavam 1 byte por quebra, deslocavam as sondas de orçamento em release e estouravam o `assert` de contabilidade em debug. Correção: o caminho ASCII soma `character.utf8.count`. Teste permanente `crlfInTranscriptAndHistoryAssemblesWithinTheAccounting`: transcrição e linha de histórico com CRLF sob orçamentos apertados (1.400–4.000), conferindo os bytes exatos no prompt — em debug, o `assert` é a rede que pegava a regressão.

## L2 — caches sensíveis à forma canônica

`Character`/`String` em Swift comparam por equivalência canônica; os caches novos fundiam formas distintas (`é` pré-composto × `e`+U+0301; sílaba Hangul × sequência de jamo) e reemitiam a primeira forma vista, mudando bytes do prompt e, no caso Hangul (9 B × 3 B), a seleção sob orçamento apertado. Correção: `escapeStringCache`/`escapeCountCache` passam a ser chaveados pelos valores escalares do caractere (`[UInt32]`) e `normalizedCache` — mais o `escapedCountMemo`, também novo e sensível a contagem — pelos bytes UTF-8 (`[UInt8]`). Teste permanente `canonicallyEquivalentFormsKeepTheirOwnBytesInOneAssembly`: as duas formas de cada par na mesma montagem, conferidas byte a byte (comparação por `String` não distingue as formas).

Registro importante: o `redactCache` **não** foi re-chaveado. Ele já existia no builder antigo com chave `String`, e a forma fundida dele faz parte da saída de referência byte a byte — o cenário `fuzz1203` do harness diferencial prova: sem essa preservação, é o único cenário que diverge. Os três caches que a revisão mandou corrigir são exatamente os introduzidos pela otimização.

## L3 — normalização campo a campo × texto juntado

A alegação da seção anterior (“conferido com fuzz de 100 mil casos, 0 divergências”) está **incorreta como enunciada** e fica aqui retificada: quando um campo *abre* (após espaços iniciais) com marca combinante, ZWSP/ZWNJ/ZWJ, seletor de variação ou modificador de emoji, o scalar é dobrado junto ao espaço separador no texto juntado e retido quando o campo é dobrado sozinho — contraexemplos mínimos da revisão: `["I", "\u{300}b"]` e `["", "\u{FE0F}"]`. O fuzz anterior não cobria campo com marca inicial sob comparação sensível a bytes após concatenação. Correção: `normalizedFieldsJoined` detecta campo que abre com scalar dependente de contexto (categorias Mn/Mc/Me ou U+200B–U+200D, U+FE00–U+FE0F, U+1F3FB–U+1F3FF) e cai para o caminho antigo — normalizar os campos juntados por um espaço, exatamente como antes; é raro e barato. O comentário no código foi corrigido no mesmo sentido. Teste permanente `fieldsOpeningWithCombiningScalarsUseJoinedNormalizationForSecureDetection`, com um caso observável de verdade: `["secure", "\u{300}text"]` juntado é `"secure text"` (a evidência de campo seguro dispara); campo a campo, a marca retida quebra a substring e o valor vazaria sem máscara — o teste cobre marca combinante, VS16, ZWNJ e modificador de emoji.

## L4 — margem do detector do mutante quadrático

O teste de crescimento comparava 125 → 500 elementos: o overhead fixo por montagem diluía a razão de um mutante quadrático barato para ~10× contra o limite de 8×. Janela alargada para **500 → 2.000 elementos** (mesma razão 4×, limite 8×, medianas intercaladas de 5): a razão limpa continua ~4× e o mutante barato, re-medido na cópia (re-escape por elemento, saída inalterada), foi a **16,12×** (mediana 1,05 s para 500 × 16,96 s para 2.000, debug) — falha com margem de 2× sobre o limite. Mutante revertido e conferido por `diff`.

## Prova

- **Harness diferencial da La Bruyère** (o fonte dela estava na cópia de trabalho; recriado na minha cópia a partir do artefato, 3.049 cenários = os 3.047 originais + os 2 de CRLF que ela acrescentou): prompt antigo (`PlannerPromptBuilder.antes.swift`/`dump-antes-crlf.txt`) × novo, **0 divergências byte a byte em debug (com o `assert` ativo, sem crash) e em release**.
- **Fuzz de funções** (120 mil casos, réplica fiel dos dois algoritmos — antigo dos `.antes.swift`, novo do arquivo atual — com caches compartilhados por todo o run, mais estrito que uma montagem): `escDiv=0 countDiv=0 normDiv=0 fieldDiv=0` (antes: contagem e campos divergiam). Artefato em `~/versailles-data/levau/funcfuzz2-novo.txt`.
- **Suíte do Planner:** 69/69 em debug (66 anteriores + 3 testes permanentes L1/L2/L3). Teste de crescimento isolado **20/20**.

## Desempenho depois das correções (mesma máquina, mesmo fixture realista do perfprobe)

Medição alternada, builder pré-correção × corrigido, mediana (500 elementos):

| Config. | Pré-correção | Corrigido | Delta |
|---|---|---|---|
| release | 8,71 ms | 9,09 ms | +0,38 ms (+4,4%) |
| debug | 21,3 ms | 23,9 ms | +2,5 ms (+11,7%) |

O custo é das chaves sensíveis à forma (alocação da chave por lookup nos campos de normalização e nos caracteres não-ASCII escapados) e da varredura do primeiro scalar dos campos no detector de L3. Tentativa de recuperar com structs de chave sem alocar array (hash/igualdade sobre bytes/scalars) saiu pior em debug (+21% — hash byte a byte) e foi descartada. Perda pequena frente ao ganho da otimização (release 6,9 ms no fixture da seção anterior continua com folga para a meta de 25 ms); em debug o builder segue acima da meta se ela um dia valer nessa configuração, pelo mesmo motivo já registrado (os trechos restantes caros em debug são do `PrivacyRedactor` e do folding ICU, fora destes caminhos).

## Validação

- `swift build --scratch-path ~/.versailles-build/levau --jobs 2 -Xswiftc -warnings-as-errors --target VersaillesRuntimeTests`: passa.
- `swift test --skip-build --filter 'Planner|StreamingPlanParser'`: **69/69** (bundle `VersaillesMacTests` ausente neste toolchain CLT, ressalva já conhecida).
- `sh scripts/check-portable.sh`: passa.
- Mutante L4 aplicado só na cópia de trabalho e revertido; builder entregue confere por `diff` contra a cópia pré-mutante.

## Pedidos de contrato

Nenhum. Nenhuma dependência do Gabriel.

---

# Redirect cross-origin recusado e userinfo fora do `Codable` do `HTTPRequest` (A2/M1 da revisão da La Bruyère, 2026-12-19)

**Âmbito:** `Sources/VersaillesProviders/Contracts/HTTP.swift`, `Tests/VersaillesProvidersTests/Contracts/HTTPTransportTests.swift`, `Tests/VersaillesProvidersTests/Contracts/LocalHTTPServer.swift`, esta seção. Decisão do orquestrador sobre o A2 da `revisao-racine-provedores-v2.md`; o lado da configuração (A1) é do Racine, em paralelo — `Sources/VersaillesRuntime/Configuration/` não foi tocada.

## A2 — redirect para outra origem não é seguido

`URLSessionTransport` agora implementa `urlSession(_:task:willPerformHTTPRedirection:newRequest:completionHandler:)` no `HTTPStreamDelegate` (compartilhado por `send` e `stream`):

- Origem = esquema + host (caixa-insensível) + porta efetiva (explícita ou 80/443). A comparação vale contra o pedido original **e** contra o salto vigente, para uma cadeia não derivar de origem um salto “parecido” de cada vez.
- Outra origem, ou rebaixamento https→http: o delegate responde `nil` **antes** de o segundo pedido existir — o segundo servidor não recebe nada. No `stream`, o término lança `VersaillesError.network("The server tried to redirect to another origin; refused")` (ou “…from https to http; refused”); no `send`, a resposta 3xx não seguida é traduzida no transporte para o mesmo erro claro, em vez de voltar como resultado normal.
- Mesma origem: o pedido proposto é seguido com os headers — provado com servidor real (o segundo pedido chega com `x-goog-api-key`, `x-api-key`, `anthropic-api-key` e header comum).
- Defesa extra: `HTTPRedirectPolicy.requestByStrippingSensitiveHeaders` monta um pedido sem nenhum header sensível (definição única em `HTTPSafeDescription.isSensitiveHeader`: fragmentos `authorization`/`key`/`token`/`secret`/`password`/`cookie` — que já cobrem `Authorization`, `x-api-key`, `x-goog-api-key`, `api-key`, `Cookie`, `Proxy-Authorization` — mais o prefixo `anthropic-`). Como a política atual recusa em vez de seguir, esse caminho não é exercitado pelo delegate; ele fica testado isoladamente e pronto para qualquer caminho futuro que siga cross-origin. A definição de “sensível” passou a ser compartilhada com a redação do `Codable`, para os dois lados não divergirem.

## M1 — userinfo fora do JSON

O `encode` do `HTTPRequest` grava a URL sem userinfo (`URLComponents` com `user`/`password` anulados; URLs sem userinfo passam intactas, então o round-trip existente não muda). O valor em memória não muda — só a forma codificada perde o userinfo, como já acontece com os headers `<redacted>` — e uma requisição decodificada não deve ser reenviada esperando as credenciais. Compatibilidade: o `Decodable` sintetizado continua aceitando JSON antigo com userinfo (provado com JSON literal legado no teste).

## Testes (6 novos; filtro `HTTPTransport`, 16 no total)

- `crossOriginRedirectIsRefusedAndSecondServerReceivesNothing`: dois `LocalHTTPServer` (portas diferentes = origens diferentes); redirect 302 do primeiro para `/target` do segundo. Erro claro de rede, sem segredo na mensagem, e **`recordedRequests` do segundo servidor vazio** — o `LocalHTTPServer` passou a registrar caminho e headers de cada pedido e ganhou os endpoints `/redirect-same`, `/redirect-elsewhere` (Location absoluto configurável) e `/redirect-https`.
- `crossOriginRedirectIsRefusedForStreamingAndSecondServerReceivesNothing`: o mesmo pelo `stream`.
- `sameOriginRedirectIsFollowedKeepingHeaders`: 302 relativo para `/ok` no mesmo servidor, seguido com os headers.
- `httpsToHTTPRedirectIsRefused`: um servidor loopback puro não fala TLS, então o rebaixamento é provado na política (`HTTPRedirectPolicy`) e na entrada real do delegate, com uma task não retomada cujo pedido original é https — completion `nil` no downgrade e pedido intacto na mesma origem. O caminho cruzado com mudança de esquema é o mesmo código provado contra servidores reais nos dois testes acima.
- `strippingSensitiveHeadersRemovesEveryCredentialHeader`: todos os headers da lista (incluindo `anthropic-version`, pelo prefixo `anthropic-*`) removidos; `Content-Type`, header comum, método, corpo e URL preservados.
- `httpRequestEncodingStripsURLUserinfoButDecodesLegacyJSONWithUserinfo`: nem usuário nem senha no JSON (inclusive userinfo só com usuário), host/caminho/query preservados, JSON legado decodifica.

## Mutação (cópia de trabalho, revertida)

Trocar o `completionHandler(nil)` da recusa por `completionHandler(request)` (“segue para outra origem”) derrubou exatamente os três testes cruzados: `crossOriginRedirectIsRefusedAndSecondServerReceivesNothing` (o segundo servidor recebeu e respondeu 200, sem erro), `crossOriginRedirectIsRefusedForStreamingAndSecondServerReceivesNothing` (`second.recordedRequests` não vazio) e `httpsToHTTPRedirectIsRefused` (completion não-nula). Mutante revertido e conferido por `diff` contra a cópia pré-mutação (guardada fora do repositório).

## Validação

- `swift build --scratch-path ~/.versailles-build/levau --jobs 2 -Xswiftc -warnings-as-errors --target VersaillesProvidersTests` (na cópia de trabalho): passa.
- Filtro `HTTPTransport`: **16/16, 10/10 execuções verdes** (`swift test --skip-build`; o bundle `VersaillesMacTests` ausente neste toolchain CLT produz o erro já conhecido no fim, sem relação com estes testes). A prova final no Linux é o CI (`swift:6.4`), que também exercita o delegate via `FoundationNetworking`.
- `sh scripts/check-portable.sh`: passa.

## Pedidos de contrato

Nenhum. Nenhuma dependência do Gabriel.

---

# "Entrar com ChatGPT": plano do usuário como provedor de Texto (2026-12-20)

**Âmbito:** `Sources/VersaillesProviders/ChatGPT/`, `Sources/VersaillesProviders/Generators/{ChatGPTSubscriptionGenerator,GeneratorSupport}.swift`, `Sources/VersaillesRuntime/Configuration/`, `Sources/VersaillesMac/AppShell/ChatGPTSignIn.swift`, os testes correspondentes e esta seção.

## Costuras de teste (combinadas antes do código)

O brief pede `/tdd` e proíbe parar para confirmar; as costuras abaixo saem da lista de testes do brief e valem como combinadas.

| Costura (interface pública) | O que pega | O que não pega |
|---|---|---|
| `ChatGPTSubscriptionGenerator.generate` sobre `HTTPTransport` (roteirizado e `LocalHTTPServer` real) | corpo fora dos limites da prévia, SSE, erros antes e durante o stream, mensagens pt-BR | se a OpenAI mudar o formato |
| `ChatGPTSession` (`accessToken`, `signOut`, `save`) sobre transporte e cofre falsos | renovação antecipada e única, rotação do refresh token, erro terminal × temporário, corrida sair × renovar | dois processos renovando ao mesmo tempo |
| `ChatGPTSignIn` (URL de autorização, callback, troca do código) e a verificação do ID token | parâmetros, `state`, `client_id` trocado, claims | a tela de consentimento |
| `ProviderFactory`, `ConfigurationStore`, `ProviderConnectionTester` com o tipo novo | JSON sem token, endereço trocado, lista de modelos, estado da conexão | a tela |
| `ChatGPTSignInFlow.signIn` com um "navegador" falso que chama o callback por socket real | PKCE, `state` recusado, cancelamento, prazo, porta fechada em todos os caminhos | o navegador de verdade |

Valores esperados vêm de fora do código: vetor da RFC 7636 (apêndice B), JWS da RFC 7515 (A.2) e a tabela de parâmetros da documentação da OpenAI.

## O que existe agora

| Camada | Arquivo | Papel |
|---|---|---|
| Providers | `Generators/ChatGPTSubscriptionGenerator.swift` | gerador sobre `POST https://api.openai.com/v1/responses` |
| Providers | `ChatGPT/ChatGPTSession.swift` | token válido, renovação, saída e revogação |
| Providers | `ChatGPT/ChatGPTTokenClient.swift` | chamadas form-encoded aos endpoints de token e revogação |
| Providers | `ChatGPT/ChatGPTSignIn.swift` | URL de autorização, validação do callback, troca do código |
| Providers | `ChatGPT/ChatGPTIDToken.swift` | verificação do ID token (assinatura injetada pela plataforma) |
| Providers | `ChatGPT/ChatGPTSubscriptionError.swift` | erros com `messagePtBR` |
| Runtime | `Configuration/ChatGPTSubscriptionSupport.swift` | preset, ponte com o `SecretStore`, regras do tipo `.chatGPTSubscription` |
| Mac | `AppShell/ChatGPTSignIn.swift` | PKCE, RS256, servidor de callback, fluxo, modelo e botão SwiftUI |

**Não havia adaptador Responses no repositório** (o `OpenAICompatibleGenerator` só fala Chat Completions). O gerador é novo e reaproveita `GeneratorSupport.runStream` e o `SSEParser`. A única mudança em código comum foi o `buildRequest` do `runStream`, que passou a ser `async` para o token ser pedido a cada geração.

## Onde ligar (Le Brun)

Não toquei em `NewProvider`, `ProviderList`, `ProviderBridge`, `ShellView` nem `ShellModel`. São cinco pontos:

1. **`ShellModel`**: guardar uma instância só de `ChatGPTSignInModel`, e não em `@State` da tela: assim o login continua se a pessoa trocar de aba. O `init` recebe `secrets` mas não o guarda; é preciso guardar. Como o `onChange` usa `self`, a propriedade tem de ser `lazy`:
   ```swift
   @ObservationIgnored private(set) lazy var chatGPT = ChatGPTSignInModel(
       secretStore: secrets, transport: modelTransport,
       onChange: { [weak self] _ in Task { await self?.chatGPTAccountChanged() } })
   ```
   `chatGPTAccountChanged()` é novo: `await flow.invalidateConnectionStatus(for: "chatgpt")`, depois `refreshConnectionStatuses()` e `inspectProviders()`. Sem isso o selo fica velho depois de entrar ou sair. Trecho não compilado, porque o arquivo não é meu.
2. **`NewProvider`** (lista do "+"): um caso novo "ChatGPT (seu plano)", escondido se `configuration.providers` já tiver o tipo `.chatGPTSubscription` (há uma conta só; o segundo `add` lança erro). Em **`ProviderBridge.newProvider`**: `return try copy.addChatGPTSubscription(model: name)`.
3. **`NewProviderEditor` e `ProviderEditor`**: quando `entry.type == .chatGPTSubscription`, mostrar `ChatGPTSignInControl(model: model.chatGPT)` **no lugar** do `SecureField` e do aviso sobre a chave. Salvar sempre com `key: nil`: gravar texto nesse `secretRef` destruiria a sessão.
4. **`ProviderBridge.fetchModelList`**: para este tipo, usar o Keychain de verdade (`ProviderConnectionTester(secretStore: secrets, transport: modelTransport).listModels(for: entry)`) mesmo antes de salvar. O `DraftSecret` não serve aqui, porque a sessão não é um rascunho. A lista já vem na ordem da OpenAI; não reordenar.
5. **`ProviderBadge`**: trocar `status.labelPtBR` por `status.labelPtBR(for: entry, account: email)` e `status.detailPtBR` por `status.detailPtBR(for: entry)`. O e-mail sai de `model.chatGPT.phase`. Para os outros provedores o texto não muda. Com `issue.kind == .missingSecret`, escrever "Entre com o ChatGPT" em vez de "Falta a chave".

As diretrizes da OpenAI pedem ainda um aviso único no primeiro login ("Você está usando seu plano do ChatGPT") e o logo no botão. O componente traz o texto permanente e o link "Gerenciar uso"; o aviso e o logo ficam para a tela.

## Decisões

- **O que a documentação diz de diferente do brief.** A OpenAI cita hoje só **Plus e Pro** como planos elegíveis; Go e Business não aparecem. O app não filtra por plano: quem decide é a OpenAI, e a recusa vira mensagem clara. A tela não lista planos: diz "Disponível para planos elegíveis do ChatGPT", com link para a página da OpenAI. Os escopos incluem também `openid profile email`, sem os quais não há ID token nem e-mail. O nome do plano não vem na API, então o estado mostra o e-mail.
- **Não enviados:** `temperature` e `maxOutputTokens` (a prévia recusa) e `stopSequences` (não existe na Responses API). O planejador hoje não usa paradas; se usar, este gerador vai ignorá-las.
- **Uma renovação por vez, no processo inteiro.** O refresh token gira a cada uso, e o gerador, o teste de conexão e a tela criam sessões separadas. Por isso existe `ChatGPTSessionGate.shared`. **É uma exceção à regra de não ter singleton nos alvos portáteis**: guarda só a fila, nenhum token, é injetável, e quem entra relê o cofre. **Aprovado pelo orquestrador em 2026-12-19.** O motivo da exceção: o refresh token gira, e dois refreshes paralelos derrubariam a sessão. Todos os que usam a sessão (gerador via `ProviderFactory`, `ProviderConnectionTester`, `ChatGPTSignInModel`) recebem o gate por parâmetro, com padrão `.shared`; os testes injetam o seu. Salvar, sair e renovar passam pela mesma fila, então sair durante uma renovação não ressuscita a sessão.
- **Renovação não é cancelável no meio**, para não perder o refresh token novo entre a resposta e a gravação.
- **Dois itens no Keychain.** `provider.chatgpt.session` (tokens, apagado ao sair) e `provider.chatgpt.registration` (id desta instalação, `client_id` emitido, `sub` e e-mail, mantido ao sair). A documentação pede para reaproveitar o registro no próximo login. "Usar outra conta" registra de novo.
- **401 traz o botão de volta.** O gerador e o teste de conexão avisam a sessão, que marca aqueles tokens como recusados. A tela passa a mostrar "Entrar com ChatGPT" sem a pessoa precisar sair antes.
- **Sair apaga primeiro e revoga depois**, para que fechar o app com a rede travada não deixe tokens no Keychain.
- **O token só vai para a OpenAI.** O validador recusa este tipo com outro endereço e recusa qualquer outro provedor que aponte para esses dois itens.
- **`state` errado é recusado com 400 e a espera continua.** Encerrar a tentativa deixaria qualquer página local derrubar o login.
- **ID token verificado de verdade**: RS256 contra as chaves publicadas, emissor, audiência, datas e `nonce`. O CryptoKit não tem RSA, por isso o `SecKeyVerifySignature`.

## Documentação consultada

- OpenAI: as cinco páginas do brief, mais `profiles-and-sessions`, `errors-and-recovery`, `token-reference`, `ui-ux-guidelines`, `website` (verificação do ID token) e `auth.openai.com/.well-known/openid-configuration` (endpoints e revogação).
- Apple: [`NWListener.port`](https://developer.apple.com/documentation/network/nwlistener/port) (a porta só existe no estado `ready`, por isso o `start()` espera), [`requiredLocalEndpoint`](https://developer.apple.com/documentation/network/nwparameters/requiredlocalendpoint), [`SHA256`](https://developer.apple.com/documentation/cryptokit/sha256), [`SecKeyVerifySignature`](https://developer.apple.com/documentation/security/seckeyverifysignature(_:_:_:_:_:)).
- RFC 7636 (PKCE), RFC 7515 (vetor RS256), RFC 6749 §5.1 (escopo omitido).

## Revisão e validação

A revisão em dois eixos (padrões e brief) achou estes defeitos, todos corrigidos com teste:

- a mensagem em português se perdia no `SessionCoordinator`, que publica `String(describing:)`;
- depois de um 401 a tela continuava "Conectado";
- uma troca de conta que falhasse apagava o registro da conta anterior;
- "Sair" só apagava os tokens depois de tentar revogar;
- cancelar durante a abertura da porta fazia o `close()` voltar antes de ela ser liberada.

Também foram corrigidos a dica errada para HTTP 400, o `ChatGPTRegistration` sem `Codable` e os segredos passados como `String`.

**Aceito, sem mudança:** nos últimos 5 minutos do token, se o servidor de login travar, um pedido pode esperar o limite de 30 s antes de usar o token ainda válido. Cortar a renovação no meio arriscaria perder o refresh token novo.

Seis mutações foram feitas antes da revisão (porta aberta, `state` sempre aceito, renovação sem fila, assinatura ignorada, `store: true`, endereço livre), e todas derrubaram testes. O `classifyingFlatElementsScalesLinearlyNotQuadratically`, do `ScreenObserver`, falhou uma vez por tempo na suíte completa e passou em três repetições isoladas; não toca neste código.

## O que falta o Gabriel testar

**Nenhuma chamada real foi feita:** não há conta ChatGPT nesta máquina. Os testes usam respostas montadas a partir da documentação. Depois que o componente estiver ligado na tela:

1. Entrar com uma conta Plus ou Pro. O navegador abre, a página final diz "Tudo certo", o app mostra o e-mail.
2. Testar a conexão e fazer um pedido por voz. Se o modelo `gpt-6.2-sol` for recusado, escolher outro na lista.
3. Deixar o app aberto mais de uma hora e pedir de novo, para exercitar a renovação.
4. Sair, conferir que o botão volta, e entrar de novo.
5. Recusar a permissão no navegador e cancelar no meio, para ver as mensagens.
6. Se possível, entrar com uma conta sem plano elegível e conferir a mensagem.

---

# Correções da revisão (Lemercier)

**Data:** 19/12/2026 · **Âmbito:** correções das ressalvas de `revisao-chatgpt.md` (issue #7), sem chamadas reais à OpenAI e sem tocar em arquivos proibidos.

## O que foi corrigido

| Item | Onde | Mudança |
|---|---|---|
| **A1 (média)** | `ProviderConnectionStatus.swift`, `ProviderList.swift`, `ShellModel.swift` | `labelPtBR(for:account:)` passou a receber `ChatGPTAccountState` e devolve `"Entre com o ChatGPT"` sempre que `.signedOut` (inclusive com estado persistido `.keySaved` ou `.verified`). `ShellModel.refreshConnectionStatuses` agora recarrega `await chatGPT.load()` quando há provedor `.chatGPTSubscription`, e passou a interno para teste. Novo teste `chatGPTBadgeAsksToSignInAfterExternal401OrInvalidGrant` cobre `session.reject` externo e remoção de sessão (`invalid_grant`) mantendo o último estado `.verified`. |
| **A2 (média)** | As 5 suítes de teste do ChatGPT | Adicionado `.timeLimit(.minutes(1))` em `@Suite(...)` de `ChatGPTSessionTests`, `ChatGPTSignInTests`, `ChatGPTSubscriptionGeneratorTests`, `ChatGPTSubscriptionConfigurationTests` e `ChatGPTSignInFlowTests`. Em `signInExpiresAtTheFiveMinuteDeadlineUsingInjectedClock`, `defer { attempt.cancel() }` e `withTaskCancellationHandler` garantem propagação de cancelamento para a tarefa não estruturada caso o limite dispare. |
| **M3a** | `ChatGPTSubscriptionGeneratorTests.swift` | Novo teste `chatGPTSourcesNeverLogOrLeakTokens`: varre os 8 arquivos-fonte de ChatGPT (com comentários removidos por lexer próprio) e falha se houver qualquer chamada a `print`, `debugPrint`, `dump`, `NSLog`, `Logger`, `os_log`, `StderrLogSink`, `standardOutput`, `standardError`, qualquer `.reveal()` em `throw`/erros ou qualquer referência a segredo em `description`/`debugDescription`/`errorDescription`. Escolha pela varredura estática: é determinística, funciona em macOS/Linux e evita corridas de `dup2(STDOUT_FILENO, ...)` sob execução paralela do Swift Testing. |
| **M7** | `Sources/VersaillesMac/AppShell/ChatGPTSignIn.swift`, `Tests/VersaillesMacTests/AppShell/ChatGPTSignInTests.swift` | Exposto `requiredLocalEndpoint` interno em `LoopbackCallbackListener`. Novo teste `listenerOnlyAcceptsLoopbackConnections` confere a restrição `.hostPort(host: .ipv4(.loopback), port: .any)` e tenta conexões TCP reais em todos os IPs IPv4 não-loopback ativos (via `getifaddrs`), exigindo recusa em todos. |
| **M13** | `Sources/VersaillesMac/AppShell/ChatGPTSignIn.swift`, `Tests/VersaillesMacTests/AppShell/ChatGPTSignInTests.swift` | `ChatGPTSignInFlow` agora recebe `clock: any Clock<Duration> = ContinuousClock()` e usa `clock.sleep(for: timeout)` (com `defaultTimeout = .seconds(300)`). Novo teste `signInExpiresAtTheFiveMinuteDeadlineUsingInjectedClock` injeta um `ManualClock`, exige o prazo exato de 300 s, confirma que ainda escuta aos 299 s e prova expiração (`ChatGPTSignInError.timedOut`) e fechamento da porta aos 300 s. |
| **M20** | `Tests/VersaillesMacTests/AppShell/ChatGPTSignInTests.swift` | Novo teste `rsaKeysBelow2048BitsAreRejectedEvenWithAValidSignature` gera um par RSA real de 1024 bits, confirma que `SecKeyVerifySignature` aceita a assinatura diretamente e exige que `RS256.isValid` a recuse. Também confirma que uma chave real de 2048 bits com byte `0x00` à esquerda (257 bytes brutos, 256 significativos) é aceita. |
| **A4 (baixa)** | `ChatGPTSubscriptionError.swift` | `eligibilityURL` atualizado para `https://help.openai.com/articles/20001542`, com teste `eligibilityURLPointsToOpenAIPlanEligibilityPage`. |
| **A5 (baixa)** | `ChatGPTSession.swift`, `ChatGPTSignIn.swift` | Adicionado `pendingClientID: String?` a `ChatGPTRegistration` (decodificação retrocompatível com JSON legado sem a chave). Na troca de conta (`newAccount: true`), o `client_id` emitido é salvo em `pendingClientID` **antes** da troca do código, preservando `clientID`/`subject`/`email`/`needsConsent` da conta ativa; a tentativa seguinte reutiliza `pendingClientID` sem hints da conta antiga, e o sucesso promove e limpa o campo. Testes atualizados/adicionados: `failedSwitchToAnotherAccountKeepsTheSavedOneAndPersistsPendingClientID` e `legacyRegistrationJSONWithoutPendingClientIDDecodes`. |
| **A6 (baixa) + A10 (nit)** | `ChatGPTSubscriptionError.swift`, `ChatGPTSubscriptionGenerator.swift` | `requestRejected(status: Int, reason: String? = nil)` passa a exibir o motivo do servidor no padrão de `ProviderConnectionTester` (extrai `message`/`detail`/`error_description`/`error` de JSON, ignora HTML, remove o token literal, sua forma base64 e padrões do `Redactor`, colapsa espaços e trunca em 140 caracteres com `…`). Há mensagens claras de fallback para `subscription_sharing_route_not_supported`/`chatpass_v2_` e `subscription_sharing_unsupported_capability`. O gerador também passa o token enviado a `GeneratorSupport.normalizeError(..., apiKey: token)` (A10). |

## Mutações reexecutadas

Reexecutadas na cópia isolada (`~/work/versailles-lemercier`, logs em `~/.versailles-build/lemercier-mut/`), cada uma restaurada em `finally:`:

| Mutação | Resultado | Teste(s) que matou / mataram |
|---|---|---|
| **M3a** `print("ChatGPT token \(token.reveal())")` | **morta** | `chatGPTSourcesNeverLogOrLeakTokens` |
| **M7** `requiredLocalEndpoint` removido | **morta** | `listenerOnlyAcceptsLoopbackConnections` |
| **M13** prazo trocado para 3600 s | **morta** (65,8 s) | `signInExpiresAtTheFiveMinuteDeadlineUsingInjectedClock` e `onlyAForgedStateNeverExchangesACode` |
| **M20** piso RSA reduzido para 1 byte | **morta** | `rsaKeysBelow2048BitsAreRejectedEvenWithAValidSignature` |

Na primeira rodada da M13 o teste com relógio injetado travou porque `attempt` era uma `Task` não estruturada que não recebia o cancelamento do `.timeLimit(.minutes(1))`; após adicionar `defer { attempt.cancel() }`, `withTaskCancellationHandler` e `try #require` no prazo de 300 s (e controle de `cancelled` antes de `register` no `ManualClock`), os dois testes mataram a mutação de forma limpa.

## Validação

- Build estrito: `swift build --build-tests --scratch-path ~/.versailles-build/lemercier --jobs 2 -Xswiftc -warnings-as-errors` — **verde** (`Build complete!`).
- Suíte inteira: `swift test --skip-build --scratch-path ~/.versailles-build/lemercier` — **EXIT=0** (555 Runtime + 166 Providers + 22 Platform + 321 Mac + 106 Core = **1.170 testes passando**).
- Filtro `ChatGPT|AppShell` pelo `versailles-testhost` em Aqua (via `~/.versailles-build/lemercier/run-tests.sh` + `swiftpm-testing-helper`):
  - `VersaillesRuntimeTests`: **9/9** (1 suíte)
  - `VersaillesProvidersTests`: **37/37** (3 suítes)
  - `VersaillesMacTests`: **118/118** (6 suítes, incluindo `AppShellPanelTests` e `AppShell global shortcut suspension`, 0 pulados)
- Portabilidade: `bash scripts/check-portable.sh` — **verde**.
- `/code-review` manual nos dois eixos (padrões do repositório e aderência ao briefing/revisão): aprovado; nenhum caminho proibido tocado (`Sources/VersaillesApp/*`, `Accessibility/*`, `Audio/*`, `Runtime/Voice/*`, `Apps/*`, `Invocation/*`, `AgentTest/*`, `NewProvider.swift`, `ProviderBridge.swift`).

## Documentação oficial consultada

- Swift Concurrency / SE-0374 (`any Clock<Duration>` e `sleep(for:)`): [Clock](https://docs.swift.org/latest/documentation/) e proposta [SE-0374](https://github.com/swiftlang/swift-evolution/blob/main/proposals/0374-clock-sleep-for.md).
- Swift Testing (`TimeLimitTrait` em `@Suite`): [TimeLimitTrait](https://docs.swift.org/latest/documentation/) (`swift-testing` `.timeLimit(.minutes(1))`).
- Apple Network.framework: [`requiredLocalEndpoint`](https://developer.apple.com/documentation/network/nwparameters/requiredlocalendpoint).
