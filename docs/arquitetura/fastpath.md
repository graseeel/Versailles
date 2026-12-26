# FastPath — desenho da camada local sem modelo

**Data:** 19/12/2026, com acréscimos datados · **Código:** `Sources/VersaillesCore/FastPath/` · **Corpus:** `docs/arquitetura/fastpath-corpus.jsonl`

O FastPath é a **Tier 0** do Benson (`JarvisOrchestrator.tryLocalFastPath`, `<35 ms, $0` — ver `docs/pesquisa/benson.md` §2) e os **comandos instantâneos** do Freefall ("scroll down", "next tab", "zoom in", "press cmd+t", "open Safari", "again" rodam "in about a millisecond with no model call and no key, through the same safety gate" — `docs/pesquisa/freefall.md` §2). No Versailles ele é o caminho local que resolve em **~110 ms do fim da fala à ação sem nenhuma chamada de rede** (`docs/pesquisa/latencia-jev.md`, "Orçamento de latência proposto"): VAD/STT locais, decisão por regras determinísticas, ação local. O Jev entra no máximo **uma vez por turno**, com as perguntas agrupadas, quando o FastPath não decide sozinho.

O FastPath **não** é um modelo menor: é um classificador por regras sobre o texto (parcial ou final) da transcrição, mais um resolvedor de nomes (apps, sinônimos de comando, rótulos AX). Tudo o que ele faz é barato, previsível e testável por fixture — o corpus ao lado deste documento é a fixture dos testes.

Três saídas, sempre:

| Saída | Significado |
|---|---|
| `local` | Endereçado, comando instantâneo reconhecido com **um único** alvo. Executa já, sem rede. |
| `decision` | Endereçado, mas a gramática local não fecha a decisão sozinha (ambiguidade, várias correspondências no snapshot, comando composto, destino incerto). Vai para **uma** chamada agrupada ao provedor de decisão (Jev/Gemini Decision/OpenAI/OpenRouter Decisions), conforme `contratos.md` §5. |
| `planner` | Endereçado, mas é uma tarefa para o planejador (objetivo aberto, texto livre a compor, vários passos dependentes, conversa). Vai para o gerador de texto, que escreve linhas canônicas (§3.1). |
| `ignore` | Não endereçado ao agente (conversa paralela, TV, ruído). Nenhuma rede, nenhum custo, nenhuma reação. |

Parar é a exceção que confirma a regra: o comando de parada é reconhecido **antes** de qualquer outra regra, inclusive sem palavra de ativação, e interrompe em ≤ 10 ms (§2).

## 1. Endereçamento: "é comigo?"

### 1.1 Palavra de ativação e variantes de transcrição

A palavra de ativação é **"Versailles"**, reconhecida no início do enunciado (ou logo após um marcador de turno, §1.3). O STT local (Apple Speech / Parakeet — `docs/pesquisa/voz.md`) transcribe nomes próprios com erros previsíveis; o FastPath aceita, **apenas na posição de ativação**, as variantes normalizadas abaixo (comparação sempre sobre o texto normalizado — §4):

| Transcrição ouvida | Forma canônica |
|---|---|
| versailles, versai, versaie, versalhes, velsailles, versalies | Versailles |
| "Oh Versailles", "Ei Versailles", "Oi Versailles" | Versailles (marcador de turno removido em §1.3) |

Detalhes:

- A variante só vale **no início** do enunciado (primeiras duas palavras, descontado o marcador de turno). "Versailles" no meio de uma frase sobre outra coisa ("o palácio de Versailles é...") **não** é ativação — é `ignore`, salvo se a sessão estiver aberta (§1.2) e o resto for um comando.
- Sem acento, caixa baixa ou pontuação não afetam: a comparação é sobre a forma normalizada (minúsculas, sem acentos).
- Se o STT entregar a wake word isolada ("Versailles."), o turno abre a sessão (§1.2) e aguarda o comando — como a Siri.

### 1.2 Modo de sessão aberta (follow-up)

Depois de um turno endereçado (wake word ou sessão já aberta), a sessão fica **aberta**: os enunciados seguintes são tratados como endereçados **até** um timeout de silêncio (padrão proposto: **8 s após o fim do turno anterior**; reinicia a cada enunciado endereçado) ou até um comando explícito de fechar a sessão ("chega", "para", "obrigado, pode parar" — §2). É o mesmo desenho do Benson ("open session" com `handleUserCommand(fromOpenSession:)`, fragmentos triviais de microfone aberto ignorados a $0 — `benson.md` §2) e do Freefall (decider "is this speech for me?" por turno).

Regras da sessão aberta:

- Dentro da sessão, **não** é preciso repetir a wake word: "abre o Safari" → "agora fecha a aba" → "volta" são três turnos endereçados.
- Fragmentos triviais em sessão aberta ("um", "é", "ah", "hmm", uma palavra só sem verbo) são `ignore` a custo zero — não fecham a sessão nem disparam decisão.
- O timeout de sessão é **configurável** e desligável (modo push-to-talk: só a wake word abre). O padrão é 8 s.
- Um enunciado com wake word **reabre/rearma** a sessão mesmo se ela tiver expirado.

**Contexto explícito no corpus (19/12/2026).** Como `evaluate` recebe contexto — `sessionOpen`, `snapshot`, `lastActionLine` (§7) —, as linhas do corpus em que a rota depende dele trazem um campo opcional:

```json
"context": {"sessionOpen": true, "snapshot": "mail-compose-pt", "lastAction": "press cmd+t"}
```

`snapshot` é o **nome de uma fixture** (§3.7), não o snapshot inteiro; `lastAction` é a última linha canônica do diário (ou ausente, quando runner repetir sem histórico). Linha **sem** `context` vale como `sessionOpen=false`, `snapshot=nil`, `lastAction=nil` — convenção testada: o harness dos testes monta `evaluate` com esses defaults e só sobrescreve o que a linha declara. Entram com contexto explícito: (a) todos os cliques e comandos dependentes de snapshot (§3.5, e as linhas `decision` irmãs — "clica em OK", "clica em Salva" —, cuja rota depende da fixture citada); (b) todas as repetições "de novo/repete/again" e irmãs (§3.6); (c) todo enunciado `addressed=true` **sem** wake word, cuja única evidência de endereçamento é a sessão aberta (`sessionOpen=true` explícito); (d) os fragmentos triviais (§1.2). Casos de repetição **sem** `lastAction` foram acrescentados ao corpus com rota `decision` (repetir sem referente não fecha local; §5).

### 1.3 Heurísticas de conversa paralela

**Só para fala sem chamado (21/12/2026).** A origem vem na transcrição (`Transcript.origin`, `RequestOrigin`). Pedido feito com o atalho ou digitado (`shortcut`, `typed`) é sempre endereçado: se a gramática não o entende, segue para a decisão ou para o planejador, e o modelo de decisão não é consultado sobre "é comigo?". As regras abaixo valem para `openMicrophone`, o microfone que continua aberto depois de um pedido, que é também o padrão quando ninguém diz a origem. Parada (§2), ruído ("hum", "tá bom") e frase incompleta ("abre o") são tratados antes, em qualquer origem. Parcial não conta como pedido. Trecho no meio da fala que a gramática não entende espera o fim e é lido com o resto. A origem não dá permissão para nada: o portão de segurança não a consulta.

O FastPath só decide "é comigo" localmente quando há evidência textual forte. Fora isso, ele **não** decide sozinho: delega ao provedor de decisão (que mede `addressed_to_assistant`) ou ignora, conforme §5. Evidências locais, em ordem:

1. **Wake word presente** (ou sessão aberta válida, §1.2) → endereçado. É a evidência mais forte e a única que dispensa o resto.
2. **Verbo de comando instantâneo no início** ("abre…", "fecha…", "rola…", "clica em…", "digita…", "para") **com sessão aberta** → endereçado.
3. **Marcador de turno dirigido** no início ("Versailles,", "Ei, Versailles,", "escuta,") → endereçado se houver wake word; sem wake word, é evidência fraca.

Não-endereçado (conversa paralela, TV, terceiros), sinais que o corpus exercita:

- **Terceira pessoa / menção sem imperativo dirigido**: "ele falou 'Versailles, abre o terminal'" (citação), "a Versailles de hoje…" — `ignore`.
- **Conversa entre pessoas**: "você viu o que ele disse?", "depois a gente decide isso com calma" — `ignore` (mesmo em sessão aberta, se não houver verbo de comando nem wake word, e o conteúdo for conversa: a sessão aberta sozinha **não** transforma conversa em comando; ela só dispensa a wake word quando o enunciado **é** um comando ou uma resposta a uma pergunta do agente).
- **Perguntas retóricas / comentários sem destinatário**: "se o assistente fosse bom, resolvia tudo sozinho, né?" — `ignore`.
- **Fala da TV/rádio**: frases completas em terceira pessoa, sem imperativo ao agente — `ignore`.

**Regra de ouro:** na dúvida sobre endereçamento **sem** wake word e **fora** de sessão aberta, o FastPath não inventa: se o enunciado parece um comando para o agente, vai para `decision` (uma chamada agrupada resolve o `addressed`); se parece conversa paralela, é `ignore`. Na sessão aberta, na dúvida entre "comando para o agente" e "conversa paralela", o FastPath tenta a gramática local (§3): se casar um comando instantâneo único, executa; senão, `ignore` — **nunca** abre uma tarefa nova a partir de fala ambiente sem wake word. (A medição de latência mostrou que decidir "é comigo?" com 50% da frase já acerta 17/18 — `latencia-jev.md` §5 — mas isso vale para o provedor de decisão; localmente, sem wake word, preferimos o falso-negativo a executar o comando errado de uma conversa alheia. Custo de um falso-negativo: repetir com a wake word. Custo de um falso-positivo: agir sobre a conversa de terceiros.)

**Janela aberta depois do nome (23/12/2026, `OpenMicrophoneFilter`).** Sem o nome, uma fala passa quando:

- o verbo só se diz de uma tela ("clica", "digita", "descurte"), ou é um verbo do dia a dia dito de algo de uma página ("curte este post", "escolhe a segunda opção"; "curte a praia" e "escolhe logo" não);
- quem é chamado no fim não faz parte do pedido: "fecha a porta, pessoal" chama alguém, "plano pessoal" e "a mais cara" não;
- é um comentário ditado num item claro ("comenta nesse post: você arrasou"): o que vem depois do item é para quem lê o comentário e não diz com quem se fala. "Comenta nesse post, gente" chama alguém;
- pede para deixar de seguir e mais nada: "para de seguir a Ana Luz". "Para de seguir ela" se diz a quem está na sala;
- a regra de texto recusou, mas o que foi dito está escrito em algo que se clica na janela da frente (`NamedInFront`). A tela só é lida neste Mac, em silêncio ou com a voz medida como de alguém na sala, por no máximo 250 ms; depois disso vale a regra de texto.
- há som saindo do Mac, o microfone não prova quem falou, e a ordem é sobre algo que está aqui agora: a aba com aquele nome está aberta, o app está aberto, o item ou o botão está à vista (`TargetHere`, em [`contratos.md`](contratos.md) §6.3). A trava pergunta o que perguntaria à caixa de som.

