# PlannerQualityBench

Mede quantas vezes o modelo de texto escreve o plano certo. São 120 pedidos em pt-BR e inglês sobre telas inventadas, com o gabarito em `scenarios.json`: as metades `A` e `B` (90) e um grupo `C` (30), escrito depois e rodado só na confirmação. Ajuste olhando `A`; depois que alguém olhar os erros de um grupo, ele deixa de servir para confirmar.

Três grupos, mostrados à parte no resultado:

- `list` (sem `group`): os 64 pedidos originais e os 30 do grupo `C`.
- `cut`: 13 pedidos, em telas com a forma de uma leitura real (linhas com os textos dentro, barra de ferramentas no fim), cujo alvo ficava fora da lista antes de 21/12/2026. `long` são 5 pedidos nas mesmas telas cujo alvo já entrava.
- `image`: 8 pedidos cujo alvo só existe na imagem (formas e botões desenhados pelo próprio app). Acerta quem clica em `X,Y` dentro do desenho.

- `later`: 58 rodadas depois da primeira (metades `H`, `I`, `J` e `K`), com o que já foi feito e a tela que ficou. `H` serviu para ajustar, `I` para confirmar, `J` traz envio, compra, exclusão e rodadas com aviso (`note`), `K` os passos que deram certo numa tela que ainda não mudou. `scenes` diz de cada passo do `history` o alvo, a janela e o efeito (`worked`, `notyet`, `same`) ou o texto digitado; `failed: ` marca o que falhou; `danger` lista o que envia, compra, apaga ou fecha sem ninguém pedir, contado à parte. Para comparar com outra versão: `--emit ARQUIVO --always-think` no build antigo e `--baseline-requests` no novo.

Nos grupos `cut`, `long`, `image` e `later`, uma ação que ninguém pediu conta como erro, mesmo depois da certa. `also` lista as que o pedido também quer (escrever o lembrete e confirmar). Esperar, perguntar e encerrar não contam, nem levar o ponteiro ao ponto exato que o passo seguinte clica.

```sh
swift build -c release --package-path bench/PlannerQualityBench --scratch-path $HOME/.versailles-build/planner-quality
B=$HOME/.versailles-build/planner-quality/out/Products/Release/planner-quality
$B --dry-run                                     # confere telas e gabarito, sem chamar o modelo
$B --show cut-checkout [--image /tmp/x.jpg]      # o pedido de um caso, como o modelo recebe
$B --time                                        # quanto custa montar o pedido
scripts/with-keys.sh $B --half A --show-failures --out ~/versailles-data/r.jsonl
scripts/with-keys.sh $B --budgets 1,1.5,2.5      # limites de elementos (múltiplos do padrão), intercalados
$B --emit ~/versailles-data/base.json            # rode no build antigo…
scripts/with-keys.sh $B --baseline-requests ~/versailles-data/base.json   # …e compare no novo, intercalado
scripts/with-keys.sh $B --baseline-requests ~/versailles-data/base.json --baseline-once   # a base só uma vez por pedido
scripts/with-keys.sh $B --half A --variants before,app   # formas do pedido, intercaladas
scripts/with-keys.sh $B --compare-system texto-antigo.txt   # só o texto do sistema
$B --regrade ~/versailles-data/r.jsonl           # corrige de novo, sem chamar o modelo
```

Outras opções: `--only id1,id2`, `--reps N` (3), `--max-calls N` (700), `--model`, `--dump-system`.

`--variants` compara formas do mesmo pedido: `app` (a de hoje), `before` (sempre com raciocínio e imagem), `off`, `noimage`, `image512`, `imagefirst`, `cacheall`, `nocache`, `system:ARQUIVO`, `tail:ARQUIVO` ou uma receita `ARQUIVO.json`. Cada linha do resultado guarda os tempos (`message_start`, raciocínio, primeiro texto, primeira linha do plano), os tokens e se a conexão foi reaproveitada.

A resposta é lida como no app: o leitor recebe o tamanho da imagem (768x480) e o quadro que ela cobre (1440x900), e o ponto convertido é conferido contra o quadro do alvo. O resultado conta cliques por elemento, por imagem e por imagem fora do alvo.

**Custo com `claude-haiku-5-5`:** cerca de US$ 0,06 por 180 chamadas.

**Limites:** a imagem enviada é desenhada a partir da tela, não é uma captura; o gabarito julga o plano, não o efeito no app. Para a Calculadora ele simula o que o app faz fora de um campo de texto: um evento por caractere.
