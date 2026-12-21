# Provedores de decisão — estado dos fatos (19/12/2026)

Convenções: **[FATO]** = fonte citada; **[INFERÊNCIA]** = minha avaliação. Preços USD por 1M tokens de entrada
salvo indicação contrária. Todos os preços foram reportados pelos docs/páginas dos provedores em dez/2026.

## 1. O primitivo comum ("System One")

Três APIs independentes convergiram para o mesmo formato **[FATO]**:
uma requisição com **evidência compartilhada** + **mapa de perguntas tipadas**; resposta tabular com
probabilidades calibradas e `confidence` por pergunta; **zero tokens de saída** em todas elas.
Tipos: binário (`noul`/`predicate`), escolha (`choice`), escala (`score`) e, onde suportado, caixa
(`box`). Perguntas independentes avaliam em paralelo sobre a mesma evidência; latência quase plana
ao adicionar perguntas (Google AI Studio, Decisions API).

## 2. Tabela comparativa

| Provedor | Endpoint | Modelo(s) | Tipos | Máx. perguntas | Preço in/out | Latência publicada | Auth |
|---|---|---|---|---|---|---|---|
| **TypeSafe Jev** | `POST https://api.typesafe.ai/v1/systemone` | `jev-latest` (texto), `jev-preview` (com imagem/`box`) | noul, choice, score, **box** | — (não publicado) | **$0,042 / $0** (preço no código do Benson `JevClient.swift:44`) | timeout 8–12 s no client | `Authorization: Bearer` + `TypeSafe-Danger-Zone-Images: true` com imagem |
| **Google Gemini Decisions** | `POST https://generativelanguage.googleapis.com/v1beta/decisions` (Developer API) ou `aiplatform.googleapis.com/v1beta1/.../decisions` (Vertex, header `X-Vertex-AI-LLM-Shared-Request-Type: priority` p/ Priority PayGo) | `gemini-decision-2` / `-1` | noul, choice, score (**sem `box`**) | **1–1.000**, janela 262.144 tokens | **$0,10 / $0** (global; US/EU $0,11) | OpenRouter mede 0,12 s (AI Studio) / 0,27 s (Vertex) | `x-goog-api-key` |
| **OpenAI Decisions** | `POST https://api.openai.com/v1/decisions` | `gpt-6-luna` (único GA) | `predicate`, `choice`, `score` (**sem `box`**) | **1–400** (subiu de 200) | **$0,10 / $0** (cache com desconto; ZDR/HIPAA elegíveis) | ~10× mais rápido que Responses (OpenAI); OpenRouter mede 0,16–0,19 s | `Bearer` |
| **OpenRouter Decisions** | `POST https://openrouter.ai/api/v1/decisions` | `google/gemini-decision-2`, `openai/gpt-6-luna-decisions`, `liquid/d1.2`, Cloudflare Clef, Inception Mercury Decide, TypeSafe Jev… | julgamentos (noul/choice/score/box/multi_choice) **+ extrações** (`extract_*`, `multi_extract_*`): 16 tipos num pedido | depende do modelo | vários ($0,10 típico) | quadro de latência por provedor na página do modelo | `Bearer` (chave única OpenRouter) |

Fontes: Google AI Studio (`aistudio.google.com/docs/decisions-api`, `learn/getting-started-with-gemini-decisions-api`),
OpenAI Developers (`/api/docs/guides/decisions`), OpenRouter docs (`/docs/guides/features/decisions`, páginas de modelo),
Benson (`~/scratch/benson/Sources/Jarvis/Brain/JevClient.swift`).

## 3. Diferenças que importam

### 3.1 O campo de entrada: `state` × `input` × `input`

- **[FATO] TypeSafe/OpenRouter**: campo **`state`** com o conteúdo (texto/JSON/imagens); perguntas num mapa
  `{ "key": { "type", "instructions", "criteria" } }`.
- **[FATO] Google**: campo **`input`** (string ou blocos de conteúdo text/image/audio/video/PDF, schema do
  Interactions API), mesmas chaves de perguntas. Áudio inline aceito (caso do Benson: WAV 16 kHz real).
- **[FATO] OpenAI**: campo **`input`** (string ou array de mensagens/tool calls/outputs + `input_json`), mas
  perguntas como **array ordenado** com `name` — a resposta vem **na mesma ordem**, não por chave.
- **[INFERÊNCIA]** Para o `DecisionProvider` do Versailles: normalizar para `state`-map (chaves nomeadas)
  internamente e traduzir por provedor; `input` é o nome do Google/OpenAI, `state` o do TypeSafe/OpenRouter.

### 3.2 Tipos e caixa

