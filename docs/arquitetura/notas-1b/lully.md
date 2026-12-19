# Notas 1b — Lully (áudio + speech)

## Entregue

- **Áudio (Mac):** `EngineAudioInput` (AVAudioEngine, tap → chunks PCM16 16 kHz mono
  por padrão, RMS via `RMSLevel`, permissão via `AVCaptureDevice`, `stop()` imediato
  para barge-in) e `EngineAudioOutput` (AVAudioEngine + `AVAudioPlayerNode`,
  conversão de formato, `stop()` descarta a fila). Ambos sem hardware em testes:
  o caminho file-fed compartilha `PCMDataEncoder`/`PCMBufferDecoder`.
- **Speech Apple (Mac):** sessão `SpeechAnalyzer` + `SpeechTranscriber`
  (macOS 26+, guarda `@available` + runtime) em `AppleSpeechSession`, provider e
  TTS `AVSpeechSynthesizer` (`AppleSpeechProvider` / `AppleTextToSpeechProvider`).
  `finishInput()` finaliza a utterance e mantém o stream aberto; `cancel()`
  libera o analyzer. Locales padrão `pt-BR`/`en-US` com normalização BCP-47.
- **Speech OpenAI-compatível (Providers):** STT por upload multipart de WAV em
  `/v1/audio/transcriptions` (buffer por utterance, um transcript final) e TTS
  streaming em `/v1/audio/speech` (`response_format=pcm`, chunks PCM16 24 kHz mono).
  Erros HTTP viram `VersaillesError.http` com preview redigido; chave só via
  `Secret`. WAV/multipart em `WAVEncoder.swift`.
- **Fakes:** `FakeOpenAISpeechToTextProvider`, `FakeBufferingSpeechSession` e
  `FakeOpenAISpeechTextToSpeechProvider` em `VersaillesTestSupport/Fakes/Speech/`,
  com gravação de chunks/requests para asserts de contrato.
- **Testes:** `RMSLevelTests`, `AppleSpeechTypesTests`, `RequiresTCCTests`
  (skip sem grant de Microphone — esperado via SSH), `OpenAISpeechProviderTests`
  e `WAVAndMultipartTests` (transport fake, sem rede/hardware).

## Pedidos de contrato (para Mansart/Le Vau)

1. **`VersaillesMac` → `VersaillesProviders` no `Package.swift`.** Hoje o target
   Mac não depende de Providers, então as conformidades concretas a
   `SpeechToTextProvider`/`TextToSpeechProvider` ficaram como adapters finos em
   `Sources/VersaillesProviders/Speech/AppleSpeechAdapters.swift` sobre os tipos
   puros do Mac (métodos idênticos ao contrato). Se Mansart autorizar a
   dependência, os adapters podem ser absorvidos pelas classes Apple e o arquivo
   removido. **Não alterei o `Package.swift` por conta própria** — fica como
   pedido registrado aqui.
2. **`@available(macOS 26)` no STT Apple:** o deployment target é macOS 14 e o SDK
   local é 27; `SpeechAnalyzer` exige macOS 26+. As classes ficaram atrás de guarda
   de disponibilidade; em SOs anteriores o registro deve omitir o provider Apple
   (o OpenAI-compatível segue disponível).
3. **`Synchronization.Mutex` não usado:** exige macOS 15+; estado compartilhado usa
   `NSLock` encapsulado em helpers síncronos (`withState`), pois o SDK 27 proíbe
   `NSLock` em contexto async direto.

## Verificação

- `swift build -Xswiftc -warnings-as-errors` (scratch `~/.versailles-build/lully`):
  **Build complete!**
- `swift test` filtrado aos testes 1b: **todos passam** (OpenAI speech, WAV/multipart,
  fakes, RMS, locales, RequiresTCC com skip).
- Suíte completa: 1 falha **pré-existente** fora do escopo 1b em
  `SecretAndRedactorTests.redactorMasksSchemeNamesUsedAsAssignmentOrHeaderFields`
  (16 issues) — não toca áudio/speech; registrada para o dono de
  `VersaillesCore/Logging`.
