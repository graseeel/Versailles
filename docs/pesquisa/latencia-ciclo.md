# Latência do ciclo de ponta a ponta (`bench/LoopLatency`)

Medição de **"fim da fala → início da primeira ação"** (`docs/arquitetura/ciclo.md` §5) com o `SessionCoordinator` real (Bontemps), `TurnRouterEngine` + `FastPathEngine` reais (Colbert) e provedor **Jev `jev-1.16.0` real** (`VERSAILLES_LIVE=1`, chave lida de `~/.config/versailles/keys.env` sem imprimir nem gravar no repositório).

- **Data:** 19/12/2026 (macmini, build debug `--jobs 2`).
- **Pacote:** `bench/LoopLatency/` (40 turnos em `turns.jsonl`: 12 `local`, 10 `decision`, 10 `planner`, 8 `ignore`).
- **Dados brutos (fora do repositório):** `~/versailles-data/colbert/loop-latency-*.jsonl` e `loop-latency-summary-{fake,live}.json`.
- **Peças em fake nesta rodada:** voz (transcrições roteirizadas, sem endpointing de áudio), observador (snapshot estático, sem custo de captura AX/SCKit), gate (sempre `.allow`) e executor (5 ms configuráveis por passo). O gerador fake entrega uma linha de plano a cada 80 ms.

## Metas vs. medido (fim da fala → `actionStarted`)

| Caminho | Meta (`ciclo.md` §5) | Fake — Coordenador (`p50` / `p95`) | Live Jev — Coordenador (`p50` / `p95`) | Live Jev — API direta (`p50` / `p95`) | Situação |
|---|---:|---:|---:|---:|---|
| **Local** (`FastPath`) | ~110 ms | 1,19 / 2,33 ms (spec)<br>1,82 / 2,12 ms (nospec) | 0,41 / 0,46 ms (spec)<br>0,37 / 0,47 ms (nospec) | 0,31 / 0,46 ms (spec)<br>0,08 / 0,14 ms (nospec) | Folga de ~109 ms para voz/endpointing e executor real |
| **Decisão** (Jev lote único) | ~290 ms | 219,5 / 223,3 ms (spec)<br>218,4 / 237,2 ms (nospec) | 245,7 / 272,4 ms (spec)<br>244,3 / 288,2 ms (nospec) | 250,6 / 294,6 ms (spec)<br>240,9 / 270,8 ms (nospec) | Abaixo da meta mesmo caindo para planejador fake de 80 ms (sem imagem) |
| **Planejador** (1ª linha) | primeira linha | 85,7 / 88,4 ms (spec)<br>89,1 / 91,3 ms (nospec) | 83,7 / 87,6 ms (spec)<br>88,0 / 90,3 ms (nospec) | 84,5 / 89,8 ms (spec)<br>81,9 / 87,8 ms (nospec) | Overhead do coordenador até a ação: **0,3–1,5 ms** após a 1ª linha |
| **Ignore** | sem ação | `route_p50` 0,64 ms | `route_p50` 0,11 ms | `route_p50` 0,09 ms | Sem custo perceptível |

> **Nota sobre `decision` nesta rodada:** o harness rodou com `screenImage: nil`. Pela correção RT1, um `local_command` sem caixa localizada **não** vira `.local([])` — vai para o planejador. Por isso `route_p50` do Jev real ao vivo foi **152,1–154,5 ms** (`p95` **186,8–202,3 ms**), e `action_p50` (**244,3–245,7 ms**) já inclui os ~85–90 ms da 1ª linha do planejador fake.

## Tabela por etapa (Coordenador real, modo `live` Jev, `n = 40` por braço)

| Etapa (`LoopTimingStage`) | `local` (`p50`) | `decision` (`p50` / `p95`) | `planner` (`p50`) |
|---|---:|---:|---:|
| `routeDecided` (fim da fala → rota) | 0,12–0,13 ms | **152,1–154,5 / 186,8–202,3 ms** | 0,21–0,24 ms |
| `firstPlannerLine` (fim da fala → 1ª linha) | — | 254,5–262,5 ms *(fallback sem imagem)* | **83,4–87,7 ms** *(gerador fake 80 ms)* |
| `actionStarted` (fim da fala → 1ª ação) | **0,37–0,41 ms** | **244,3–245,7 / 272,4–288,2 ms** | **83,7–88,0 ms** |
| Overhead interno (`route` → `action`) | ~0,25–0,28 ms | ~0,3–1,5 ms *(além do planejador)* | ~0,3–1,5 ms |

No modo `fake` (`decisionMs = 120`, `generatorMs = 80`, `executorMs = 5`, `reps = 2`, 320 linhas totais), o overhead total de `SessionCoordinator` + `BenchGate` + `BenchObserver` ficou entre **0,3 ms** (live) e **1,3 ms** (fake) — a variação é ruído de agendamento em debug.

## Especulação (50% / 75%): com vs. sem

