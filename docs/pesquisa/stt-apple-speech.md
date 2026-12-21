# Apple Speech (SpeechAnalyzer) — spike de latência e qualidade

**Data:** 19/12/2026 · **Código:** `spikes/SpeechSpike/` (pacote separado, executável `speech-spike`) · **Máquina:** iMac, Apple M1 (arm64), macOS 27.3 (build 26C62), Swift 6.4, SDK macOS 27.0

Contexto: a meta do Versailles é reagir em ~300 ms do fim da fala até a ação. O orçamento do Colbert (`latencia-jev.md`, "Orçamento") supõe **STT final em ≤80 ms** depois do fim da fala, com STT local. Este spike mede se o padrão sem chave — Apple Speech (`SpeechAnalyzer` + `SpeechTranscriber`, macOS 26+) — cabe nesse orçamento, sem microfone (arquivos gerados com `say`).

## Resumo executivo

1. **Cabe nos 80 ms em pt-BR, com folga.** Em streaming em ritmo real (chunks de 20 ms), o tempo entre o fim da alimentação e o resultado final é **p50 25 ms / p95 50 ms** em pt-BR e **p50 49 ms / p95 95 ms** em en-US. No modo "o mais rápido possível" (sem ritmo), o fim→final sobe para p50 65 ms / p95 76 ms (pt-BR) e p50 77 ms / p95 129 ms (en-US) — porque todo o trabalho de inferência se concentra depois do último chunk. **A métrica que vale para o produto é a de ritmo real**: com fala contínua, o transcriber já processou quase tudo enquanto a pessoa falava.
2. **Qualidade pt-BR boa, en-US ruim com voz sintética.** WER médio 0,110 (pt-BR, CER 0,038) contra 0,512 (en-US, CER 0,399). Os piores casos en-US são sistematicamente da voz **Alex** (`click send` → `Play Kissing G.`, `stop` → `These thoughts.`), enquanto a voz Samantha acerta quase tudo — artefato da voz TTS, não necessariamente do modelo; mas é um sinal de que vozes mais "naturais" por fora podem degradar. Em pt-BR as duas vozes (Luciana e Eddy) se comportam bem.
3. **O legado `SFSpeechRecognizer` on-device está morto nesta máquina**: os 80 casos falharam com `kLSRErrorDomain Code=201 "Siri and Dictation are disabled"`. Além disso, `supportsOnDeviceRecognition` é **falso para pt-BR** (só en-US tem). Não usar como fallback.
4. **Disponibilidade:** 45 locales suportados pelo `SpeechTranscriber`; `pt_BR` já instalado; `en_US` precisou de download/instalação de **~9,4 s** na primeira sessão. `prepareToAnalyze` custa p50 ~23 ms (pt-BR) / ~36 ms (en-US) por sessão — ou seja, a sessão precisa estar **preparada com antecedência** (manter quente), senão o `prepare` entra no caminho crítico.
5. **Primeira parcial** em ritmo real chega a ~530 ms (p50) depois do início da fala nos dois idiomas — o transcriber espera contexto antes de emitir volátil. Isso não afeta o fim→final, mas limita decisão especulativa "aos 50% da frase" que o Colbert mediu com texto cortado por palavras.
6. **TTS (`AVSpeechSynthesizer` + `write(_:toBufferCallback:)`)**: primeiro buffer em ~463 ms (pt-BR Luciana) e ~473 ms (en-US Samantha). Todas as vozes expostas são qualidade `q=1` (padrão) nesta máquina — não há enhanced/premium baixadas. 463 ms até o primeiro buffer é alto para interatividade: o caminho de voz de saída precisa de sessão quente ou de modelo local, senão o "falar rápido" vira o gargalo.

## Como reproduzir