- **[FATO] `box`** (rect `[x,y,w,h]` normalizado) só existe no **TypeSafe Jev** (e no OpenRouter para modelos
  que o servem). O Benson usa `jev-preview` + asset `screen_img` para localizar elemento; sem Jev, a mira
  cai para OCR+AX (§4 de `benson.md`).
- **[FATO] Nenhum dos outros três publica `box`** — Google Decision 2 e OpenAI Luna são só noul/choice/score.
- **[INFERÊNCIA]** `box` não pode ser contrato obrigatório do `DecisionProvider`: é capacidade extra do
  Jev. O contrato certo é "noul/choice/score sempre; box opcional com fallback OCR/AX".

### 3.3 Limites e calibração

- **[FATO]** Google: até **1.000 perguntas**/pedido, janela **262.144 tokens**, 2–255 opções/níveis.
  Decision 1 devolve noul em [0,01; 0,99]; Decision 2 cobre [0,1] — **não fixe limites [0,01;0,99] no parser**
  e recalibre limiares ao trocar de versão (doc Google).
- **[FATO]** OpenAI: até **400 perguntas** (era 200 no beta), 2–255 escolhas, scores 2–10 níveis; qualquer
  pergunta pode voltar `refusal` sem derrubar as outras.
- **[FATO]** OpenRouter: rejeita com **400 pré-cobrança** quando o modelo não serve o tipo pedido
  (capability errors) — falha rápido e de graça.
- **[FATO]** TypeSafe: `score`/`choice`/`noul` documentados na página pública; preço $0,042/1M no código do
  Benson; **sem teto público de perguntas** localizado nesta pesquisa.

### 3.4 Autenticação, chaves e custo

- **[FATO]** Quatro esquemas: Jev `Bearer` (+ header de imagem), Google `x-goog-api-key` (Developer API) ou
  IAM Vertex, OpenAI `Bearer`, OpenRouter `Bearer` único para todos os modelos.
- **[FATO]** No Benson as chaves vivem no Keychain (`jev_api_key`, `gemini_decision_api_key`, …) e a ausência
  de chave desliga o acelerador silenciosamente (`benson.md §3`).
- **[INFERÊNCIA]** O Versailles (BYOK, regra da casa) deve tratar cada chave como opcional e independente:
  chave ausente → aceleração desligada, nunca erro visível ao usuário. Uma chave OpenRouter pode cobrir
  vários provedores — vantagem prática para o onboarding.

## 4. Quem já usa o quê (evidência)

- **[FATO] Benson**: Jev `jev-latest` (triagem/injeção/choice AX) + `jev-preview` (`box`), Gemini Decision 2
  com áudio nativo como primeira opção, Jev-texto como fallback. Cascata em `JarvisOrchestrator.swift:6073`.
- **[FATO] Freefall**: backend de decisão configurável (`--decider openai:gpt-6-luna`, TypeSafe, structured
  output genérico ou heurística offline) + medição de **736 ms (5 julgamentos, OpenAI Decisions) vs 2.619 ms
  (primeiro texto, Responses API)** no README.
- **[INFERÊNCIA]** Os dois produtos independentes convergem: decisão tipada rápida como camada separada do
  planejador gerador — que é exatamente a tese "o modelo grande só planeja" do Plano do Versailles.

## 5. Recomendação de desenho para o `DecisionProvider` **[INFERÊNCIA]**

1. **Contrato mínimo comum**: `noul`/`choice`/`score` sobre evidência `state` (mapa nomeado), confiança
   calibrada, zero output. `box` como capacidade opcional (só Jev hoje).
2. **Ordem de tentativa** (espelhando o Benson, que é o deploy mais completo): Gemini Decision 2
   (áudio real quando disponível) → Jev (texto/`box`) → OpenAI Luna → heurísticas locais; sem chave,
   `nil` e o loop principal segue — decisão **acelera**, nunca bloqueia.
3. **Limiares no código**, não no prompt (Benson: side-chatter <0,25; sleep ≥0,78; injeção ≥0,72) — e
   recalibrar ao trocar de modelo (doc Google: Decision 1→2 muda o range do noul).
4. **Contabilidade por turno**: registrar tokens de entrada e custo estimado (Benson já faz em
   `recordJevUsage`/`recordGeminiDecisionUsage`); cache de prompt quando o provedor suporta (OpenAI).
5. **Capability check barato**: antes de montar o pedido, confirmar que o modelo escolhido serve os tipos
   (o fail-fast do OpenRouter é o padrão a copiar; no client, tabela estática de capacidades).
6. **Offline-first**: heurística local (regras como as do Freefall) como último degrau — decisão nunca
   depende de rede para o stop/pause.
