# Benson — estudo de arquitetura (19/12/2026)

Referência clonada em `~/scratch/benson` (github.com/kenveroworks/benson, MIT, Copyright © 2026 Kenvero).
Convenções: **[FATO]** = verificado no código com `arquivo:linha`; **[INFERÊNCIA]** = leitura minha, sem fonte direta.

## 1. O que é

- **[FATO]** App macOS nativo (Apple Silicon, macOS 14+, Swift 6) de voz+visão, BYOK, STT local por padrão:
  `README.md` — "native macOS (Apple Silicon, macOS 14+) voice and vision desktop agent built in Swift 6… listens 100% locally ($0 voice API fees), controls your Mac with your own API keys (BYOK)".
- **[FATO]** Dependência única de pacote: FluidAudio `from: "0.18.4", traits: []` — `Package.swift:15`.
  FluidAudio é Apache 2.0 (`README.md` "FluidAudio: Apache License 2.0").
- **[FATO]** Cérebro principal recomendado no README: Claude Haiku 5.5 (Anthropic direto ou via OpenRouter
  `anthropic/claude-haiku-5-5`); também GPT-6 Luna (OpenAI). Gemini Decision 2 é "optional helper only,
  not a supported main brain yet" (`README.md` Features).

## 2. Ciclo do agente — `Sources/Jarvis/Brain/JarvisOrchestrator.swift` (7.727 linhas)

É um monolito `@MainActor` (`JarvisOrchestrator.swift:255`). Estrutura em tiers:

### Entrada — `handleUserCommand(_:fromOpenSession:untrustedOrigin:)` `:1203`

- **[FATO]** Filtros baratos antes de qualquer coisa: comando de sono direto (`isDirectSleepCommand`) dorme
  imediatamente; fragmentos triviais de microfone aberto (`isTrivialOpenSessionNoise`: "or", "um", "Jarvis" pelado)
  são ignorados a $0 (`:1210-1218`, texto verificado).
- **[FATO]** Cancela trabalho anterior (`cancelActiveWork()` `:1255`), para TTS, limpa fila de steering,
  e só então dispara `runCommandPipeline` como `@MainActor Task` com `taskID` (`:1275-1300`).
- **[FATO]** Origem não-confiável (`untrustedOrigin: true`, p.ex. follow-up escrito pelo modelo) força
  `sessionWebTainted = true`; comando do usuário semeia hosts permitidos (`extractHosts`) (`:1268-1273`).
- **[FATO]** Consome percepção pré-aquecida especulativamente (`warmPerceptionTask`/`warmPerceptionMeta`,
  `matchingDraft`) se o usuário finalizou exatamente as palavras previstas (`:1240-1255`).

### Pipeline — `runCommandPipeline` `:1577`

1. **Tier 0 — fast-path local zero-LLM** (`tryLocalFastPath` `:3322`, comentário `:1610` "Zero-LLM Instant
   Local Fast-Path (<35 ms, $0)"): comandos instantâneos (abrir app/site, scroll ao vivo, atalhos de página,
   find, ditar) respondidos sem modelo. Se `fastPath.reply` existe, retorna em `:1620-1640`.
2. **Rota de provedor** (`resolveProviderRoute()` `:5900`): escolhe modelo por tier (`fast`/`vision`/`deep` —
   `LLMTypes.swift:4-6`: luna/haiku-5.5/custom; terra/haiku; sol/sonnet-5.5) e nível de esforço de raciocínio.
   Sem chave → erro com CTA para Settings (`:1647-1658`).
3. **Loop streaming Tier 1–3**: o LLM escreve passos `ActionStep` em stream; `LiveStreamBatchRunner`
   (`:4407`, `drainLoop` `:4472`) executa cada passo **assim que ele completa**, com cancelamento determinístico
   ("Zero Double-Execution & Zero Zombie Clicks", `:4270`). Cada passo passa por `SafetyGate` antes de agir
   (`executeBatch` `:4844`, `executeSingle` `:5208`).
4. **Verificação pós-ação**: hash de tela (OCR/`previousScreenHash`, `unchangedScreenStreak`), ROI pós-clique
   (`verifyPostClickROIChange` `:6185`), detecção de repetição (`repeatActionStreak`, `recentActionSignatures`),
   escalação para modelo deep quando trava (`Deep Model Escalation` no README).
