# Notas da Fase 2 — Lalande (ruído na escuta, issue #13)

**Data:** 20/12/2026 · **Peças:** `Sources/VersaillesRuntime/Voice/VoiceEndpointing.swift`, `Sources/VersaillesRuntime/Configuration/VoiceInputSettings.swift`, `Sources/VersaillesMac/Audio/EngineAudioInput.swift`

## Resumo

- **Tempo mínimo de fala: feito, com TDD.** O detector só declara que a pessoa começou a falar depois de 150 ms de áudio acima do limiar de 0,02 RMS (com tolerância de 100 ms para pausas dentro da fala) e publica `VoiceActivityEvent.userSpeechStarted`; o pipeline o expõe como `VoiceEvent.userSpeechStarted`, uma vez por turno, no formato combinado com o orquestrador. No corpus isso zera os inícios falsos em silêncio e com ruído a 15 dB (8/56 → 0/56), rejeita clique, tecla, palma, batida de porta e copo sintéticos (só a rajada de digitação passa) e **não perdeu nenhuma fala** em 140 arquivos, nem a de uma palavra só ("Para", 430 ms).
- **O tamanho do chunk importa, e o `/code-review` achou isso.** O tap do microfone entrega 100 a 400 ms por vez (cabeçalho do SDK), não os 20 ms da minha calibração, e a primeira versão julgava cada chunk inteiro: com chunks de 400 ms, 5 dos 6 ruídos curtos abriam um turno. O detector agora julga janelas de cerca de 20 ms dentro de cada chunk, e com 100 e 400 ms o resultado ficou igual ao de 20 ms (tabela "Tamanho do chunk do microfone").
- **Limite medido: voz muito baixa.** Uma palavra solta a −32 dBFS de RMS (6 dB abaixo do corpus) abre o turno em 10 de 12 gravações com 150 ms (12 de 12 sem o mínimo) e, a −38 dBFS, em nenhuma (8 de 12 sem o mínimo). Sem turno aberto não há fim de fala, e o turno só acaba no `turnTimeLimit` do coordenador (90 s por padrão). É o ponto a conferir no teste real (`--tag voz-baixa`); se aparecer, `minimumSpeechDuration` de 100 ms recupera as 12 de 12 a −32 dBFS ao custo de deixar passar o copo e a batida de porta sintéticos.
- **"Reduzir ruído": o modelo está pronto.** `VoiceInputSettings` (`Versailles.reduceNoise` em `UserDefaults`). O `VoicePipeline` lê a escolha a cada `start`, e o padrão lê o valor salvo, então os Ajustes só precisam gravar a chave. `EngineAudioInput` só pede o processamento de voz do sistema quando a opção está ligada.
- **Padrão recomendado: LIGADO, e provisório.** É o comportamento de hoje: o `VoicePipeline` sempre fixou `voiceProcessing: true` (a issue parte da premissa contrária, de que ele estaria desligado). Desligar tiraria o cancelamento de eco sem prova de ganho. A regra da issue ("se piorar o reconhecimento em silêncio, a opção começa desligada") só se aplica com o microfone real, que o brief manda não usar; o roteiro de 15 minutos está abaixo. Se o teste real mostrar perda, a mudança é uma constante (`VoiceInputSettings.defaultReduceNoise`).
- **O que a medição mostra, sem o VP do sistema:**
  - ventilador e música quase não pioram o reconhecimento até 5 dB (Apple 20,4% e 14,6% contra 20,0% no silêncio; Parakeet 10,4% e 6,7% contra 7,5%);
  - o que pesa é a conversa de fundo (Apple 32,5%; Parakeet 25,0%, e 56% a 5 dB);
  - um redutor de ruído clássico (`afftdn`, só referência) **não melhora nada e piora** com música e conversa (+10 e +12 pontos no Apple): "reduzir ruído" não é de graça para o reconhecimento;
  - a latência do texto final não muda com o ruído: 40 a 56 ms depois de `finishInput()`, nos dois motores.
- **O que a medição não alcança:** o processamento de voz do sistema não roda sobre arquivo (o SDK o recusa em modo offline, erro −10863) e o brief proíbe o microfone. Não há nenhum número do VP real nesta nota.
- **Achados fora do escopo do #13, para o orquestrador:**
  1. **O fim de fala quebra com ruído forte.** O limiar de silêncio é absoluto (0,02 RMS, −34 dBFS). Com ruído a −36 dBFS (ventilador, música ou conversa a 10 dB abaixo da fala) o turno só terminou em 10 de 42 arquivos (com o mínimo de 150 ms); a −31 dBFS, em nenhum. O tempo mínimo reduz os inícios falsos (41/42 → 19/42 a 10 dB) mas não conserta isso. Proposta para outro item: piso de ruído adaptativo medido nos primeiros ~300 ms do turno. Provavelmente é aí que o VP, se baixar o piso, mais ajudaria.
  2. **Eco com `EngineAudioOutput`:** a voz do app sai por um engine separado e o cabeçalho do SDK não diz se o cancelador de eco do VP a enxerga. Não verificável sem microfone (seção "Eco"). O detector também recebe o áudio enquanto o app fala, então eco não cancelado pode disparar `userSpeechStarted` (e, como antes, `endpointReached`); quem ligar o #9 deve ignorar o evento com o app falando (está documentado em `VoiceEvent.userSpeechStarted`).
  3. **A interrupção por voz (`noteLevel`) não tem tempo mínimo**: um buffer acima de 0,08 RMS interrompe o app. Não mexi.
  4. **Se o VP não liga, a escuta falha** (`EngineAudioInput` lança `providerUnavailable`). Um fallback para um engine sem VP é possível, mas trocaria um erro por um eco que ninguém explica; deixei como estava. "Reduzir ruído" desligado é a saída.
  5. **Uma linha fora da minha lista:** `SessionCoordinator.swift` (Bontemps) ganhou `case .userSpeechStarted` no `switch` exaustivo (tabela acima). Nenhuma ligação em `AppShell/` é obrigatória.
  6. **O fim de fala depende do tamanho do chunk** (657 ms depois da fala com chunks de 20 ms, 732 ms com 100 ms, 1291 ms com 400 ms): ele continua julgando o chunk inteiro, como antes. Está na seção "Tempo mínimo de fala", com a proposta.
  7. **Crash que já existia:** o `VersaillesMacTests` aborta neste Mac com `AXAccessibilityReader.swift:334: Accessibility hit test reached Versailles' own process` (trabalho ainda não commitado do Le Nôtre). Cinco testes ao vivo de AX foram pulados nas minhas rodadas, nas mesmas condições da linha de base (seção "Gate").

## O que mudou no código