```bash
# 1) gerar o áudio de teste (say/afconvert) — ~2 min; say precisa rodar fora de sandbox
python3 /tmp/lully_say.py   # ver "Reprodução do áudio" abaixo; escreve ~/versailles-data/lully/audio + reference.json

# 2) compilar (SwiftPM falha dentro do sandbox do agente: sandbox-exec; usar swiftc direto)
swiftc -O -o spikes/SpeechSpike/.build/speech-spike \
  spikes/SpeechSpike/Sources/speech-spike/main.swift \
  -framework Speech -framework AVFoundation -framework AVFAudio -framework CoreMedia \
  -sdk /Applications/Xcode.app/Contents/Developer/Platforms/MacOSX.platform/Developer/SDKs/MacOSX27.0.sdk \
  -target arm64-apple-macosx26.0

# 3) medições (fora do sandbox)
OUT=spikes/SpeechSpike/results spikes/SpeechSpike/.build/speech-spike probe
OUT=spikes/SpeechSpike/results spikes/SpeechSpike/.build/speech-spike auth
OUT=spikes/SpeechSpike/results spikes/SpeechSpike/.build/speech-spike stream    # ritmo real, 20 ms
OUT=spikes/SpeechSpike/results spikes/SpeechSpike/.build/speech-spike fast      # sem ritmo (throughput)
OUT=spikes/SpeechSpike/results spikes/SpeechSpike/.build/speech-spike baseline  # SFSpeechRecognizer legado
spikes/SpeechSpike/.build/speech-spike tts
```

- **Áudio de teste:** 30 frases pt-BR (comandos de computador + conversa paralela) e 10 en-US, duas vozes por idioma (pt-BR: Luciana, Eddy; en-US: Samantha, Alex), `say -v <voz> -o .aiff` → `afconvert` WAV mono 16 kHz Int16. Total 80 enunciados (0,6–2,8 s). Referências em `~/versailles-data/lully/reference.json`; áudios em `~/versailles-data/lully/audio/` (fora do repo; via `~/versailles-data/lully/` conforme a regra de dados).
- **Resultados:** `spikes/SpeechSpike/results/` (`stream-stdout.jsonl`, `fast-stdout.jsonl`, `baseline-stdout.jsonl`, `tts-stdout.jsonl` — 80 linhas cada nos três primeiros).

## 1. Disponibilidade e assets

| Item | Valor |
|---|---|
| macOS / toolchain | 27.3 (26C62) · Swift 6.4 (swiftlang-6.4.0.34.1) · SDK 27.0 |
| Chip | Apple M1 (arm64) |
| `SpeechTranscriber.isAvailable` | `true` |
| Locales suportados | **45** (inclui `pt_BR`, `en_US`, `pt_PT`, …) |
| Instalados antes do spike | `pt_PT`, `pt_BR` |
| `pt_BR` (AssetInventory) | `supported` → já instalado, sem download |
| `en_US` (AssetInventory) | `supported` → download+instalação de **9.407 ms** na 1ª sessão; depois `installed` |
| `SFSpeechRecognizer` pt-BR | disponível, **sem** `supportsOnDeviceRecognition` |
| `SFSpeechRecognizer` en-US | disponível, **com** on-device |

Leitura: o onboarding precisa tratar a **primeira** sessão de um locale não instalado como uma operação de ~10 s com progresso (ou baixar em segundo plano no setup), nunca bloquear o primeiro uso. Para pt-BR, felizmente, já vem instalado nesta máquina — mas isso pode variar por máquina/região; o desenho deve consultar `AssetInventory.status(forModules:)` e oferecer instalação explícita (a política do Benson: download só com ação do usuário).

## 2. Streaming em ritmo real (métrica principal)

Chunks de 20 ms alimentados no relógio; `final_after_end_ms` = tempo do fim da alimentação até `finalizeAndFinishThroughEndOfInput()` retornar com o resultado final drenado.

| Idioma | Métrica | p50 | p95 | Média | Mín–Máx |
|---|---|---|---|---|---|
| pt-BR (n=60) | `prepare` (por sessão) | 23 ms | 30 ms | 25 ms | 22–46 ms |
| pt-BR | primeira volátil após início da fala | 531 ms | 992 ms | 608 ms | 519–1.004 ms |
| pt-BR | **fim do áudio → final** | **25 ms** | **50 ms** | 28 ms | 20–70 ms |
| pt-BR | parciais por enunciado | 6,5 | 11 | 6,8 | 3–11 |
| en-US (n=20) | `prepare` (por sessão) | 36 ms | 46 ms | 40 ms | 33–99 ms |
| en-US | primeira volátil após início da fala | 533 ms | 1.001 ms | 629 ms | 523–1.080 ms |
| en-US | **fim do áudio → final** | **49 ms** | **95 ms** | 54 ms | 28–121 ms |
| en-US | parciais por enunciado | 5 | 8 | 5,1 | 2–10 |