- Testes que exigem Microphone/TCC rodam só via `VersaillesTestHost` na sessão
  Aqua após grant do Gabriel (`docs/arquitetura/testhost.md`); aqui apenas
  auto-pularam por `guard`.

## Correção SIGTRAP em `PCMDecodingTests.decodeAndConvert`

- **Causa:** `AnalyzerInput(buffer:)` dispara `EXC_BREAKPOINT/SIGTRAP` com buffers
  `pcmFormatFloat32` (interleaved ou não) neste SDK; o formato recomendado por
  `SpeechAnalyzer.bestAvailableAudioFormat` é `pcmFormatInt16` 16 kHz mono
  interleaved. O teste e o caminho live podiam entregar float32 ao analyzer.
- **Correção:** `PCMBufferDecoder` normaliza sempre para `pcmFormatInt16`
  interleaved na taxa/canais do alvo (`safeAnalyzerFormat`), e
  `AppleSpeechSession` prepara o analyzer nesse formato seguro. O teste foi
  estendido para cobrir chunk float32 de contrato.
- **Validação:** `PCMDecodingTests` passa local e em Aqua; a suíte
  `VersaillesMacTests.xctest` inteira roda em Aqua via
  `versailles-testhost run -- xctest …` sem trap (72 testes, 1 falha alheia
  pré-existente: `ScreenCaptureKitSourceTests.screenCaptureKitStreamsFirstFrameThenHonorsCancellation` timeout).

## Correções da revisão Dangeau (achados 1–10)

Reprodução pelas sondas P1–P6/Q1–Q4 (`~/work/versailles-dangeau/`) antes de
corrigir; cada achado tem teste de regressão
(`Tests/VersaillesMacTests/Speech/DangeauRegressionTests.swift`,
`Tests/VersaillesProvidersTests/Speech/DangeauRegressionTests.swift` e os
testes de arquivo/TTS sem TCC em `RequiresTCCTests.swift`).

1. **`AppleSpeechSession.finishInput()` travava.** Causa: `finalizeAndFinish…`
   era chamado sem fechar o stream de entrada; o finalize só retorna após
   end-of-input. Correção: fecha o `inputContinuation` **antes** do finalize,
   roda o finalize sob timeout configurável (`finalizeTimeout`, padrão 10 s →
   `VersaillesError.providerUnavailable`), drena a task de análise e, para o
   próximo enunciado, cria `SpeechAnalyzer`/`SpeechTranscriber` **novos** e
   preparados (um analyzer finalizado não reinicia — o restart trava). O fim
   do enunciado N rotaciona a identidade no momento em que o final é emitido,
   para um final atrasado nunca nascer com o ID de N+1. `cancel()` captura o
   analyzer sob lock (nada de `self.analyzer` fora do estado) e aguarda as
   tasks. Teste: transcrição de arquivo com 1 e **2 enunciados** na mesma
   sessão (P5) em Aqua.
2. **TTS Apple nunca terminava; `stopAll()` não encerrava o stream.** Causa: o
   término dependia do buffer sentinela de fim de stream, que não chega neste
   SO. Correção: cada síntese tem uma `ActiveSynthesis` própria
   (sintetizador + continuation + delegate retido); o stream termina por
   `didFinish` do delegate, por `stopAll()` ou pelo cancelamento do
   consumidor — exatamente uma vez (`finish()` idempotente sob lock). Cada
   síntese é independente: terminar uma não para as outras (rachado 10).
   Testes: enunciado curto termina sozinho; `stopAll()` no meio de fala longa
   encerra o stream na hora (P6/P6b), em Aqua.
3. **Conformidades.** `VersaillesMac` já depende de `VersaillesProviders` no
   `Package.swift` atual; `AppleSpeechProvider`/`AppleTextToSpeechProvider`
   conformam direto aos protocolos congelados (os adapters da Fase 1b foram
   absorvidos na Fase 2 e removidos). Teste de compilação concreto→protocolo
   + registro em `ProviderRegistry` em `AppleConformanceRegressionTests`.
