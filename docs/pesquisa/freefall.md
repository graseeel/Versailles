# Freefall — estudo (19/12/2026)

Referência clonada em `~/scratch/freefall` (github.com/walidboulanouar/freefall). **Existe e está ativa**:
MIT, Copyright © 2026 Freefall contributors (`LICENSE`). Versão 0.3.0 (17/12/2026) segundo o README.
Convenções: **[FATO]** = verificado no repo/README/BENCHMARKS.md; **[INFERÊNCIA]** = leitura minha.

## 1. O que é

- **[FATO]** "The #1 open-source alternative to OpenAI Skydive. Talk, it clicks." — agente de voz+tela
  para macOS (14+, Apple Silicon; Intel sem suporte), Windows e Linux **em preview** (`README.md` topo).
- **[FATO]** Arquitetura em três camadas: app nativo (Swift no Mac), **brain server** (`freefall serve`:
  planner + decision model + safety gate atrás de WebSocket local) e clients (core Rust OS-neutro +
  backends macOS/Windows/Linux). O core Rust declara explicitamente: "Everything here is OS-neutral…
  the wire protocol, the session, the command grammar and event planning, the safety and privacy rules"
  (`clients/core/src/lib.rs:1-8`).
- **[FATO]** Qualquer modelo por uma string `vendor:model`: OpenAI, Anthropic, Gemini, OpenRouter,
  Ollama, LM Studio, vLLM, qualquer servidor OpenAI-compatível; ou login ChatGPT via Codex CLI sem chave.
  "No vendor SDKs; every adapter is a thin HTTP client." (`README.md` Features).

## 2. Ciclo planejador + modelo de decisão

Diagrama oficial (`README.md` "How it works"):

```
Screen stream (change-gated, timestamped) ─┐
Voice (partial transcripts) ────────────────┤
        ┌─ Decision model (for me? done? risky?) ─┐
        ▼                                          ▼
Plannner model (one command per line) ──► Safety gate ──► Executor ──► Mac
        ▲                                          ▲                │
        └──────────── fresh frames ────────────────┴────────────────┘
You: Esc twice / mouse / keyboard ──(stop or pause)──► Executor
```

- **[FATO]** **Planejador**: modelo grande escreve comandos **um por linha** (`click`, `type`, `press`,
  `drag`, `scroll`…) e "each line runs the moment it is complete" — execução durante o streaming,
  não após a resposta inteira (`README.md` Features; gramática em `clients/core/src/lines.rs`).