**Leitura:** em pt-BR o fim→final fica abaixo dos 80 ms em 100% dos casos (máx 70 ms). Em en-US, p50 49 ms, mas o p95 (95 ms) e o máx (121 ms) estouram os 80 ms — e os enunciados en-US são mais curtos (0,7–2,8 s), logo têm menos "tempo de fala" para pré-processar. Com frases mais longas o efeito tende a se diluir. A primeira volátil (~530 ms) é latência de contexto do modelo (ele espera ~0,5 s de áudio antes de emitir), não de CPU.

### Sobre o "atraso de cada parcial"

A métrica `partial_lag` (tempo de parede da parcial menos o `range.end` do resultado) saiu **negativa** (−500 a −2.000 ms) nos dois modos. Isso indica que `result.range.end` **não** é o instante do áudio já alimentado quando a parcial é emitida — o intervalo reportado cobre áudio futuro ou o relógio do resultado é o do *início* da janela. Não é uma métrica utilizável neste formato; a correção para a Fase 1b é medir "áudio alimentado até a parcial X" (posição de alimentação no instante da chegada), não o `range.end`. Fica registrado como limitação, sem bloquear o veredito (que usa fim→final, medido diretamente).

## 3. Modo rápido (throughput, sem ritmo)

Todo o áudio alimentado de uma vez; mede o custo de inferência puro.

| Idioma | Métrica | p50 | p95 | Média | Mín–Máx |
|---|---|---|---|---|---|
| pt-BR | fim→final | 65 ms | 76 ms | 66 ms | 49–154 ms |
| en-US | fim→final | 77 ms | 129 ms | 86 ms | 58–152 ms |
| pt-BR | RTF (feed/áudio) | ~0,004 | — | — | 0,003–0,015 |
| en-US | RTF | ~0,008 | — | — | 0,006–0,011 |

**Leitura:** o motor é ~100–250× mais rápido que o tempo real — sobra CPU de sobra; o gargalo real é o **escalonamento** (ritmo de alimentação + espera de contexto), não throughput. O fim→final maior no modo rápido confirma que, em uso real (ritmo da fala), a maior parte do trabalho já aconteceu quando a pessoa termina de falar.

## 4. Qualidade (WER/CER)

Normalização: minúsculas, sem pontuação, espaços colapsados. Mesma hipótese nos modos realtime e fast (a inferência é determinística).

| Idioma | WER médio | CER médio | n |
|---|---|---|---|
| pt-BR | **0,110** | **0,038** | 60 |
| en-US | 0,512 | 0,399 | 20 |

Piores casos (todos en-US, voz Alex salvo indicação): `stop` → `These thoughts.` (WER 2,0); `click send` → `Play Kissing G.` (1,5); `click the cancel button` → `Clicky, the king, save that, and.` (1,25); `scroll up` → `So happy.` (1,0); `click send` (Samantha) → `Clicksand.` (1,0); `save the file` → `Savidify you.` (1,0).

**Leitura:** em pt-BR o modelo erra pouco (CER 3,8% — maioria dos erros é troca de palavra homófona, ex.: `voos` → `voz`). Em en-US, o fracasso concentra-se na voz Alex do `say` (pausas e prosódia pobres); a Samantha acerta 9/10 dos enunciados dela. **Não dá para concluir que o modelo en-US é fraco** — dá para concluir que voz sintética de baixa qualidade é um péssimo proxy de fala humana em en-US. Para o veredito de produto, valem duas coisas: (a) pt-BR está bom o bastante para comandos curtos, com o refinamento do Jev/planos cobrindo erros residuais; (b) na Fase 1b, reavaliar en-US com fala gravada ou TTS de voz neural antes de escolher parâmetros.

## 5. Linha de base: `SFSpeechRecognizer` legado

80/80 casos falharam imediatamente com:

```
kLSRErrorDomain Code=201 "Siri and Dictation are disabled"
```

Além disso, `supportsOnDeviceRecognition` é falso para pt-BR nesta máquina. **Veredito: não usar o legado como fallback** — ele depende de Siri/Ditado habilitado pelo usuário e nem todos os locales têm on-device. O caminho é `SpeechAnalyzer` (macOS 26+) ou Parakeet Ultra local abaixo dele.