5. **Undo**: `ActionJournal` (`Brain/ActionJournal.swift:668` linhas) registra efeitos reversíveis
   (`switchedFromApp`, `openedURL`, `typedText`, `replacedSelection`, `modifiedClipboard` `:16-22`) e expõe
   "undo all of that" + chip `↩ Undo`. `undoLastTask()` está em `JarvisOrchestrator.swift:577`.

### Interrupção e steering (tempo real)

- **[FATO]** `emergencyStop` (`:1446`), `sleepListening` (`:1481`), kill-switch por hardware via
  `InputInjector.startHardwareMonitor()` (tap de eventos CGEvent; README: `"STOP"`, `Option+Esc`, `Esc × 2`,
  ou mover o mouse).
- **[FATO]** `injectSteeringNote` (`:1319`): esclarecimento/redirecionamento **sem matar** a tarefa em curso —
  acorda um `wait_ms` ativo, mostra "Noted: …", e só faz triagem em segundo plano se houver chave de decisão.
  STOP explícito por voz → `emergencyStop` imediato.
- **[FATO]** Draft especulativo: enquanto o usuário ainda fala (~190 ms de pausa acústica), o Benson já prepara
  percepção + rascunho de LLM (`startSpeculativeDraft` `:747`, `warmTurn1Perception` `:1027`) e pré-abre
  app/site provável; se a fala final não casar, cancela tudo (`cancelSpeculativeDraft` `:1016`).

### Sessão e contexto

- **[FATO]** Compactação rolante de sessão com poda de screenshots expirados por TTL do cache
  (`compactAndPruneSession` `:3141`, chamado em `:1660-1670` quando `cacheTTLSeconds` expira).
- **[FATO]** Web-taint persistente na sessão: conteúdo não-confiável marca a sessão e restringe
  shell/AppleScript/CDP/fetch a hosts novos (`sessionWebTainted` `:1269`, detalhado em §5).

## 3. Aceleradores de decisão

Dois clients paralelos, mesma API interna (`JevVoiceTriage`, `JevChoiceResult`, `JevInjectionCheck`):
`Brain/JevClient.swift` (332 linhas) e `Brain/GeminiDecisionClient.swift` (354 linhas). Ambos **totalmente
opcionais**: sem chave no Keychain, retorno `nil` e o orquestrador segue o caminho normal.

### Jev (TypeSafe System One) — `JevClient.swift`

- **[FATO]** Endpoint `POST https://api.typesafe.ai/v1/systemone`, auth `Authorization: Bearer <key>`,
  header `TypeSafe-Danger-Zone-Images: true` quando há imagem (`:286-300`). Custo publicado no código:
  `$0.042 / 1M input, $0.00 output` (`:44-48`, `inputCostPerMillionUSD = 0.042`). Timeout 8 s/12 s via
  `LLMNetworking.makeHardenedSession`.
- **[FATO]** Quatro usos, um por método:
  1. `classifyVoiceUtterance` (`:66`) — triagem de microfone aberto: `state = {assistant_name, active_app,
     heard_speech}`; perguntas `noul` `addressed_to_assistant` e `wants_sleep`, modelo `jev-latest`.
  2. `screenForPromptInjection` (`:110`) — `noul` `has_injection` sobre texto externo (web/tela), truncado a
     4.000 chars, exige ≥24 chars.
  3. `locateUIElementBox` (`:145`) — `box` via modelo `jev-preview` + assets (`screen_img` JPEG base64),
     rect normalizado `[0,1]` com `confidence` (`buildVisionBoxRequestBody` `:215`).
  4. `chooseBestAXNode` (`:165`) — `choice` semântico sobre nós AX (máx. 40, títulos redactados), com critério
     explícito `none`.
- **[FATO]** Limiares (derivados): `isLikelySideChatter = addressedToJarvisProb < 0.25 && wantsSleepProb < 0.5`
  (`:10`); `wantsSleep = wantsSleepProb >= 0.78` (`:11`); `isSuspicious = injectionProb >= 0.72` (`:37`).
- **[FATO]** Defaults em falha: `addressedToJarvisProb ?? 1.0` (assume que é com o agente), `wantsSleep ?? 0.0`,
  `injectionProb ?? 0.0` — ou seja, falha de rede/parse **nunca bloqueia** o fluxo principal.