Os verbos novos ficam em `CalledByName.pageOrders`, fora de `imperatives`, que o portão de segurança também lê.

**Cortesia (24/12/2026, `Courtesy`).** "Por gentileza", "se puder" e "obrigado" saem do começo e do fim da frase só para reconhecer o que este Mac faz sozinho. O modelo e quem escreve recebem a frase como foi dita (`FastPathEngine.asAnOrder`): em "pede pra Ana me ligar quando puder", só eles podem saber se o fim é cortesia ou recado. Um comando local que leva texto ("anota…", "bota na lista…") perde só o que vem antes da ordem, e "me", "te" e "lhe" nunca são cortesia: "se puder me manda o link" pede "me manda o link".

**Logo depois de uma troca (24/12/2026, `RecentConversation.mayGoOn`).** "Alinha à direita" e "que horas abre?" não dizem para quem são, e dependem do que acabou de ser feito. Por isso uma fala recusada acima ainda vai ao modelo, com a última troca e o que há na janela da frente, quando:

- veio até 25 s depois do fim da última troca (ação, pergunta ou resposta) e tem até 10 palavras, ou até 25 quando uma das orações pede ou pergunta algo;
- o Mac estava em silêncio, ou a voz foi medida como de alguém na sala;
- não é claramente para alguém de lá (`OpenMicrophoneFilter.isForTheRoom`): parente, coisa da casa, corpo, "você", "a gente", quem é chamado, recado para "ele" ou "ela". Depois de uma troca sobre mensagem ou e-mail, o recado é para o app escrever;
- não é uma parada sozinha ("para", "chega", "cancela isso", "pode parar", `StopPhrases.onlyStops`): sem nada rodando não há o que parar, e isso nunca vira turno do modelo. "Pode cancelar" e "chega mais" dizem mais que isso, e vão;
- não tem segredo nem nome de documento ou de conta do banco ("CPF", "minha identidade", "driver's license", "SSN", "agência e conta"), com o número em algarismos ou por extenso;
- não é só conversa ("valeu", "ah, oi!", "nossa, que incrível!"), e não é um som, um "sim" ou um "não" solto, a não ser depois de uma pergunta;
- na frente não há gerenciador de senhas, campo de senha em foco, Terminal, nem página de banco ou de compra. Isso quem vê é a sessão, antes de chamar o modelo: termina em silêncio e esquece a última troca. Um pedido que acaba num desses lugares também não deixa troca para continuar.

**"Para", depois do nome (`CalledByName`).** "Versailles, para um pouco aí que eu já volto", "para de tocar", "para a música, tá alta" e "para quem faltou, manda o resumo" são pedidos. "Para" só apresenta quando vem gente em geral, uma finalidade ou um ano e, depois da vírgula, o que o lugar é, era, tem ou foi: "para muitos, é o mais bonito", "para visitar, é preciso reservar", "para 2027, é esperado um recorde". Aí é conversa sobre o nome. Na dúvida, é pedido.

**Só o jeito do texto, depois do nome (`CalledByName.saysOnlyHow`).** "Versailles, agora em inglês", "em espanhol", "sem emoji" e "um por linha" não têm verbo, e podem ser conversa sobre o nome. O chamado vale, e quem vê a tela decide: sem um texto que o app acabou de deixar e sem texto no campo em foco, tudo termina em silêncio, como antes. A frase inteira tem de dizer só o jeito ("em inglês se escreve igual" fica de fora), e "Versailles em inglês", sem pausa e sem "agora", é nome de livro. Com som saindo do Mac, continua não valendo.

**Comentário e pedido na mesma frase (`LongerSentence`).** Quem continua também diz por quê: "tá ficando tarde, então muda o alarme pras sete". A frase é lida oração por oração. Numa maior que 10 palavras, uma delas precisa abrir com uma ordem ou ser uma pergunta. É para quem a ordem fala que decide, e não quem é citado: "minha mãe mandou o endereço, abre ele no mapa" vai ao modelo, e "filho, fecha a porta que a janta está pronta" não. Um verbo que só conta ("abre às nove e fecha às seis"), um chamado, um pedido a alguém de lá em qualquer oração ("desliga isso e vem jantar") e um código no meio da frase deixam tudo no Mac. O código conta escrito ou falado, dígito a dígito ou em grupos ("quatro um oito meia", "482 913"). Depois de um pedido de lista ou de anotação, uma sequência de coisas ("martelo, fita métrica e duas lixas") também vai, se não houver um código nela.

A mesma leitura fecha um pouco a regra de quem é certo sem o nome (`OpenMicrophoneFilter`). "Liga pro encanador e pergunta se ele vem" e "fecha a janela do quarto" ficam no Mac. Numa frase com mais de 10 palavras e um comentário ao lado, uma ordem que a gramática local não conhece, que não fala de nada que só existe numa tela nem tem um nome ("troca de lugar comigo, eu não tô vendo nada com essa coluna na frente"), vira dúvida: logo depois de um pedido o modelo diz, e fora disso é ignorada. Nada disso vale para o que é escrito, mandado, anotado ou lembrado, que pode dizer qualquer coisa.

O modelo tem uma saída a mais, `not-for-me`, que termina em silêncio. Também terminam em silêncio a conversa fiada, o "não sei" e o "não consigo" dele, e uma resposta falada a quem não perguntou nada. Pergunta também é a que só tem o verbo ("tem como aumentar", "conhece outro", "is there a way"), com ou sem o ponto de interrogação. Uma ordem que se cumpre com palavras ("me conta uma piada", "ficou comprido, resume", "vê se já saiu", "me dá uma dica") também tem resposta, mesmo que o modelo a chame de conversa (`LongerSentence.asksForWords`). "Fecha a porta" e "diz pra ela que eu vou" não têm. Para essas falas não há gramática local, resposta pronta, rascunho, busca na web nem movimento do mouse. Duas recusas seguidas do modelo fecham esse modo até a próxima troca.

Ele tem 3 s para a primeira linha (`TextModelWaitLimits.firstLineInDoubt`); passou, silêncio. Falha de rede, resposta que não veio e alguém que chamou no meio não contam como recusa. Uma resposta que não deu para ler ("vou abrir a linha", e nenhum passo) é pedida de novo, uma vez. `not-for-me`, conversa fiada e resposta vazia nunca são.

Até o modelo aceitar, nada aparece, e uma resposta que já estava na tela fica como está. A escuta do nome continua: "Versailles, abre o Safari", ou o atalho, larga a dúvida e é atendido na hora ([`contratos.md`](contratos.md) §6.1). "Deixa pra lá", "esquece" e "mudei de ideia" também a largam (`RequestRefusal.isRefusal`); sem dúvida nenhuma no modelo, são palavras como as outras.

A imagem da tela não vai junto: ela mostra também o que está ao lado da janela da frente. Vai só a lista de elementos dessa janela. Depois que o modelo aceita, as rodadas seguintes levam a imagem, como em qualquer pedido.

Como nada mostra que a fala está sendo julgada, a pessoa segue trabalhando. Quando o modelo aceita, a janela da frente é olhada uma vez, e se não é mais a mesma (outro app, outra janela, outra aba) a fala é largada em silêncio. Vale a identidade da janela e da aba; só sem elas vale o título, sem a contagem e sem a hora que ele traz (`FrontWindow`).

## 2. Parar e pausar (pt-BR e en)

A parada é uma regra **pré-gramática**: é testada antes de endereçamento, antes de sessão, antes de qualquer comando. Se casar, interrompe **na hora** (alvo: ≤ 10 ms do fim da transcrição à interrupção — é só um match de string normalizada), qualquer que seja o estado do agente (`acting`, `thinking`, esperando confirmação). No Benson é o `emergencyStop` por voz + kill-switch de hardware (`Esc ×2`, `Option+Esc`, mover o mouse — `benson.md` §2); no Freefall, `KillSwitch::on_escape` ("Esc twice / mouse / keyboard — stop or pause"). O FastPath cobre o canal de voz; Esc/mouse/teclado são do `InputDriver`/`UserInputEvent` (`contratos.md` §6) e **não** passam pelo FastPath.

Formas reconhecidas (após remoção de marcadores de turno e normalização §4; basta a forma aparecer como **verbo do enunciado**, isolada ou no início — "espera, não faz isso" também para):

| Família | Formas (pt-BR) | Formas (en) |
|---|---|---|
| Parar tudo | para, pare, para tudo, pare com isso, chega, chega de agir, cancela, cancela isso, cancela tudo, aborta, interrompe, interrompe isso | stop, stop it, halt, cancel, cancel that, abort, never mind?? — ver nota abaixo |
| Pausar | pausa, pausar, espera, espera aí, espera um pouco, aguenta aí, segura aí | pause, wait, hold on, hang on |
| Desfazer a parada errada não existe | — | — |

Notas:

- **"never mind"** em inglês é ambíguo (pode ser "esquece o que eu disse" = cancelar o pedido, ou só encerrar a conversa). Tratamos como **parar** quando há trabalho em curso e como fechar a sessão quando não há — nunca como comando novo.
- **"espera"** sozinho para e pausa; "espera, abre o Safari" (pausa + comando novo) é tratado como parar o anterior e **ignorar** o resto do enunciado neste turno — o comando novo, se a pessoa ainda quiser, ela repete. Parar é atômico: não se executa metade de um enunciado de parada.
- **"Para de seguir a Ana Luz"** e "stop following this account" não param nada: pedem para deixar de seguir (§3.8), em qualquer origem. "Para de seguir" sozinho, "para de rolar" e "para de me seguir" param. Se o que está em andamento é seguir aquela mesma pessoa, a frase é a parada dele. O nome se reconhece pela maiúscula. Digitado sem ela ("para de seguir a ana luz"), só é pedido quando não há nada para parar: "para de seguir os links" se escreve igual.
- A parada **fecha a sessão** (§1.2)? Não por padrão: parar o trabalho não é o mesmo que dispensar o agente. "para" interrompe a ação e mantém a sessão aberta (a pessoa pode dizer "continua" ou repetir); "chega" / "pode parar" / "stop" com o agente ocioso fecha a sessão. O match de parada emite `AgentEvent.interrupted(.voice)` (`contratos.md` §4) e o ciclo decide o destino da sessão.
- **Falsos positivos a evitar** (o corpus inclui): "para onde fica o café?" (para = preposição), "espera ele responder" (espera = aguarda alguém, dirigido a terceiro), citação ("ele disse 'para!'") — nenhuma dessas é parada. A regra exige posição de verbo no início do enunciado (ou após o marcador de turno) e, idealmente, que o agente esteja trabalhando; com o agente ocioso e sem sessão, "para" só fecha a sessão se já houver sessão aberta.
- **"Para baixo" e "para cima"** (24/12/2026) dizem para onde, e não param nada. Sozinhos, rolam a página (`FastPathEngine.wayAlone`): só no texto final, com o atalho, com o nome ou em silêncio, e nunca o que o próprio Mac pode ter dito. Com uma pergunta na tela, a página rola e a pergunta continua aberta. "Para trás" e "para frente" também não param nada, e não rolam.

