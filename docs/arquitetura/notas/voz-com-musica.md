# Voz com música tocando no próprio Mac (etapa 111)

Com música saindo dos alto-falantes, o microfone do MacBook ouve a música junto com a voz e os pedidos se perdem. O Mac sabe o que está tocando, então o `EchoCanceller` (`Sources/VersaillesMac/Audio/EchoCanceller.swift`) aprende o caminho do alto-falante até o microfone e subtrai a música. Esta etapa traz só essa peça e a bancada; ela ainda não está ligada ao app.

## A conta

- 16 kHz, blocos de 256 amostras (16 ms), sem atraso a mais na saída.
- Filtro no domínio da frequência com 12 partes de 16 ms (192 ms de sala) e duas referências: a soma e a diferença dos canais, que se parecem menos entre si do que esquerdo e direito.
- Passo de Kalman por frequência (modelo de Enzner e Vary, 2006; forma particionada de Kuech, Mabande e Enzner, 2014). O que sobra no microfone conta como ruído da medida: quando alguém fala, o filtro aprende menos em vez de desaprender. 30% do erro do próprio bloco entra nessa conta na hora, para o começo da voz não estragar o que já se sabe.
- O atraso (0 a 300 ms) vem da correlação branqueada entre microfone e referência, em cerca de 0,3 s de música. O filtro começa pelo menos 10 ms antes do som mais forte.
- No primeiro segundo depois de achar o atraso, cada bloco também relê dois blocos anteriores. Na gravação real, partindo do zero, isso dá de 3 a 13 dB a mais entre 0,5 e 1,5 s de música.
- `personSpeaking` compara, em 10 faixas de 190 Hz a 5 kHz, o que sobrou com o resto de música esperado e com o ruído do ambiente.
- `outputGainChanged` multiplica o que foi aprendido. `reset` esquece tudo: serve para troca de microfone ou de alto-falante. Entre uma escuta e outra basta guardar o objeto.

## Gravação real

MacBook Pro, alto-falantes e microfone do próprio Mac, volume 0,56, 74,5 s, 22/12/2026. A gravação não está no repositório. Acima de 300 Hz (abaixo disso o ronco do microfone é mais alto que a música):

| Trecho só com música | Tirado |
|---|---|
| 0,5 a 1 s / 1 a 1,5 s / 1,5 a 2 s do começo | 8,6 / 13,4 / 10,8 dB |
| 2 a 3 s / 3 a 5 s | 15,2 / 20,6 dB |
| logo depois de 13 s de fala quase seguida | 13,2 dB |
| trechos seguintes | 26 a 29 dB |
| acordando sem saber nada em outros 5 pontos, após 0,5 / 1 / 1,5 s | 16 a 21 / 21 a 25 / 24 a 27 dB |

- `personSpeaking`: nenhum falso em 2181 blocos só com música; 677 de 717 blocos com voz alta; os 24 começos de fala foram notados em 32 ms.
- Com a referência de outro momento (como num fone de ouvido, em que a música não chega ao microfone), a saída muda 0,01 dB.
- Custo: 23 µs por bloco no MacBook Pro da gravação e 33 µs num M1, 0,1 a 0,2% de um núcleo; perto do dobro no primeiro segundo.

## O texto reconhecido

O Parakeet do app, no mesmo Mac, nos 23 trechos com voz da gravação:

- **Sem** o cancelador, 10 trechos perderam ou trocaram palavras do pedido; um deles saiu em outro alfabeto.
- **Com** ele, os pedidos desses 10 trechos ficaram legíveis, e nenhum dos outros 13 piorou.
- Continuam errados, com ou sem ele, nomes próprios: o do app, com grafia que varia, e o do YouTube, que sai "o tube" em três trechos.

Não houve transcrição de referência feita à parte: a comparação é entre os dois textos e a lista de pedidos combinada antes da gravação. Com esse resultado, não há redutor para o que sobra: ele só poderia distorcer a voz.

## Limites

- Uma gravação, um Mac, um volume e uma pessoa.
- Notas que ainda não tinham tocado chegam a frequências que o filtro não conhece; por isso o ganho cai por instantes nos primeiros segundos.
- Se o alto-falante distorcer muito em volume alto, a parte distorcida não sai: a conta é linear.
- A simulação da bancada mediu só os dB e a detecção de voz: o texto dela ainda não foi medido.
