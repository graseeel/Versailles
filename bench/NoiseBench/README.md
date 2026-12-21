# NoiseBench

Bancada portátil para medir o `VoiceEndpointingDetector` real com fala e ruído gerados pelo próprio programa. Não usa microfone, arquivos de áudio, SwiftUI ou dependências externas; importa somente Foundation e os alvos portáteis do Versailles.

## Como rodar

A partir da raiz do repositório:

```sh
swift run --package-path bench/NoiseBench \
  --scratch-path ~/.versailles-build/noise-bench noise-bench
```

Para gravar também o resumo em CSV, fora do repositório:

```sh
swift run --package-path bench/NoiseBench \
  --scratch-path ~/.versailles-build/noise-bench \
  noise-bench --csv ~/versailles-data/noise/noise.csv
```

`--help` mostra o uso resumido. O pacote aponta para `../..` em `Package.swift`, como `bench/LoopLatency`; ao copiar só `NoiseBench` para outro lugar, é preciso manter essa relação com a raiz do Versailles.

Para medir as issues #28 e #30 com palavra curta/baixa, ruídos curtos e latência por tamanho de bloco:

```sh
swift run --package-path bench/NoiseBench \
  --scratch-path .build/noise-bench \
  noise-bench voice-issues > voice-issues.csv
```

O CSV de `voice-issues` inclui `adaptive_enabled=0` e `adaptive_enabled=1`, para comparação A/B do piso adaptativo. As execuções têm ruído branco de fundo a −50 dBFS e o campo `realized_dbfs` informa o RMS realizado no intervalo do tom. Na matriz principal, `--fixed-noise-floor` desliga a adaptação somente na execução; sem a opção, o comportamento padrão continua igual:

```sh
swift run --package-path bench/NoiseBench \
  --scratch-path .build/noise-bench \
  noise-bench --fixed-noise-floor --csv depois-fixo.csv
```

Essas medições usam envelopes sintéticos e não substituem o teste com microfone real. Em durações de 20–40 ms, o envelope e o alinhamento com as janelas de 20 ms fazem o nível efetivamente julgado variar; por isso `realized_dbfs` deve ser lido junto com o nível nominal.

## O que é medido

- PCM16 mono, 16 kHz; blocos de **20, 100 e 400 ms**.
- Ruído **branco e rosa**, em SNR nominal de **30, 20, 10, 5 e 0 dB**.
- Três falas sintéticas de energia: curta (600 ms), frase com pausas (1.400 ms) e duas partes separadas por 200 ms (1.000 ms).
- Oito sementes por combinação. Cada célula tem 24 execuções com fala e 24 controles só com ruído, todos com 4,4 s no total; as execuções com fala têm 800 ms de áudio antes dela.
- A fala é normalizada para RMS 0,0625 (−24,08 dBFS). O ruído é normalizado no trecho da fala para atingir a SNR pedida; o CSV traz a SNR realizada média, calculada após a quantização PCM16.

O gerador é determinístico. “Fala sintética” aqui é um substituto de energia com envelope, fundamental e harmônicos: **não é voz inteligível** e não mede reconhecimento de fala.

## Como ler a tabela

| Coluna | Significado |
|---|---|
| `ruído` | espectro do ruído gerado: branco ou rosa |
| `SNR` | relação sinal/ruído nominal em dB; quanto menor, mais ruído |
| `bloco` | tamanho do `AudioChunk` entregue ao detector, em ms |
| `início` | execuções com fala em que `userSpeechStarted` ocorreu / total |
| `antec.` | execuções com fala em que o início foi carimbado antes do início real / total |
| `falso` | controles só com ruído em que houve início de fala / total |
| `fim` | execuções com fala em que `endpointReached` ocorreu / total |
| `corte` | endpoints cujo carimbo é anterior ao fim real da fala / total |
| `clip` | máximo de amostras acima do fundo de escala em uma execução; deve ser 0 |
| `atraso_ms` | mediana com sinal de `endpointReached.hostTimeNanos − fim real da fala`; `—` quando não houve endpoint |

Um início no controle é sempre contado como falso. `antec.` e `falso` têm denominadores próprios: 24 execuções com fala e 24 controles, respectivamente. Um atraso negativo indica antecipação do endpoint.

O carimbo do evento é o do bloco que o entregou, como manda o contrato do detector. Por isso, com blocos de 400 ms, o atraso pode incluir quase um bloco inteiro além dos 700 ms de silêncio configurados. Isso é latência de entrega simulada, não uma medição de microfone real.

## Limites

O detector mede energia, não classifica fala. Ruído sustentado pode qualificar como fala; pausas e envelope sintéticos não representam todos os falantes. A mixagem é digital, sem sala, microfone, eco ou processamento de voz do sistema. Use as comparações entre condições para depurar o detector; não generalize os percentuais para uso real sem o roteiro com microfone.