- **[FATO]** Parser tolerante: `extractNoul` clampa [0,1]; `extractBox` aceita `box` aninhado ou plano,
  exige `w,h > 0.001` (`:272-288`); `extractChoice` default de confiança 0,5.

### Gemini Decision 2 — `GeminiDecisionClient.swift`

- **[FATO]** Endpoint `POST https://generativelanguage.googleapis.com/v1beta/decisions`, auth
  `x-goog-api-key: <key>` (`:300-310`), modelo `gemini-decision-2`, custo `$0.10 / 1M input, $0 output`
  (`:13-14`). Em vez de `state`, usa campo **`input`** (`buildTextDecisionBody` `:210-218`).
- **[FATO]** Mesmas três perguntas do Jev (triagem, injeção, choice AX, máx. 40 elementos, truncado a 6.000
  chars na injeção) **mais áudio nativo**: `classifyVoiceUtterance` aceita WAV 16 kHz real do microfone
  (44 B–4 MB) para detectar tonalidade (`:100-135`), com cache de formato de fio
  (`FormatCache`: `contentBlocks` → `inlineDataParts` → `textOnly`, cooldown de 600 s após 3 rejeições
  consecutivas só-texto, `:24-86`) e fallback só quando o servidor responde **400** (`:250-270`).
- **[FATO]** Reusa os parsers do Jev (`extractNoul`/`extractChoice` delegam a `JevClient` `:235-243`);
  `parseDecisionsJSON` lê `usageMetadata` (padrão Gemini) antes de `usage` (`:220-233`).

### Como entram no ciclo (`JarvisOrchestrator.swift`)

- **[FATO]** Prioridade: Gemini primeiro, Jev depois — `runDecisionTriageIfEnabled` (`:6073-6105`) chama
  Gemini com áudio; se retornar `nil`, tenta Jev só-texto. Chave lida do Keychain a cada turno
  (`:2089-2091`, `:1342-1344`).
- **[FATO]** Triagem só em sessão de microfone aberto (`fromOpenSession && !untrustedOrigin`, `:1664`);
  resultado `isLikelySideChatter` pula o turno sem tocar o LLM principal; `wantsSleep` dorme.
- **[FATO]** Loop de escolha AX (`:7607-7622`): Gemini `chooseBestAXNode` → se `nil`, Jev idem — só quando
  matching exato de texto/OCR falha.
- **[FATO]** Tela de injeção (`:7629-7645`): Gemini primeiro, Jev depois; uso contabilizado em
  `recordGeminiDecisionUsage`/`recordJevUsage` (`:7583-7600`) com custo estimado de tokens de entrada.
- **[FATO]** Prewarm de conexão em provider ativo (`prewarmActiveProvider` `:389-405`).
- **[INFERÊNCIA]** O desenho "acelerador opcional com fallback silencioso para nil" é a parte mais copiável
  do Benson para o Versailles: nenhum caminho depende de decisão; ela só acelera/substitui julgamento caro.

## 4. Mira na tela — `Hands/ScreenVisionEngine.swift` (3.328 linhas) + `Hands/AccessibilityEngine.swift`

### Captura

- **[FATO]** `ScreenCaptureKit` via `SCStream` persistente em ring buffer zero-copy (`LiveRingStreamOutput`
  `:321`, `startLiveBuffer` `:555`): 2 FPS ocioso acordado → boost dinâmico para 12 FPS agindo/settling
  (`setActingHighFPS` `:660`). Comentário `:553`: "~8 MB RAM while awake -> ~1 ms grab!".
- **[FATO]** Eventos `.idle` do SCStream confirmam "tela não mudou" sem OCR/JPEG (zero trabalho ocioso)
  (`isScreenConfirmedUnchanged` `:489`); hash rápido de display para diff (`currentRingHash` `:2630`).
- **[FATO]** Retarget automático para o display que contém janela ativa/cursor (`retargetLiveDisplayIfNeeded`
  `:908`); filtro atualizável sem recriar stream (`refreshLiveFilter` `:1137`).
- **[FATO]** Captura sob demanda: contexto ativo, janela ativa, crop Retina 1:1 de 640×640 em retries ou
  consultas "this" (`captureActiveContext` `:1488`, crop `:1885`), dimensões preservando aspecto
  (`aspectPreservingPixelSize` `:503`), screenshot fria de fallback via `SCScreenshotManager`-equivalente
  (`:2649`).

