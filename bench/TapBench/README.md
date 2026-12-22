# TapBench

Mede a torneira do Core Audio (`SystemAudioTap`), que dá ao app o som que o Mac está tocando com uma permissão só de áudio. Só para quem desenvolve.

`Sources/TapBench/FromTheApp` tem links para os arquivos do app, então a bancada mede o código de verdade.

```sh
bench/TapBench/run.sh 20
```

**Na primeira vez o macOS pergunta se pode**: esteja na frente do Mac e clique em "Permitir". Compilar de novo com mudanças troca a assinatura, e o macOS pode perguntar outra vez. O `run.sh` monta um app pequeno porque, aberta direto no terminal, a permissão seria do terminal.

Deixe uma música tocando em outro app. No meio, mude o volume e a saída de som (caixa, fone) para ver o que acontece. Nada é gravado: só números, na tela e em `~/.versailles-build/tap-bench/last-run.txt`.

| Linha | Significado |
|---|---|
| `Open after` | quanto demorou para ligar; na primeira vez pode incluir a espera pelo clique |
| `first block`, `first sound` | quando chegou o primeiro bloco e o primeiro som que não é zero |
| `blocks`, `sizes` | quantos blocos e de quantos quadros |
| `level` de cada segundo | o nível; compare com `gain` ao mudar o volume: o filtro conta com um nível que **não** muda junto |
| `holes`, `overlaps` | blocos que não começam onde o anterior acabou (mais de 1 ms) |
| `time jumps` | vezes em que a hora pulou mais de 20 ms, o limite do app |
| `delay` | do primeiro quadro do bloco até ele chegar ao app; o microfone espera no máximo 120 ms |

`only zeros` com música tocando quer dizer que a permissão foi negada.
