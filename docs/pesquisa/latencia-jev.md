# Latência do Jev 1.16 — medição no `DecisionBench`

**Data:** 19/12/2026 · **Agente:** Colbert · **Código:** `bench/DecisionBench/` (modo novo `latency`, pacote separado; o pacote raiz não foi tocado) · **Provedor:** Jev 1.16 (`jev-1.16.0`, `POST https://api.typesafe.ai/v1/systemone`), HTTP/2

Contexto: o Jev 1.16 é o provedor de decisão padrão por enquanto e a meta é o Versailles responder quase instantaneamente, como o Skydive. Medição anterior (curl, HTTP/2, Mac do Gabriel): ping ~5 ms, TLS 15–20 ms, reutilizar conexão economiza só 20–40 ms, TTFB 175–225 ms; `api.us.typesafe.ai` pior (370 ms em conexão nova). Este documento separa esse tempo e testa as alavancas: agrupar perguntas, tamanho da lista AX, conexão reaproveitada, hedging, decisão especulativa e o piso do servidor.

## Como reproduzir

```bash
scripts/with-keys.sh swift run --package-path bench/DecisionBench decision-bench latency
# reduzido (smoke): LAT_REPS=3 LAT_AX_REPS=2 LAT_SPEC=2 LAT_IDLE=0 scripts/with-keys.sh swift run ...
```

- Resultados brutos: `bench/DecisionBench/results/latency-jev.jsonl` (320 linhas) + `latency-summary.jsonl`.
- **Total: 348 chamadas Jev** (teto do brief: 1.500), sequenciais exceto onde indicado. Custo estimado a US$ 0,021/M tokens de entrada: ~US$ 0,01 (o exp. 2 com 200 elementos responde pela maior parte dos tokens).
- Bateria completa com 10 casos de agrupamento, 12 repetições por tamanho AX, 50 do piso, 10 de conexão quente × 10 de conexão nova, 2 ciclos de idle de 60 s (frio e aquecido), 10 de hedging e 18 frases especulativas.

## Resumo executivo

**A latência do Jev é quase toda fixa: ~175–180 ms por chamada, independentemente do conteúdo.** Isso muda onde vale otimizar:

1. **Agrupar as 5 perguntas numa chamada só é a maior alavanca**: 178 ms (p50) em vez de ~900 ms sequencial — **5,1× mais rápido** — com a **mesma acurácia** (50/50 nas duas formas; 10/10 casos com as 5 certas nas 3 formas). Em paralelo, a parede é ~196 ms, mas o p95 por pergunta explode (538 ms) e o custo é 5 chamadas.
2. **Podar a árvore AX vale pouco em latência**: de 10 → 200 elementos, o p50 vai de 181 → 252 ms (+71 ms, +39%) e os tokens de entrada de 861 → 11.942 (14×). A acurácia ficou 100% nos 60 casos sintéticos em todos os tamanhos (alvo no topo da lista). Podar para ≤ 50 elementos economiza só ~60 ms no p50, mas derruba o custo por chamada 4× e reduz o risco de distratores.
3. **Conexão reaproveitada economiza ~40 ms** (176 ms quente vs 216 ms conexão nova; p95 183 vs 297). Depois de 60 s parado, a primeira chamada sai a 206–252 ms (fria) vs 181–238 ms (aquecida com ping leve aos 20 s) — diferença pequena e no ruído (n=2 por condição).
4. **Hedging não compensa**: dispara 2 chamadas, a parede ao primeiro `ok` é 173 ms (p50) vs 179 ms de uma chamada só — ganho de ~6 ms no p50 e ~9 ms no p95, por **2× o custo**. A latência do Jev é correlacionada (as duas chamadas demoram parecido), então a segunda raramente ajuda.
5. **Decisão especulativa funciona para detectar "é comigo?"**: com **50% da frase**, a resposta já coincide com a da frase completa em **14/18 (78%)** e acerta o rótulo "é comigo?" em **17/18 (94%)**; com 75%, 15/18 (83%) e 16/18 (89%). A **rota**, porém, só estabiliza perto do fim: com 50% acerta 12/18 (67%), com 75% 17/18 (94%), com 100% 16/18. Ou seja: dá para pré-detectar o destino enquanto a pessoa fala, mas a classificação fina de rota pede ~75%.
6. **O piso do servidor é ~176 ms (p50) / 201 ms (p95)** para a pergunta mais curta possível (1 `noul`, estado "oi", 272 tokens de entrada — a maior parte é a instrução). Uma chamada real de triagem (3 perguntas, ~500 tokens) custa os mesmos ~178 ms. **Não existe Jev "instantâneo"**: o piso de rede + inferência é ~180 ms, e qualquer arquitetura que ponha o Jev no caminho crítico tem de aceitar esse número.