### OCR e ancoragem

- **[FATO]** `VNRecognizeTextRequest` (Vision) em linha única por captura (`recordOCRSnapshot` `:1251`,
  `textLineRects` `:2409`); `findSubstringRect` com OCR rápido primeiro e request completo depois (`:2453`);
  `detectRectangleRect` para alvos visuais (`:2549`).
- **[FATO]** Redação de imagem reusando as mesmas observações OCR (sem OCR duplo):
  `redactImageUsingObservations` `:1362`, `redactWithDirtyROI` `:1446`, `applyMasksAndReencode` `:2114`.
- **[FATO]** Espera de assentamento após ação (`waitForScreenSettle` `:2198`, `waitForScrollSettle`
  `:2326`) — o ciclo não age sobre frame velho.

### Árvore AX — `AccessibilityEngine.swift` (2.100+ linhas)

- **[FATO]** BFS com filas de prioridade por rank de papel (6 buckets FIFO, `:897-945`): coleta nós da
  janela focada + raízes de overlay/menubar (`collectOverlayRoots` `:824`), com teto de elementos.
- **[FATO]** Hit-test no ponto (`hitTestElementDetailed` `:1337`), leitura de seleção/clipboard sob política
  (`shouldReadSelectionContext`/`shouldReadClipboardContext` no orquestrador `:6246-6265`), walker de menu
  nativo com invocador direto (`ax_menu`, `:1500-1622`), `press`/`setValue`/`backgroundPress` (`:1675-1856`).