| Arquivo | Mudança |
|---|---|
| `Sources/VersaillesRuntime/Voice/VoiceEndpointing.swift` | Tempo mínimo de fala (`minimumSpeechDuration`, `speechPauseTolerance`), julgado em janelas de ~20 ms dentro de cada chunk (o tap do microfone entrega 100 a 400 ms por vez), enum público `VoiceActivityEvent` e `VoiceEndpointingDetector.ingest(_:)` devolvendo `VoiceActivityEvent?` no lugar de `Bool`. Conversões de `Duration` e de formato de áudio sem estouro; áudio de duração desconhecida não segura o início do turno. |
| `Sources/VersaillesRuntime/Voice/VoicePipeline.swift` | Novo `VoiceEvent.userSpeechStarted` (sem payload, separado do `.speechStarted(String)` do TTS). `Dependencies.voiceInput` lê a escolha salva da pessoa a cada `start` (padrão: `VoiceInputSettings.load()`); o `voiceProcessing: true` fixo saiu. |
| `Sources/VersaillesRuntime/Configuration/VoiceInputSettings.swift` (novo) | Modelo da opção "Reduzir ruído", salvo em `UserDefaults` (`Versailles.reduceNoise`). |
| `Sources/VersaillesMac/Audio/EngineAudioInput.swift` | O formato do microfone passa a ser lido **depois** de ligar o processamento de voz; nível mínimo de ducking de outros sons. |
| `Sources/VersaillesRuntime/Loop/SessionCoordinator.swift` | **Fora da minha lista, uma linha:** `case .userSpeechStarted` no `switch` exaustivo de `handleVoiceEvent`. Sem ela o pacote não compila. Quem ligar o #9 troca o `break` pela transição de estado. |
| `Tests/VersaillesRuntimeTests/Voice/VoiceEndpointingTests.swift` (novo) | 23 testes do detector (vários parametrizados por tamanho de chunk: 10, 20, 64, 100, 250 e 400 ms, e por formato de áudio), com áudio gerado de verdade. |
| `Tests/VersaillesRuntimeTests/Voice/VoicePipelineTests.swift` | Testes do evento no pipeline; os testes antigos do detector migraram para o arquivo acima; cinco fixtures que usavam um único chunk de 10 ms como "fala" agora usam uma fala de verdade. |
| `Tests/VersaillesRuntimeTests/Voice/VoiceInputSettingsTests.swift` (novo) | 8 testes: o modelo "Reduzir ruído", sua ligação com o pipeline (escolha explícita) e, só em Darwin, o padrão de produção, que segue a escolha salva. |

**Ligação com os Ajustes** (`AppShell/`, fora do meu escopo): nenhuma é obrigatória. O padrão de `Dependencies.voiceInput` já lê o valor salvo (`VoiceInputSettings.load()`), então `SessionAssembly.swift` pode ficar como está. A tela dos Ajustes só precisa gravar a chave: `@AppStorage(VoiceInputSettings.reduceNoiseKey)` (valor `Bool`; padrão `VoiceInputSettings.defaultReduceNoise`) ou `VoiceInputSettings.load()`/`save()`. A mudança vale a partir da próxima escuta, não da que está aberta.

## Método

- **Corpus** (`~/versailles-data/lalande/corpus/`, fora do repositório): 14 pedidos típicos em pt-BR ("Abre o Safari", "Pesquisa no YouTube receita de pão de queijo", "Manda um e-mail para a Marina…", "Para", "Sim, pode enviar"…), de 0,4 s a 4,9 s. Todos com a voz **Luciana** do `say`, em três velocidades (165, 180 e 195 palavras por minuto) e dois tons, normalizados para −26 dBFS RMS.
- **Por que só a Luciana.** A primeira versão do corpus usava também Reed e Shelley. As vozes Eloquence do `say` (Reed, Shelley, Eddy, Flo, Sandy, Rocko, Grandma, Grandpa) são ininteligíveis para os dois motores até numa sala silenciosa: WER de 64% a 92% sem nenhum ruído, contra 10% (Parakeet) e 31% (Apple) na Luciana naquela rodada. Com uma base dessas não dá para ver o efeito do ruído. O corpus foi refeito só com a Luciana; Eddy ficou só como voz de fundo.
- **Ruído**, misturado com `ffmpeg` em relação sinal-ruído (RMS da fala contra RMS do ruído no mesmo trecho) de 15, 10 e 5 dB, mais a sala silenciosa (ruído rosa a −58 dBFS):
  - *ventilador*: ruído marrom e rosa, zumbido de motor a 120 Hz e leve oscilação;
  - *música*: **sintética** (acordes, baixo, arpejo, bumbo e chimbal, mais uma "voz" de vogais). Não é música gravada;
  - *conversa*: a voz Eddy lendo um monólogo sem relação com os pedidos, em volume baixo.
  Cada arquivo tem 1,0 s de ruído antes da fala e 1,2 s depois. São 14 frases × 10 condições = 140 arquivos por rodada.
- **Motores**, pelos próprios provedores do app, com áudio PCM16 de 16 kHz em pedaços de 20 ms em ritmo real, até 700 ms depois do fim da fala (a janela de silêncio do detector), e então `finishInput()`:
  - Apple: `AppleSpeechProvider` (`SpeechAnalyzer`/`SpeechTranscriber`, pt-BR, no aparelho);
  - Parakeet: `ParakeetSpeechToTextProvider` com o modelo `parakeet-ultra-coreml`, já baixado neste Mac (`state == .ready`).
  Uma rodada de aquecimento antes de medir. As passagens rodam em sequência, nunca em paralelo.
- **WER:** distância de Levenshtein em palavras, minúsculas, sem pontuação, com números por extenso normalizados para dígitos ("nove" = "9") e "e-mail" = "email". É o mesmo cálculo do teste de hardware do Parakeet. O valor de cada condição é a soma dos erros sobre a soma das palavras das 14 frases, com a meia-largura do intervalo de 95% por reamostragem das frases (`±`).
- **Tempo até o primeiro texto:** do início da fala (marcado no arquivo) até o primeiro resultado não vazio, parcial ou final. O Apple entrega parciais; o Parakeet só entrega o texto depois de `finishInput()`. Por isso a tabela traz também o "texto final pronto" (do início da fala até o último resultado final), que é o que se pode comparar entre os dois.
- **"Com denoise (ref.)":** cópias dos mesmos arquivos passadas por `ffmpeg afftdn` (`nr=18:nf=-45:tn=1`). **Não é o processamento de voz do sistema.** Está na tabela só para mostrar o que um redutor de ruído clássico faz com o reconhecimento; o resultado do VP do macOS pode ser outro.
- **Detector:** o `VoiceEndpointingDetector` real, o mesmo do pipeline, sobre os arquivos de 140 mixagens em pedaços de 20 ms (e, para a seção sobre o tamanho do chunk, de 100 e 400 ms, recortando os mesmos arquivos), variando o tempo mínimo (0 = o comportamento anterior). Mais seis ruídos curtos isolados (tecla, digitação, clique, batida de porta, palma, copo) e 48 respostas de uma palavra em quatro níveis de voz, para calibrar.

## Processamento de voz do sistema: o que não deu para medir

O brief pedia a comparação "com e sem" o processamento de voz do sistema (`setVoiceProcessingEnabled(true)`). **Essa metade não pode ser feita com arquivos de áudio.**

1. Teste direto: criei um `AVAudioEngine`, liguei o modo de renderização manual offline (o que permite alimentar o engine com um arquivo, sem hardware) e chamei `inputNode.setVoiceProcessingEnabled(true)`. Resultado, em `results/vp-probe.txt`:

   ```
   manual rendering mode: enabled
   setVoiceProcessingEnabled(true) in manual rendering mode: FAILED domain=com.apple.coreaudio.avfaudio code=-10863
   ```

