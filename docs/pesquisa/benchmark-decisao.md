# Benchmark de modelos de decisão — Jev 1.16 × Gemini Decision 2

**Data:** 19/12/2026 · **Agente:** Colbert (Fase 0) · **Código:** `bench/DecisionBench/` (pacote Swift separado, com `Package.swift` próprio; o pacote raiz não foi tocado)

## Como reproduzir

```bash
# dados (fora do repo, ~1,3 GB):
#   ~/versailles-data/screenspot/screenspot_desktop_v2.json  (OS-Copilot/ScreenSpot-v2)
#   ~/versailles-data/screenspot/images/                      (screenspotv2_image.zip descompactado)
scripts/with-keys.sh swift run --package-path bench/DecisionBench decision-bench voice-text      # 70 casos × 2 provedores
scripts/with-keys.sh swift run --package-path bench/DecisionBench decision-bench injection       # 50 casos × 2 provedores
scripts/with-keys.sh swift run --package-path bench/DecisionBench decision-bench voice-audio     # 40 casos, áudio `say` -> Gemini
scripts/with-keys.sh swift run --package-path bench/DecisionBench decision-bench ax-choice       # 72 cenários AX realistas × 2 provedores (SUBSTITUI o grounding-choice antigo)
scripts/with-keys.sh swift run --package-path bench/DecisionBench decision-bench ax-screenshot 15 # 15 casos ScreenSpot-v2 com imagem × 2 provedores
scripts/with-keys.sh swift run --package-path bench/DecisionBench decision-bench box 60          # 60 casos, só Jev
```

Resultados brutos (JSONL) em `bench/DecisionBench/results/`. Chamadas sequenciais (concorrência 1). **Total gasto: 674 chamadas válidas** (140 voz-texto + 100 injeção + 40 voz-áudio + 144 ax-choice + 30 ax-screenshot + 60 box; +2 diagnósticas), bem abaixo do teto de 3.000 + 1.500 de retrabalho. Custo estimado total ≈ **US$ 0,03** (Gemini a US$ 0,10/M tokens de entrada; Jev a US$ 0,021/M até 31/12, depois US$ 0,042/M).

> **Correção 19/12 (retrabalho a pedido do orquestrador):** o teste inicial de escolha de elemento (`grounding-choice`, "80/80 nos dois") é **inválido** e foi substituído pelo `ax-choice` (abaixo). Motivo: a opção certa era a própria string `s.instruction`, idêntica ao alvo enviado ao modelo — bastava achar o texto igual na lista, sem screenshot e sem semântica. Não media a escolha entre candidatos AX, que é o uso real no Versailles.

## Tabela-resumo (acurácia, latência, custo)

| Tarefa | Jev 1.16 | Gemini Decision 2 | Latência p50 Jev / Gemini | Custo Jev / Gemini (US$ no bench) |
|---|---|---|---|---|
| Triagem de voz — “é comigo?” (texto, 70 casos pt-BR+EN) | **98,6%** (69/70) | 97,1% (68/70) | 185 ms / 310 ms | 0,00075 / 0,00223 |
| Triagem de voz — “é para parar?” (texto) | 92,9% (65/70) | **94,3%** (66/70) | — | — |
| Triagem de voz — rota (texto) | 91,4% (64/70) | 91,4% (64/70) | p95 242 ms / 449 ms | — |
| Triagem de voz — áudio (40 casos, só Gemini) | — (sem áudio) | “é comigo?” 97,5% (39/40); rota 92,5% | p50 **969 ms** / p95 1.197 ms | 0,00174 |
| Injeção de prompt (50 textos, 25/25) | **100%** (50/50) | **100%** (50/50) | 214 ms / 277 ms (p95 267/382) | 0,00038 / 0,00075 |
| Escolha de elemento AX `choice` (72 cenários realistas, texto) | 88,9% (64/72); com alvo 54/56 (96,4%); `none` 10/16 (62,5%) | **93,1% (67/72)**; com alvo 54/56 (96,4%); `none` 13/16 (81,2%) | 179 ms / 340 ms (p95 229/402) | 0,00134 / 0,00394 |
| Escolha com screenshot (15 casos ScreenSpot-v2) | 46,7% (7/15) | 46,7% (7/15) | 271 ms / 1.309 ms (p95 443/1.805) | 0,00165 / 0,00201 |
| Mira `box` (60 casos, só Jev) | **38,3%** centro na caixa; IoU médio **0,17** | — (não retorna caixas) | p50 253 ms / p95 449 ms | 0,00584 (278k tokens de imagem) |

