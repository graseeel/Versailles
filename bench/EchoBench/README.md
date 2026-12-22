# EchoBench

Mede o `EchoCanceller` (tira do microfone a música que o próprio Mac toca) pelo que importa: o texto que o Parakeet entende **sem** e **com** ele. Não abre o microfone nem toca som.

`Sources/EchoBench/FromTheApp` tem links para os arquivos do app, então a bancada mede o código de verdade e compila só com as ferramentas de linha de comando.

## Simulação

```sh
swift build -c release --package-path bench/EchoBench --scratch-path ~/.versailles-build/echo-bench
~/.versailles-build/echo-bench/release/echo-bench --text --detail --model <pasta parakeet-ultra-coreml>
```

Sete pedidos em duas vozes do `say`, por cima de uma música gerada (acordes, baixo, bateria e uma voz em português), com uma sala inventada para cada alto-falante, um pouco de saturação e ruído de fundo de RMS 0,003.

- `--lead 1.5,6`: segundos de música antes do pedido. `--ratio -5,0,5,10`: voz em relação à música, em dB.
- Sem `--text` não usa o modelo: só mede quanto saiu, em segundos.
- `--data <pasta>`: onde ficam as vozes geradas, fora do repositório.

| Coluna | Significado |
|---|---|
| `dB before / during` | música tirada logo antes do pedido e durante ele |
| `false voice / found` | blocos com `personSpeaking` só com música, e com voz |
| `learned s` | segundos de música até tirar 10 dB |
| `exact sentences` | pedidos entendidos sem erro: sem, com, e a voz sozinha |
| `word errors` | palavras erradas: sem, com, e a voz sozinha |

## Gravação real

```sh
echo-bench real <pasta com mic.wav e ref.wav> --cut auto --model <pasta>
```

Os dois arquivos começam juntos. `--start 29` acorda o cancelador nesse segundo, sem saber nada; `--music 29-34` diz quanto saiu num trecho só com música (acima de 300 Hz); `--headphones` usa a referência de outro momento, como se a música não chegasse ao microfone. As gravações ficam fora do repositório.