## 6. TTS (`AVSpeechSynthesizer`)

Medido com `write(_:toBufferCallback:)`, sem tocar nos alto-falantes:

| Locale | Voz | Qualidade | Tempo até o 1º buffer |
|---|---|---|---|
| pt-BR | Luciana | `q=1` (padrão) | **463 ms** |
| en-US | Samantha | `q=1` (padrão) | **473 ms** |

Vozes disponíveis nesta máquina: 9 pt-BR e 28 en-US, **todas `q=1`** — não há vozes enhanced/premium baixadas (são downloads de ~100 MB+ por voz, via Ajustes → Acessibilidade → Vozes pronunciadas). O sinal de "fim" do callback não chegou em 10 s (`completed: false`), mas buffers fluíram (282/210 buffers) — a medição de primeiro buffer é válida; a de término total, não.

**Leitura:** ~470 ms até o primeiro buffer é muito para um assistente que fala em ~300 ms de reação total. Na Fase 1b, o TTS precisa de: sintetizador/session **quente** (pré-aquecer na primeira interação), ou um motor local (Kokoro/Piper via runtime próprio — lacuna já notada em `voz.md` §1), ou aceitar feedback visual primeiro e voz depois. Medir também com vozes enhanced baixadas antes de fechar o desenho.

## 7. Autorização

- `SFSpeechRecognizer.authorizationStatus()` a partir deste terminal: **`notDetermined`** — o binário CLI nunca disparou o prompt do sistema, e mesmo assim o `SpeechAnalyzer` transcreveu arquivos normalmente. Ou seja: **transcrição por arquivo via `SpeechAnalyzer` não exige a permissão de Reconhecimento de Fala** (o daemon do sistema decide sem prompt para este caminho).
- Para captura por microfone na Fase 1b, a permissão pertinente é a de **Microfone** (e, conforme o desenho, talvez a de Reconhecimento de Fala para o app empacotado).
- **O que o Gabriel precisa liberar (se o app empacotado pedir):** Ajustes do Sistema → Privacidade e Segurança → **Reconhecimento de Fala** → habilitar o **Versailles** (e Microfone, se aplicável); o binário deste spike (`speech-spike`) não precisa de nada para o caminho `SpeechAnalyzer` por arquivo. Nenhum bloqueio encontrado; nada foi contornado.

## 8. Veredito sobre os 80 ms

| Cenário | Fim→final (p50/p95) | Cabe em 80 ms? |
|---|---|---|
| pt-BR, ritmo real | 25 / 50 ms | **Sim, com folga** |
| en-US, ritmo real | 49 / 95 ms | p50 sim; p95 estoura por ~15 ms |
| pt-BR, sem ritmo | 65 / 76 ms | Sim (modo não é o de uso real) |
| en-US, sem ritmo | 77 / 129 ms | Não no p95 (modo não é o de uso real) |

**Veredito: o Apple Speech cabe no orçamento de 80 ms em pt-BR e marginalmente em en-US, desde que a sessão esteja quente.** As condições são arquiteturais, não do modelo: (1) `prepareToAnalyze` (~25–40 ms) **fora** do caminho crítico — sessão mantida preparada; (2) alimentação contínua no ritmo da fala (não "grava tudo e transcreve depois"); (3) aceitação de que a primeira volátil demora ~0,5 s (decisão especulativa só faz sentido depois disso).

## 9. Orçamento revisado (proposta)

Substituindo a linha "≤80 ms" do Colbert pelo medido, mantendo o total ~300 ms:

| Etapa | Orçamento revisado | Base |
|---|---|---|
| Fim da fala detectado (VAD) + STT final | **≤80 ms** (pt-BR medido 25/50; en-US 49/95) | este spike, modo realtime |
| `prepare` da sessão STT | **0 ms no caminho** (sessão quente) | medido 23–36 ms → manter preparada |
| Detecção "é comigo? / parar?" local | ≤10 ms | `latencia-jev.md` |
| Jev agrupado | 178 ms p50 / 196 ms p95 | `latencia-jev.md` |
| Ação local | ≤20 ms | `latencia-jev.md` |
| **Total** | **~290 ms p50 / ~310 ms p95** (pt-BR) | 80+10+178+20 ≈ 288 ms |

