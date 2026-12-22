# Captura e codificação de áudio

## `EngineAudioInput`: parar durante o início

O slot de "início em andamento" guarda a geração dona. `stop()` o libera na hora, e um novo `start()` não espera o anterior sair do pedido de permissão (que pode demorar dezenas de segundos). O início antigo nunca limpa a reivindicação do sucessor. A permissão é uma sonda injetável (`PermissionProbe`), o que permite testar o ciclo de vida sem hardware nem TCC.

## Entradas inválidas

- `WAVEncoder` confere `blockAlign`, `byteRate` e tamanho do RIFF em `UInt64` antes de converter; o que não cabe devolve vazio ou `nil`, em vez de encerrar o processo (SIGTRAP).
- Na conversão para PCM16, NaN vira silêncio e ±infinito satura.

## `AVAudioConverter` e `Sendable`

No SDK 26.5 o bloco de entrada do conversor é `Sendable`; no 27.3 não. Capturar o buffer e uma variável mutável compila num e falha no outro. `ConverterInputBox` (classe com lock que entrega o buffer uma única vez) resolve nos dois.

## Testes

- Testes que precisam de microfone ou de um arquivo de áudio local usam `.enabled(if:)` com o motivo: sem a condição aparecem como **pulados**, nunca como aprovados.
- O microfone real roda pelo VersaillesTestHost (ver [`testhost.md`](../testhost.md)).
