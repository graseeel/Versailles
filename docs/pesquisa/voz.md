# Voz — pilha, modelos locais e tempo real (19/12/2026)

Convenções: **[FATO]** = fonte citada (código Benson, docs oficiais ou medição publicada);
**[INFERÊNCIA]** = minha avaliação. Preços em USD; datas de verificação ao lado das fontes.

## 1. STT local — o que existe e quanto custa em bytes

### No Benson (verificado no código — detalhe em `benson.md §6`)

- Era local padrão: Earlybird-29M (streaming, MIT/Moonshine), Parakeet Ultra ANE
  (`parakeet-tdt-0.6b-ultra`, ~600 MB classe, descarregável só com ação explícita), Apple Speech
  (SpeechAnalyzer macOS 26, fallback 14–15). Cloud = refinamento opcional (`gpt-4o-mini-transcribe`,
  `whisper-large-v3-turbo`), nunca caminho único.

### Panorama 2026 (fontes primárias)

| Engine | Runtime | Tamanho | Idiomas | Velocidade/qualidade **[FATO]** |
|---|---|---|---|---|
| **Apple SpeechAnalyzer** (macOS 26+) | sistema (assets gerenciados pelo macOS) | 0 no app | locales do macOS | ~0,036 RTF medido; 6 min de áudio em ~13–16 s num M4 Air; modelo roda em daemon do sistema (~19 MiB no processo) (Scribed Care, Qiita) |
| **WhisperKit** (Argmax OSS) | CoreML/ANE | Tiny 77 MB … Large-v3 1,6 GB; **Large-v3 Turbo 626 MB recomendado** | 99 | 48 s/58 s para 48 s de áudio em M2 Max (ANE/GPU) — Qiita; `WhisperKit` sem modelo baixa "the recommended model for the device" automaticamente (README oficial) |
| **FluidAudio Parakeet** | CoreML/ANE | v3 ~477–494 MB; **Ultra ~595 MB** (int8); Redux ~220 MB (iOS 18+/macOS 15+); EOU streaming 120M | 25 europeias (+ja no v3); v2 inglês | ~120× realtime em M4 Pro (1 min ≈ 0,5 s); Ultra melhor que v3 em todos os benchmarks (LibriSpeech test-other 3,81 vs 4,12% WER); pico ~125–255 MiB RSS (FluidAudio docs/Korean measurements) |
| **Moonshine** (UsefulAI) | onnx/CoreML | Tiny ~29 MB; Base ~107 MB; streaming Tiny 33 MB / Small 105 MB / Medium 202 MB | 10 (básico)/inglês | RAM 60 MB (Tiny) … 380 MB (Medium streaming) (tabela de variantes publicada) |
| **sherpa-onnx** (multiformato) | ONNX CPU | Moonshine 44–142 MB; SenseVoice ~890 MB; Cohere ~2,9 GB | varia | CPU-only; nicho de Macs com pouca RAM / russo (GigaAM) / chinês (ScribeCare) |
| **Parakeet EOU / Nemotron streaming** (FluidAudio) | CoreML | 120M / 0,6B | streaming com chunks 160–2240 ms | Detecção de fim de enunciação embutida — EOU variants 160/320/1280 ms (FluidAudio Models.md) |

