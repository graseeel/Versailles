# Voz: captura, transcrição e interrupção

`VoicePipeline` (`Sources/VersaillesRuntime/Voice/`) é um actor portátil que liga microfone, sessão de STT e fala do assistente, falando só com os protocolos.

## Fim de turno

O turno termina quando há fala seguida de silêncio (padrão 700 ms). Abaixo de ~600 ms, pausas naturais cortam a frase; acima de 800 ms a conversa fica lenta. Cada milissegundo entra direto na latência percebida. A transcrição final do provedor, sozinha, não encerra o turno enquanto houver som. Um trecho com menos de 150 ms de fala (clique, porta, tecla) não abre turno.

A ordem garantida é parciais, final e `.endpointReached`. `finishInput()` só retorna depois de emitir o final; o pipeline espera no máximo 500 ms por provedores que não cumpram isso. `hostTimeNanos` dos chunks precisa ser crescente.

## Interrupção por voz (barge-in)

O microfone continua aberto enquanto o assistente fala, e o áudio segue para o STT. Nos primeiros 300 ms nada interrompe, e o que se ouve serve de referência de eco. Depois, só conta o som acima do limiar de fala e de uma margem sobre essa referência. Ver `BargeInGate`.

## Falhas e ciclo de vida

- `start`, `stop` e `cancel` são idempotentes; um `start` logo após um `stop` não se perde.
- `stop()` não fica preso numa tarefa que ignora cancelamento (teto de 500 ms).
- Erro de áudio ou de transcrição encerra a escuta e é publicado uma única vez em `errors`; não se inventa transcrição vazia.

## Armadilhas dos frameworks da Apple

- `AnalyzerInput(buffer:)` derruba o processo (SIGTRAP) com buffers float32 no SDK usado. O áudio é normalizado para PCM16 antes.
- Finalizar o `SpeechAnalyzer` só retorna depois de o stream de entrada ser fechado. Um analyzer finalizado não reinicia: cada enunciado cria um novo.
- O TTS da Apple não entregou o buffer sentinela de fim; o término vem do `didFinish` do delegate, de `stopAll()` ou do cancelamento.
- PCM estéreo precisa respeitar `isInterleaved`; a leitura e a escrita de amostras ficam num único lugar (`PCMBufferAccess`).
- O Speech da Apple (`SpeechAnalyzer`) exige macOS 26.

## STT e TTS compatíveis com OpenAI

A transcrição envia um WAV por enunciado a `/v1/audio/transcriptions`. A fala usa `/v1/audio/speech` com PCM16 24 kHz. Um byte ímpar no fim de um pedaço de rede é guardado para o seguinte, para não partir amostras.

## Testes sem relógio de parede

Esperas fixas ("colete eventos por 400 ms") falhavam sob carga no CI. Os testes aguardam o evento esperado, com prazo de segurança, e provam ausência de eventos por ordem causal (um turno sentinela depois do ruído).