Sem mudança no número total: o medido confirma a suposição de 80 ms para pt-BR. Para en-US, reservar 100 ms na linha do STT (p95) — o total vai a ~310/330 ms, ainda na meta de ~300 ms com folga pequena. O caminho local (sem Jev, ~110 ms) continua válido.

## 10. Detecção de fim de turno (curto, sem medição)

O tempo de silêncio do VAD historicamente domina o fim→ação: um silêncio de 300–500 ms engoliria todo o orçamento acima. Conforme `voz.md` §4, a abordagem do Versailles deve ser em estágios, herdando o desenho do Benson:

1. **Wake word rápida** (Earlybird, hop de ~80 ms) abre a sessão e mantém o `SpeechAnalyzer` preparado — o `prepare` nunca entra no caminho.
2. **Silero VAD** (CoreML) decide atividade frame a frame; o fim de turno começa como **timer de silêncio adaptativo** (ex.: 250 ms de silêncio sustentado, encurtando para comandos curtos conhecidos).
3. **Smart Turn** (prosódia, ~8 s de janela, opt-in) refina: se a prosódia indica continuação, o timer estica; se indica fim, corta cedo. Falha aberta para o timer (nunca trava esperando o modelo).
4. **Decisão especulativa do Colbert** aos ~50% da fala (só "é comigo?") roda em paralelo e não depende do fim de turno.
5. Meio-duplex por construção: mic mudo durante o TTS (barge-in por evento físico — Esc×2, mouse, Option+Esc), sem depender de AEC para o caminho padrão.

Nesta fase não meço o VAD; o ponto de decisão para a Fase 1b é que **o orçamento de 80 ms da §9 é só do STT** — o VAD precisa do seu próprio orçamento (proposta: ≤150 ms de silêncio para comandos, ≤300 ms para conversa), medido em spike separado com áudio real (misto de fala e pausas naturais, não TTS contínuo).

## 11. Limitações

- **Vozes sintéticas, não humanas.** Os WAVs são TTS do `say`. Em pt-BR o viés é pequeno (WER baixo e hipóteses naturais); em en-US ele distorce fortemente (voz Alex). Latência tende a ser representativa; qualidade en-US deve ser re-medida com fala real na Fase 1b.
- **Métrica de lag parcial inválida** neste formato (`range.end` não é o ponto de alimentação); substituída por primeira-volátil e fim→final. Correção descrita na §2.
- **n pequeno por célula** (60 pt-BR, 20 en-US; 2 vozes por idioma). p95 com n=20 é indicativo, não preciso.
- **Máquina única** (M1). Em chips mais novos (M3/M4) o `prepare` e o fim→final tendem a melhorar; em Intel sem ANE, piorar — o onboarding por hardware cobre isso.
- **Sem ruído, sem sobreposição, sem AEC**: condições limpas de arquivo. Fala com TV ligada ou microfone longe pode degradar latência percebida (retentativas do modelo) e qualidade.
- **TTS**: só vozes padrão (`q=1`) baixadas; sem medição de vozes enhanced/premium nem de término total (`completed:false`).
- O modo rápido concentra a inferência no fim; seu fim→final **não** é comparável ao de uso real — serve só de throughput.

## Arquivos

- `spikes/SpeechSpike/Package.swift`, `spikes/SpeechSpike/Sources/speech-spike/main.swift` (modos `probe|auth|stream|fast|baseline|tts`)
- `spikes/SpeechSpike/results/` — `stream-stdout.jsonl`, `fast-stdout.jsonl`, `baseline-stdout.jsonl`, `tts-stdout.jsonl`
- Áudios e referências (fora do repo): `~/versailles-data/lully/audio/` (80 WAVs), `~/versailles-data/lully/reference.json`
- Compilar com `swiftc` direto (SwiftPM quebra no sandbox com `sandbox-exec`; fora do sandbox o `swift build` deve funcionar — não testado aqui):

```bash
swiftc -O -o spikes/SpeechSpike/.build/speech-spike spikes/SpeechSpike/Sources/speech-spike/main.swift \
  -framework Speech -framework AVFoundation -framework AVFAudio -framework CoreMedia \
  -sdk /Applications/Xcode.app/Contents/Developer/Platforms/MacOSX.platform/Developer/SDKs/MacOSX27.0.sdk \
  -target arm64-apple-macosx26.0
```
