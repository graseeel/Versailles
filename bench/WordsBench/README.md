# WordsBench

Mede se o Parakeet escreve certo as palavras que a pessoa usa (nomes de apps, de gente, de coisas) **sem** e **com** a lista dela, e se a lista faz aparecer palavra que ninguém disse. Não abre o microfone nem toca som.

`Sources/WordsBench/FromTheApp` tem links para os arquivos do app, então `check` e `cut` medem o código de verdade. Compila só com as ferramentas de linha de comando.

```sh
swift build -c release --package-path bench/WordsBench --scratch-path ~/.versailles-build/words-bench
~/.versailles-build/words-bench/release/words-bench voices --data <pasta>
~/.versailles-build/words-bench/release/words-bench check --detail --data <pasta> --model <pasta parakeet-ultra-coreml>
```

| Comando | O que faz |
|---|---|
| `voices` | grava as frases com o `say`, fora do repositório |
| `check` | código do app, sem e com a lista: acertos por palavra, trocas erradas e custo |
| `cut <wav> --cut 5.2-6.4,…` | o mesmo em trechos de uma gravação real |
| `read` | escreve num arquivo cada trecho parecido com uma palavra e as duas probabilidades, para escolher os limites |
| `boost --bonus 1,2,3` | o caminho que não foi escolhido: pontos para a palavra durante a leitura |
| `hear` | grava os pedidos de `pedidos.tsv` em cada voz e guarda o que o Parakeet escreve |
| `route` | o que o app faz com cada um, chamado pelo nome e na janela aberta: na hora, modelo ou ignorado; `--detail` mostra todos, `--time` mede a leitura |
| `pieces` | como o vocabulário do modelo escreve cada palavra |

Opções de `check`: `--detail` mostra cada frase mudada, `--every 9` usa uma em nove, `--once` lê uma vez só (o tempo fica menos confiável), `--rotate` dá uma voz por frase, `--texts` guarda os textos sem a lista e `--without` nunca passa a lista, para comparar a memória.

## Frases

`frases.tsv`, separado por tabulação: palavra, frase e, se preciso, como um brasileiro a diz (só para o `say`). Palavra sem frase está na lista e nunca é dita. Frase sem palavra não pode mudar.

São 8 falantes sintéticos feitos de duas vozes (uma brasileira e uma portuguesa), com velocidade, tom e ruído diferentes. Confira quais vozes o seu Mac tem: o `say` usa a voz padrão, sem avisar, quando a pedida não está instalada.

`pedidos.tsv`: língua, onde o pedido devia acabar (`agora` ou `modelo`) e a frase, dita como gente fala ("é…", "ó", "deixa eu ver").