2. É o que o SDK documenta (`AVAudioIONode.h`, macOS 27.2, `setVoiceProcessingEnabled:error:`): "Voice processing is only supported when the engine is rendering to the audio device and not in the manual rendering mode."
3. Rotear o arquivo por um dispositivo virtual de áudio exigiria instalar um driver (dependência externa, proibida sem aval) e, mesmo assim, o VP só enxerga o microfone real. Falar na frente do microfone exige permissão e uma pessoa, o que o brief pede para não fazer.

Então **nenhum número desta nota é do VP real.** O que existe é a linha de base sem processamento, a referência com `afftdn` e o roteiro abaixo para o Gabriel fechar a conta com a própria voz.

## Resultados

Tabelas geradas por `harness/summarize.py` a partir de `results/*.tsv`.

### Corpus

| Condição | Arquivos | Nível do ruído (dBFS RMS) | SNR realizado (dB) |
|---|---|---|---|
| silêncio (sala) | 14 | -58,0 | – |
| ventilador 15 dB | 14 | -41,0 | 15,0 |
| ventilador 10 dB | 14 | -36,0 | 10,0 |
| ventilador 5 dB | 14 | -31,0 | 5,0 |
| música 15 dB | 14 | -41,0 | 15,0 |
| música 10 dB | 14 | -36,0 | 10,0 |
| música 5 dB | 14 | -31,0 | 5,0 |
| conversa 15 dB | 14 | -41,0 | 15,0 |
| conversa 10 dB | 14 | -36,0 | 10,0 |
| conversa 5 dB | 14 | -31,0 | 5,0 |

### Taxa de erro de palavras (WER)

| Condição | Apple | Apple + denoise (ref.) | Parakeet | Parakeet + denoise (ref.) |
|---|---|---|---|---|
| silêncio (sala) | 20,0% ±8 | 18,8% ±10 | 7,5% ±7 | 7,5% ±6 |
| ventilador 15 dB | 18,8% ±9 | 17,5% ±7 | 8,8% ±7 | 6,2% ±6 |
| ventilador 10 dB | 16,2% ±8 | 20,0% ±9 | 11,2% ±6 | 6,2% ±6 |
| ventilador 5 dB | 26,2% ±10 | 22,5% ±10 | 11,2% ±6 | 20,0% ±12 |
| música 15 dB | 13,8% ±9 | 23,8% ±11 | 7,5% ±7 | 8,8% ±7 |
| música 10 dB | 12,5% ±8 | 21,2% ±12 | 6,2% ±6 | 10,0% ±7 |
| música 5 dB | 17,5% ±10 | 28,7% ±12 | 6,2% ±6 | 15,0% ±11 |
| conversa 15 dB | 25,0% ±11 | 38,8% ±16 | 8,8% ±6 | 12,5% ±12 |
| conversa 10 dB | 30,0% ±11 | 42,5% ±18 | 10,0% ±7 | 27,5% ±21 |
| conversa 5 dB | 42,5% ±16 | 51,2% ±15 | 56,2% ±34 | 60,0% ±35 |

### WER por tipo de ruído (SNR 15, 10 e 5 dB juntos)

| Ruído | Apple | Apple + denoise (ref.) | Parakeet | Parakeet + denoise (ref.) |
|---|---|---|---|---|
| silêncio (sala) | 20,0% ±8 | 18,8% ±10 | 7,5% ±7 | 7,5% ±6 |
| ventilador | 20,4% ±5 | 20,0% ±5 | 10,4% ±4 | 10,8% ±5 |
| música | 14,6% ±5 | 24,6% ±7 | 6,7% ±3 | 11,2% ±5 |
| conversa | 32,5% ±8 | 44,2% ±9 | 25,0% ±13 | 33,3% ±15 |

### Tempo até o primeiro texto (ms, a partir do início da fala; mediana / p90)

O Apple entrega parciais enquanto a pessoa fala; o Parakeet só entrega um texto final depois de `finishInput()`. Por isso, "primeiro texto" do Parakeet inclui a espera do silêncio de 700 ms.

| Condição | Apple: 1º texto | Apple: texto final pronto | Parakeet: texto final pronto |
|---|---|---|---|
| silêncio (sala) | 1054 / 1062 | 2640 / 4437 | 2654 / 4451 |
| ventilador 15 dB | 1056 / 1060 | 2636 / 4423 | 2671 / 4471 |
| ventilador 10 dB | 1052 / 1058 | 2643 / 4440 | 2660 / 4463 |
| ventilador 5 dB | 1052 / 1060 | 2632 / 4440 | 2667 / 4449 |
| música 15 dB | 1052 / 1058 | 2642 / 4429 | 2672 / 4447 |
| música 10 dB | 1051 / 1053 | 2637 / 4437 | 2666 / 4447 |
| música 5 dB | 1050 / 1053 | 2642 / 4427 | 2650 / 4466 |
| conversa 15 dB | n/d¹ | 2644 / 4437 | 2663 / 4462 |
| conversa 10 dB | n/d¹ | 2644 / 4425 | 2661 / 4456 |
| conversa 5 dB | n/d¹ | 2645 / 4424 | 2662 / 4470 |

¹ Com a conversa de fundo, o primeiro texto do Apple costuma vir do falante de fundo, que já está falando na entrada de 1 s sem a fala do pedido; o número não mede o pedido.

### Tempo entre o fim da entrada e o texto final (`finishInput()` → final, ms; mediana / p90)

| Condição | Apple | Parakeet |
|---|---|---|
| silêncio (sala) | 46 / 56 | 48 / 64 |
| ventilador 15 dB | 44 / 58 | 51 / 65 |
| ventilador 10 dB | 53 / 60 | 52 / 63 |
| ventilador 5 dB | 41 / 54 | 49 / 55 |
| música 15 dB | 52 / 64 | 50 / 60 |
| música 10 dB | 40 / 55 | 52 / 57 |
| música 5 dB | 46 / 56 | 45 / 61 |
| conversa 15 dB | 54 / 60 | 50 / 61 |
| conversa 10 dB | 54 / 60 | 52 / 64 |
| conversa 5 dB | 56 / 62 | 52 / 62 |

Falhas de sessão durante as medições: 0.

### Primeiro texto do Apple em função de onde a fala começa (ms depois do início da fala; mediana / p90)

O Apple não publica o texto no instante em que o reconhece: os resultados saem em marcas fixas do áudio recebido (neste experimento, perto de 1,1 s e de 2,05 s depois do início do stream). Por isso o primeiro texto depende de onde a fala cai nessa grade. O corpus principal põe o início da fala em 1,00 s; as linhas abaixo aparam o início de cada arquivo para mudar essa posição.

| Fala começa em | silêncio (sala) | ventilador 15 dB | música 15 dB | Os três juntos |
|---|---|---|---|---|
| 1,00 s (corpus principal) | 1054 / 1062 | 1056 / 1060 | 1052 / 1058 | 1054 / 1060 |
| 0,75 s | 1302 / 1306 | 1303 / 1308 | 1300 / 1307 | 1302 / 1307 |
| 0,50 s | 1551 / 1554 | 1550 / 1553 | 1548 / 1554 | 1550 / 1554 |
| 0,25 s | 853 / 856 | 853 / 857 | 850 / 857 | 852 / 857 |