- **[FATO]** WhisperKit expõe **`recommendedModels()` → `ModelSupport`** ("Get locally recommended models
  for current device", DeepWiki) e baixa o modelo recomendado automaticamente quando nenhum é passado
  (README do WhisperKit). É o precedente direto do onboarding ideal do Versailles: detectar hardware
  e baixar o modelo certo **sem o usuário escolher tamanho**.
- **[FATO]** Parakeet via FluidAudio/Argmax: v2 476 MB "9x faster than Whisper Large v3 Turbo… slightly
  higher accuracy" para inglês; v3 494 MB mesmas velocidades com 25 idiomas (Argmax docs). Sobre
  Neural Engine, o Parakeet Unified mede **0,46 W / 14–37 ms** vs **2,69 W / 46–53 ms** em GPU
  (`powermetrics`, M5) — ~6× menos energia, ~1,5–3× mais rápido (Sotto).
- **[FATO]** SpeechAnalyzer tem limites: sem diarização e sem detecção de idioma (precisa fixar o locale
  antes; um projeto japonês usa WhisperKit para detectar e FluidAudio para diarizar).

### TTS

- **[FATO]** Benson: **Darian Voice** (binários standalone, pico/nano/clear, 24 kHz) **não versionados
  no git** — a UI exige colocado manualmente em `Resources/Darian/` (MIT; `DarianTTSPlayer.swift:1-33`).
  Como fallback de sistema existe **AVSpeechSynthesizer** (nativo, $0, offline no macOS).
- **[INFERÊNCIA]** Para o Versailles: AVSpeechSynthesizer como base imediata ($0, zero download) e
  modelo neural local (ex. Kokoro/Piper/KittenTTS via sherpa-onnx/FluidAudio) como upgrade opt-in —
  nenhum dos dois precisa de rede. **[FATO]** Nenhuma fonte primária de TTS 100% local em Swift além do
  AVSpeechSynthesizer apareceu na pesquisa; tratar como lacuna a prospectar, não como fato.

## 2. STT por API (cloud) — preços e latência

| Provedor | Modelo | Preço **[FATO]** | Latência/fato |
|---|---|---|---|
| OpenAI | `gpt-4o-mini-transcribe` | ~$0,006/min (estimativa de mercado, out/2026 — Forasoft) | refinamento típico 150–300 ms (Benson) |
| Groq | `whisper-large-v3-turbo` | ~$0,0000x/min (promocional) | idem |
| Deepgram | Nova-3 streaming | **$0,0077/min** ($0,0048 promo); Flux EN idem, com **turn-detection embutida** em vez de VAD separado | melhor opção citada para agentes em 2026 (Forasoft) |
| Google | `gemini-transcribe-live-1` | por token (Live API) | 88 idiomas, 1.000 termos de vocabulário custom (Google Live docs) |

- **[FATO]** Deepgram Flux "folds end-of-turn detection into the transcriber, which fixes the interruption
  problem that wrecks most cascaded pipelines" (Forasoft) — quando o STT já decide fim de turno, a
  cascata inteira simplifica.

## 3. Speech-to-speech em tempo real (STS) — quando o "ouvir e falar junto" vale

Dois modos de interação de fato em 2026 **[FATOS]** (Google Live docs, tabelas comparativas):

| Família | Modos | Exemplos | Áudio | Sessão |
|---|---|---|---|---|
| **Turn-based com VAD + barge-in** | VAD automático/manual/híbrido; interrupção cancela geração e descarta function calls pendentes | Gemini Live 1 (GA); OpenAI Realtime (`server_vad`/`semantic_vad`) | Gemini: PCM 16 kHz in / 24 kHz out; OpenAI: 24 kHz ou G.711 | Gemini ~10–15 min (resumption token 2 h); OpenAI até 60 min |
| **Full-duplex** | Ouve e fala simultaneamente, backchannels, sem VAD customizável | **Gemini Live Duplex 1** (`gemini-live-duplex-1`, v1beta, envelope/1 FPS de visão contínua; caps 1/10/25/50 sessões) · **OpenAI GPT-Live-1** (GA set/2026) | Gemini Duplex: vídeo 1 FPS contínuo; GPT-Live: PCM 24/16 kHz | GPT-Live: $0,05/min por segundo + backend separado |

- **[FATO]** **Preços**: OpenAI Realtime `gpt-realtime-2.1` **$32 in / $0,40 cached / $64 out por 1M
  tokens de áudio** (mini $10/$20) → ~$0,06–0,11/min com cache, até $0,18–0,46/min sem cache;
  Gemini Live **$3 in / $12 out por 1M** (~$0,005+$0,018/min); GPT-Live **$0,05/min** + backend.
  Deepgram Voice Agent (cascata gerenciada): $0,075/min Standard.
- **[FATO]** **Latência até o primeiro áudio** (Artificial Analysis, 19/11/2026): GPT-Realtime-2.1 High
  1,21 s; GPT-Live-1 1,34 s; Gemini 3.8 Live 1,18 s. Um teste de fornecedor (Stream, jan/2026, modelos
  antigos + vídeo) mediu OpenAI 0,39 s vs Gemini 3,06 s — **os dois testes discordam** porque transporte
  (WebRTC vs WebSocket) e entrada de vídeo mudam tudo. Não existe "latência do provedor" sem contexto.
- **[FATO]** O Freefall usa **Gemini Live Duplex** como modo "Live" opcional (`freefall.md §4`): ouve e
  fala ao mesmo tempo, barge-in natural. É um modo à parte do loop planejar→agir, não um substituto.

### Meio-duplex vs full-duplex para computer use

- **[INFERÊNCIA]** Para computer use, o modo turn-based meio-duplex (fala → transcreve → planeja → age →
  fala o resultado) é o correto por construção: o agente **não pode agir enquanto o usuário está falando**
  sem apagar plano em andamento — e o kill-switch por voz/mouse precisa de silêncio de saída para ser
  audível. Full-duplex (Duplex/GPT-Live) serve para conversa contínua e coaching, não para ação no desktop.
- **[INFERÊNCIA]** Barge-in no nosso desenho = `response.cancel` + truncamento de áudio já tocado
  (protocolo documentado da OpenAI Realtime: `conversation.item.truncate` com `audio_end_ms` exato) —
  se um dia montarmos uma camada STS, esse par de eventos é o contrato mínimo.

## 4. AEC, VAD, turn-taking e wake word

- **[FATO]** **VAD em dois estágios** é o padrão do Benson: palavra-gatilho rápida (Earlybird, 80 ms de
  hop) dispara a sessão; Silero VAD (CoreML via FluidAudio, carregado **só do cache local**, zero download
  silencioso) decide atividade; **Smart Turn v3.2** (~16 MB, opt-in) decide fim de turno por prosódia
  sobre 8 s de áudio e **falha aberta** para timers de silêncio (ver `benson.md §6`).
- **[FATO]** **AEC (cancelamento de eco)**: LocalVQE v1.3 do FluidAudio (realtime 16 ms, CPU-only, opt-in)
  usa o loopback do áudio do sistema (Core Audio Process Tap, macOS 14.2+) como referência; 0% de CPU
  quando desligado ou sem fone conectado. Em telefonia, a ausência de AEC faz o LLM ouvir a si mesmo e
  travar em loop (Forasoft, "pitfall #1") — no desktop, o microfone pode captar o TTS e virar falso turno.
- **[FATO]** **Barge-in por desenho do Versailles**: em vez de esperar o ecossistema STS, o mic **fica
  mudo** enquanto o TTS fala (meio-duplex por construção) e o stop por voz/mouse/teclado é tratado como
  evento físico (`Option+Esc`, `Esc×2`, movimento de mouse — Benson hardware monitor) — a versão "desktop"
  do barge-in, sem depender de detecção de voz sobre a própria voz.
- **[INFERÊNCIA]** Sem AEC dedicado, qualquer modo "escuta enquanto fala" (full-duplex ou dictation
  enquanto TTS toca) exige LocalVQE-equivalente; com mic-mudo-durante-TTS esse requisito some. É o
  desenho mais simples que fecha tempo real sem STS.

## 5. Onboarding ideal de voz (a lição do Soto)

Evidência de três produtos independentes, mesmo padrão:

1. **[FATO]** Sotto (evertjr/Sotto): "The app recommends a model based on your hardware during onboarding"
   — tabela com 11 modelos (Whisper Tiny 39 MB … Large v3 1,5 GB; Parakeet v2/Ultra ~600–630 MB;
   Phonon-2 360 MB) baixados no primeiro uso.
2. **[FATO]** speaktype PR #96: `DeviceCapability` detecta família do chip + geração, núcleos de
   performance, presença de Neural Engine e RAM via `sysctl`, deriva **tier 0–1**; recomendação com
   pontuação por caso de uso (ditado/balanceado/transcrição), headroom de RAM e penalidade para Intel
   sem ANE; UI mostra "Apple M3 Pro · 18 GB · Neural Engine".
3. **[FATO]** Otonota: preset por memória — **8 GB lite** (engines embutidos + Whisper large-v3 +
   Qwen3.5 2B), **16 GB balanced** (+ modelos Pro médios), **24 GB+ max** (14B+); a lista de engines só
   mostra o que cabe, e há estimativa de orçamento de memória no pico.
4. **[FATO]** WhisperKit já faz a metade disso: `recommendedModels()` + auto-download do recomendado.

### Desenho recomendado para o Versailles **[INFERÊNCIA]**

1. Detectar chip/RAM/ANE/sistema na primeira tela (`HardwareProfile`).
2. Recomendar **um** modelo a baixar (p.ex. Parakeet Ultra ~595 MB se ANE+RAM folgam; Whisper
   large-v3-turbo 626 MB se precisa de idioma fora das 25; Tiny embutido ou SpeechAnalyzer macOS 26
   se RAM é curta) — baixar **só** esse, com progresso e SHA-256; SpeechAnalyzer entra como "zero
   download" quando disponível.
3. Mostrar por que ("Neural Engine capaz · 16 GB · inglês+português") e permitir trocar depois em
   Ajustes; nunca baixar modelo silenciosamente (lição de política do Benson: todo download é explícito).

**[FATO]** Nenhuma fonte pública descreve o onboarding interno específico do "Soto" com mais detalhe
que as três acima; a recomendação por hardware está documentada nos READMEs citados.