4. **Estéreo intercalado corrompido (P1)** em `PCMDataEncoder.data`,
   `PCMBufferDecoder.decode` e `EngineAudioOutput.decode` (indexavam
   `channelData[ch][i]` ignorando `isInterleaved`). Correção: novo
   `PCMBufferAccess` — único lugar que sabe ler/escrever samples respeitando
   intercalação; os três caminhos (e o tap do `EngineAudioInput`) passam por
   ele, com mixagem para mono na conversão de canais. Teste com estéreo real
   intercalado e não-intercalado.
5. **`EngineAudioInput` vazava no restart e no stop-durante-start.** Correção:
   slot de start reclamado sob lock com geração; `start` concorrente/duplo
   lança em vez de orfanar a captura anterior; `stop()` durante a espera de
   permissão (até 30 s) incrementa a geração e o starter aborta
   (`VersaillesError.cancelled`) antes de publicar o engine; a caixa de
   permissão virou thread-safe (`resolve`/`resolved`). `start`/`stop`
   idempotentes. Falha de voice-processing agora vira
   `providerUnavailable` em vez de `try?` engolido.
6. **TTS OpenAI quebrava o PCM16 em divisão ímpar de bytes (Q1)** e usava
   contagem de bytes como `hostTimeNanos`. Correção: o byte ímpar pendente é
   guardado e juntado ao próximo chunk de rede — todo chunk emitido tem
   contagem par e a concatenação é byte-exata; `hostTimeNanos` deriva da
   duração acumulada dos samples (monotônico por construção). Um byte final
   órfão (stream malformado) é descartado em vez de virar meio-sample.
7. **STT OpenAI não lia `expectedFormat`; `WAVEncoder.wav(from:)` descartava
   chunks divergentes em silêncio.** Correção: `append` rejeita chunk com
   formato ≠ ao da sessão (`.invalidInput`); `wav(from:)` retorna `nil` se
   qualquer formato divergir do primeiro. `languageCode` aceita `pt_BR`.
8. **`WAVEncoder` fazia `Int(.nan)` → SIGTRAP (Q4).** Validação de faixa
   (`isFinite`, > 0, ≤ `UInt32.max`; canais 1…`UInt16.max`) antes de qualquer
   conversão: `wav(from:)` → `nil`, `wav(sampleRate:…)` → `Data` vazio.
9. **RMS de Int16 dava 0 (P3).** `RMSLevel.level(of:)` lia só `floatChannelData`;
   agora usa `PCMBufferAccess` (lê Int16 intercalado/não-intercalado e float).
10. **Conversão float→PCM16 truncava (P2).** Agora arredonda com clamp
    (`PCMBufferAccess.pcm16`): −1.0 → −32767 (escala simétrica; o RMS divide
    por 32768 na leitura). Gate de TCC dos testes de arquivo corrigido:
    transcrição de arquivo **não** exige microfone — roda sem TCC; o teste de
    microfone real continua atrás da guarda e pula sem a permissão.

### VoicePipeline sobre as classes corrigidas

`VoicePipeline` (Fase 2) fala só pelos contratos congelados, então as
correções 1–10 não mudam sua API; conferido por teste: endpointing chama
`finishInput()` e emite `.endpointReached` após o final; `speak` consome o
stream TTS até o término natural (agora garantido pelo achado 2) e o
cancelamento/barge-in param o playback. 14 testes verdes em Background e em
Aqua.

### Validação desta rodada

- `swift build --jobs 2 -Xswiftc -warnings-as-errors`: limpo.
- `scripts/check-portable.sh`: sem imports proibidos nem traps fora da lista.
- Background (SSH): `VersaillesProvidersTests` 107/107 ✅;
  `VersaillesMacTests` 125/125 ✅ (RequiresTCC pulando sem permissão);
  suítes Voice 14/14 ✅.
- Aqua (`versailles-testhost run -- xctest …`): `VersaillesMacTests`
  125/125 ✅ (P5 arquivo 2 enunciados e P6/P6b TTS incluídos);
  `VersaillesProvidersTests` 107/107 ✅; `VoicePipelineTests` 10/10 ✅.
- Fora do escopo: `SessionCoordinatorTests` "Esc×2 during listening…"
  falhou 1× em Background (fonte e teste idênticos aos do repo; flaky de
  sequência de estados — dono: Loop). `ScreenCaptureKitSourceTests` é flaky
  sob carga (passou isolado e na rodada Aqua completa).