**"Pode cancelar" e o que vem depois de "chega" (24/12/2026, `StopPhrases`).** As mesmas palavras param um pedido ou pedem algo, conforme haja um pedido entregue, rodando ou na fila:

| Fala | Com um pedido em andamento | Sem nada em andamento |
|---|---|---|
| "pode cancelar", "você pode cancelar isso?", "can you cancel it?" | para | pedido, com o nome ou o atalho (pode haver um "Cancelar" na tela); nada, sem o nome ou logo depois do último passo |
| "chega de rolar", "chega mais perto", "enough of the ads" | para | pedido, com o nome ou o atalho; nada, na sala |
| "chega, para a música", "enough, stop the music" | para e faz o resto | faz o resto |
| "chega, já entendi", "enough, I got it" | para | nada |

- Depois de "chega", só pede algo o que abre com verbo de ordem, "mais" com um lugar ou "de" com uma coisa. `LeadWords` só tira "chega" e "enough" antes de uma ordem: "chega de tela cheia" nunca vira "tela cheia".
- "Cancela a reunião das três" diz o que cancelar: é um pedido, na vez dele. "Cancela meu pedido", "cancela o pedido 12" e "cancel my order" também são; "cancela o pedido" e "cancela a operação de apagar tudo" são sobre o que está rodando.
- "Cancela isso", "interrompe tudo", "espera um pouco" e "para o que você está fazendo", ditos em silêncio na conversa com um pedido rodando, param na hora, sem esperar a vez, e encerram a pergunta que estiver na tela (`StopPhrases.onlyStopsTheWork`). "Pausa" é do player. Com som, só "pare", "para" e "stop" param o que roda (`stopsTheAssistant`).
- O nome, antes ou depois, conta como chamada e não muda a tabela: "Versailles, pode cancelar" e "pode cancelar, Versailles" param o que está em andamento.
- Na fala ao vivo (`LiveSpeechCoordinator`), a parada passa na frente da fila na pausa, no meio e no fim da fala, e o que vem depois dela é feito. Na conversa aberta cada frase é lida sozinha, e o painel diz que há algo em andamento (`hasRequestRunning`).

**Convenção das paradas no corpus** (19/12/2026): paradas têm `"route": "local"` e `"expected": []` — não mais `"ignore"`/`null`. A parada é uma decisão **local** (nenhum modelo, nenhuma rede) e `stop=true` já carrega toda a semântica da interrupção; a lista vazia diz apenas que não há **linha canônica** a executar — interromper é o efeito, via `AgentEvent.interrupted(.voice)` (`contratos.md` §4), que o ciclo emite a partir do sinal `stop`. Isso mantém um invariante simples para os testes: `route == "local"` ⇔ decidido localmente, e `expected == actions.map(\.line)` — vazio nas paradas, uma linha nos comandos. A parada fecha a sessão ou não conforme a nota de sessão acima; isso é decisão do ciclo, não da rota.

## 3. Gramática de comandos instantâneos → linhas canônicas (§3.1)

Cada comando reconhecido emite **uma** linha canônica de `docs/arquitetura/contratos.md` §3.1 (`Action.line`, com ida e volta testada). O FastPath só emite linhas que o `Action` sabe parsear: `click`, `type`, `press`, `scroll`, `open`, `open-url`, `wait` — e, por extensão direta das regras de §3.1 (`click @e12`, `click 640,380 right x2`, `type "…" @e7`, `press cmd+t`, `scroll @e3 0,-400`, `open "Safari"`, `open-url https://…`, `wait 300`), nada além disso. Comandos que precisariam de uma linha que não existe em §3.1 (ex.: "arrasta da lixeira para a área de trabalho") vão para `planner`, nunca são inventados localmente.

Princípio da gramática: **um comando instantâneo = um verbo local + um alvo nomeado (app, site, combinação de teclas, rótulo AX) ou nenhum alvo**. Se o enunciado tem dois verbos de ação ("abre o Safari e digita…"), é composto → `decision`/`planner` (§5), aqui não.

### 3.1 Abrir app

```
abra o Safari            → open "Safari"
abre o chrome            → open "Google Chrome"        (apelido, §4)
abre as configurações    → open "System Settings"      (apelido pt-BR do Ajustes do Sistema)
abre o zap               → open "WhatsApp"
open Spotify             → open "Spotify"
```

- O objeto é resolvido pela tabela de apelidos (§4); sem apelido conhecido, o FastPath usa o nome falado como está (`open "nome falado"`) **somente** se houver um app instalado correspondente — a conferência com os apps instalados é do `ApplicationController.open` (`contratos.md` §6); se não existir, o FastPath **não** adivinha: `decision`.
- Sem wake word e sem sessão, "abre o Safari" dito a outra pessoa é conversa paralela — §1.3 decide antes da gramática.
- "Abre o maior", "open the red one" apontam algo da tela → `decision`. Um app ou um site conhecido que se chama assim inteiro ("abre o Melhor Frete") abre na hora.
- "Esconde o Terminal" traz o app e aperta `cmd+h`, se ele está aberto. Com outro app na frente, uma aba, um painel ou um título de seção à vista com esse nome pode ser o que a pessoa quer: quem decide é o modelo. "Esconde o app Terminal" é sempre o app.

### 3.2 Abrir site ou URL

```
abre o google.com        → open-url https://google.com
vai para github.com      → open-url https://github.com
open https://exemplo.com/news → open-url https://exemplo.com/news
```

- Domínio falado sem esquema ganha `https://`. URL com esquema já presente é preservada.
- "o site da/do/de X", "a página da/do X", "the X website", "X's site": site pelo nome (lista de sites e histórico), nunca o app de mesmo nome. Sem endereço conhecido ("abre o site do banco") → `planner`, com a tela, nunca a escolha de um item; o FastPath não inventa URL.
- Pesquisa sem site (`SearchSites`, `WebSearchRouting`): "pesquisa", "googla", "search for" e "look up" abrem a busca na hora, em qualquer página. "Procura", "busca" e "find" também se dizem do que está na frente: numa página com campo de busca à vista, decide o modelo. "Nesta página", "neste site" e "nesta loja" ficam na página.
- Com um site da tabela na frente, a busca sai nele, no país ou idioma aberto. Vão ao modelo: o que só diz qual, sem dizer o quê ("procura um mais barato", "find a red one"), e com "pesquisa", "search for" ou "na internet" só quando a frase para ali; o que é parte da página (avaliação, comentário, pedido, vendedor, tamanho); "procura um…" ouvido por um microfone aberto sem ninguém ter chamado; e "busca o Pedro…" depois das primeiras palavras de uma conversa aberta. Vão ao Google o tempo, o caminho, "perto de mim" e, fora de loja, o telefone, o endereço e o horário de um lugar, quando a busca começa por eles ou termina neles.
- O assunto vai sem o artigo da frase (`SearchSites.withoutTheArticle`): "sobre o Arthur Morgan" procura "Arthur Morgan". Escrito com maiúscula, o artigo é do nome ("O Globo", "The Last of Us") e fica. Antes do que não é nome ("o preço do dólar") também fica, até numa enciclopédia: "o cortiço" pode ser o livro. "The" só sai de um pedido em inglês.

### 3.3 Navegação de página (scroll, abas, voltar, zoom)

Ações de janela do app da frente. Rolar emite `scroll` com delta em pontos (§3.1: `scroll @e3 0,-400` no alvo focado; sem alvo explícito, o alvo é `.focused`):

| Fala | Linha canônica |
|---|---|
| rola para baixo / desce a página / scroll down | `scroll @focused 0,-400` |
| rola para cima / sobe a página / scroll up | `scroll @focused 0,400` |
| página abaixo / próximo | `press pagedown` |
| página acima / anterior | `press pageup` |
| nova aba / abre uma aba nova / new tab | `press cmd+t` |
| fecha a aba / fecha esta aba / close tab | `press cmd+w` |
| voltar / volta / go back | `press cmd+[` |
| zoom mais / aumenta o zoom / zoom in | `press cmd+plus` |
| zoom menos / diminui o zoom / zoom out | `press cmd+-` |
| recarrega a página / reload | `press cmd+r` |

(Os nomes de tecla seguem o vocabulário de `KeyCombo` de §3: `"return"`, `"escape"`, `"pageup"`, `"pagedown"`, `"plus"` etc. — a tabela definitiva de nomes está no enum.)

Comandos cujo alvo a fala nomeia (nunca vão para a escolha de um item da tela):

| Fala | Resultado |
|---|---|
| fecha a janela / fecha essa aba / close the window | `press cmd+w` |
| fecha X / sai do X / encerra o X / quit X / close X, com X um app instalado e rodando | `open "X"` e `press cmd+q` |
| o mesmo, com X instalado e não rodando | frase "O app X não está aberto."; nada abre |
| volta para o X / vai pro X / muda para o X / troca para o X / switch to X / go back to X | `open "X"`; com "e faz Y", como "abre X e faz Y" |
| vai para o topo, o começo, o início / go to the top | `press cmd+up` |
| vai para o fim, o final da página / desce até o fim / go to the bottom | `press cmd+down` |
| abre a pasta Downloads / Documentos / Mesa / Aplicativos / open the X folder | abre o Finder e usa o atalho do menu Ir (`⌥⌘L`, `⇧⌘O`, `⇧⌘D`, `⇧⌘A`); Imagens e outras pastas → `planner` |

