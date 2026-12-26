# WeightBench

Mede quanto o app gasta enquanto ninguém pede nada: processador, vezes que ele acorda, memória e energia. Não abre o microfone, não toca som, não pede permissão e não chama serviço nenhum.

O som inventado passa pelas peças de verdade do app, no ritmo de verdade: o conversor do microfone, o `MusicFilter` com o cancelador, a escuta do nome com o portão de voz e o modelo do nome. As perguntas ao Core Audio também são feitas de verdade. Só a resposta delas é a do estado medido.

```sh
swift build -c release -Xswiftc -enable-testing --package-path bench/WeightBench --scratch-path ~/.versailles-build/weight-bench
cd <raiz do repositório>
~/.versailles-build/weight-bench/release/weight-bench silence
```

| Estado | O que acontece |
|---|---|
| `nothing` | só a bancada com o microfone, para descontar de `silence` e `talk` |
| `nothingPlayed` | só a bancada com o microfone e o que o Mac toca, para descontar de `zeros` e `music` |
| `silence` | chamada por voz ligada, sala quieta, nenhum app com som |
| `zeros` | o mesmo, depois que outro app tocou música, pausou e deixou a saída aberta |
| `music` | outro app toca música e o microfone a ouve |
| `talk` | alguém conversa perto do Mac sem chamar, e nada toca |

- `--seconds 60 --warmup 15`: quanto mede, e quanto espera antes.
- `weight-bench pid <número>`: um processo seu já aberto, como o app instalado.
- `VERSAILLES_TREE=<outra cópia>` na compilação: mede outra versão com a mesma bancada.

| Coluna | Significado |
|---|---|
| `instr_M_s` | milhões de instruções por segundo. É o número a comparar: quase não muda com a carga do Mac |
| `cpu_ms_s` | milissegundos de processador por segundo. Muda com a velocidade em que o núcleo estava |
| `wakeups_s`, `interrupts_s` | vezes que tirou o processador do repouso, e interrupções |
| `energy_mW` | energia do processo, contada pelo sistema |
| `footprint_MB` | memória de agora, com a bancada e o som inventado junto: as duas primeiras linhas mostram quanto é só deles. Serve para comparar versões no mesmo estado |
| `allocs_s`, `alloc_KB_s` | pedidos de memória, contados nos 20 s depois da medida |

Fica de fora o que é de outros processos (o `coreaudiod`, a captura de som do sistema) e o motor de áudio do microfone, que a bancada não abre.

## Referência: versão 0.2.2

Mac com M1 e 8 GB, macOS 27, 25 processos na lista do Core Audio, média de 3 vezes de 60 s, com os estados rodando lado a lado.

| Estado | `instr_M_s` | `cpu_ms_s` | `interrupts_s` | `footprint_MB` | `allocs_s` |
|---|---|---|---|---|---|
| `nothing` | 0,14 | 0,23 | 12 | 28 | 12 |
| `nothingPlayed` | 0,66 | 0,94 | 62 | 36 | 63 |
| `silence` | 5,2 | 5,5 | 12 | 35 | 262 |
| `zeros` | 29,3 | 22,2 | 68 | 57 | 1.742 |
| `music` | 56,4 | 31,4 | 68 | 45 | 1.651 |
| `talk` | 20,6 | 18,9 | 15 | 31 | 584 |

O custo de `silence` e `talk` cresce com o número de processos na lista do Core Audio. Compare só medidas feitas no mesmo Mac.
