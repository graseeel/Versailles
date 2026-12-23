# Ruído na escuta (issue #13)

Medição de 20/12/2026 num Mac de desenvolvimento (macOS 27). Desenho: o detector (`VoiceEndpointing`) só declara que a pessoa começou a falar depois de 150 ms de áudio acima do limiar, com tolerância de 100 ms para pausas, julgando janelas de ~20 ms dentro de cada bloco do microfone. O mesmo mínimo arma o fim de fala. Nenhum áudio é cortado: o detector só decide eventos.

A medição usou limiar fixo de 0,02 RMS (−34 dBFS). Depois dela o código ganhou um piso de ruído adaptativo (`adaptiveNoiseFloorEnabled`), que os números abaixo não cobrem.

## Método

14 pedidos em pt-BR na voz sintética Luciana (`say`), 3 velocidades e 2 tons, a −26 dBFS; ruído de ventilador, música sintética e conversa de fundo a 15, 10 e 5 dB de relação sinal-ruído, mais sala silenciosa (140 arquivos). Reconhecimento pelos provedores do app: Apple Speech no aparelho e Parakeet.

## Taxa de erro de palavras (15, 10 e 5 dB juntos; ± intervalo de 95%)

| Ruído | Apple | Apple + `afftdn` | Parakeet | Parakeet + `afftdn` |
|---|---|---|---|---|
| silêncio | 20,0% ±8 | 18,8% ±10 | 7,5% ±7 | 7,5% ±6 |
| ventilador | 20,4% ±5 | 20,0% ±5 | 10,4% ±4 | 10,8% ±5 |
| música | 14,6% ±5 | 24,6% ±7 | 6,7% ±3 | 11,2% ±5 |
| conversa | 32,5% ±8 | 44,2% ±9 | 25,0% ±13 | 33,3% ±15 |

- Ventilador e música quase não atrapalham; a conversa de fundo é o que pesa.
- O redutor clássico `afftdn` (só referência, **não** é o processamento de voz do macOS) não ajudou e piorou com ruído variável.
- Do fim da entrada ao texto final: mediana de 40 a 56 ms nos dois motores, em qualquer ruído.
- O primeiro parcial do Apple sai em marcas fixas do áudio (perto de 1,1 s e 2,05 s do início do stream), entre 0,85 s e 1,55 s depois do início da fala.

## Tempo mínimo de fala

- Sem ele, 8 de 56 arquivos fáceis (silêncio e 15 dB) tinham início falso; com 150 ms, 0, sem perder nenhuma fala em 140 arquivos.
- Ruídos curtos sintéticos (tecla, clique, palma, porta, copo) não abrem turno; digitação rápida (240 ms) passa.
- A borda é de cerca de uma janela: até 120 ms nunca abre, a partir de 160 ms sempre abre.
- Julgar o bloco inteiro falhava: o tap entrega de 100 a 400 ms por vez, e com 400 ms cinco dos seis ruídos abriam turno. Por isso as janelas.
- Voz baixa é o limite: palavras soltas abriram turno em 10 de 12 a −32 dBFS e em 0 de 12 a −38 dBFS.
  Desde 23/12/2026 o limiar acompanha a sala silenciosa: vale 3 × o ruído medido + 0,002, no máximo os 0,02 de antes, e nunca menos que 2 × o ruído + 0,002. Abaixo dos 0,02 só vale voz com pausas de até 40 ms, para teclas baixas não abrirem turno. Esse limiar só vale para **começar**: depois, silêncio é o que fica abaixo de 40% da altura desta fala (no máximo 0,02), e um som baixo e curto como uma tecla não recomeça a contagem. Quem chamou pelo nome começa o pedido acima de 40% da altura da chamada. Dita 1 s depois de abrir, a palavra a −38 dBFS abre turno em 10 de 10 com ruído até 0,003, e em 0 de 10 com ruído de 0,006.
- Com ruído forte o limiar fixo não encerrava o turno (a −31 dBFS, nunca).
- O fim de fala julga o bloco inteiro: mediana de 657, 732 e 1291 ms depois da fala com blocos de 20, 100 e 400 ms.

## "Reduzir ruído"

`VoiceInputSettings` (`Versailles.reduceNoise`), lido a cada início de escuta, liga o processamento de voz do sistema com o mínimo de atenuação dos outros sons. **Padrão desligado.**

Medimos: com ele ligado, os outros apps recebem o microfone cerca de 27 dB mais baixo enquanto o Versailles está aberto. Acontece mesmo sem escutar, porque o motor de áudio fica preparado para o próximo atalho. É um defeito conhecido do macOS ([WebKit 294623](https://bugs.webkit.org/show_bug.cgi?id=294623), [Mozilla 1922313](https://bugzilla.mozilla.org/show_bug.cgi?id=1922313)). No uso real com a opção desligada, o reconhecimento funcionou bem.

A opção fica em Ajustes › Voz e vale na hora: o motor preparado é trocado. Ao desligar, o motor com processamento de voz é solto logo ou, se estiver em uso, quando a escuta (ou a resposta que toca nele) termina.

Quem já escolheu mantém a escolha. O ganho da opção em lugar barulhento ainda não foi medido: o processamento de voz não roda sobre arquivo (erro −10863 no modo offline).

Desligado, nada cancela o eco das respostas faladas. Quem evita que o app ouça a si mesmo é o `VoicePipeline`: fora do modo de segurar o atalho, o som ouvido durante uma resposta não vai ao reconhecedor, a não ser que alguém fale bem mais alto que ela (`BargeInGate`).

O formato do microfone precisa ser lido **depois** de ligar o processamento de voz, que reconfigura os nós.

## Limites da medição

Uma única voz sintética, 80 palavras por condição (cada erro vale 1,25 ponto), ruído misturado digitalmente, uma execução por arquivo. Vale a comparação entre condições, não o erro absoluto.