- "Avança" e "go forward" são `press cmd+]`, a não ser que a pessoa veja um botão que continua ("Continuar", "Próximo passo", "Next"). Se só um conta, está à vista e o nome dele é só isso, é o clique nele, o mesmo passo de "clica em continuar", que o portão julga do mesmo jeito. Com dois, com um nome que diz mais ("Continuar com Google") ou com o botão de um formulário fora da vista, decide o modelo. Depois que o modelo leu alguma tela, num pagamento ou numa conversa o portão pode perguntar em "avança" o que não pergunta em "clica em continuar": só a segunda diz o nome do botão. Não contam o que está fora da parte visível, a barra do navegador, nome com tecla ("Próximo (SHIFT+n)"), "Próximo post", link que só diz "Próximo" e nada quando há um tocador à vista (`VisibleWindow`, `PlayerOnScreen`).
- No Finder (ou sem saber qual é o app da frente), topo e fim são `press home` e `press end`: ali Cmd+↓ abriria o item selecionado.
- "fecha o aviso / a mensagem / o menu / isso" continua sendo da tela (`decision`).
- Com "fecha"/"close", só um nome que o catálogo resolve fecha um app; o nome "de ouvido" vale apenas com "sai", "encerra" e "quit" (e para voltar), e só para um app rodando.

### 3.4 Pressionar teclas e digitar

```
pressiona cmd+t          → press cmd+t
aperta escape            → press escape
digita "voos para Lisboa" → type "voos para Lisboa"
escreve olá mundo        → type "olá mundo"
```

- Combinação falada ("cmd t", "command shift p") é parseada pela gramática de teclas: modificadores conhecidos (`cmd/command/comando`, `shift`, `option/alt`, `control/ctrl`, `fn/function`) + uma tecla. Sem modificador e sem tecla conhecida → `decision`.
- `digita/escreve "…"` preserva o texto **literal** entre aspas (ou o restante da frase) na linha `type "…"`; aspas internas são escapadas no formato canônico (`\"`), conforme a ida-e-volta de §3.1. Sem destino (`@e7`), o texto vai para o elemento focado — o `typeText(text, into:)` de §3 aceita `into: nil`. Pedir para digitar **num campo nomeado** ("digita x no campo de busca") exige mira → `decision` (o provedor escolhe o elemento; o FastPath não mira).
- **Pedido sobre um texto** (`WritingRequest`, lido por `FastPathEngine.writing(in:afterText:)`): "escreva nas notas", "põe isso aqui" e "escreve outra versão" dizem onde ou o que escrever. Nunca são digitados como estão → `planner`.
  - São quatro tipos: texto novo (`compose`), pôr num lugar o texto que já existe (`put`), refazer (`remake`) e continuar (`goOn`).
  - As palavras são de classes fechadas, e a frase inteira tem de caber nelas: "escreve nas notas de rodapé" e "escreva aqui jaz o rei" continuam ditado.
  - O que se diz de qualquer coisa ("maior", "continua", "põe aqui") só é lido assim quando a troca de antes deixou um texto (`afterText`).
  - Quando o pedido nomeia um texto que já existe ("o texto da página"), a leitura diz qual (`pointed`) e o que conta dele (`told`). Quando não nomeia, diz se as palavras também são de um vídeo ou de uma página (`mayBeOf`). "Não escreve isso" não é pedido; "não, mais curto" é.
  - `isWhole` é falso quando as palavras não bastam para escrever: o que elas pedem tem de ser lido antes ("uma lista dos e-mails", "com os dados da página"), ou pedem mais que escrever ("… e envia").
  - Uma ordem sobre o texto nunca vira o texto (`isOrderToWrite`): "escreve mais", "escreve de novo", "escreve melhor", "write it again" e, em inglês, "type more" e "type it again". Continuam ditado "digita mais", "escreve mais amor" e o que vem depois de dois-pontos ou entre aspas ("escreve: mais").
  - `isOfAText`: as palavras só se dizem de um texto, então valem para o que a pessoa tem no campo mesmo sem um texto do app antes. "Maior" e "mais claro" também se dizem da letra e da tela, e ficam de fora.
  - O que está errado num texto vale pelo texto: "corrige os erros", "revisa a ortografia do resumo", "fix the typos" e "proofread it" são lidos como "corrige o texto", ou como o texto que vem depois. "Arruma", "ajeita" e "conserta" só com um texto nomeado: "arruma a mesa" fica de fora.
  - `isOfAPart`: "troca o título pra Maré", "apaga a última linha", "tira o emoji", "troca amanhã por sexta", "não é equipe, é fornecedores" mudam uma parte e mais nada. As palavras do título e as que trocam são dadas, então podem ser "reunião" ou "agenda"; com outra ordem depois ("… e depois salva"), o pedido não é inteiro. "Apaga a luz", "a linha do tempo" e "título em negrito" ficam de fora. "Não, melhor amanhã cedo" só vale logo depois de um texto.
  - `layout` (`TextLayout`): as mesmas palavras, arrumadas de outro jeito. "Põe um embaixo do outro", "um por linha", "em ordem alfabética", "numera os itens", "em tópicos", "separado por vírgula", "junta numa linha só", "tudo em maiúscula", "tudo maiúsculo", "sort the list". Todas as palavras têm de caber numa classe fechada, e antes delas só cabe o que aponta um texto. "Põe um copo embaixo do outro", "bota um do lado do outro" (das janelas) e "coloca os arquivos em ordem alfabética" ficam de fora. Janelas e arquivos também se arrumam (`mayBeOf` é `things`): só vale se há um texto com o que arrumar.
  - "Sem emoji" e "sem o último parágrafo" são "tira o emoji" e "tira o último parágrafo". "Sem palavras" e "sem açúcar" ficam de fora.
  - Pôr uma coisa numa lista (`FastPathEngine.addition(in:after:)`, à parte de `writing`): "bota macarrão no final", "adiciona café e açúcar na lista", "anota macarrão na lista", "acrescenta macarrão", "add milk". O artigo, o "aí" e o "também" não entram. Só o texto que está lá diz se é uma lista (`ListInText`). O que precisa ser descoberto ou desenhado antes ("a data", "um coração"), o que é da tela ("a música", "a janela") e o que se diz a alguém ("obrigado", "um abraço", "bom dia") ficam de fora. Logo depois de um pedido desses, ou de arrumar a lista, basta "e café também", "e sal", "and milk too"; "e liga a luz", "e pronto", "e eu também" e "e amanhã" não são coisas da lista. Sem verbo de pôr, só entra o que é uma coisa (`WritingRequest.isAThing`): "e dois quilos de arroz" entra, e uma frase com verbo ("e o arroz acabou", "e a carne é cara"), com "também" no meio ou sobre gente ("e as crianças") não. "É" não é "e". Sem o nome, essas frases e as que deixam dúvida ("e a aula começa") são conversa da sala e ficam em silêncio (`FastPathEngine.isTalk`). O que se diz a alguém ("te amo", "me avisa", "take care") também não é coisa da lista; "me matricular na academia" é. `Added.whole` diz de que é o fim: do texto, da lista, ou nenhum dos dois ("no final").
  - Outra língua é o mesmo texto, trocado: "passa isso pro espanhol", "vira pro inglês", "põe em francês" e "put this in Spanish" são "traduz isso".
  - Voltar um texto (`GoingBack`, lido por `FastPathEngine.goingBack(in:)`): "volta como estava", "desfaz isso", "o de antes tava melhor", "put it back" e "undo that" pedem o texto de uma troca atrás; "volta o primeiro", "desfaz tudo" e "back to the original", o do começo. Toda palavra tem de caber numa classe fechada: "volta a música anterior", "desfaz a mala" e "não desfaz isso" ficam de fora. "Volta pra nota anterior" e "go back to the list" são um lugar aonde ir, e também ficam de fora; "volta pra versão anterior" é do texto. "Desfaz" e "undo" sozinhos continuam sendo ⌘Z. A leitura não olha se há o que voltar: isso é da conversa ([`contratos.md`](contratos.md) §6.1).
  - "O próximo parágrafo" e "the second stanza", com um verbo de escrever ou fazer, continuam o texto. "Refaz o primeiro parágrafo" refaz.
  - "E faz", "re faz" e "re do", sozinhos e logo depois de um texto, são "refaz" ouvido errado (`meant`).
  - O que fazer com o pedido é com o ciclo ([`ciclo.md`](ciclo.md) §2).
- **O que é texto e o que só diz como** (`DictatedWords`). Depois de "escreve", "digita", "write" e "type" vêm as palavras do texto, e às vezes também o que não é dele. A leitura é por classes fechadas de palavras e, na dúvida, o pedido vai ao modelo.
  - Contar a alguém não é ditar: "escreve pra ela que eu chego mais tarde", "escreve que eu ligo depois", "uma resposta dizendo que…", "write him that…" → `planner`, que escreve a frase. "Que pena" e "escreve: que dia lindo" são o texto. Sem modelo de texto, com o cursor num campo, entra a frase contada: "Eu chego mais tarde" (`FastPathEngine.wordsTold`).
  - Apontar também não: "isso do lado do total", "o valor", "a frase que eu falei", "the total" → `planner`. "O valor subiu" e "isso aqui: leite" são ditado.
  - Um lugar antes de dois-pontos sai do texto: "no canal: reunião às dez" digita "reunião às dez" onde está o cursor. "Embaixo", "no fim" e "below" abrem uma linha no fim; "em cima", "no começo" e "at the top", no começo (`FastPathDecision.textPlacement`). "No assunto:" é outro campo → `planner`. "Lista: arroz e feijão" não perde nada.
  - Sem os dois-pontos, só o sentido diz onde o lugar acaba: "no chat tô chegando", "embaixo, ligar pro João" e "oi no chat" → `planner`, e "bom dia em inglês" também. "No final, deu tudo certo" e "a festa é no canal" são ditado.
  - "…, não manda", "mas segura", "sem enviar" e "but don't send it", no fim, saem do texto, e nada é enviado. "Escreve: não manda isso pra ninguém" fica inteiro. "… e manda" → `planner`.
  - Sem um campo de texto em foco, nada é digitado: em muitos sites e apps cada letra é um atalho. O pedido vai ao modelo, que abre o campo certo (`TurnRouterEngine.typesIntoNoField`).
  - "Anota quanto custa a obra" pede a resposta, e não a pergunta escrita: o modelo recebe a dica de achar a resposta na tela e escrevê-la (`WritingRequest.keepsAnAnswer`, `RequestHints`).
  - Quando o modelo escreve o que a pessoa disse, a dica lembra que a ordem não é texto, que escrever não é enviar e se há um campo em foco (`WritingRequest.saysWhatToWrite`).
- **Como se escreve** (`WordsToWrite`). "Escreve: que eu ligo mais tarde" digita "Eu ligo mais tarde"; "que pena", "que horas são?" e "that story" ficam inteiros. Sinal dito pelo nome vira o sinal ("vírgula", "ponto final", "nova linha", "question mark"), numa lista fechada. "Dois pontos", "colon" e "period" também são coisas: só valem entre pausas. Aspas, só em par. "Uma vírgula", "nova linha de produtos" e o que está entre aspas ficam como foram ditos.
- O nome do app num texto ditado sai como se escreve ("enviado do Versalhes" → "enviado do Versailles"). O lugar continua: "Palácio de Versalhes" (`SpokenName.written(in:)`).

