# O som do nome

**O que é.** Uma rede pequena que ouve 1,5 s do começo de uma frase e responde de 0 a 1: quanto aquilo soa como "Versailles". Não escreve palavras e não conhece outro nome. Ajuda quando o reconhecedor escreve o nome como outra coisa: "Nessa abre o Safari", "For sales, mute".

**Como o app usa.** A nota só diz que o nome foi dito. Vira chamada se o que sobra, sem as primeiras 1 a 3 palavras, é um pedido: algo feito na hora, uma ordem clara ou uma pergunta. "Versailles fica na França" tem nota alta e não abre nada. Essa chamada vale menos do que o nome escrito: enviar, pagar, apagar e encerrar app continuam perguntando. As regras e os limites estão em `NameInTheSound.swift`; a conta, em `SoundOfTheName.swift`.

**Privacidade e custo.** Tudo roda no computador da pessoa, no Mac e no Windows. Nada é gravado, e o som fica na memória só até a nota sair. Parado, nada roda. Os pesos entram na memória quando a escuta pelo nome liga e saem quando ela desliga.

| | |
|---|---|
| Entrada | 24.000 amostras (16 kHz, mono), com a fala começando em 0,15 s |
| Por dentro | 40 faixas de frequência × 148 instantes, sem o volume; 7 camadas de convolução; 132 mil números |
| Arquivo | `Resources/NameSound/versailles.f16`, 264 KB, em ponto flutuante de 16 bits |
| Tempo por janela | 0,35 ms (mediana), 0,48 ms (pior), só com o Accelerate; são três por frase |
| Memória | 1,8 MB |

## Dados do treino

14 mil frases ditas por 28 vozes sintéticas (Piper), com e sem o nome e com palavras parecidas, mais gravações reais: MLS em português e francês e LibriSpeech em inglês. Cada som foi variado em ruído, sala, volume e velocidade. A lista de créditos está no `NOTICE`.

- **Licenças aceitas:** CC BY 4.0, Apache 2.0, CC0 e domínio público.
- **Fora:** vozes afinadas de bases só para pesquisa ou não comerciais.

## Números

Medidos com 615 chamadas e 748 falas que não chamam, todas de vozes sintéticas, e com 36,6 h de leitura de gente real. Cada limite foi escolhido em sons separados do treino, pela parte de falsos aceitos neles.

A nota é a maior de três janelas: 50 ms antes do começo achado, nele e 50 ms depois. Com o mesmo número de falsos ela não acha mais, mas erra menos quando o começo foi achado errado (com erro de 200 ms, 78% contra 73%).

| Limite no app | Para quê |
|---|---|
| 0,600 | o que o app faz na hora, sem modelo; ouvir a frase até o fim |
| 0,903 | uma ordem clara ou uma pergunta, que vai ao modelo; e mandar parar |
| 0,930 | só o nome, sem um pedido que confirme |

O de 0,903 deixa passar 2% dos sons sem o nome separados para isso. O de 0,600 foi escolhido depois, com as 222 chamadas abaixo: dá o mesmo que 0,550 e erra menos com outros nomes. Só o nome fica em 0,930 porque perto de 0,97 metade das chamadas certas se perde.

Com uma janela só, a 2% de falsos:

- O som acha 513 das 615 chamadas em silêncio e 537 com ruído. Somando o que o reconhecedor já acertava, o nome vai de 383 para 581.
- "Versái", quase nunca escrito como o nome: 88 de 104.
- Das 748 falas que não chamam, 1 passa em silêncio e 6 com ruído.

## Onde o nome acaba

Só com a nota no limite e até 12 palavras no texto:

1. Se a primeira palavra começa 0,35 s ou mais depois da voz, o nome não foi escrito. O texto inteiro é o pedido, se for um. Mas às vezes essa palavra é o fim do nome: "sai, que horas são em Tóquio". Aí ela sai, se o resto é um pedido. "Sai da conta" fica inteiro.
2. Senão, tiram-se 1, 2 ou 3 palavras, e vale o primeiro corte que o app faz na hora. Uma conta e a hora ou a data daqui também são na hora.
3. Se nenhum, vale o primeiro que é ordem clara ou pergunta, desde que a palavra seguinte comece de 0,4 a 1,3 s depois da voz. É quanto o nome dura.
4. Se o que sobrou ainda começa pelo que pode ser o fim do nome ("Ver sai, que horas são em Tóquio") e o resto também é um pedido, essa palavra sai. "Sai da conta" e "vai para a segunda aba" ficam inteiros: depois de "vai", "para" não é uma ordem.