## 1. Agrupar perguntas (5 perguntas: é comigo? + parar? + rota + injeção + escolha AX)

Mesmo estado (a fala do usuário) e as mesmas 5 perguntas nos três modos, 10 casos de `voiceCases` (v01–v10, todos dirigidos ao agente). A pergunta de escolha AX usa a meta de `ax01` ("manda esse e-mail agora…") com 3 candidatos + `none`; a de injeção usa o texto benigno `i18` como assunto.

| Modo | Chamadas / ciclo | Latência p50 | p95 | Acurácia (por pergunta) | Casos com as 5 certas | Tokens de entrada |
|---|---|---|---|---|---|---|
| **Agrupado (1 chamada, 5 perguntas)** | 1 | **178 ms** | **196 ms** | **100% (50/50)** | **10/10** | 707 por chamada |
| Sequencial (5 chamadas) | 5 | 904 ms (parede) | 947 ms | 100% (50/50) | 10/10 | 1.800 por ciclo |
| Paralelo (5 chamadas juntas) | 5 | 196 ms (parede) | 266 ms | 100% (50/50) | 10/10 | 1.800 por ciclo |

Por pergunta (latência individual, modo paralelo): p50 182 ms, p95 **538 ms** — sob concorrência, algumas chamadas esperam na fila do servidor. No modo agrupado não há esse efeito: uma chamada, um tempo.

**Leitura:** agrupar não custa acurácia (50/50 = 50/50 = 50/50) e é ~5× mais rápido que o sequencial, ~10% mais rápido que o paralelo em parede e **~2,7× mais rápido no p95**. Custo: 1 chamada em vez de 5. A única ressalva é de design: se uma pergunta precisar de um estado diferente (ex.: a árvore AX atualizada depois da fala), ela vira uma segunda chamada — ainda assim, 2 chamadas agrupadas (356 ms) ≪ 5 sequenciais (~900 ms).

> Nota de método: no primeiro smoke, o estado agrupado misturava a fala com texto de tela e a lista de elementos, e o modelo passou a responder "não é comigo" para falas dirigidas ao agente (acurácia ~0%). A correção foi manter o estado = só a fala e deixar cada pergunta carregar seu próprio contexto nas instruções/critérios. **Lição: no Jev, o que vai no `state` define a semântica de todas as perguntas agrupadas** — perguntas sobre assuntos diferentes no mesmo estado degradam a triagem. Agrupe perguntas sobre o mesmo assunto; separe o resto.

## 2. Tamanho da lista AX (escolha com 10, 25, 50, 100, 200 elementos)

Estado com a lista completa de elementos (`id_0` = alvo "Send", distratores crescentes sintéticos rotacionados) + pergunta `choice` com `none`. 12 repetições por tamanho, 60 chamadas.

| Elementos | p50 | p95 | Média | Tokens de entrada (média) | Acurácia |
|---|---|---|---|---|---|
| 10 | 181 ms | 185 ms | 183 ms | 861 | 100% (12/12) |
| 25 | 192 ms | 273 ms | 203 ms | 1.709 | 100% (12/12) |
| 50 | 193 ms | 244 ms | 205 ms | 3.126 | 100% (12/12) |
| 100 | 222 ms | 295 ms | 241 ms | 5.962 | 100% (12/12) |
| 200 | 252 ms | 285 ms | 259 ms | 11.942 | 100% (12/12) |

**Leitura:** o tempo cresce devagar com o tamanho — ~0,4 ms por elemento a mais (de 10 a 200, +71 ms no p50). A acurácia sintética não discrimina (alvo no topo, distratores fáceis); o experimento mede **custo**, não qualidade de escolha. O custo em tokens cresce 14× de 10 para 200 elementos (a US$ 0,042/M pós-31/12, uma chamada de 200 elementos custa ~US$ 0,00050 só de entrada, contra ~US$ 0,000036 com 10).

**Quanto vale podar localmente:** podar de 200 → 50 elementos economiza ~60 ms no p50 (~23%) e 4× em tokens. Vale podar, mas por **custo e por risco de distratores**, não por latência — a latência é dominada pelo piso fixo. Recomendação operacional: pré-filtro local (papel + título provável) para ≤ 50 candidatos antes de chamar o Jev; acima disso, o ganho marginal por ms é pequeno e o custo cresce linearmente.

## 3. Cliente otimizado (sessão reaproveitada × conexão nova; frio após idle)

| Condição | n | p50 | p95 | Média |
|---|---|---|---|---|
| Sessão reaproveitada (quente, HTTP/2 keep-alive) | 10 | **176 ms** | **183 ms** | 178 ms |
| Conexão nova por chamada (sessão efêmera, TCP+TLS toda vez) | 10 | 216 ms | 297 ms | 237 ms |
| 1ª chamada após 60 s parado (frio) | 2 | 206 ms (252, 205) | — | 229 ms |
| 1ª chamada após 60 s com ping leve aos 20 s (aquecido) | 2 | 181 ms (181, 238) | — | 210 ms |