Juntando as quatro fases: mediana 1058 ms, p90 1551 ms.

### Detector de fala sobre o corpus (tolerância de pausa 100 ms)

`início falso` = o detector declarou início de fala mais de 100 ms antes da fala real (ou seja, no ruído da entrada). `fim` = o silêncio de 700 ms foi detectado e o turno terminou.

| Condição | Início falso com mínimo de 0 · 100 · 150 · 200 · 300 ms | Fala perdida (qualquer mínimo) | Turno terminou (0 → 150 ms) | Cortou a fala (0 → 150 ms) | Atraso do aviso, 150 ms (mediana, ms) | Fim após a fala (mediana, ms) |
|---|---|---|---|---|---|---|
| silêncio (sala) | 0/14 · 0/14 · 0/14 · 0/14 · 0/14 | 0 | 14/14 → 14/14 | 0/14 → 0/14 | 180 | 656 |
| ventilador 15 dB | 0/14 · 0/14 · 0/14 · 0/14 · 0/14 | 0 | 14/14 → 14/14 | 0/14 → 0/14 | 180 | 656 |
| ventilador 10 dB | 13/14 · 6/14 · 2/14 · 2/14 · 2/14 | 0 | 1/14 → 0/14 | 1/14 → 0/14 | 180 | – |
| ventilador 5 dB | 14/14 · 14/14 · 14/14 · 14/14 · 14/14 | 0 | 0/14 → 0/14 | 0/14 → 0/14 | – | – |
| música 15 dB | 4/14 · 0/14 · 0/14 · 0/14 · 0/14 | 0 | 13/14 → 13/14 | 1/14 → 0/14 | 170 | 657 |
| música 10 dB | 14/14 · 8/14 · 8/14 · 7/14 · 4/14 | 0 | 8/14 → 7/14 | 1/14 → 0/14 | 200 | 779 |
| música 5 dB | 14/14 · 14/14 · 14/14 · 14/14 · 14/14 | 0 | 0/14 → 0/14 | 0/14 → 0/14 | – | – |
| conversa 15 dB | 4/14 · 0/14 · 0/14 · 0/14 · 0/14 | 0 | 13/14 → 13/14 | 0/14 → 0/14 | 180 | 659 |
| conversa 10 dB | 14/14 · 12/14 · 9/14 · 6/14 · 3/14 | 0 | 3/14 → 3/14 | 1/14 → 1/14 | 160 | 664 |
| conversa 5 dB | 14/14 · 14/14 · 14/14 · 14/14 · 12/14 | 0 | 0/14 → 0/14 | 0/14 → 0/14 | – | – |

### Escolha da tolerância de pausa (mínimo 150 ms; silêncio, ventilador, música e conversa a 15 dB)

| Tolerância | Fala perdida | Início falso | Atraso do aviso (mediana / p90, ms) |
|---|---|---|---|
| 0 ms | 0/56 | 0/56 | 180 / 420 |
| 50 ms | 0/56 | 0/56 | 170 / 420 |
| 100 ms | 0/56 | 0/56 | 170 / 420 |
| 150 ms | 0/56 | 0/56 | 170 / 420 |
| 200 ms | 0/56 | 0/56 | 170 / 320 |
| 300 ms | 0/56 | 2/56 | 190 / 320 |

### Ruídos curtos isolados: algum deles inicia um turno? (tolerância 100 ms)

| Ruído | Tempo acima do limiar | mín. 0 ms | mín. 100 ms | mín. 150 ms | mín. 200 ms | mín. 300 ms |
|---|---|---|---|---|---|---|
| cup-clink | 140 ms | sim | sim | não | não | não |
| door-thud | 100 ms | sim | sim | não | não | não |
| hand-clap | 40 ms | sim | não | não | não | não |
| keystroke | 20 ms | sim | não | não | não | não |
| mouse-click | 40 ms | sim | não | não | não | não |
| typing-burst | 240 ms | sim | sim | sim | sim | não |

### Estrutura das falas limpas no limiar do detector (RMS 0,02)

| Frase | Duração | Tempo acima do limiar | Maior pausa interna | Pausas ≥ 40 ms | Pausas ≥ 100 ms |
|---|---|---|---|---|---|
| p01 | 1150 ms | 830 ms | 110 ms | 2 | 2 |
| p02 | 3050 ms | 2060 ms | 170 ms | 9 | 5 |
| p03 | 3710 ms | 3020 ms | 120 ms | 7 | 2 |
| p04 | 1100 ms | 790 ms | 90 ms | 2 | 0 |
| p05 | 440 ms | 340 ms | 20 ms | 0 | 0 |
| p06 | 4050 ms | 2620 ms | 150 ms | 15 | 5 |
| p07 | 2910 ms | 2300 ms | 110 ms | 3 | 2 |
| p08 | 2060 ms | 1540 ms | 140 ms | 2 | 2 |
| p09 | 1180 ms | 1000 ms | 60 ms | 2 | 0 |
| p10 | 3610 ms | 2710 ms | 150 ms | 8 | 4 |
| p11 | 1500 ms | 1100 ms | 110 ms | 2 | 1 |
| p12 | 1310 ms | 720 ms | 240 ms | 2 | 1 |
| p13 | 1770 ms | 1140 ms | 100 ms | 5 | 2 |
| p14 | 3080 ms | 2220 ms | 170 ms | 7 | 4 |

### Tamanho do chunk do microfone (mínimo 150 ms, tolerância 100 ms)

O tap do `AVAudioEngine` entrega 100 a 400 ms de áudio por vez (`AVAudioNode.h`: "Supported range is [100, 400] ms"); o corpus principal usa chunks de 20 ms. A primeira versão do detector julgava o chunk inteiro, e com chunks grandes um ruído curto passava a valer como fala. A versão final julga janelas de cerca de 20 ms dentro de cada chunk. A coluna "antes" é essa primeira versão.

| Chunk | Ruídos curtos que abrem um turno, antes | Depois | Fala perdida (140 arquivos) | Início falso (56 arquivos fáceis) | Atraso do aviso no silêncio (mediana, ms) | Fim de fala depois do fim da fala (mediana, ms)¹ |
|---|---|---|---|---|---|---|
| 20 ms | typing-burst | typing-burst | 0/140 | 0/56 | 180 | 657 |
| 100 ms | cup-clink, typing-burst | typing-burst | 0/140 | 0/56 | 200 | 732 |
| 400 ms | cup-clink, door-thud, hand-clap, mouse-click, typing-burst | typing-burst | 0/140 | 0/56 | 200 | 1291 |

¹ Depois do início do turno o fim de fala continua julgando o RMS do chunk inteiro (não mudou), então o chunk grande o atrasa: o silêncio só abre no primeiro chunk inteiramente abaixo do limiar. É o comportamento de antes desta mudança.

### Respostas de uma palavra em voz baixa (Luciana, sala silenciosa; 12 gravações por nível)

"Sim", "Não", "Ok", "Isso", "Pode" e "Cancela", em dois tons, normalizadas para o RMS indicado (a fala do corpus principal está em −26 dBFS; o limiar do detector é 0,02, cerca de −34 dBFS). A tabela mostra quantas das 12 abrem um turno (tolerância 100 ms, chunks de 20 ms; com chunks de 100 ms o resultado é idêntico).