Uma palavra solta só vale como pedido se for um comando: "mute" vale, "me" não.

Um "não" nunca é cortado, nem quando é a primeira palavra: "Não fecha o Safari", com o nome fora do texto, não fecha. Uma parada também não: "para de aumentar o volume" nunca vira "aumentar o volume". E os dois valem com um resto do nome antes: "First, I não desce a página" não desce. Também não é pedido o que vem depois de quem faz a ação ("ela fecha a loja"), nem "de novo" ou "again", que terminam frases comuns. Depois do corte, só "para", "pare" e "stop" sozinhos mandam parar, e "pausa" pausa o que toca, sempre com 0,903.

**Com duas vozes.** Quando outro reconhecedor lê a mesma frase, vale o que ele escreveu. Se ele não achou pedido, o do primeiro fica de pé quando os dois escreveram as mesmas palavras, ou quase os mesmos sons num pedido feito na hora ou de até três palavras: "abre as notas" e "Vê Sales. Abri as notas". Numa frase longa isso não prova nada. Também não vale se o segundo ouviu um "não", uma parada, quem faz a ação, o nome de outra pessoa ou um verbo no passado.

**Chamou, e nenhuma das duas entendeu o pedido.** A pílula que já estava na tela fica aberta e pede só o pedido de novo, em vez de sumir (`SecondHearing.isACallMisheard`). Para isso a nota tem de passar de 0,930, e os dois textos têm de ter até três palavras depois do nome, sem falar dele ("Versailles é lindo"), sem negar e sem chamar outra pessoa. O que for dito nela vale tanto quanto depois do nome achado só pelo som. Com som saindo do Mac, só quando a medida diz que as duas leituras são de alguém na sala.

O nome só conta como escrito enquanto está no texto. Às vezes o reconhecedor escreve "Versalhes" no começo e, no fim da frase, troca por "Vê Sales, tira o som". Aí volta a valer o som.

**Outros nomes.** Para o som, alguns nomes de gente parecem "Versailles": "Rafael, abre o YouTube" passava em 14 de 30 falas. Por isso o texto pode vetar. Se as palavras tiradas, sem "oi", "ei" ou "hey", são só um ou dois nomes de gente ou tratamentos ("Rafael", "mãe", "João Pedro"), ou se uma delas é o nome de outro assistente ("Siri", "Alexa"), não é chamada. Vale também com mais palavras depois do nome: "mãe do céu, que horas são".

As listas estão em `GivenNames.swift`. "Nessa", "miles", "percy", "sales" e "man" ficaram de fora de propósito, porque o reconhecedor às vezes escreve "Versailles" assim. Em 5.046 textos escritos para "Versailles", nenhuma chamada certa é barrada. Em 1.200 falas que chamam outra pessoa, em silêncio, sobram 4 ações erradas; com ruído, 13.

| | Certas | Erradas | Sem ação |
|---|---|---|---|
| 222 chamadas que só o som ganhou | 164 | 20 | 38 |

Quase todas as erradas são um pedido mal ouvido, que nenhum corte salva. A regra foi afinada vendo parte dessas chamadas.

**Leitura de gente real, sem ninguém chamando:** 6 pedidos falsos em 36,6 h (1,6 a cada 10 h). Nas 19 h que não serviram para afinar a regra foram 5 (2,6 a cada 10 h). Quase todos iriam ao modelo. O único que agiria na hora era "They're safe enough", e por causa dele "enough" deixou de mandar parar depois do corte. Só o nome passaria 9 vezes nas 36,6 h. Medido antes dessa mudança, com 0,550 no lugar de 0,600 e sem o veto dos outros nomes.

## Limites conhecidos

- A prova é de vozes sintéticas, e algumas têm bases em comum com as do treino. Falta medir com umas 20 pessoas, em português e inglês, no microfone do Mac.
- Vai pior com vozes limpas demais: as duas do sistema ficaram em 28% e 62%.
- Não havia gente real dizendo o nome em português.
- Os falsos foram medidos em leitura de livros, sem conversa nem TV.
- O veto só conhece as palavras das listas, e não ajuda quando o nome da pessoa é ouvido errado ("Cavalo que horas são").
- O começo da fala é achado pelo volume. Com som alto o tempo todo, vale o instante em que o app percebeu a voz.