### 3.5 Clicar em "rótulo" no snapshot AX atual

```
clica em Enviar          → click @e12      (correspondência exata/normalizada única no snapshot)
clica no botão Salvar    → click @e7
click on Send            → click @e12
```

- A correspondência é **textual e local**: o rótulo falado é normalizado (§4) e comparado com `title`/`label`/`placeholder` de cada `ScreenElement` do `AccessibilitySnapshot` atual (`contratos.md` §3). Só elementos **clicáveis** contam: habilitados (`isEnabled`) e com `AXPress` nas ações, ou um controle que se clica (`ScreenElement.isPressable`: botão, link, caixa de marcar, aba…) com posição conhecida. Um navegador que acabou de acordar mostra os botões sem `AXPress` por uns 2 s.
- **Exatamente uma** correspondência → `click @eN`. **Zero** → `decision` (o provedor escolhe por semântica, §5). **Duas ou mais** (ex.: dois "OK", um no alerta e um atrás dele) → `decision` — o FastPath nunca desempata por ordem no snapshot.
- Correspondência "normalizada" = igualdade após §4 (minúsculas, sem acentos, espaços colapsados, artigo removido). Correspondência parcial/fuzzy ("clica no enviar" para "Send") **não** é local: vai para `decision`.
- Variante sem "em": "clica em Voltar" e "clica Voltar" são a mesma regra. Clicar "no botão de fechar da janela" (descrição em vez de rótulo) é mira por descrição → `decision`.

### 3.6 Desfazer e repetir

| Fala | Linha canônica |
|---|---|
| desfaz / desfazer / undo | `press cmd+z` |
| de novo / repete / outra vez / again | repete a **última** linha executada do turno anterior (ver abaixo) |

- "desfaz" é sempre o atalho do app da frente (`cmd+z`) — local, sem rede, e reversível por definição do app. Se o app não tiver undo, o atalho é inofensivo (§3.1 não tem linha "undo" própria; `press cmd+z` é a tradução correta).
- "de novo" **reemite a última ação canônica do diário** (`ActionJournal`, contratos §2). Se não houver ação anterior nesta sessão, "de novo" não tem referente → `decision` (ou `ignore` se for conversa: "ele fez de novo" é terceira pessoa, §1.3).
- "refaz" (redo) → `press cmd+shift+z`, mesma regra do desfazer.
- **Saltos de contexto:** o `lastAction` chega a `evaluate` como a **última linha do diário** (§7, `lastActionLine`); no corpus ele aparece em `context.lastAction`. Repetição pode encadear: "de novo" sobre um "de novo" reemite a mesma linha já reemitida — o diário registra a linha **reemitida**, não a fala, então repetir N vezes repete a mesma ação N vezes. Isso é deliberado; os testes cobrem esse caso.

### 3.7 Fixtures de snapshot citadas no corpus

O campo `context.snapshot` das linhas do corpus (§1.2) nomeia o snapshot que o harness dos testes deve montar em memória. As fixtures vivem em `Tests/VersaillesCoreTests/FastPath/` (adjacentes ao corpus — o corpus continua a fixture dos casos; os snapshots são acessórios nomeados). Em `ScreenElement` (`contratos.md` §3): `id` é o `ElementID` serializado como `e12` etc.; `role`/`actions` conforme o tipo de papel AX (`button`, `textField`, `staticText`…); só elementos com `AXPress` nas ações e `isEnabled=true` são clicáveis (§3.5). Elementos não listados não existem para efeitos da fixture.

| Fixture | Locais / app | Elementos |
|---|---|---|
| `mail-compose-pt` | pt-BR, Mail | `e2` button "Fechar" · `e3` button "Cancelar" · `e5` button "Voltar" · `e7` button "Salvar" · `e12` button "Enviar" |
| `mail-compose-en` | en, Mail | `e7` button "Save" · `e12` button "Send" |
| `alert-ok-duplicate` | qualquer, alerta do sistema | `e4` button "OK" · `e9` button "OK" (duplicado deliberado: "clica em OK" ⇒ `decision`, §3.5) |
| `browser-search-pt` | pt-BR, navegador | `e6` textField "Buscar" (placeholder "campo de busca") |
| `notes-editor` | pt-BR, Notas | `e8` textField "Notas" (placeholder "campo de notas") |

Mapeamento dos cliques locais do corpus: nas fixtures pt, `Enviar=e12`, `Salvar=e7`, `Cancelar=e3`, `Voltar=e5`, `Fechar=e2`; nas en, `Send=e12`, `Save=e7` — o mesmo `expected` (`click @e12`, `click @e7`, `click @e3`, `click @e5`, `click @e2`) vale nas duas línguas porque as fixtures foram desenhadas com os mesmos ids. Nos testes, cada nome vira um `AccessibilitySnapshot` sintético construído em teste (`Tests/Fixtures/FastPath/<nome>.json` ou função Swift equivalente o corpus não muda).

### 3.8 Um item da tela e os botões dele

"Curte esse post", "salva o vídeo da Ana", "dá RT no segundo post", "comenta nesse post, que lindo", "segue a Ana Luz". O `ItemRequest` lê a frase inteira: a ação (`like`, `save`, `repost`, `comment`, `follow`), se é para desfazer, qual item (`this`, `of`, `about`, `position`) e o texto ditado. Sobrou uma palavra, não é isso: "curte o show" e "segue em frente" seguem como antes. A decisão é `local` com `intent: .item(…)`, e quem tem a tela acha o botão.

- **Sem nome de site.** O `ItemButtonFinder` (Runtime) junta cada botão ao item em que ele está: o artigo, a linha ou o item de lista mais próximo, ou o menor grupo que se repete ao lado de outros com o mesmo botão.
- **"Esse"**, nesta ordem: o item de que a página trata, o único inteiro à vista, o que está sob o mouse, o que está no meio. O meio não vale para repostar nem comentar.
- **Dúvida** vira pergunta ("Qual: o de Ana Luz ou o de Bento Reis?"), com os nomes na ordem da tela. Sem botão, o pedido vai ao modelo.
- **À vista.** "Esse" aparece mais de 15% na página, mesmo quando é o único item lido. O botão da própria página (seguir o canal, dar estrela no repositório) vale fora da vista, se a página foi lida inteira.
- **Página lida pela metade** (`truncated`). Repostar e comentar leem a tela mais uma vez quando o item pedido pode estar no que faltou (`ItemButtonFinder.mayBeAnother`): abaixo do último item lido sobra lugar à vista, e nem a posição dita, nem o mouse, nem o assunto da página dizem qual é. Se a leitura sai cortada de novo, o app pergunta uma vez antes de publicar, também quando quem escolhe o botão é o modelo. Num comentário em que já o primeiro clique pergunta, a pergunta mostra o autor e o texto, e o sim vale para publicar aquele texto naquele item. Com um rascunho ou um diálogo à vista, abrir e publicar são duas perguntas. Página lida inteira não ganha pergunta nem leitura.
- **O item que o modelo escolheu.** Se a pessoa disse um nome e o botão que o modelo quer apertar é do item de outra pessoa, o app pergunta de quem é antes: "Repostar o post de Bento Reis?". Vale para o que outras pessoas veem (`ItemRequest.Action.isSeenByOthers`): repostar, comentar, responder e seguir. Curtir e salvar não perguntam.
  - Não pergunta quando o nome confere, escrito igual ou pelo som, nem quando a palavra dita está no texto do item: "o post da receita" é o que fala de receita (`ItemButtonFinder.isAnothers`). Um nome que o texto só cita ou agradece não faz do post um post dela (`WrittenName`).
  - "Esse post", "o segundo post", "o post que fala de bolo" e "o post de hoje" não dizem de quem é e seguem como antes.
  - Vale também na frase que só o modelo lê: "curte e reposta o post da Ana", "dá RT no último post da Ana", "comenta que lindo no post da Ana" (`ItemRequest.mention`). Aí só pergunta se o autor do item é conhecido. O texto ditado não conta: "comenta que amei a foto da Ana" não diz onde comentar.
  - O clique do modelo por posição na imagem passa pela mesma pergunta, com o item que está debaixo do ponto. Rolar a página com o mouse em cima do botão não pergunta.
- **O sim vale para o item da pergunta.** Depois do sim, a tela é lida de novo e o botão apertado é o do mesmo item nessa leitura (`ItemFlow.buttonAskedAbout`), mesmo que a página tenha rolado ou a contagem tenha mudado. Se o item saiu da tela, se o botão agora mostra outro preço ou se o texto da resposta mudou, nada é clicado e o app diz o que houve. Pedido sem pergunta não ganha essa leitura.
- **O sim nas palavras do pedido.** Com "Repostar o post de Bento Reis?" na tela, "pode repostar", "dá RT" e "yes, retweet it" respondem (`ItemRequest.saidBack`, `ItemAct`). Nunca viram um pedido sobre o post que estiver na frente, nem quando o tempo acaba enquanto a pessoa fala. Quem pode aprovar assim está em [`politica-safetygate.md`](../seguranca/politica-safetygate.md) §6.3.
  - "Reposta esse post" pode ser o da pergunta ou outro: a pergunta fica na tela, com a dica de como responder.
  - Quando é o modelo que aperta o botão de repostar ou comentar para esse mesmo pedido, a pergunta também diz de quem é o item, e responde-se do mesmo jeito. No de seguir, só quando é outra pessoa. Se o botão de seguir pode cobrar, fica a pergunta da trava, com o que está escrito nele.
  - Se a pergunta só diz o botão, como na escolha de um menu, valem as respostas de qualquer pergunta, e o ato dito não começa outro pedido: ela fica na tela.
  - "Não, o da Ana" recusa e faz o mesmo com o da Ana, como se ela tivesse sido escolhida em "Qual deles?": conta o menos confiável entre quem pediu e quem respondeu, e a trava pergunta de novo.
  - Sem "do", "da", "by" ou "'s", a palavra depois do "não" só escolhe outro item se for o nome de quem o escreveu: "não, Ana" escolhe, "não, foguete" não. "Não, o do foguete" escolhe.
  - "Não, obrigado", "não reposta", "não, outro" e "no, thanks" só recusam (`ItemAct.isRefused`).
  - Quem pediu pelo nome do app corrige do mesmo jeito: "Versailles, não, o da Ana", "Versailles, não reposta" (`ItemAct.isCorrected`). "Versailles, não, o jogo acabou" não faz nada, e a pergunta fica.
  - Fala que ninguém sabe para quem é (`GoingOn.perhaps`) não escolhe outro item.