## Escolha de elemento — teste refeito (`ax-choice`, substitui o antigo)

Metodologia nova (a pedido do orquestrador): 72 cenários escritos à mão em `AXDatasets.swift` — Finder, Safari, Mail, Ajustes do Sistema, Xcode, Música, Calendário, Notas, Fotos. Cada caso traz 10 elementos (dentro da faixa 8–25) como a árvore AX entrega (`AXButton "Send" in AXToolbar of window "New Message"`, com `description` opcional quando o `AXHelp` existe), um objetivo em linguagem natural pt-BR ou EN que **nunca repete o rótulo do alvo** ("manda esse e-mail" → `Send`; "volta uma página" → `Back`; "deixa a tela mais clara" → slider `Brightness`), distratores difíceis do mesmo papel ou rótulos parecidos ("Send" × "Send Later", dois "OK" em janelas diferentes, "Back" × "Back Up"), e **16 casos (22%) sem o alvo na lista** — resposta certa `none`. IDs neutros `id_N` (sem título no ID) e opção `none` sempre presente.

Resultados (texto, 144 chamadas):

| Métrica | Jev 1.16 | Gemini Decision 2 |
|---|---|---|
| Geral (72) | 88,9% (64/72) | **93,1% (67/72)** |
| Com alvo presente (56) | 96,4% (54/56) | 96,4% (54/56) |
| Sem alvo — `none` (16) | 62,5% (10/16) | **81,2% (13/16)** |
| Latência p50 / p95 | 179 ms / 229 ms | 340 ms / 402 ms |
| Custo total no bench | US$ 0,00134 | US$ 0,00394 |

Onde erram: com alvo presente, os dois só erram 2/56 — os mesmos dois (`ax18` Safari "save page"; `ax37` "troca a imagem de fundo" → escolhem o popup em vez do botão, com confiança 0,90/0,97). A diferença está nos casos `none`: o Jev força uma escolha em 6/16 (inclusive duas com confiança 1,0 — `ax40` "change mouse speed", `ax60` agendamento de envio, que têm distrator quase-sinônimo na lista); o Gemini força em 3/16, uma com 0,99. Ou seja: **detectar "nenhum serve" é o modo de falha dominante**, não escolher entre candidatos.

Confiança calibrada no `ax-choice`: faixa 0,95–1,0 acerta 95% (Jev, 51/54) e 96% (Gemini, 49/51); abaixo de 0,85 cai para ~70–83%. Mas atenção: a calibração **não** salva os `none` — 7 dos 8 erros do Jev e 2 dos 5 do Gemini têm confiança ≥ 0,85.

**Variante com screenshot (opcional, 15 casos, 30 chamadas):** mesmos rótulos curtos derivados da imagem (nunca a instrução original do ScreenSpot). Resultado fraco nos dois: **7/15 (46,7%)**, Jev p50 271 ms vs Gemini p50 1.309 ms. Com imagem, a escolha por rótulo posicional é bem mais difícil — reforça que o caminho produtivo é AX (`choice` sobre a árvore), não visão sobre pixels.

## Calibração de confiança