- **[FATO]** Campos seguros e apps bloqueados nunca entram no snapshot: `captureSecureFieldRects` `:1251`,
  `blockedAppReason` `:2062`, `computeBlockedApplications` na visão (`ScreenVisionEngine:2662` — "NEVER
  captured in live SCStream frames or screenshots" dos apps excluídos do Privacy Shield).
- **[FATO]** Fallback de mira em cascata no orquestrador: texto exato AX → OCR snap → Jev `box` → choice semântico
  de decisão (`:5575-5596` box Jev com rects seguros mascarados; `:7607-7622` choice AX).

## 5. Segurança e privacidade

### `Security/SafetyGate.swift` (1.130 linhas)

- **[FATO]** portão de OS em Swift "cannot be bypassed by LLM prompt injection" (`:46-55`, docstring).
  Estrutura `SafetyRisk {reason, summary, preview, hardBlocked, targetRect, allowSessionRemember,
  fullPayload}` (`:6-43`).
- **[FATO]** Hard-blocks (recusa mesmo sem confirmação por voz): roubo de credenciais — padrões
  `secret dump-keychain`, `.ssh/id_`, `.aws/credentials`, `.kube/config`, cookies de navegador,
  tampering das próprias defaults (`com.kenveroworks.benson.byok`, `jarvis.confirmdestructive`
  etc., `:76-103`); auto-interação com a própria UI; diálogos de segurança do macOS; esquemas de URL inseguros.
- **[FATO]** Allowlist silenciosa de shell somente-leitura (`ls, pwd, date, uptime, cal, df, sw_vers,
  whoami, echo, wc, which` `:108-110`) **apenas** sem web-taint e sem metacaracteres. Substring perigosa
  (`|sh`, `.ssh`, `.env`…) bloqueia (`:113-…`).
- **[FATO]** Confirmação com timeout de 15 s (`confirmationTimeoutSeconds` `:59`), allowlist "esta sessão"
  chaveada por SHA-256 de `(reason|summary|payload)` (`sessionAllowKey` `:67-72`) — mas **nunca** para
  payloads web-tainted/alto privilégio (`allowSessionRemember=false`, `:17-19`).
- **[FATO]** Normalização anti-ofuscação (aspas, barras, continuações AppleScript) antes do matching (`:50-52`);
  avaliação usa títulos/apps/bundle IDs reais resolvidos pelo AX, não rótulos do LLM (`:54`).

### `Security/PrivacyRedactor.swift` (496 linhas)

- **[FATO]** 100% local, prefilter O(n) de bytes ASCII (~50 ns, zero falsos-negativos reivindicados) que pula
  ~99,5% do texto de UI (`:9-15`, `scanSecretHint` `:88-…`).
- **[FATO]** Regex única fundida em 1 passada: PEM, URLs credenciadas, chaves `sk-…` (OpenAI/Anthropic/
  OpenRouter/Stripe), tokens GitHub/GitLab/HF/npm/PyPI/Google/Vercel/AWS/Slack/Groq/xAI, headers
  `Bearer/Basic`, JWTs, SSN (`fusedSecretRegex` `:21-47`).
- **[FATO]** Scanner Luhn de cartão (gated em ≥13 dígitos) (`:49-51`, docstring `:12`).
- **[FATO]** Helper de OCR em passada única (`redactImageWithObservations`) elimina OCR duplo (`:13`).
- **[FATO]** Chaves BYOK só no Keychain: serviço `com.kenveroworks.benson.byok`, contas
  `openai_api_key`, `anthropic_api_key`, `custom_api_key`, `jev_api_key`, `gemini_decision_api_key`,
  `groq_api_key` (`KeychainStore.swift:20-32`).

## 6. Pilha de voz (`Audio/`)

Modo selecionável `STTProviderMode` (`CloudSTTClient.swift:9-16`): `appleLocal`, `earlybird`, `parakeet`,
`openAI`, `groq`. Todos os locais são $0; cloud só refina transcrição (reusa chave já salva).

| Peça | Arquivo | Fato verificado |
|---|---|---|
| Earlybird-29M | `Audio/EarlybirdEngine.swift` (3.447 l) | Streaming trigger rápido: updates a cada 80 ms (1.280 amostras), palavras com confiança por palavra (`:15-45`); Montaigne/Moonshine família, MIT (`README` licença Earlybird/Moonshine) |
| Parakeet Ultra (ANE) | `Audio/ParakeetLocalSTT.swift` (857 l) | `parakeet-tdt-0.6b-ultra` via FluidAudio CoreML/ANE, int8; actor serializado evita dupla alocação (~600 MB), `unload` libera p/ ~45 MB idle (`:36-45`); variante inglês v2 separada (`:7-33`) |
| Apple Speech | `Audio/ModernSpeechEngine.swift` (318 l) | `SpeechAnalyzer` macOS 26+ (`@available(macOS 26.0,*)` `:20`), fallback macOS 14–15 automático; $0 |
| Silero VAD | `Audio/SileroVADController.swift` (470 l) | `FluidAudio.VadManager` CoreML; carrega **só** de cache local na abertura (zero downloads silenciosos), download explícito em Settings; estado lock-free p/ não bloquear o tap de áudio (`:8-15`); fallback VAD RMS com histerese |
| Smart Turn v3.2 | `Audio/SmartTurnController.swift` (543 l) | CoreML ~16 MB, opt-in/off default, prosódia de fim de turno sobre últimos 8 s/128k amostras 16 kHz, `p >= 0.5` = terminou; falha aberta (`nil`) → timers de silêncio (`:7-15`) |
| LocalVQE (AEC) | `Audio/SpeechEnhancerController.swift` (841 l) | `FluidAudio.LocalVqeManager` v1.3 realtime 16 ms, CPU-only, opt-in; cancelamento de eco usando loopback do áudio do sistema (Core Audio Process Tap, macOS 14.2+); 0% CPU desligado/sem fone/RMS de referência < 0,002 (`:14-25`) |
| Speaker ID | `Audio/SpeakerVerifierController.swift` (929 l) | `wespeaker_v2` ~8 MB opcional macOS 15+; guarda só fingerprint ~1 KB, zero áudio cru (README) |
| Cloud refine | `Audio/CloudSTTClient.swift` (376 l) | OpenAI `gpt-4o-mini-transcribe` ou Groq `whisper-large-v3-turbo` (~150–300 ms) como refinamento opcional (`:13-16`) |
| Orquestração de áudio | `Audio/WakeAndSTTManager.swift` (5.156 l) | Ring buffer PCM 16 kHz potência-de-2 (262.144 amostras ≈ 16,4 s, 512 KB) `:18-40`; wake word, sessão aberta, barge-in, dictation ao vivo |
| TTS offline | `Audio/DarianTTSPlayer.swift` (635 l) | Binários standalone Darian Voice (pico/nano/clear, 24 kHz mono) **não empacotados no git** — colocados manualmente em `Resources/Darian/` (`:1-33`, README "optional offline voice replies") |
| Loopback sistema | `Audio/SystemAudioLoopback.swift` (518 l) | Captura de áudio do sistema p/ referência de cancelamento de eco e "escuta" sob demanda (orquestrador `:6211`) |

- **[FATO]** Filosofia consistente: tudo opt-in com download explícito, zero bytes de RAM/CPU quando desligado,
  falha aberta para o mecanismo simples anterior (padrão repetido em Silero, Smart Turn, LocalVQE, Parakeet).

## 7. Servidor MCP — `MCP/JarvisMCPServer.swift` (814 linhas)

- **[FATO]** MCP stdio zero-dependência em Swift puro, protocolo `2024-11-05`, servidor `benson-macos`
  v0.5.0 (`:7-16`). Lançado com `Benson --mcp` (README "Hardened MCP server").
- **[FATO]** Loop NDJSON com teto de 4 MB/linha (erros `-32600` sem travar), leitura em fila de background
  bombeando `RunLoop.main` para não dar deadlock em handlers `@MainActor` (`:20-35`, `:56-115`).
- **[FATO]** 10 ferramentas `benson_*` (aliases legados `jarvis_*` ainda aceitos): `desktop_context`,
  `screenshot`, `click`, `type`, `hotkey`, `scroll`, `open_app`, `open_url`, `web_search`, `fetch_url`
  (`tools/list` `:188-189`, handlers `:636-741`). Todas passam pelo `SafetyGate`/Privacy Shield do app.
- **[FATO]** Métodos JSON-RPC: `initialize`, `tools/list`, `tools/call` (dispatch `:175-560`).

## 8. O que vale copiar como ideia

1. **[INFERÊNCIA]** Acelerador de decisão opcional e degradável: nil sem chave, fallback silencioso,
   limiares conservadores no código (0,25/0,78/0,72), Gemini-com-áudio → Jev-texto como cascata.
2. **[INFERÊNCIA]** Tier 0 zero-LLM + pipeline streaming passo-a-passo: comandos instantâneos locais e
   execução enquanto o modelo ainda escreve — diretamente alinhado à meta "<1 s" do Plano.
3. **[INFERÊNCIA]** Percepção especulativa durante a fala (prewarm + draft-cancel) e steering sem reiniciar.
4. **[INFERÊNCIA]** Ring buffer SCStream com `.idle` zero-work + boost 12 FPS agindo; settle-wait antes de agir.
5. **[INFERÊNCIA]** SafetyGate de OS (não de prompt) com hard-blocks, web-taint persistente e confirmação com
   timeout — ideia central a reimplementar no Versailles (Vauban).
6. **[INFERÊNCIA]** Voz toda opt-in, sem downloads silenciosos, falha aberta em camadas (Silero→RMS,
   SmartTurn→silêncio, Parakeet→Earlybird), 0% CPU quando desligado.
7. **[INFERÊNCIA]** Diário de ações reversíveis (`ActionJournal`) como base do undo no VersaillesCore.

## 9. O que é código MIT reaproveitável (com atribuição)

- **[FATO]** Repositório MIT (Copyright © 2026 Kenvero, `LICENSE`). Reuso exige manter o aviso de copyright
  e o texto da licença em cópias substanciais.
- **[INFERÊNCIA]** Candidatos naturais (reimplementar a ideia, não colar o monolito):
  `JevClient.swift`/`GeminiDecisionClient.swift` (parsers `extractNoul/Choice/Box`, FormatCache de áudio),
  `PrivacyRedactor.swift` (regex fundida + prefilter ASCII + Luhn), `SafetyGate.swift` (padrões hard-block e
  allowlist), `KeychainStore.swift`, `JarvisMCPServer.swift` (loop stdio + teto de linha), cabeçalhos de
  `SmartTurnController`/`SileroVADController` (política de download verificado por SHA-256).
- **[FATO]** Dependências com licenças próprias a respeitar: FluidAudio Apache 2.0; Earlybird-29M/Moonshine
  MIT; Smart Turn v3.2 BSD-2-Clause (declarado em `SmartTurnController.swift:7`); Darian Voice MIT mas
  binário externo não versionado.
- **[INFERÊNCIA]** O `JarvisOrchestrator.swift` (7.727 l) e `WakeAndSTTManager.swift` (5.156 l) são
  anti-referência de fatoração: monolitos `@MainActor` difíceis de portar. Copiar padrões, não arquivos.