- **O que foi publicado.** O botão que envia a resposta é o do campo dela, dentro do item ou do diálogo, e só quando não há outro texto escrito ali. O app só diz que respondeu quando leu a página inteira, o item continua nela e o texto saiu do campo. Senão, diz que não viu acontecer.
- **O mesmo item depois do clique** é o que ainda diz o que dizia (`ItemContent.goesOn`), e não o que ficou no lugar dele. O que a página acrescenta ("Você repostou"), troca no botão ou tira ("Nenhum comentário ainda") não faz dele outro.
- **A resposta curta** continua o pedido: "o do Bento", "Bento", "o segundo", "o último", "o de cima", "o do meio", "o de baixo", "esse" com o mouse em cima, "Bento's", "the top one". O `ItemAnswer` (Core) lê a frase inteira, e o nome tem de ser de um dos itens da pergunta, igual ou, se ninguém tem o nome igual, pelo som ("o do David" para "Davi", com a regra do pedido inteiro): "o do vizinho" e "o Bento chegou" não escolhem nada.
  - A pergunta (`ItemQuestion`, guardada no `RecentRequest`) vale 30 s e uma resposta, só na memória. Some com outro pedido, com "cancela", "deixa" ou "nenhum", quando a pessoa encerra a conversa e quando a tela é bloqueada. Se a janela aberta apenas acaba, ela continua valendo para o atalho. Numa página de banco ou de pagamento ela vale do mesmo jeito, embora nada do que foi dito ali fique guardado.
  - A resposta só diz **qual**. O que fazer e o texto são os do pedido guardado, e `Transcript.origin`, `conversation` e `measured` são os da resposta. Para a trava, conta o menos confiável entre quem pediu e quem respondeu (`RequestSpeaker.lessTrusted`): pedir em duas vezes nunca é mais fácil do que pedir de uma vez.
  - **Conversa não responde.** Agradecimento, elogio, saudação (`SmallTalk.isTalk`) e pausa nunca são o nome de um autor, mesmo que ele se chame "Bom Dia Brasil". O nome é o do autor: palavra do texto do post não serve. Produto e e-mail são chamados pelo título.
  - **Nome solto** no microfone aberto ("Caio", "a luz", sem "do", "by" ou "'s") só vale se for o primeiro nome ou o nome inteiro. Ele e "esse" sozinho contam para a trava como `.overheard`, no máximo: repostar, comentar e seguir perguntam uma vez, também com o ajuste desligado.
  - **"Para", "pare", "pausa" e "stop"** encerram a pergunta e fazem o que fariam sem ela.
  - **Com o nome do app antes** ("Versailles, o do Caio") vale o mesmo, também com a janela já fechada. Sem pausa depois do nome, um nome solto não responde ("Versailles Caio"). Dizer o nome do app não aumenta a confiança em quem falou.
  - **Quem digitou** fica com o campo aberto para responder.
  - No microfone aberto, ela passa em silêncio ou com a voz medida como de alguém na sala. Com som sem medida, não.
  - A tela é lida outra vez. Em outro app ou outra página, a pergunta não vale mais. Na mesma página, o item tem de ser o mesmo (`ItemButtonFinder.still`): o mesmo autor e o texto idêntico, com os números, sem a hora do post e as contagens da barra (`ItemContent`). Se nenhum é idêntico, vale o que está no mesmo lugar e só difere no que a página escreve, como "Mostrar mais". Se saiu, o app diz isso e não escolhe outro.
- **O botão da própria página** (o do cabeçalho de um perfil, o do vídeo) não está em lista nenhuma, e ao lado costuma haver uma: quem mais seguir, os comentários. Ele é achado de novo a cada leitura, mesmo que a lista apareça ou suma com o clique. Dito o nome inteiro, vale o dono da página, mesmo que outra pessoa com esse nome esteja na lista. Um pedaço do nome que serve aos dois vira pergunta.
- **Já feito** não é clicado de novo, porque desfaria. "1.234 seguindo" e "Seguindo 1.234" são contagens, e o "Seguindo" do menu do site (`AXLandmarkNavigation`) é uma página: nenhum deles diz que a pessoa já segue. "Seguindo @360" e "Following 50 Cent" são nomes. Numa página lida pela metade, o app diz de quem é o que ele viu: "Você já repostou o post de Ana Luz. Pode haver outro."
- **Seguir não paga** (`PaidFollow`, Core). O botão que segue e cobra não é clicado: tem valor ("Subscribe · $4.99/month"), outro verbo de pagar ("Inscrever-se e pagar") ou um meio de pagar ("Subscribe with PayPal"). Conta o rótulo inteiro, com o que vem depois de "·", o título, o valor e a ajuda. Conta também "Inscrever-se" sozinho num diálogo que mostra um preço por mês.
  - Se é o único, a pílula diz que é pago, com o rótulo, e nenhum modelo é chamado. "Clica em…" e o nome dele continua valendo, com as regras de pagar.
  - Ao lado de "Seguir", vale o grátis. Ao lado de "Seguindo", a resposta é que a pessoa já segue. Um grátis e um pago em partes diferentes da página, ou com um texto entre eles, podem ser de duas pessoas. Só contam como de uma quando dizem o mesmo nome, ou quando o título da página diz de quem ela é. Senão, o modelo lê.
  - Quem é seguido pode ter nome de preço ou de meio de pagar: "Follow 50 Cent", "Follow PayPal" e "Seguir · 1.234 seguidores" continuam um clique.
- **Seguir não é assinar.** Se a página tem um botão que diz só "Seguir" ou "Seguindo", "segue" nunca aperta "Subscribe" nem "Inscrever-se", mesmo sem preço no rótulo: costuma ser uma assinatura.
  - Eles guardam o lugar: "segue o segundo perfil" não pula para o terceiro. Se o de quem foi pedido só diz "Subscribe", a pílula mostra o rótulo e avisa que pode ser pago.
  - "Inscrito" não diz que a pessoa já segue, e "deixa de seguir" não cancela a inscrição.
  - Sem nenhum botão que diga só "Seguir", "Inscrever-se" é como a página chama o seguir, e continua um clique. Não contam como botão de seguir a aba "Seguindo", o link que abre a lista de quem se segue e "Follow us on…".
  - Quem diz "se inscreve" ou "subscribe" quer o outro botão (`ItemRequest.subscribes`).
- **Texto do comentário:** só o que foi ditado: o que vem depois do item ("comenta nesse post, que lindo"), depois de dois-pontos, entre aspas ou depois de "dizendo", "escrevendo", "com", "saying". "Comenta que eu adorei", "comenta elogiando a foto" e "comenta uma piada" pedem um texto novo e vão ao modelo.
- **"Comenta nesse post" e uma pausa:** `SpokenSentence.isComplete` é falso, e a escuta espera o resto. Se nada vier, a resposta é uma dica de como pedir.
- **Nome do app no comentário:** `SpokenName.written(in:)` corrige "usando Versalhes" e deixa "fui a Versalhes".
- **Palavras trocadas pelo reconhecedor:** "o posto do Davi", "curtiu o primeiro post", "retweita". "Discute esse post" só é descurtir se o item já está curtido (`isGuess`).
- **Chamado pelo nome**, o pedido abre nas duas línguas: "follow Ana Luz", "like Ana's video", "se inscreve nesse canal". Um palpite (`isGuess`) ou o passado ("curtiu o vídeo da Ana") não abrem: o nome do app é também o de um lugar, e isso pode ser notícia.
- **"Salva", "salva isso" e "salva o arquivo"** não são de item.
- **Microfone aberto com som no Mac:** `onlyMovesTheScreen` é falso para item. Vídeo pede curtida o tempo todo.

### 3.9 Um item novo e o app que o faz

"Cria uma nota com o título X e escreve um poema", com qualquer app na frente. O ⌘N só serve no app que faz aquele tipo de item, então o ciclo decide o lugar antes de apertar. O `ItemApplications` (Core) é a única tabela: quais apps fazem nota, documento, arquivo de texto, planilha e apresentação, por identificador, na ordem em que são tentados. App novo é uma linha nova. No Windows o identificador é o nome do executável (`windowsStandard`): nota vai para o app de notas que estiver aberto (OneNote, Notas Autoadesivas, Evernote, Notion, Obsidian) e senão para o Bloco de Notas; documento para o Word ou o LibreOffice e senão o Bloco de Notas; planilha para o Excel ou o LibreOffice; apresentação para o PowerPoint ou o LibreOffice.

- **Na frente mesmo**, se a tabela ou o menu do ⌘N diz que ele faz o tipo. Um app que ninguém conhece, com um menu que não diz nada, recebe o ⌘N como sempre.
- **Na página da frente**, se ela mostra um botão que cria aquele tipo ("Nova nota", "New page"). O `NewItemButton` lê o rótulo inteiro, com palavras de listas fechadas, e nunca o site. Vai ao modelo, com o recado de fazer ali. Página suspeita não conta.
- **Em outro app** (`NewItemPlace`, Runtime), nesta ordem: um já aberto que faz o tipo, o usado por último primeiro (150 ms ao todo para ler os menus); o do macOS ou da Apple; outro da tabela que esteja instalado. Ele é aberto por um passo local, com a trava de sempre, e o resto do pedido segue igual ao de "abre as Notas e cria uma nota".
- **E-mail** vai para o app de e-mail padrão. **Mensagem** continua com o modelo. **Janela e aba** são sempre do app da frente.
- **Só o modelo decide** quando o pedido nomeia outro app, tem o nome de um arquivo ("teste.txt") ou precisa ler a tela antes. O recado (`missingItemNote`) diz qual app faz o item. `cannot`, só quando nenhum faz.

O lugar dito vale: "escreve um poema nas notas", "faz uma lista no bloco de notas", "anota nas notas: comprar pão", "write a poem in Notes" (`TextPlace`, lido por `FastPathEngine.textPlace(in:)`). É um item novo, a não ser que o cursor já esteja num texto daquele app. "Na nota", "nessa nota" e "aqui" são o que está aberto, e "nas notas da reunião" é uma que já existe: nenhum dos dois é lido assim.

Com as palavras no pedido ("cria uma nota escrito X", "que diga X", "com o texto X", "com X escrito", "cria uma nota: X", "a note that says X"), o item novo recebe X como foi dito, sem modelo (`DictatedItem`). Vão ao modelo um texto a compor, um que já existe ("o texto dessa página"), um assunto ("falando os ingredientes do bolo", "que diga a capital da França": um nome sem verbo), uma pergunta e um pedido com outra ordem depois. O que ele digita no texto ou no título do item é conferido com o que foi dito (`DictatedItem.whole`): se faltou palavra, vale o que foi dito. Se a pessoa se corrigiu no caminho ("com a Ana, não, com a Bia"), vale o que ele escreveu.