| Nível da palavra | Tempo acima do limiar (mín. / mediana / máx.) | mín. 0 ms | mín. 100 ms | mín. 150 ms | mín. 200 ms |
|---|---|---|---|---|---|
| −20 dBFS | 180 / 360 / 520 ms | 12/12 | 12/12 | 12/12 | 8/12 |
| −26 dBFS | 180 / 320 / 500 ms | 12/12 | 12/12 | 12/12 | 8/12 |
| −32 dBFS | 140 / 240 / 440 ms | 12/12 | 12/12 | 10/12 | 8/12 |
| −38 dBFS | 0 / 60 / 100 ms | 8/12 | 1/12 | 0/12 | 0/12 |

## Leitura dos resultados

1. **Ruído estacionário e música quase não atrapalham o reconhecimento**, até 5 dB. Com ventilador: Apple 20,4% e Parakeet 10,4%, contra 20,0% e 7,5% no silêncio; as diferenças cabem nos intervalos. Com música (sintética) não há piora: o Apple até "melhora" (14,6%), que é variação da amostra de 14 frases, não efeito.
2. **Conversa de fundo é o que pesa.** O Apple vai de 20,0% para 32,5% (25,0%, 30,0% e 42,5% a 15, 10 e 5 dB). O Parakeet segura 8,8% e 10,0% a 15 e 10 dB e desmorona a 5 dB (56,2% ±34): como lê o arquivo inteiro de uma vez, transcreve também o falante de fundo, que a 5 dB está quase tão forte quanto o pedido.
3. **O Parakeet erra bem menos que o Apple** nestas frases: 7,5% contra 20,0% no silêncio. As frases são curtas (cada palavra vale 1,25 ponto) e têm nomes de produto (Safari, Finder, Slack, YouTube), onde o Apple escorrega ("Abre um safári", "Abre um Fy dele"). Concorda com a medição do Lully (`lully-parakeet.md`). Isto não altera o motor padrão, que é decisão da issue #8.
4. **O redutor de ruído clássico não ajuda em nada e piora com ruído que muda:** música +10 pontos no Apple e +4,5 no Parakeet; conversa +12 e +8; ventilador e silêncio, iguais. **Não é o VP do macOS**, que é outro algoritmo e também cancela eco. Mas é um alerta: tirar ruído antes do reconhecedor não é de graça, e quem espera que o VP melhore o WER precisa do dado real para saber.
5. **A latência do texto não depende do ruído.** Do fim da entrada até o texto final: mediana de 40 a 56 ms nos dois motores, em todas as condições. O texto final fica pronto uns 750 ms depois do fim da fala (700 ms de silêncio mais ~50 ms), igual no Apple e no Parakeet.
6. **O primeiro texto do Apple chega em marcas fixas do áudio, não numa latência fixa.** Os resultados saem quando o áudio recebido chega perto de 1,1 s e de 2,05 s do início do stream, e só se já houver fala suficiente. Com a fala sempre começando em 1,0 s (corpus principal) isso dá 1,05 s depois do início da fala em todas as condições; mudando onde a fala começa (tabela acima), o primeiro texto fica entre 0,85 s e 1,55 s depois do início da fala (mediana 1,06 s, p90 1,55 s). O valor não varia com o ruído. Com conversa de fundo o número não vale (o primeiro texto é do falante de fundo).
7. **O texto vem igual de uma rodada para outra?** Para o Apple, sim: repeti o silêncio e as 14 hipóteses saíram idênticas (16 erros em 80 palavras nas duas). Não repeti o Parakeet; ele é um modelo local sem amostragem, mas não testei.

## Tempo mínimo de fala