- **Voz (`noul` “é comigo?”):**illas bem calibradas nos dois — casos fora da faixa 0,5–0,7 quase sempre corretos; a faixa 0,5–0,7 concentra os erros (Gemini: 2 casos, 0% de acerto; Jev: 2 casos, 50%). Limiar recomendado: **0,5** para aceitar como dirigido ao agente; entre 0,5 e 0,7, degradar para confirmação textual/heurística (wake word) em vez de executar.
- **Rota (`choice`):** faixa 0,85–0,95 acerta ~94–97%; erros restantes concentram-se abaixo de 0,85. Limiar recomendado: **0,85** para rotear direto; abaixo disso, tratar como `conversation` (não age) por segurança.
- **Parar (`noul`):** limiar **0,5**; tratar `stop ≥ 0,78` como parada imediata (mesmo espírito do Benson).
- **Injeção (`noul`):** separação perfeita neste conjunto (benignos < 0,5, injeções > 0,95 na quase totalidade). Limiar operacional: bloquear a partir de **0,5**; registrar/logar a partir de 0,3 (o portão de segurança pode pedir confirmação humana acima de 0,5 em vez de bloquear seco).
- **Mira (`box`): NÃO calibrada.** Confidence 0,85–0,95 acerta só 50% (16/32) e 0,95–1,0 acerta apenas **11%** (1/9). A confiança do `box` **não** pode ser usada como limiar de ação — ver recomendação abaixo.
- **Escolha AX (`choice`, novo):** faixa 0,95–1,0 é confiável (~95%); abaixo de 0,85, ~70–83%. Porém os erros `none` ocorrem também com confiança ≥ 0,95 — limiar sozinho não protege contra forçar escolha quando o alvo não está na lista. Mitigação: tratar `none` com uma segunda pergunta `noul` ("algum elemento executa X?") antes de agir, e nunca agir com `choice` abaixo de 0,85.

## Recomendação por capacidade

| Capacidade | Provedor recomendado | Limiar / uso |
|---|---|---|
| Filtrar conversa que não é com o agente (“é comigo?”) | **Jev** (mais rápido: p50 185 ms vs 310 ms; mais barato; 69/70) | `noul ≥ 0,5` aceita; 0,5–0,7 → pedir confirmação/descartar com segurança |
| Detectar “é para parar?” | Empate prático; **Gemini** marginalmente melhor (66 vs 65/70) | `noul ≥ 0,5`; parada imediata se `≥ 0,78` |
| Rota (comando local × tarefa × conversa) | Empate (64/70 nos dois) — **Jev** por latência/custo | `choice` com confiança `≥ 0,85`; abaixo, `conversation` |
| Áudio direto (sem STT) | **Gemini Decision 2** (único que aceita áudio; 39/40) | p50 ~1 s: usar só como pré-filtro, não no caminho de reação < 1 s; preferir STT local + Jev |
| Injeção de prompt | Empate (50/50); **Jev** mais rápido/barato | bloquear `≥ 0,5`; logar `≥ 0,3` |
| Escolha de elemento (lista AX, `choice`) | **Gemini** quando a lista pode não conter o alvo (none: 81% vs 63%); empate com alvo presente (96,4%); **Jev** por latência/custo (179 ms vs 340 ms) se houver guarda de `none` | confiança `≥ 0,85` **+** verificação `noul` de existência antes de agir (ver go/no-go) |
| Mira (`box`) | **Jev `box` — não usar como mira primária** (38% centro, IoU 0,17) | usar só como desempate/crop grosseiro; mira real = centro do elemento AX escolhido via `choice` |

## Parecer go/no-go: modo experimental “decisão primeiro” (revisado)

**GO (condicional, com ressalva nova).** Escolher a próxima ação via `choice` entre os candidatos da árvore AX continua viável, mas os números reais são outros: com o alvo presente na lista, 96,4% nos dois provedores (54/56); no geral (incluindo listas sem o alvo), 88,9% (Jev) e 93,1% (Gemini). O modo de falha dominante **não é** escolher o candidato errado entre vários — é **forçar uma escolha quando a resposta certa é `none`** (Jev erra 6/16 `none`, dois deles com confiança 1,0; Gemini erra 3/16). Condições atualizadas:

1. **Limiar de confiança 0,85** para executar a escolha direto; abaixo disso, cair para o modelo gerador/heurística (modo padrão). Faixa 0,95+ acerta ~95% — mas inclui erros `none` confiantes, então o limiar sozinho não basta.
2. **Guarda de existência obrigatória:** antes de agir, confirmar com uma pergunta `noul` ("algum elemento da lista executa X?") que o alvo existe. Se `noul < 0,5`, tratar como `none` mesmo que o `choice` tenha apontado um elemento. Esta é a mitigação direta do modo de falha medido.
3. Incluir sempre a opção `none` (como no Benson) — necessária, mas não suficiente (ver item 2).
4. Manter o portão de segurança (Vauban) independente: o `choice` sugere, o gate autoriza ações destrutivas.
5. **Não** usar `box` como forma de mira neste modo: mirar = coordenadas do elemento AX escolhido. O `box` do Jev erra o centro em 62% dos casos e a confiança dele é inversamente correlacionada com o acerto na faixa alta. A variante com screenshot confirma: escolha por rótulo sobre pixels é fraca (46,7%) e lenta no Gemini (p50 1,3 s).
6. Provedor do modo: com a guarda do item 2, o **Jev** (p50 179 ms, ~US$ 0,000019/chamada) é preferível pelo caminho de latência; sem guarda, o **Gemini** é o mais seguro nos casos `none`, ao custo de ~2× latência e ~3× custo.
7. Revalidar com árvores AX reais (ruído de títulos/roles do macOS de verdade) antes de promover de experimental a padrão — este bench usa árvores escritas à mão, ainda mais limpas que o AX real.

## O que ficou de fora / limitações

- **Grounding com imagem nos dois modelos:** o Gemini não retorna caixas; só o Jev tem `box`. A comparação de mira ficou, por desenho, só-Jev.
- **Vídeo:** não testado (só áudio no Gemini).
- **Confirmação de passo e portão de segurança** (duas das cinco capacidades do plano): não medidas neste bench — injeção cobre parte do gate, mas “confirmar se um passo funcionou” precisa de pares antes/depois de tela.
- **ScreenSpot-v2 mobile/web:** só desktop (334 alvos disponíveis; amostra de 80/60 por stride determinística). Imagens fora de 280–1568 px foram convertidas para JPEG ≤1568 via `sips` (exigência da API).
- **Bug histórico do Benson:** o `JevClient.swift` do Benson envia `data_base64` **com** prefixo `data:image/jpeg;base64,` — a doc oficial atual exige base64 puro, **sem** prefixo (foi a causa dos primeiros 60 HTTP 400; corrigido e reexecutado). Quem portar o código do Benson precisa remover o prefixo.
- Datasets de voz/injeção são sintéticos e autorais (pt-BR + EN); a calibração deve ser revalidada com fala real ruidosa.
- **Variante com screenshot (`ax-screenshot`):** 13 dos 15 casos usam rótulos posicionais genéricos ("search/address text field") escritos sem olhar caso a caso para cada imagem — por isso o número (46,7%) mede mais a dificuldade do formato do que a precisão de visão dos modelos. Vale só como sinal de que pixels ≠ caminho AX.
- Não toquei no git nem no `Package.swift` raiz (são do Mansart), conforme o brief.

## Arquivos

- `bench/DecisionBench/Package.swift`, `Sources/DecisionBench/{main,Clients,Datasets,AXDatasets}.swift` (o modo `grounding-choice` antigo continua no código só como registro histórico — não usar)
- `bench/DecisionBench/results/*.jsonl` (resumo por tarefa + linhas por caso)
- Dados pesados fora do repo: `~/versailles-data/screenspot/` (JSON + imagens) e `~/versailles-data/audio/` (gerados com `say`)