O título é o que vem depois de "chamada", "com o título", "com título", "intitulada", "de nome", "titled", "called" ou "named". Ele pode ter um "e" ("Pão e leite") e acaba onde começa outro passo ou o nome do lugar.

O que garante que a nota de antes não muda está em [`ciclo.md`](ciclo.md) §2.

### 3.10 Apagar um item

"Apaga essa nota", "joga fora esse lembrete", "exclui a nota do mercado", "delete this file". O `AskedDeletion.thing(in:)` (Core) lê a fala. O `ItemDeletion` (Runtime) acha o item e o jeito de apagar na árvore da janela da frente. Nenhum modelo participa.

- **Qual item.** O dito pelo nome, se só um se chama assim, inteiro ou em parte. Com "essa", "isso" ou só "a nota", o único escolhido na lista mais à direita, que é também o que está aberto ao lado. "Essa nota do mercado" é a escolhida, se tiver esse nome, mesmo que outra se chame só "Mercado". As pastas à esquerda não contam. Numa janela de ícones, tudo o que está ao lado do escolhido conta como item, seja de que tipo for, também nos outros grupos da janela.
- **O nome de um arquivo em lista** fica num campo, e a leitura da tela esconde o que está em campos. A data ao lado não é o nome. Só nesse caso a lista diz como chama o escolhido (`StepExecutor.selection(in:)`); se não disser, o pedido vai ao modelo. Esse nome só aparece na tela.
- **O tipo dito.** Tem de ser o que o app lista (`AskedDeletion.isListed`): nota nas Notas, mensagem no Mail, lembrete nos Lembretes, arquivo, pasta, foto e outros arquivos no Finder, conversa num app de conversas. "Esse PDF", nas Notas, é o anexo. No Finder, a terminação do nome também conta (`AskedDeletion.mayBe`): "essa foto" não é "Gastos.xlsx", e um nome sem terminação não diz nada. Num app que ninguém conhece, o nome da janela, do lugar escolhido ou do comando da linha tem de dizer o tipo. "Esse item" e "isso" só valem com o foco na lista, e "o item pão" pede o nome inteiro.
- **Como.** Só com o que o item ou o app oferece, nesta ordem: a ação da própria linha ("lixo", nas Notas); o comando do menu para o item escolhido, só com o foco na lista dele ou num texto fora de listas (sem isso, um clique escolhe o item antes); a tecla Delete, só com o foco na lista (`DeletingKeyGuard`). A ação e o comando são reconhecidos pelos verbos e nomes de apagar, nunca pelo app. Com o cursor num texto, um "Apagar" sozinho no menu fala do texto e não serve.
- **Uma vez só.** Outro jeito só é tentado enquanto nada foi enviado, e depois de ler a tela de novo: o item tem de continuar lá e, se era o escolhido, continuar sendo o único. Senão, nada é apagado e o pedido termina.
- **Conferência.** O item tem de sair da lista, em até 2 segundos. Aí a pílula diz que apagou e onde ele fica ("Apagadas Recentemente", lido depois de apagar, porque a pasta pode só aparecer então), ou que ⌘Z traz de volta, quando o menu do app oferece isso. Quando a linha do Mail vale por uma conversa e a lista mostra isso (uma contagem ou a seta), a pílula diz quantas mensagens foram. O que já estava no Lixo foi "para sempre", sem lugar nem ⌘Z. A voz não diz nome, lugar nem contagem: "Apaguei a nota." Se não saiu, diz que não conseguiu. Se o app fizer uma pergunta dele, quem responde é a pessoa.
- **Vai ao modelo**, como antes: vários ou nenhum escolhido, dois com o mesmo nome, "tudo", "a última", "a de ontem", "a outra", "aquela", "a do lixo", duas coisas na mesma fala ("essa nota e a do mercado"), um tipo que o app não lista, um pedaço de texto, uma página da web, uma janela com uma pergunta aberta, e "isso" com o cursor num texto. O foco é o que o próprio app informa: nas Notas, a linha escolhida também se diz com ele. Também quando a fala pode ser de outra linha: "apaga a nota mãe", com uma nota "Mãe" na lista.

Quando é o modelo que aperta Delete e a trava recusa, porque o foco ficou no texto, a ação da própria linha faz o que a tecla faria, se a fala pediu para apagar um item.

## 4. Normalização

Toda comparação do FastPath roda sobre a **forma normalizada** do enunciado. A normalização é local, determinística e sem rede; o texto original é preservado para `type` (§3.4) e para o log.

1. **Caixa e pontuação:** minúsculas; pontuação final removida; vírgulas internas viram espaço.
2. **Acentos:** remoção total (NFD + remoção de diacríticos) — "configurações" → `configuracoes`, "três" → `tres`. Vale para comandos, rótulos AX e apelidos.
3. **Espaços:** colapso de sequências; remoção de artigo inicial do objeto ("o chrome", "a aba", "o terminal" → `chrome`, `aba`, `terminal`).
4. **Números por extenso** (pt-BR e en): um→1 … vinte→20, trinta→30 … cem→100; hundred/thousand compostos. Forma canônica: dígito. "abre 3 abas" → `3` abas (comando composto por quantidade >1 → `decision`, §5 — o FastPath não abre N abas; "nova aba" singular é local). Erros típicos de STT em números ("três" ouvido como "treis") entram como variantes na mesma tabela.
5. **Apelidos de apps** (tabela extensível, normalizada):

| Fala | App canônico (`open "…"`) |
|---|---|
| o chrome | Google Chrome |
| o safari | Safari |
| configurações, ajustes, ajustes do sistema, preferências do sistema | System Settings |
| o zap, whatsapp (normalizado: `whatsapp`) | WhatsApp |
| o terminal | Terminal |
| o word | Microsoft Word |
| o excel | Microsoft Excel |
| o xcode | Xcode |
| o finder | Finder |
| o mail, o correio | Mail |
| o spotify | Spotify |

6. **Wake word:** as variantes de §1.1 são aplicadas **antes** da remoção de acentos da frase inteira (a comparação é por palavra inteira, não substring: "versailles" dentro de "aversailles" não ativa).

O que a normalização **não** faz: tradução (pt↔en). Um comando em inglês com gramática inglesa é reconhecido pela gramática en (§3); misturas ("open o Safari") casam pelo verbo de qualquer locale e pelo objeto normalizado. Stemming/lematização: fora — "abrindo" não é "abre" (“abrindo o Safari” sem imperativo vai para `decision`, não para `open`).

### Palavra trocada pelo microfone

Quando a gramática não reconhece uma frase curta, o pedido é lido de novo pelo som, com as palavras da própria gramática. Não há lista de erros.

| Onde | O que lê | Exemplo |
|---|---|---|
| `HeardOrder` | O mesmo som com outra grafia, e "abre"/"fecha" com o nome exato de um app | "Abriu notas" → abre o Notas |
| `NearOrder` | Som próximo, até seis palavras, só o que se desfaz | "Cola para baixo" → rola; "Fecha saba" e "Fechaba" → fecha essa aba |
| `MisheardVerb` | O verbo de rolar ou de pular, com o resto exato | "Uma dez segundos" → pula dez segundos |
| `PlayerRequest.isHeardWrong` | O que só vale com um tocador na tela | "Ela é cheia" → tela cheia |

O que é de aba só vale com um navegador na frente (`FastPathApplicationResolving.frontBundleID`). Volume, enviar, apagar, comprar e sair nunca são deduzidos pelo som. Com som tocando, só depois de a voz ter sido medida como da pessoa.

"Fecha essa" se diz também de uma gaveta: só fecha a aba com o nome na fala ou com o atalho segurado. "Fechá-la", "nova alba" e "novada" também, e "essa" com uma palavra só parecida com "aba" ("fecha essa, Ana"). "Vai para o Mail", com maiúscula e o app instalado, é o app, mesmo com um vídeo em tela cheia.

O imperativo formal ("minimize a janela", "atualize a página") é o mesmo pedido (`FormalOrder`). "Volta a página" e "avança uma página" são ⌘[ e ⌘] com um navegador ou o Finder na frente; num documento seguem para o modelo (`PageHistory`).

Número aproximado é o número: "volta uns vinte segundos", "go back about ten seconds", "aumenta o volume uns dez por cento" (cada tecla do volume é um dezesseis avos). "Mais uns dez segundos", sem um pulo antes, é conversa. Com som tocando, um número assim só vale para quem chamou o app (`MediaCommands.saysALooseAmount`).

## 5. Regras de escalonamento

O FastPath decide localmente só o que é **certo**. Todo o resto escala exatamente uma vez, para o destino certo. Ordem de avaliação por turno:

```
1. parada? (§2)                      → interrompe (≤10 ms), sem ação canônica
2. endereçado? (§1)                  → não: ignore (ou decision se plausivelmente comando sem wake word, §1.3)
3. gramática casa 1 comando único? (§3)
   ├─ sim, alvo único                → local (+ linha canônica)
   ├─ sim, mas alvo ambíguo           → decision
   └─ não casa                        → 4
4. é conversa/pergunta aberta?       → planner (se endereçado) / ignore (se não)
5. resto (tarefa com contexto)       → planner se o destino é claro; decision se falta só o alvo
```

| Situação | Destino | Por quê |
|---|---|---|
| Ambiguidade de alvo (dois "OK", três abas chamadas X) | `decision` | Uma chamada agrupada escolhe por semântica; o FastPath não desempata. |
| Repetição sem referente ("de novo" com `lastAction=nil`) | `decision` | Não há linha a reemitir; o provedor decide se há intenção repetível ou ignora. (§3.6; linhas do corpus sem `lastAction`.) |
| `clica em "…"` sem correspondência exata/normalizada | `decision` | Mira semântica é trabalho do provedor (choice/box), não da string. |
| Rótulo parcial/fuzzy ("clica no enviar" para "Send") | `decision` | Idem. |
| Comando composto ("abre o Safari e digita…", "abre 3 abas e fecha a primeira") | `decision` se falta só o alvo/início; `planner` se são passos dependentes | O FastPath emite **uma** linha; composto tem várias. |
| App não resolvível localmente (app não instalado) | `decision` | O provedor/planejador resolve o nome; o FastPath não inventa. |
| Site pedido como site, sem endereço conhecido ("abre o site do banco") | `planner` | O planejador resolve o endereço a partir da tela; o FastPath não inventa. |
| Objetivo aberto ("organiza minha caixa de entrada", "resume esta matéria") | `planner` | É geração/plano, não comando. |
| Pergunta/conversa dirigida ao agente ("conta uma piada") | `planner` | Resposta em linguagem natural é do gerador (que pode responder sem agir). |
| Fala claramente para terceiros, TV, citação | `ignore` | §1.3. Nenhuma rede. |
| Fragmento trivial em sessão ("um", "é", "hmm") | `ignore` | Custo zero, sessão continua (§1.2). |
| Ordem com uma negação ou uma parada antes, na mesma oração ("acho que não rola para baixo", "chega de tela cheia") | `planner` se chamado; senão `ignore` | A gramática faz as últimas palavras de algumas frases, e o que vem antes pode pedir o contrário (`DeniedOrder`). Com vírgula ou ponto depois do "não", vale a ordem. "Rola para baixo de novo" também: antes do "de" já há uma ordem inteira, e nada a para. |
| Ordem com o "não" logo depois, sem pausa e sem pergunta ("rola para baixo não", "faz isso não") | o da mesma ordem com o "não" antes | Em português ele também nega no fim. `restored` o põe antes do verbo, onde todos que leem o pedido o procuram. Só quando a ordem é feita na hora e não leva palavras da pessoa: "escreve que hoje não", "vai para a aba agora não" e o nome de um app que termina assim ficam inteiros. Com vírgula ou "?" vale a ordem, e em inglês nada muda. |
| Digitar texto livre longo / compor mensagem | `planner` | `type "…"` local só vale para texto curto ditado literalmente (§3.4). |