**Contrato** (fechado com o orquestrador; o #9 não depende deste tipo): `VoiceActivityEvent` (`userSpeechStarted(hostTimeNanos:)`, `endpointReached(hostTimeNanos:)`) sai de `VoiceEndpointingDetector.ingest(_:)`, que passou a devolver `VoiceActivityEvent?` no lugar de `Bool`. `VoicePipeline` publica `VoiceEvent.userSpeechStarted`, sem payload e separado do `.speechStarted(String)` do TTS. `userSpeechStarted` sai **uma vez por turno**, só depois do tempo mínimo. `hostTimeNanos` é o carimbo do chunk que continha o início da fala (o microfone carimba o instante da entrega, e entrega 100 a 400 ms por vez), então pode estar até um chunk atrasado em relação ao som.

**Decisões, com a medição:**

- **150 ms de áudio acima do limiar.** Rejeita os cinco ruídos curtos isolados do corpus que ficam abaixo disso (clique, tecla, palma, batida de porta e copo têm até 140 ms acima do limiar) e **não perdeu nenhuma fala** em 140 arquivos, com mínimos de 0 a 300 ms. Com 100 ms, copo e batida de porta passam; com 300 ms, "Para" (340 ms acima do limiar) fica a 40 ms de ser perdido e o aviso demora 330 ms (mediana) depois do início da fala. No silêncio, com 150 ms, o aviso chega 180 ms depois do início (mediana; p90 420 ms, máximo 460 ms). Com 200 ms, 4 de 12 palavras soltas já não abrem turno, mesmo a −26 dBFS. **A borda é mole em cerca de uma janela:** o mínimo é contado em janelas de ~20 ms e uma rajada conta todas as janelas que toca. Uma rajada de até 100 ms nunca abre turno e uma de 200 ms ou mais sempre abre, em qualquer posição e com qualquer tamanho de chunk (teste que varre a posição em passos de 5 ms, com seis tamanhos de chunk); entre uns 110 e 170 ms depende de onde a rajada cai. O copo sintético (140 ms) está nessa faixa: no corpus, com as janelas alinhadas ao início do arquivo, ele é rejeitado; em outra posição passa.
- **100 ms de tolerância para pausas dentro da fala.** As falas limpas têm pausas de até 240 ms (a vírgula de "Sim, pode enviar") e de 7 a 15 pausas de 40 ms ou mais nas frases longas; sem tolerância, cada consoante oclusiva zeraria a contagem. De 0 a 150 ms o resultado é o mesmo (0/56 falsos, 0/56 perdidos); 200 ms melhora o p90 do atraso (420 para 320 ms) mas se aproxima do ritmo de digitação rápida; 300 ms já dá inícios falsos (2/56).
- **O nível é julgado em janelas de cerca de 20 ms dentro de cada chunk**, e o tempo de fala é a soma do áudio das janelas acima do limiar. Assim o mínimo vale em tempo de áudio, qualquer que seja o tamanho do chunk que o produtor entregue (10 a 400 ms nos testes). Com chunks de 20 ms (a calibração) uma janela é um chunk, e os resultados do corpus ficaram idênticos aos da primeira versão. Um chunk cujo formato não diz a duração do áudio (taxa de amostragem inválida) conta como longo o bastante: falhar aberto mantém o comportamento de antes do mínimo, em vez de impedir todo início de turno.
- **O mesmo mínimo arma o fim de fala.** Sem isso, um clique logo depois do atalho abriria o turno e o fecharia 700 ms depois, com um turno vazio (teste `shortNoiseBurstDoesNotArmEndpointing`).
- **Nada é cortado:** o áudio inteiro continua indo ao reconhecedor; o detector só decide eventos.
- **Durações absurdas saturam** em vez de estourar, uma de cada vez (testes `anAbsurdlyLongSilenceWindowMeansNeverEndingNotACrash` e `anAbsurdlyLongMinimumSpeechMeansNeverStartingNotACrash`; a mutação que tira a saturação os derruba).

**Depois do início, o fim de fala continua julgando o chunk inteiro** (RMS do chunk acima do limiar zera a janela de silêncio), como antes desta mudança, e por isso depende do tamanho do chunk. Medido no corpus (mediana, depois do fim da fala): 657 ms com chunks de 20 ms, 732 ms com 100 ms e 1291 ms com 400 ms. Com o tap entregando 100 ms são uns 75 ms a mais por turno; com 400 ms, mais de meio segundo. A mesma regra faz um ruído curto no silêncio final (10 ms de tecla, a 600 ms da fala) zerar a janela e empurrar o fim, embora esse ruído não conseguisse abrir um turno. Proposta para outro item, junto com o piso adaptativo: julgar o silêncio em janelas também e abrir a janela de silêncio no fim da última janela com fala.

**O que ele não resolve:**

- **Digitação rápida passa** (a rajada do corpus tem 240 ms acima do limiar, com pausas curtas). Teclado perto do microfone é o ruído mais provável de quem está no computador: calibrar com gravação real. O mesmo vale para uma batida longa ou um ruído sustentado: o mínimo é um filtro de duração, não um classificador de fala.
- **Ruído sustentado acima do limiar** (a 10 dB ou mais forte): o tempo mínimo reduz os inícios falsos (41/42 → 19/42 a 10 dB) e não os elimina, e o fim de fala continua sem disparar (achado 1 do resumo).
- **Voz muito baixa** (tabela "Respostas de uma palavra em voz baixa"): a −32 dBFS, 2 de 12 palavras soltas não chegam a 150 ms acima do limiar; a −38 dBFS, nenhuma. Antes da mudança o início de turno bastava de um único trecho acima do limiar. Quem tem esse tipo de voz já estava no limite do próprio limiar de 0,02 (o fim de fala também enxerga mal uma voz assim). O plano B é baixar o mínimo para 100 ms.
- Os ruídos curtos do corpus são sintéticos (amplitude e decaimento escolhidos por mim); um copo ou uma porta de verdade podem ressoar mais que 140 ms.

## Eco: a voz do Versailles voltando pelo microfone

O que o código faz hoje e o que se sabe:

- `EngineAudioOutput` toca a voz do app por um **`AVAudioEngine` próprio** (player node → `outputNode`), sem processamento de voz. `EngineAudioInput` liga o VP no `inputNode` de **outro** engine.
- O SDK diz que o VP "does signal processing on the incoming audio (taking out any of the audio that is played from the device at a given time from the incoming audio)" e que "requires both input and output nodes to be in the voice processing mode". A referência do cancelamento é o áudio que **sai pelo dispositivo**. O cabeçalho não diz se isso inclui o que **outro engine do mesmo processo** toca. Sem microfone não há como saber.
- **Se o cancelamento não cobrir o `EngineAudioOutput`**, a correção robusta é tocar a voz do app no mesmo engine da entrada (player node ligado ao engine que tem o VP), para que o cancelador tenha a referência exata. Isso muda `EngineAudioOutput` e o contrato de `AudioOutput`. Não fiz: não dá para validar sem o teste real e foge do escopo. O comando `echo` do roteiro mostra se é preciso.
- **Com o processamento desligado**, o eco chega inteiro. `VoicePipeline.noteLevel` trata como interrupção do usuário qualquer buffer acima de `speechThreshold` (0,08 RMS, cerca de −22 dBFS) depois dos 300 ms de `echoSuppressionWindow`. Um volume de alto-falante que devolva eco acima disso faz o app se interromper sozinho. Esse caminho **não tem tempo mínimo** e eu não mexi nele (o #13 trata da abertura do Versailles, não da interrupção).
- **Ducking:** por padrão o VP abaixa o volume dos outros sons (`AVAudioVoiceProcessingOtherAudioDuckingLevel.default`), o que inclui a música da pessoa e, possivelmente, a voz do próprio app. `EngineAudioInput` agora pede o nível mínimo (`enableAdvancedDucking: false`, `duckingLevel: .min`). O efeito real também só aparece no teste com microfone. O ducking avançado (`enableAdvancedDucking: true`), que segundo o cabeçalho só abaixa os outros sons enquanto alguém fala, pode abaixar menos; não troquei sem poder ouvir, e a comparação é um item do teste real (música tocando).
- **Correção de formato:** o código lia o formato do microfone **antes** de ligar o VP e instalava o tap com esse formato. O SDK diz que "The output format of the input node and the input format of the output node have to be the same and they can only be changed when the engine is in a stopped state", e ligar o VP reconfigura os dois nós. Agora o formato é lido depois. Não há teste automático para isso, porque exige o hardware de entrada.

## Roteiro para o Gabriel (teste real, uns 15 minutos)

As ferramentas estão em `~/versailles-data/lalande/harness/bench` (um pacote Swift que não entrou no repositório e depende, por caminho local, da cópia de trabalho `~/work/versailles-lalande`, a árvore com as minhas mudanças; depois que o Mansart integrar, troque esse caminho em `Package.swift` pelo do repositório). A primeira gravação pede a permissão de microfone para o app de terminal que você usar: responda você mesmo. Eu só executei estes comandos com arquivos no lugar do microfone (`--simulate arquivo.wav`), para testar as próprias ferramentas; nenhuma gravação real foi feita.

```
cd ~/versailles-data/lalande/harness/bench
swift build -c release --scratch-path ~/.versailles-build/lalande-bench
B=~/.versailles-build/lalande-bench/release/lalande-bench
```

1. **Ruído de fundo e tempo de abertura do microfone** (uns 20 s, em silêncio): `$B floor`. Mostra o RMS da sala com o processamento desligado e ligado, comparado ao limiar de 0,02 do fim de fala, e quanto demora para o microfone entregar o primeiro áudio. Se o VP levar centenas de milissegundos, as primeiras sílabas depois do atalho se perdem. Também informa de quantos milissegundos são os chunks que o microfone entrega de verdade (o detector foi testado com 20, 100 e 400 ms).
2. **Eco** (uns 30 s, alto-falantes no volume de uso): `$B echo`. O app fala e o comando mede o que volta pelo microfone, se passa do limiar de interrupção (0,08) e o que a Apple "entende". Repita com a música tocando para ver se ela é abaixada.
3. **Frases em cinco ambientes** (uns 3 min cada): `$B dictate --tag silencio`, depois `--tag ventilador`, `--tag musica` (tocando nos alto-falantes, volume de trabalho), `--tag conversa` (TV ou podcast baixo ao lado) e `--tag voz-baixa` (sala silenciosa, falando baixo, como com alguém dormindo ao lado: é o caso em que o tempo mínimo mais arrisca perder uma resposta curta). Cada rodada grava quatro frases, com o processamento desligado e ligado, e transcreve com a Apple e o Parakeet.
4. **Tabela:** `python3 ../summarize_real.py` (WER e ruído de fundo por ambiente, modo e motor).
5. **Fones Bluetooth** (AirPods): repita o passo 1 com eles como entrada e escute se o som cai para qualidade de chamada com o processamento ligado.

**Como decidir** (regra da própria issue): se, em `silencio`, o WER com o processamento ligado for **pior** que desligado, a opção começa **desligada**: mude `VoiceInputSettings.defaultReduceNoise` para `false` (e o teste `reduceNoiseStartsOnWhenNothingWasChosen`). Com 4 frases por célula só diferenças grandes valem; repita as frases se ficar na dúvida. Se o eco ou a abertura lenta do microfone aparecerem, vale mais que o WER.

## Gate

Rodado na cópia de trabalho (`~/work/versailles-lalande`, um `rsync` da árvore principal com o meu trabalho em cima), com o `--scratch-path` fora da pasta sincronizada, depois da última mudança de código.

| Passo | Resultado |
|---|---|
| Build estrito: `swift build --build-tests -Xswiftc -warnings-as-errors` | verde, sem avisos |
| Suíte inteira: `swift test -Xswiftc -warnings-as-errors --skip <5 testes de AX>` | verde: `VersaillesRuntimeTests` 532 testes (linha de base 501), `VersaillesMacTests` 295 (igual), e 162, 22 e 106 nos outros alvos (iguais) |
| `scripts/check-portable.sh` | verde |
| Vermelho antes do verde (TDD) | observado em cada fatia: mínimo de fala, tolerância de pausa, evento no pipeline, modelo "Reduzir ruído", tamanho de chunk (clique e batida falhavam com 100, 250 e 400 ms), duração desconhecida, escolha salva |
| Mutação | conferido que os testes caem com: janela do tamanho do chunk inteiro; conversão de `silenceDuration` e de `minimumSpeechDuration` sem saturação; duração da janela ignorando os canais (estéreo contado em dobro); pausa longa que nunca descarta o candidato; `reset()` que não limpa o candidato |
| `/code-review` | duas passagens, abaixo; nenhum achado ficou sem resposta |
| Job Linux do CI (`swift test` no contêiner `swift:6.4`) | **não rodei** (sem Docker neste Mac). Só os fontes foram checados (`check-portable.sh`). Os testes novos usam só a API básica de `UserDefaults`; o único que usa domínio volátil é só de Darwin. Primeiro ponto a olhar se o CI do Linux falhar |

**Cinco testes pulados nas minhas rodadas do `VersaillesMacTests`, e por quê.** Com a árvore principal na linha de base (antes de qualquer mudança minha), o alvo inteiro aborta neste Mac com `AXAccessibilityReader.swift:334: Fatal error: Accessibility hit test reached Versailles' own process`: trabalho ainda não commitado do Le Nôtre na leitura de acessibilidade, que cai quando o teste roda numa sessão Aqua com janelas. Pulei exatamente `ownWindowHitPolicyFollowsWindowServerOrder`, `accessibilityReaderHitTestsTopLeftGlobalPoints`, `onboardingDemoTurnSendsNoAccessibilityRequestToTheOwnProcess`, `inProcessAccessibilityRequestRunsAppKitOnTheCallingThread` e `readerNeverEntersOwnWindowsOffTheMainThread` (a regex está em `~/.versailles-build/lalande-mac-skips.txt`). Nenhum deles toca em voz ou em áudio. Quem rodar a suíte inteira sem pular esses cinco vai ver o aborto, com ou sem as minhas mudanças.

**Primeira passagem do `/code-review` (nível alto, nove achados) e o que fiz:**

| # | Achado | Gravidade | Resolução |
|---|---|---|---|
| 1 | O detector julga o chunk inteiro, mas o tap entrega 100 a 400 ms: o mínimo e a tolerância só valiam para chunks pequenos | importante | **Corrigido.** Janelas de ~20 ms dentro do chunk; testes em seis tamanhos (vermelhos com 100, 250 e 400 ms antes); corpus refeito com 100 e 400 ms (tabela "Tamanho do chunk do microfone"). |
| 2 | Uma resposta curta e baixa ("sim", "não") pode nunca armar o detector, e então nada chama `finishInput()` | importante | **Medido e documentado.** Com janelas, um "sim" de 180 ms acima do limiar abre turno com chunks de 100 ms. O limite real (−32 dBFS: 10/12; −38 dBFS: 0/12) está na nota, com o plano B (100 ms) e uma rodada `voz-baixa` no roteiro. Não criei um fim de fala sem detector armado: o Parakeet não emite parciais, e a decisão mexe no desenho do turno. |
| 3 | A interrupção por voz não tem tempo mínimo; o eco também chega ao detector enquanto o app fala | pré-existente | **Não mexi** (a interrupção por voz é decisão de produto, e o #13 trata da abertura do turno). Documentado em `VoiceEvent.userSpeechStarted` e nesta nota. |
| 4 | Se o VP não liga, a escuta falha | pré-existente | **Comentário corrigido**; mantive o erro (um fallback silencioso trocaria erro por eco). |
| 5 | A escolha salva nunca é lida no app | detalhe | **Corrigido sem tocar em `AppShell/`:** o padrão de `Dependencies.voiceInput` lê `UserDefaults`; teste com a escolha salva (vermelho antes). |
| 6 | Testes vácuos: saturação de `silenceDuration` nunca exercitada; `didFinishInput() == false` não prova nada | detalhe | **Corrigido:** dois testes de saturação separados (confirmados por mutação); asserção vácua removida (o evento `.endpointReached` já cobre). |
| 7 | Comentários que prometem demais ("nunca") ou erram o carimbo de tempo | detalhe | **Corrigido.** |
| 8 | `audioNanos` não saturava e formato inválido zerava a duração em silêncio | detalhe | **Corrigido:** saturação, e duração desconhecida falha aberto (teste). |
| 9 | O comentário do ducking afirma que é o mínimo que o sistema oferece, mas o ducking avançado pode abaixar menos | detalhe | **Comentário corrigido;** a comparação ficou para o teste real. |

**Segunda passagem do `/code-review` (nível médio, só no detector novo e nos testes, oito achados) e o que fiz:**

| # | Achado | Gravidade | Resolução |
|---|---|---|---|
| 1 | O mínimo é contado em janelas: uma janela só em parte acima do limiar vale inteira, e só janela inteiramente quieta conta como pausa, então a borda de 150 ms fica mole (rajadas de 120 a 145 ms abrem turno em algumas posições) | importante | **Documentado e travado por teste, sem trocar o método.** A incerteza é de uma janela (~20 ms), inerente a contar janelas, e a calibração do corpus (chunks de 20 ms) já tinha essa quantização. Os comentários de `minimumSpeechDuration` e `speechPauseTolerance` e esta nota dão a faixa (até 100 ms nunca abre, 200 ms ou mais sempre abre, entre uns 110 e 170 ms depende da posição). Um teste varre a posição em passos de 5 ms com seis tamanhos de chunk. Creditar a fração de cada janela exigiria recalibrar todas as tabelas, sem ganho de produto que eu consiga medir sem gravações reais. |
| 2 | O teste do domínio volátil usa `volatileDomain`, que pode não existir no `swift-corelibs-foundation`, e o CI roda `swift test` no Linux | importante | **Corrigido:** a suíte é só de Darwin (`#if canImport(Darwin)`), e `ScratchDefaults.remove()` só usa `removePersistentDomain` no Darwin. Não consegui rodar o job Linux. |
| 3 | O fim de fala continua julgando o chunk inteiro: a latência depende do chunk, e uma tecla no silêncio final adia o fim | pré-existente | **Não mexi** (é o comportamento de antes). Medi (657, 732 e 1291 ms com chunks de 20, 100 e 400 ms) e deixei a proposta na seção "Tempo mínimo de fala". |
| 4 | Duração desconhecida era representada por `UInt64.max`, que colide com um mínimo "infinito" | detalhe | **Corrigido:** ramo explícito (duração desconhecida sempre qualifica), sem sentinela. |
| 5 | Faltavam testes de formato (estéreo, float32, 44,1 e 48 kHz), de limite de tolerância em chunks grandes e de `reset()` com candidato aberto | detalhe | **Corrigido:** três testes novos (formatos; tolerância de 80 contra 140 ms em seis tamanhos de chunk; `reset`), cada um confirmado por mutação. |
| 6 | Os testes que esperam `[true]` passam mesmo se o pipeline ignorar o valor salvo, e "lembrada pela próxima execução" não prova disco | detalhe | **Corrigido:** um teste faz desligado, ligado, desligado, nada salvo (a marca vira nos dois sentidos); o comentário do teste de persistência diz o que prova e o que não prova. |
| 7 | Comentários e nomes de teste prometem "nunca" | detalhe | **Corrigido.** |
| 8 | Paradas na entrega do microfone não contam como pausa | detalhe | **Documentado** em "Limites". Consertar exige comparar carimbos com a duração do áudio e tolerar o jitter de entrega. |

## Limites desta medição

- **Uma voz sintética só:** a Luciana, em três velocidades e dois tons. Sem outros falantes, sotaques, hesitações ou respiração. O WER absoluto não é estimativa de produto; vale a comparação entre condições.
- **14 frases:** 80 palavras por condição, cada erro vale 1,25 ponto. O intervalo de 95% é de ±6 a ±16 pontos por condição (e ±3 a ±9 juntando os três SNR). Diferenças menores que isso não são evidência. Os `±` do Parakeet com conversa a 5 dB (±34) mostram o pior caso.
- **Música e conversa sintéticas:** a música foi gerada por mim (acordes, baixo, bateria, "voz" de vogais), não é gravada; a conversa é a voz Eddy (Eloquence), sem a prosódia nem o espectro de gente de verdade.
- **Mixagem digital:** o ruído entra no mesmo canal da fala, sem acústica de sala, resposta de microfone, distância nem reverberação. A relação sinal-ruído vale no RMS do trecho; ruído real varia mais.
- **Máquina não ociosa:** a carga média ficou entre 2,3 e 3,5 durante as passagens (outros agentes e o Elyra). As latências são medianas de 140 arquivos, ainda assim com ± dezenas de milissegundos.
- **Uma execução por arquivo.**
- **Tamanho do chunk simulado:** os chunks de 100 e 400 ms são os mesmos arquivos recortados de outro jeito, não a saída do tap. Nenhum teste mediu o tamanho que o `AVAudioEngine` entrega neste Mac; o roteiro (`floor`) mede.
- **Paradas na entrega:** se o microfone parar de entregar por alguns segundos (troca de dispositivo, engine reiniciando), o tempo parado não conta como pausa; só o áudio entregue conta. Duas rajadas separadas por uma parada assim somariam como uma só.
- **Voz baixa sintética:** as respostas de uma palavra são a Luciana normalizada para cada nível. Uma pessoa falando baixo muda também o timbre e o ritmo, e fica mais perto do ruído da sala.
- **Processamento de voz do sistema, eco e ducking: sem número.** Ver as seções acima.
- **Detector:** o limiar é absoluto, então o corpus mede também a partir de que nível de ruído o detector quebra: −41 dBFS passa, −36 dBFS já não, −31 dBFS nunca.
- **Apple Speech:** `AssetInventory.status` devolveu `supported` para pt-BR, que `AppleSpeechAssetStatus.map` lê como `needsDownload`, mas as sessões rodaram sem baixar nada e com resultado coerente. É o que o spike já registrava (`docs/pesquisa/stt-apple-speech.md`, seção 1). Vale o dono do onboarding conferir se há um passo de download desnecessário.

## Fontes consultadas

- Apple, `AVAudioIONode.h` do SDK do macOS 27.2: `setVoiceProcessingEnabled:error:` (modo de renderização manual, formatos dos nós, só com o engine parado) e `voiceProcessingOtherAudioDuckingConfiguration` (padrão e níveis). Decidiu o teste offline, a ordem de leitura do formato e o ducking mínimo.
- The Swift Programming Language, "Concurrency", seção "Sendable Types" (https://docs.swift.org/swift-book/documentation/the-swift-programming-language/concurrency/): um tipo valor só com estado `Sendable` pode ser `Sendable`, e a conformidade só é implícita se o tipo **não** for `public`. Por isso `VoiceInputSettings` declara `Sendable` explicitamente.
- The Swift Programming Language, "Attributes", `@Sendable` (https://docs.swift.org/swift-book/documentation/the-swift-programming-language/attributes/): "Applying this attribute to a function type has the same meaning as conforming a non–function type to the `Sendable` protocol". Por isso `Dependencies.voiceInput` é `@Sendable () -> VoiceInputSettings`, e `Dependencies` continua `Sendable`.
- Swift 6.4, anúncio de 15/09/2026 (https://www.swift.org/blog/swift-6.4-released/): lido; nenhuma das novidades (`await` em `defer`, `withTaskCancellationShield`, acessores `borrow`/`mutate`) muda as decisões desta nota. `Synchronization.Mutex` não é opção: o `.swiftinterface` do SDK marca `@available(macOS 15.0, …)` e o pacote mira macOS 14, então ficaram o `NSLock` e o `LockedState` que o projeto já usa. Tempos de fala usam `Duration`.
- `docs/pesquisa/stt-apple-speech.md` e `docs/arquitetura/notas-2/lully-parakeet.md`: método de WER, ritmo de 20 ms e latências de referência do Apple Speech.

## Como reproduzir

Tudo em `~/versailles-data/lalande/` (fora do repositório; sugiro ao Mansart levar `harness/` para `bench/lalande/`, trocando o caminho da dependência em `Package.swift`):

- `python3 harness/make_corpus.py` refaz o corpus (uns 25 s); `python3 harness/make_short_words.py` gera as 48 respostas de uma palavra.
- `bench`: `lalande-bench recognize --engine apple|parakeet --variant raw|dn`, `detector [--chunk-ms N]`, `short-words`, `status`, `vp-probe` (e os comandos do roteiro). `python3 harness/chunk_compare.py` compara o detector por tamanho de chunk.
- `results/before-chunk-fix/` guarda a saída da primeira versão do detector (a que julgava o chunk inteiro), usada na coluna "antes" da tabela de tamanho de chunk; ela não se refaz sem aquele código.
- `harness/run_all.sh` roda as quatro passagens de reconhecimento em sequência (uns 40 min); `python3 harness/summarize.py` gera as tabelas em `results/summary.md`.