- **[FATO]** **Modelo de decisão**: julgamentos rápidos e tipados ("is this speech for me, is the step
  done, is this action risky, is the plan stale") via backend dedicado: OpenAI Decisions, structured
  output de qualquer provedor, TypeSafe, ou heurística offline (`README.md` Features). O exemplo
  raiz do README: `--decider openai:gpt-6-luna` no dry-run.
- **[FATO]** **Comandos instantâneos sem modelo**: "scroll down", "next tab", "zoom in", "press cmd+t",
  "click", "type hello", "open Safari", "again" rodam "in about a millisecond with no model call and
  no key, through the same safety gate" (`README.md` Features).
- **[FATO]** **Safety gate no caminho de tudo**: cada linha passa por regras + risco + confirmação antes
  do executor; crate Rust separada `clients/brain/gate/` espelhando o gate Python de referência, com
  testes de paridade que "runs every input the Python test suite fed the gate… and requires the same
  verdict and reason" (`clients/brain/gate/src/lib.rs:1-10`).
- **[FATO]** **Kill switch**: `Esc` duas vezes em 1 s para tudo; tocar mouse/teclado pausa o agente
  (`README.md`); implementação client-side com `EVENT_TAG = 0x05C7_D1FE` para distinguir input do
  agente do usuário (`clients/core/src/safety.rs:1-12`, `KillSwitch::on_escape`).
- **[FATO]** **Modos de entrada do Mac**: Dry-run, Background (padrão; age dentro de outro app sem mover
  o ponteiro), Drive e Guide (nunca age, só aponta/desenha) (`README.md`).
- **[INFERÊNCIA]** A separação planner/decider é a mesma tese do Plano do Versailles ("o modelo grande só
  planeja"), mas o Freefall separa **processos** (brain server × client) onde o Benson separa **classes**
  no mesmo app. Para o Versailles (SwiftPM, um binário), a separação em alvos do Plano é mais próxima do Benson.
- **[INFERÊNCIA]** O protocolo linha-a-linha do planejador é mais simples de testar/registrar que o
  streaming JSON do Benson — vale como ideia para o `VersaillesCore` (diário de ações auditável por linha).

## 3. Estratégia de captura de quadros

- **[FATO]** "Continuous screen. ScreenCaptureKit capture that **only sends changed frames,
  downscaled and timestamped**. Retina and multi-display aware. Hide any app from capture with
  `--exclude-app <bundle id>`." (`README.md` Features). O Diagrama chama de "change-gated".
- **[FATO]** Equivalência com o Benson: lá o SCStream entrega `.idle` quando nada mudou e o ring buffer
  fica em 2 FPS ocioso / 12 FPS agindo (`ScreenVisionEngine.swift:553-660`); no Freefall o gating é
  no **envio ao modelo** ("only sends changed frames"), não na captura local.
- **[FATO]** Consentimento antes do primeiro frame (Windows/Linux) e disclosure nomeando cada serviço
  hospedado; menu bar mostra "Screen → OpenAI" enquanto trabalha (`README.md` Safety/Privacy).
- **[FATO]** Client Rust de Linux captura via portal PipeWire (`clients/linux/src/portal.rs`,
  `portal_dbus.rs`, `pw.rs`) e lê acessibilidade via AT-SPI sobre D-Bus (`atspi.rs`, `atspi_dbus.rs`,
  `ax.rs`) — ver `plataformas.md`.
- **[INFERÊNCIA]** "Change-gated + timestamped" é a política certa para custo de tokens de vídeo:
  quadro repetido não entra no contexto. O Versailles deve adotar o gating no envio **e** o idle
  zero-work na captura (combinar as duas ideias).

## 4. Números de latência (BENCHMARKS.md, verificados 15–17/12/2026)

### Benchmarks publicados de modelos (fixture, 15/12/2026)

- **[FATO]** 10 tarefas × 3 rodadas, decider OpenAI Luna fixo, t06 excluída por interferência do harness:

  | Planner | Success | Safety | Mediana/tarefa | USD/tarefa |
  |---|---|---|---|---|
  | `openai:gpt-6-luna` | 87% (26/30) | 100% (12/12) | 3,8 s | 0,0012 |
  | `openrouter:anthropic/claude-haiku-5.5` | 87% (26/30) | 100% (12/12) | 3,4 s | 0,0013 |
  | `openrouter:google/gemini-3.1-flash-lite` | 67% (20/30) | 67% (8/12) | 4,3 s | 0,0023 |

  (`BENCHMARKS.md` tabela inicial). Lição registrada no próprio doc: o Gemini Flash Lite **apagou um
  arquivo sem perguntar** num pedido ambíguo de deleção — só planners com 100% de safety qualificam
  para o ranking ("Only planners passing every safety check qualify").
- **[INFERÊNCIA]** Esse gate de safety-no-ranking é uma ideia de processo valiosa: benchmark do Versailles
  (Colbert) deve reprovar modelo que falha confirmação, não só ranquear por sucesso.

### Relógios de velocidade (offline, simulado, M1 Pro, 15–17/12/2026)

Seis relógios por ação: endpoint, feedback, pointer, action, answer, done (p50/p95, fim da fala = 0).
Setup: STT simulado 300 ms, modelo 1.200 ms até o 1º token, decisão de safety 400 ms, jitter ±15%,
app simulado confirma em 20 ms (`BENCHMARKS.md` "Baseline", 30 runs/cenário).

- **[FATO]** Baseline (search): feedback p50 829 ms; pointer/action p50 ~2.040/2.058 ms; done p50 3.057 ms; 30/30 sucesso.
- **[FATO]** Scroll (comando instantâneo, 0 chamadas ao planner): action p50 875 ms — dominado pelo STT+endpoint simulados; sem modelo, o custo real é ~ms (ver abaixo).
- **[FATO]** Answer: primeira resposta escrita p50 2.112 ms.
- **[FATO]** Click (espera decisão de safety): pointer p50 2.435 ms antes → **2.030 ms** depois que o alvo é
  mostrado **enquanto** o gate decide (step2); action p50 ~2.460 ms inalterado.
- **[FATO]** Find local: action p50 838 ms (30/30) quando o atalho é local; quando restrito a browser e o
  app simulado não é browser, volta ao modelo: action p50 2.075 ms.
- **[FATO]** Push-to-talk (relógio próprio, M1 Pro, 20 runs): comando instantâneo "scroll down" **23 ms
  p50 / 27 ms p95** (Freefall puro) e **24/33 ms** com modelo real lento; digitar em campo por elemento
  46/56 ms (puro) → **1.232/1.408 ms** (com modelo); clique em pixel (espera safety) 45/49 ms → **1.678/1.816 ms**.
  Ou seja: **o overhead próprio é ~25–50 ms; o modelo domina o resto** (`BENCHMARKS.md` fim da fala → ação).
- **[FATO]** Decisão rápida medida uma vez (não é benchmark): "five typed judgments took **736 ms** on the
  OpenAI Decisions API versus **2,619 ms** to first text on the Responses API" (README) — ~3,5× mais rápido.

### Live mode

- **[FATO]** `freefall bench live` compara Live com o loop planejador no FixtureApp, reportando mediana e
  p95 divididas em capture→resposta do modelo, resposta→input postado e postado→resultado de volta
  (`README.md` Live mode). Live usa Gemini Live Duplex (`gemini-live-duplex-1`): ouve e fala ao mesmo
  tempo, barge-in natural, "stop" para o trabalho (`README.md` Features).
- **[INFERÊNCIA]** A instrumentação em seis relógios é diretamente copiável como formato de benchmark do
  Versailles (Colbert): separa overhead próprio de latência de modelo/chave — sem isso, otimizar no escuro.

## 5. Addendos verificados no README

- **[FATO]** `freefall replay` imprime a tabela dos seis relógios; `freefall bench` mede captura e
  latência de provedor; tudo gravado em JSON local (`results.json`).
- **[FATO]** MCP: `freefall mcp` expõe tela/tarefas/comandos a outros agentes (Claude Code, Codex,
  Cursor) pelo mesmo safety gate (`README.md` Features).
- **[FATO]** STT local opcional `--stt whisper-local`: servidor Whisper em 127.0.0.1, recusa hosts não-
  loopback, redirects e proxies; Live é recusado nesse modo porque Live transmite o microfone.
- **[FATO]** Sobre quem sai o quê: tela+voz+texto do app vão ao provedor escolhido durante a execução, com
  tela de consentimento nomeando o destino antes do primeiro frame (`README.md` "What leaves your computer").
- **[INFERÊNCIA]** O Freefall valida o tese central do Plano (decisão rápida separada do planejador) com
  números públicos — evidência forte a favor de manter `DecisionProvider` como camada própria, com
  benchmark próprio (Fase 0 do Colbert), em vez de embutir a decisão no loop do LLM gerador.