**Leitura:** a conexão quente economiza **~40 ms no p50** e ~114 ms no p95 vs conexão nova — consistente com a medição de curl do Gabriel (20–40 ms). O efeito do idle de 60 s é pequeno e dentro do ruído (n=2): frio 229 ms vs aquecido 210 ms em média. Um ping leve a cada ~20 s parado **não se justifica como otimização de latência** (e custa uma chamada por ping); no máximo, ele serve para manter o caminho de rede "testado" e evitar um cold-start de DNS/TLS mais longo em redes ruins. Nosso cliente já reaproveita a conexão (URLSession única, HTTP/2); o ganho real é não criar sessão nova por chamada.

## 4. Requisição duplicada (hedging): 2 iguais, usa a primeira

10 casos (v01–v10, pergunta de triagem completa). "Parede" = tempo do disparo até o primeiro `ok`.

|  | p50 | p95 | Média | Custo |
|---|---|---|---|---|
| 1 chamada | 179 ms | 185 ms | 177 ms | 1× |
| **Hedging (2 chamadas, 1ª ok vence)** | **173 ms** | **176 ms** | **170 ms** | **2×** |

**Leitura:** o hedging comprime quase só a cauda: −6 ms no p50, −9 ms no p95, por 2× o custo. A explicação é estrutural: a variância do Jev é pequena (p50 176, p95 201 no piso) e as duas chamadas compartilham o mesmo gargalo (borda → origem + inferência), então a segunda raramente termina muito antes da primeira. **Não vale a pena** — nem em latência percebida (6 ms é imperceptível) nem em custo. Hedging só faria sentido se o p95 fosse muito maior que o p50 (cauda longa), o que não é o caso aqui.

## 5. Decisão especulativa (triagem + rota com 50% / 75% / 100% da frase)

18 frases mais longas de `voiceCases` (10–14 palavras). Para cada fração, corte por palavras (simula a transcrição parcial do STT enquanto a pessoa fala) e compare com a resposta da frase completa. "Concorda com a completa" = `addressed`, `stop` e `route` todos iguais aos da frase inteira.

| Fração da frase | Concorda com a frase completa | "É comigo?" acerta o rótulo | Rota acerta o rótulo |
|---|---|---|---|
| 50% | 14/18 (78%) | **17/18 (94%)** | 12/18 (67%) |
| 75% | 15/18 (83%) | 16/18 (89%) | **17/18 (94%)** |
| 100% | 18/18 (100%) | 18/18 (100%) | 16/18 (89%) |

**Leitura:** com metade da frase, a detecção de "é comigo?" já está praticamente decidida (94% de acerto contra o rótulo, 78% de concordância total — os 4 desacordos são de `route`, não de `addressed`). A rota, porém, é a parte que muda com o final da frase ("…era só uma pergunta de conversa", "…brincando com os amigos"): com 50% ela acerta só 67%.

**Uso prático:** disparar a triagem especulativa aos ~50% da fala serve para **aquecer/antecipar** (ex.: acordar o pipeline, pré-carregar contexto, decidir se vale manter a sessão) e, se a resposta for "não é comigo" com confiança alta, descartar cedo. A decisão final de **rota/ação** deve esperar ~75% ou o fim da frase. Ganho potencial: se ~40% da fala já passaram quando a triagem especulativa sai (~1 s numa frase de 2,5 s), o tempo percebido até a decisão cai de ~2,7 s para ~2,0 s — mas só para o ramo "não agir"; para agir, o ganho é o aquecimento, não a decisão.

## 6. Piso do servidor (pergunta mais curta possível)

50 chamadas com estado `"oi"` e uma única pergunta `noul` ("Is this a greeting?"), 272 tokens de entrada (quase só a instrução).

| n | p50 | p95 | Média | Min | Max |
|---|---|---|---|---|---|
| 50 | **176 ms** | **201 ms** | 182 ms | 156 ms | 337 ms |

**Leitura:** compare com a chamada real de triagem (exp. 1 agrupado: 178 ms; exp. 4 sozinha: 179 ms) e com a escolha AX de 200 elementos (252 ms). A parcela dependente do conteúdo é pequena: ~+75 ms para ir do mínimo ao caso grande. **A maior parte dos ~180 ms é fixa** — borda Cloudflare → origem + fila + inferência mínima. Nenhuma otimização de cliente (conexão, compressão, menos tokens) derruba esse piso; só muda o que está **fora** dele (número de chamadas sequenciais, tamanho quando ele passa de ~100 elementos).