| Camada | Braço | `reused_speculation` | Local `p50` | Decision `route_p50` | Planner `action_p50` |
|---|---|---:|---:|---:|---:|
| Coordenador (`TurnRouter` porta) | `fake-spec` vs `fake-nospec` | **0 / 80** | 1,19 vs 1,82 ms | 129,6 vs 126,6 ms | 85,7 vs 89,1 ms |
| Coordenador (`TurnRouter` porta) | `live-spec` vs `live-nospec` | **0 / 40** | 0,41 vs 0,37 ms | 152,1 vs 154,5 ms | 83,7 vs 88,0 ms |
| API direta (`TurnRouterEngine`) | `direct-fake-spec` vs `direct-fake-nospec` | **50 / 80 (62,5%)** | 0,09 vs 0,08 ms | 214,9 vs 212,3 ms | 83,8 vs 85,0 ms |
| API direta (`TurnRouterEngine`) | `direct-live-spec` vs `direct-live-nospec` | **25 / 40 (62,5%)** | 0,31 vs 0,08 ms | 250,6 vs 240,9 ms | 84,5 vs 81,9 ms |

### O que os dados mostram sobre RT3 e RT4

1. **RT3 (reaproveitamento na porta):** a lógica do `TurnRouterEngine` reaproveitou **62,5%** dos turnos (25/40 em `live`, 50/80 em `fake`: todos os parciais compatíveis de `local`, `decision` e `planner`). Na porta atual (`TurnRouter.speculate -> Void`), o reaproveitamento é **0%** — ela descarta o `PreparedRoute`. A economia em CPU local (`PlannerPromptBuilder` + `DecisionBatchBuilder`) é pequena (~1–2 ms em fake); o ganho grande só aparece quando a especulação **disparar a rede (Jev) ou o aquecimento antes do fim da fala** — o que economizaria até ~150 ms no caminho de decisão.
2. **RT4 (`sessionOpen` na porta):** nos 40 turnos há comandos de continuação sem wake word (`abre o Safari`, `fecha a aba`, `clica no enviar`, `acha o botão de enviar`, `organiza minha caixa de entrada`). Pela porta atual (`sessionOpen = false` fixo), eles viraram `ignore`:
   - `local`: **8/12** executados pela porta vs **12/12** na API direta (os outros 4 são 2 continuações sem wake + 2 paradas `none` no collector).
   - `decision`: **7/10** planejados + **1/10** local pela porta vs **8/10** + **2/10** na API direta (os 2 sem wake viraram `ignore`).
   - `planner`: **7/10** pela porta vs **8/10** na API direta.

## Onde está o tempo

1. **Caminho local:** praticamente todo o orçamento de ~110 ms está livre para o que ainda é fake — endpointing da voz (Lully) e execução real via AX/CGEvent. O roteamento + coordenador custa **< 2 ms**.
2. **Caminho decisão:** **~98% do tempo até `routeDecided`** está na chamada HTTPS ao Jev (**152 ms `p50`**, **187–202 ms `p95`**). Com `screenImage` real para `target_box`, espera-se somar o custo de upload/visão medido na 1b (~400–600 ms com imagem 300×300; ver `revisao-1b-colbert.md` e `latencia-jev.md`).
3. **Caminho planejador:** **>98% do tempo até `actionStarted`** é o TTFT (tempo até o primeiro token/linha) do gerador. O roteador e o coordenador adicionam **< 2 ms**.

## Recomendações concretas (com número)

1. **Fechar RT3 e RT4 na porta `LoopPorts.swift` (Bontemps):** adicionar `sessionOpen: Bool` em `RoutingContext` e retornar/devolver `PreparedRoute?` em `speculate`/`route`. Isso restaura 100% dos comandos de continuação sem wake word e libera o disparo especulativo real.
2. **Disparo especulativo de rede aos 75% (ganho alvo: ~100–150 ms na decisão):** hoje a especulação pré-monta o `DecisionRequest` (CPU, ~1 ms). Como o Jev leva **152 ms `p50`**, disparar a chamada em paralelo quando a fala atingir ~75% (cancelando se divergir no final) reduz a espera percebida pós-fala para **< 50–80 ms** em comandos previsíveis — trazendo o caminho decisão com imagem de volta para perto de ~290 ms.
3. **Manter o orçamento de 600 ms no roteador (RT2 já entregue):** o `p95` do Jev texto foi **202 ms** (folga de ~3×); com o `DecisionRaceGate`, qualquer travamento de rede é abandonado imediatamente aos 600 ms em favor do planejador.
4. **Próxima medição com peças reais:** assim que Lully (voz/endpointing) e Le Nôtre (observador AX/SCKit) forem aprovados, trocar `BenchVoice` e `BenchObserver` em `bench/LoopLatency/Sources/LoopLatency/Fakes.swift` sem alterar `turns.jsonl`, e medir o braço `decision` **com `screenImage` real** e gerador em streaming real (em vez dos 80 ms fake).

## Como reproduzir

```sh
swift build --package-path bench/LoopLatency --scratch-path ~/.versailles-build/colbert-bench --jobs 2
LAT_REPS=2 ~/.versailles-build/colbert-bench/debug/loop-latency fake
set -a && . ~/.config/versailles/keys.env && set +a
VERSAILLES_LIVE=1 LAT_REPS=1 ~/.versailles-build/colbert-bench/debug/loop-latency live
```