**Contas, horas e data** não vão ao modelo. A gramática continua mandando essas frases para `planner`, e o roteador responde antes de chamar alguém: `SpokenArithmetic` (contas) e `SpokenClock` (horas e data, aqui ou em uma cidade ou país). O pedido inteiro tem de ser a pergunta. Cidades vêm dos fusos do sistema (`VVV`, no idioma do pedido e em inglês) e países do `zone.tab`, só quando todos os fusos do país mostram a mesma hora. Lugar desconhecido, nome que vale para duas horas diferentes ou país com várias seguem para o modelo.

**Uma chamada, nunca duas no mesmo turno pela decisão:** quando o FastPath escala para `decision`, o ciclo monta **uma** requisição agrupada (triagem + injeção + escolha do alvo, mesmo assunto, `contratos.md` §5) — a regra medida na latência: 178 ms agrupado vs ~900 ms sequencial, com a mesma acurácia. Se nem a decisão fechar o alvo, o turno vai ao planejador com o contexto já resolvido.

## 6. Uso das transcrições parciais (decisão especulativa)

O STT emite parciais contínuos (`Transcript.isFinal == false`, `contratos.md` §3); o fim do turno é decidido pelo VAD/timer do pipeline de voz, não pelo FastPath. O FastPath usa as parciais em dois pontos, ambos derivados do experimento de decisão especulativa (`latencia-jev.md` §5: com 50% da frase o provedor acerta "é comigo?" em 17/18; a rota só estabiliza aos ~75%):

1. **Wake word em parcial:** assim que a forma normalizada da parcial começa com a wake word (ou uma variante §1.1), o FastPath marca o turno como endereçado e **abre a sessão na hora** — sem esperar o fim da frase. Isso aquiece o pipeline (sessão aberta, cronômetro de follow-up armado) e encurta a percepção do fim do turno.
2. **Parada em parcial:** uma parcial que casa a gramática de parada (§2) interrompe **imediatamente**, sem esperar o `isFinal` — é o caso mais importante: a pessoa diz "para!" no meio da própria frase para estancar uma ação errada. Alvo: ≤ 10 ms da parcial à interrupção.
3. **Comando completo em parcial:** se a parcial já casa **inteiramente** um comando instantâneo (§3) **e** houve pausa acústica curta (o sinal de fim de turno do VAD), o FastPath pode executar antes do `isFinal` formal — é o "scroll down" de 23 ms p50 do Freefall (`freefall.md` §4). Se a parcial ainda pode crescer ("abre o…" sem objeto), **não** executa: espera o final.
4. **Nunca** decide rota fina (`decision`/`planner`) a partir de parcial: a classificação de destino só roda sobre o texto final (ou sobre parcial já estável com pausa, regra 3). A pré-triagem "é comigo?" em parcial serve para aquecer/descartar cedo, nunca para agir.

Risco conhecido: parciais do STT são revisadas (palavras mudam); por isso as regras 1–2 são **monotônicas e reversíveis** (abrir sessão, interromper são seguros), mas a execução da regra 3 exige o casamento **completo** da gramática na parcial atual. Se o texto final divergir do que foi executado, isso é erro do STT, não do FastPath — e o "desfaz" (§3.6) é a correção.

## 7. Tipos e funções (`Sources/VersaillesCore/FastPath/`)

Parte principal da API pública do módulo (tudo se apoia em `Transcript`, `AccessibilitySnapshot` e `Action` de `contratos.md`):

```swift
// FastPath/FastPathDecision.swift
public enum FastPathRoute: String, Sendable, Hashable, Codable, CaseIterable {
    case local, decision, planner, ignore
}

public struct FastPathDecision: Sendable, Hashable {
    public var addressed: Bool
    public var stop: Bool
    public var route: FastPathRoute
    public var actions: [Action]                  // linhas já parseadas (§3); num pedido composto, só o primeiro passo
    public var reason: FastPathReason?            // diagnóstico p/ log e testes (ex.: .multipleMatches, .noMatch)
    public var clarification: FastPathClarification?  // responder com uma pergunta em vez de agir
    public var remainder: String?                 // o resto de um pedido composto, para o planejador
    public var directWriteTitle: String?          // título dito para um item novo
    public var actionItemKinds: [NewItemKind?]    // tipo de item pedido, paralelo a `actions`
    public var intent: ScreenIntent?              // comando de tela que quem chama resolve (mídia, volume, rolagem)
}

public struct FastPathConfig: Sendable, Hashable, Codable {
    public var followUpTimeout: Duration      // padrão 8 s (§1.2)
    public var wakeWordVariants: [String]     // §1.1
    public var appAliases: [String: String]   // §4
    public var stopPhrases: [String]          // §2
}

// FastPath/FastPathEngine.swift
public struct FastPathEngine: Sendable {
    public init(config: FastPathConfig = .default, appResolver: (any FastPathApplicationResolving)? = nil)
    /// Pure, synchronous, no I/O. Called for partials and finals alike (§6).
    public func evaluate(
        transcript: Transcript,
        sessionOpen: Bool,
        snapshot: AccessibilitySnapshot?,
        lastActionLine: String?
    ) -> FastPathDecision
    /// Same, but may wait a moment for the browser history right after launch.
    public func evaluateKnowingSites(
        transcript: Transcript,
        sessionOpen: Bool,
        snapshot: AccessibilitySnapshot?,
        lastActionLine: String?
    ) async -> FastPathDecision
    public func noteTurnEnded(addressed: Bool, at date: Date)  // hoje não guarda nada
}

// FastPath/Normalizer.swift
public enum TextNormalizer: Sendable {
    public static func normalize(_ text: String) -> String        // §4 (caixa, acentos, espaços)
    public static func normalizeNumberWords(_ text: String) -> String
    public static func stripLeadingArticle(_ normalized: String) -> String
    public static func words(_ normalized: String) -> [String]
}

// FastPath/CommandGrammar.swift
public struct CommandGrammar: Sendable {
    /// One instant command: canonical lines, a screen intent, a question, or why it did not close (§3, §5).
    public func parse(
        normalized: String,
        originalRemainder: String?,
        snapshot: AccessibilitySnapshot?,
        lastActionLine: String?
    ) -> CommandMatch
}
```

Arquivos principais (todos portáteis, só `Foundation`):

| Arquivo | Conteúdo |
|---|---|
| `FastPathDecision.swift` | `FastPathRoute`, `FastPathDecision`, `FastPathReason`, `FastPathClarification`, `FastPathConfig` |
| `FastPathEngine.swift` | Orquestração das regras §1–§2, §5–§6; sessão aberta |
| `Normalizer.swift` | §4 (acentos, números por extenso) |
| `CommandGrammar.swift`, `AppCommands.swift`, `TabCommands.swift`, `MediaCommands.swift`, `SearchSites.swift`, `WebAddress.swift` | §3 (apps, abas, mídia e volume, sites e buscas, teclas, digitar, clicar, desfazer/repetir) |
| `CompoundRequest.swift`, `NewItemRequest.swift`, `WriteIntoNewItem.swift` | pedidos com mais de um passo |
| `ItemApplications.swift`, `TextPlace.swift` | §3.9 (qual app faz um item novo; o texto que tem o lugar dito) |
| `WritingRequest.swift` | §3.4 (pedidos sobre um texto: escrever, pôr num lugar, refazer, arrumar, continuar, pôr numa lista) |
| `GoingBack.swift` | §3.4 (um texto como ele era antes de uma troca) |
| `LiveSpeech.swift` | execução trecho a trecho enquanto a pessoa fala |
| `StopPhrases.swift`, `LeadWords.swift` | §2 (listas pt-BR/en + posição de verbo) e as palavras com que se começa a falar |
| `VisibleWindow.swift`, `Model/PlayerOnScreen.swift` | o que a pessoa vê da janela da frente, e se há um tocador nela |
| `Addressing.swift`, `CalledByName.swift`, `OpenMicrophoneFilter.swift` | §1 (wake word e variantes, conversa paralela, escuta pelo nome) |

Testes: `Tests/VersaillesCoreTests/FastPath/` alimentado por `fastpath-corpus.jsonl` (este documento) como fixture — cada linha vira um caso: `addressed`, `stop`, `route` conferem; `expected` confere com `actions.map(\.line)` — **inclusive nas paradas**: `route=local`, `expected=[]`, `stop=true` (paradas são decisão local sem linha canônica, §2). O harness monta o contexto de cada linha a partir de `context` (`sessionOpen`, `snapshot` → fixture §3.7, `lastAction`); linha sem `context` usa os defaults (`false`, `nil`, `nil`). Sem rede, sem snapshot real.

## Referências

- `docs/arquitetura/contratos.md` §3.1 (linha canônica), §5 (DecisionProvider, regra "uma chamada por turno"), §3 (`Transcript`, `AccessibilitySnapshot`, `Action`, `AgentEvent`)
- `docs/pesquisa/benson.md` §2 (Tier 0 zero-LLM, sessão aberta, `emergencyStop`), §6 (pilha de voz)
- `docs/pesquisa/freefall.md` §2 (comandos instantâneos ~1 ms, kill-switch), §4 (relógios: comando instantâneo 23 ms p50)
- `docs/pesquisa/voz.md` §4 (VAD em dois estágios, fim de turno, barge-in por mic mudo + stop físico)
- `docs/pesquisa/latencia-jev.md` §5 (especulativa: 50% decide "é comigo?", 75% decide a rota) e "Orçamento de latência proposto" (caminho local ~110 ms; Jev 1 chamada agrupada)
- Corpus: `docs/arquitetura/fastpath-corpus.jsonl` (200+ casos pt-BR/en, positivos e negativos)