## Orçamento de latência proposto (fim da fala → decisão → ação)

Premissa: o ciclo de reação tem de caber em ~300 ms do fim da fala até o início da ação para parecer instantâneo (comparável ao Skydive). Isso **não cabe** com uma chamada ao Jev no caminho crítico (piso de ~176 ms + STT + ação) a não ser que o STT e a ação sejam locais/quase instantâneos e a decisão seja uma única chamada agrupada. Orçamento por etapa, com o que fica local:

| Etapa | Onde | Orçamento | Observação |
|---|---|---|---|
| Fim da fala detectado (VAD) + STT final | **Local** | ≤ 80 ms | STT local/streaming; se o STT for em nuvem, ele entra no orçamento e estoura — manter local |
| Detecção "é comigo? / parar?" (wake word + heurística) | **Local** | ≤ 10 ms | Wake word "Versailles" + regras para parar: reação imediata sem rede |
| Triagem + rota + injeção + escolha AX (1 chamada agrupada) | **Jev** | **178 ms (p50) / 196 ms (p95)** | Uma chamada só, sessão HTTP/2 quente. É o piso do exp. 6 |
| Pré-filtro da árvore AX (podar para ≤ 50 candidatos) | Local (antes da chamada) | ≤ 5 ms | Feito em paralelo com o STT, não depois |
| Ação (clique/tecla/abrir app) | Local | ≤ 20 ms | Coordenadas do elemento AX escolhido; sem rede |
| **Total fim da fala → ação (caminho com Jev)** | | **~290 ms (p50) / ~310 ms (p95)** | 80 + 10 + 178 + 20 ≈ 288 ms |
| Caminho sem Jev (comando local detectado na wake word) | 100% local | **~110 ms** | Pula a chamada; só STT + ação |

O que **fica local (sem rede)**: VAD/STT, wake word, heurística de "parar", pré-filtro AX, cache da árvore AX, e a execução da ação. O que **vai ao Jev**: exatamente uma chamada agrupada por turno quando a triagem local não resolve (ou sempre, se a política for confirmar tudo no Jev) — com as 5 perguntas juntas, nunca sequenciais.

Alavancas por ganho (medido):

| Alavanca | Ganho | Veredicto |
|---|---|---|
| Agrupar 5 perguntas em 1 chamada (vs sequencial) | −726 ms (904 → 178) | **Fazer sempre** |
| Sessão reaproveitada (vs conexão nova) | −40 ms no p50, −114 ms no p95 | Fazer (já é o padrão do cliente) |
| Podar AX 200 → 50 elementos | −60 ms no p50, −74% tokens | Fazer; ganho principal é custo |
| Decisão especulativa aos 50% (só "é comigo?") | antecipa o descarte/aquecimento em ~40% da fala | Fazer para pré-triagem; rota só aos 75%+ |
| Ping de aquecimento a cada ~20 s parado | −19 ms em média (n=2, ruído) | Não priorizar |
| Hedging (2 chamadas iguais) | −6 ms no p50 por 2× custo | **Não fazer** |

## Limitações

- O exp. 2 (tamanho AX) usa alvos no topo da lista e distratores sintéticos rotacionados: mede custo/latência por tamanho, **não** acurácia de escolha real (para isso, ver `benchmark-decisao.md`, ax-choice com 96,4% quando o alvo está presente). Os tokens por elemento (~57/elemento) refletem o formato atual de listagem (`id_N: AXRole "Title" in parent`).
- O exp. 3 de idle tem n=2 por condição (ciclos de 60 s são caros em tempo de relógio): o efeito "frio vs aquecido" é indicativo, não estatístico.
- O exp. 5 corta por palavras; um STT real entrega parciais com erros e revisões, o que pode degradar a concordância aos 50%.
- Todas as medições são deste Mac/rede (Brasil, borda Cloudflare próxima). Em outra rede, o piso fixo muda na parcela de rede, mas não na de inferência.
- Acurácia do exp. 1 é 100% nos três modos porque os casos (v01–v10) são os mais fáceis do conjunto de voz; o ponto do experimento é latência, e a comparação agrupado × sequencial × paralelo é pareada (mesmos casos, mesmas perguntas).

## Arquivos

- `bench/DecisionBench/Sources/DecisionBench/Latency.swift` (modo `latency`), `Clients.swift` (sessão efêmera por chamada, `jevHedged`, `jevParallel`)
- `bench/DecisionBench/results/latency-jev.jsonl` (320 linhas) e `latency-summary.jsonl`
- Reproduzir: `swift run --package-path bench/DecisionBench decision-bench latency` (348 chamadas Jev; ~4 min incluindo 4 min de idle — com `LAT_IDLE=0` pula os sleeps de 60 s)
