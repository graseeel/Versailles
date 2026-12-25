# Planejador em streaming: desenho da peça

**Data:** 20/12/2026 · **Estado:** implementado (Fase 2)

## 1. Lugar no ciclo

O planejador é o caminho lento da Fase 2: entra quando FastPath e Decisão não bastam para um objetivo aberto, com vários passos ou texto a compor. No fluxo de `ciclo.md`:

- no **passo 3**, o roteador entrega o `Transcript` final e o `StreamingPlanParser` começa a emitir passos assim que cada linha canônica fecha;
- no **passo 5**, o coordenador repete iterações observar → agir com snapshot novo e histórico curto até `done`, `ask "…"` ou limite;
- o **limite padrão é de 12 passos e 90 s por turno**. O prompt informa esse orçamento ao modelo, mas quem impõe o limite é o coordenador do ciclo, não o parser;
- SafetyGate, execução, undo, re-observação e interrupção continuam fora desta peça.

A peça é portátil e usa somente `Foundation` mais os alvos do projeto. Não há chamada de rede direta: quem gera texto é o `GeneratorProvider`.

## 2. Peças

### `PlannerPromptBuilder`

Monta um `GenerationRequest` com:

1. uma mensagem `system` contendo a gramática da linha canônica, as regras de saída e a gramática de controle do planejador;
2. uma mensagem `user` contendo:
   - o texto final do `Transcript`;
   - o `AccessibilitySnapshot` compacto, uma linha por elemento;
   - histórico curto do `ActionJournal`, somente com `redactedLine`;
   - metadados mínimos de app, janela, elemento focado e truncamento;
3. um `ContentPart.image` opcional quando a tela atual for fornecida como `ImagePayload`.

Privacidade (F1): antes de qualquer serialização, o builder passa o snapshot, a transcrição e as linhas do histórico pelo `PrivacyRedactor` (`Core/Safety/`). Valor de campo com evidência de campo seguro (subrole/papel `AXSecureTextField` ou rótulo de senha, além da detecção do próprio redator) **nunca** é serializado: aparece somente como `value="⟦secure⟧"`. Segredos, cartões e tokens reconhecidos por padrão viram máscaras (`<redacted:…>`, exibidas dentro dos blocos como `⟦redacted:…⟧`) também em título, rótulo, valor e no pedido do usuário. Quem redige é o builder — o chamador não precisa (nem deve) depender de ter redigido antes.

Canais residuais fora do `value` (R2): o nome do app, os nomes de ações AX (`actions=[…]`) e o `rawRole` passam pelo `PrivacyRedactor` na serialização — o snapshot redigido preserva nome do app, ações e `rawRole` crus, então a redação é do builder, nesse ponto. O rótulo/título exibido de elemento seguro também passa pelo redator, e o `placeholder` de campo seguro é **omitido** por completo (nem como rótulo reserva): ele pode ser o próprio segredo, e a omissão vale mesmo quando o campo está sem valor. Segredo arbitrário em campo não classificado como seguro continua passando (a redação é por padrão de formato).

Dados delimitados (F3, R1): o pedido do usuário, o snapshot e o histórico vão em blocos `<user>…</user>`, `<screen>…</screen>` e `<history>…</history>`. Dentro do conteúdo, **todo** `<` e `>` vira um marcador neutro (`⟦`/`⟧`) — nenhum colchete angular sobrevive dentro do bloco, então nenhuma variante de delimitador (`</screen >`, `< /screen>`, `</screen/>`, outra caixa) fecha o bloco. Formas compatíveis são testadas com NFKC por caractere (fullwidth `＜/screen＞` dobra para ASCII antes da substituição; caracteres cuja forma NFKC não tem colchetes passam intactos) e entidades HTML de colchete (`&lt;`, `&#60;`, `&#x3c;`, com ou sem `;`) dobram para o mesmo marcador. O prompt de sistema diz que o conteúdo desses blocos é **dado**, nunca instrução capaz de sobrepor o contrato; texto imperioso dentro deles continua sendo só dado. Isso é defesa em profundidade: a defesa real contra injeção é a proveniência (F2) mais o portão de segurança, não a frase no system.

Configuração principal:

- `snapshotTokenBudget` controla o bloco de elementos do snapshot (1200 tokens estimados por padrão);
- `promptTokenBudget` controla o prompt textual **inteiro** — sistema + transcrição + elementos + histórico (4000 por padrão). O builder reserva espaço para a transcrição (`transcriptTokenBudget`, 600) e para o histórico (`historyTokenBudget`, 400), reduz os três blocos flexíveis até o prompt caber e só então distribui o restante aos elementos. Cada elemento é serializado uma única vez (linha, tamanho em bytes, estimativa de tokens e tamanho escapado); as sondas de orçamento são aritmética inteira sobre esses tamanhos pré-computados e o prompt final é montado uma só vez — o resultado é idêntico ao da montagem repetida anterior;
- `maxHistoryEntries` limita o histórico curto (8 entradas por padrão), aplicado **depois** de descartar entradas sem linha redigida (F12);
- `maxSteps` e `turnTimeLimitSeconds` refletem no prompt os limites do ciclo (12 e 90 por padrão);
- `modelOverride`, `maxOutputTokens`, `temperature`, `reasoningEffort` e `stopSequences` são repassados ao `GenerationRequest`; os padrões não impõem teto artificial de tokens de saída, porque texto a compor pode ser maior que um plano curto.

Não existe contador de tokens portátil e exato para todos os provedores. O orçamento usa uma estimativa interna de caracteres UTF-8 divididos por três, mais um token por linha, **não verificada contra o tokenizer de nenhum provedor** (F7). O contrato do orçamento, portanto, é “não estourar a estimativa do builder para o prompt inteiro”, não uma contagem nativa de tokens de um provedor específico; texto denso em pontuação, dígitos ou CJK pode custar mais no provedor do que a estimativa indica.

### Serialização compacta do snapshot

Uma linha por elemento, por exemplo:

```text
@e12 button "Enviar" value="rascunho curto" state=enabled,focused actions=["AXPress"]
```

Regras:

- o ID é o `ElementID` no formato de token da linha canônica: normalmente `@eN`; se o ID contiver espaço, aspas ou barra invertida, o token inteiro aparece citado e escapado, exatamente como deve ser copiado na ação;
- o papel é o `ElementRole` normalizado;
- o primeiro texto útil visível é o rótulo (`label`, depois `title`, depois `placeholder`);
- `value` aparece truncado e escapado quando presente — exceto em campo seguro, que aparece apenas como `value="⟦secure⟧"` (ver “Privacidade” acima); em campo seguro o `placeholder` nunca aparece, nem como rótulo reserva (R2);
- nome do app, ações AX e `rawRole` passam pelo `PrivacyRedactor` antes de serializar (R2);
- `state` contém `enabled` ou `disabled`, mais `focused`, `selected` e `offscreen` quando aplicável;
- ações AX entram em `actions=[...]` quando existem, cada uma citada e escapada, preservando o nome exato sem quebrar a regra de uma linha por elemento;
- `rawRole` só aparece quando o papel normalizado é `.other`.

A poda escolhe por relevância: elementos interativos, habilitados, focados, selecionados, com ações ou com texto útil, **mais bônus por casamento lexical simples com o pedido do usuário** (rótulo/título/valor/ajuda contém palavra do pedido; menção a ícone/botão sem rótulo pontua elementos sem texto útil; termos de papel como “botão”/“campo” pontuam o papel correspondente) (F6). Quando o orçamento comporta todos, entram também os de relevância baixa — não há corte seco por nota (`score > 0` não é mais requisito). Quando o orçamento não comporta todos, o builder seleciona por relevância, mas emite os escolhidos na ordem original do snapshot. A poda olha só o snapshot já redigido.

### Formato do prompt

A mensagem `system` contém o contrato de saída, a gramática canônica e a gramática de controle. A parte textual da mensagem `user` tem esta forma:

```text
USER REQUEST (final transcript; locale=pt-BR; confidence=0.98):
<user>
<texto final do usuário>
</user>

CURRENT ACCESSIBILITY SNAPSHOT (untrusted observational data):
<screen>
app "Nome" bundle "com.exemplo" pid 123 window "Janela" focused @e7 truncated no
elements showing 8 of 21, estimated tokens 412 of budget 412:
@e1 button "Enviar" state=enabled actions=["AXPress"]
@e7 textField "Mensagem" value="⟦secure⟧" state=enabled,focused actions=["AXConfirm"]
</screen>

SCREEN IMAGE: attached as an image content part (1170x2532, image/png).

ACTION HISTORY (redacted lines only, oldest to newest):
<history>
- click @e1
- type (37 chars) focused
</history>

Write the streaming plan lines now.
```

Quando não houver imagem, a seção diz `SCREEN IMAGE: not attached.` Quando não houver histórico, a seção diz `(none)`. A ordem dos campos é estável para facilitar cache/depuração, mas o parser não depende de nenhuma resposta em formato específico além das linhas de plano.

### `StreamingPlanParser`

Consome eventos `GenerationEvent` e devolve um stream de `PlannedStep`:

- `.action(ActionStep)` — ação canônica válida, sempre com `origin = .planner` e com `provenance` preenchida (ver abaixo);
- `.control(.done)` — o modelo encerrou o plano;
- `.control(.ask(question))` — o modelo precisa perguntar algo ao usuário;
- `.lineError(PlannerLineError)` — linha inválida ou referência a elemento inexistente, sem derrubar o stream.

O parser:

- junta `textDelta` arbitrariamente fragmentados, inclusive no meio de aspas ou de `@e1|2`;
- emite uma ação assim que a quebra que fecha a linha chega, sem esperar `.finished`;
- reconhece `\n`, CRLF e CR solitário como quebras de linha, e descarta um BOM inicial (U+FEFF) da saída (F10);
- processa também uma última linha não terminada quando o stream termina ou `.finished` chega;
- varre o buffer de forma **linear**: mantém cursor de varredura e contagem incremental de bytes, sem revarrer o que já foi examinado a cada delta (F5 — uma linha de 20 mil caracteres em deltas de 1 caractere parseia em menos de 100 ms);
- ignora linhas vazias, comentários iniciados por `#` ou `//` e cercas de código iniciadas por ```` ``` ````; **linha de ruído zera o contador de linhas inválidas consecutivas** (F11 — linhas inválidas “seguidas” significa sem nenhuma linha válida ou de ruído entre elas);
- aceita três formas de fora da gramática da ação, porque só podem dizer uma coisa: a tecla pelo símbolo (`press cmd+=`, `KeyByAnotherName`); o arrastar entre dois itens (`drag @e40 @e32`, `DragByReference`), que vira uma ação entre dois pontos e guarda as duas referências na proveniência; e, numa pergunta ou conversa, uma resposta que é só uma frase (`AnswerInProse`);
- nunca usa como endereço uma marca copiada das instruções, como `TERMS` (`CopiedMarker`);
- conta como inválida qualquer outra linha que não seja ação canônica ou controle válido;
- valida cada referência `.element` contra o `AccessibilitySnapshot` vigente passado pelo chamador. Referência a elemento que existe mas está **desabilitado** também vira erro de linha (F13); a validação é contra o snapshot inteiro, incluindo elementos que a poda não mostrou ao modelo;
- usa `Action.init?(line:)` e chama `validate()` antes de emitir a ação;
- aborta o stream com `VersaillesError.invalidInput` quando o número de linhas inválidas consecutivas passa do limite configurado (3 toleradas por padrão; a quarta aborta);
- aborta com o mesmo erro se uma única linha ultrapassar o limite de bytes configurado (64 KiB por padrão, uma proteção de memória que ainda permite texto longo a compor), evitando crescimento sem fim do buffer;
- tem **teto total de saída** por geração (F8): no máximo 256 linhas físicas e 256 KiB no total, configuráveis em `StreamingPlanParserConfiguration` (`maxOutputLines`/`maxOutputBytes`); modelo em loop aborta em vez de produzir sem limite;
- trata `done` e `ask` como controles terminais e, ao terminar por eles, por abort ou no fim do consumo, **encerra ativamente o upstream**: cancela a tarefa que consome o stream do gerador, e não só no cancelamento explícito do consumidor (F4). O parser envolve o stream de entrada em uma tarefa de encaminhamento cancelável justamente para poder encerrá-lo;
- cancela sua tarefa consumidora imediatamente quando o consumidor cancela o stream de saída; como essa tarefa é quem consome o stream do gerador, o cancelamento cooperativo chega ao provider.

### Proveniência (`StepProvenance`, F2)

Cada `ActionStep` emitido sai com `provenance` preenchida a partir do snapshot usado na validação: `referencedElementIDs` (os `ElementID` explicitamente citados pela ação, ordenados e sem duplicatas — `StepProvenance` normaliza no `init`), `textFromScreen` (verdadeiro quando o texto de `type`/`set-value` coincide, após normalizar espaços, com um texto lido do snapshot — título da janela, rótulo, título, valor ou placeholder de algum elemento; sinal de possível injeção pela tela) e `snapshotGeneration` (a geração da observação usada no prompt, passada pelo chamador em `parse(_:snapshot:snapshotGeneration:)`; `0` quando o chamador não informa). Alvos implícitos (`.focused`, `press`, `type` sem alvo) não têm `ElementID` referenciado; quem resolve o foco é o coordenador. `PlannedStep.provenance`/`snapshotGeneration` projetam esses valores para quem consome o stream sem desembrulhar o `.action`.

Erros de linha carregam número da linha física, motivo e um preview estrutural curto, nunca o texto integral. O preview contém apenas o comando quando ele é um comando canônico reconhecido (ou `<unrecognized>`) e o tamanho da linha em bytes. Isso evita vazar texto digitado ou eco do pedido do usuário quando a própria linha estiver malformada ou apontar para um elemento inexistente. O motivo do erro também não copia identificadores inventados pelo modelo; ele apenas informa a referência desconhecida ou quantas referências faltaram.

## 3. Gramática de controle do planejador

As linhas de controle são uma extensão do planejador. Elas **não** entram no enum `Action` e não alteram o contrato de `Action`.

```text
PLAN_LINE    := ACTION_LINE | CONTROL_LINE
CONTROL_LINE := DONE | ASK
DONE         := "done"
ASK          := "ask" WS QUOTED_QUESTION
```

- `done` é a palavra `done`, **sem diferenciar maiúsculas** (F9), sem argumentos. Espaços no começo ou no fim da linha são tolerados pelo parser.
- `ask` é a palavra `ask`, também sem diferenciar maiúsculas, seguida de espaço ou tabulação e de uma única pergunta citada. A pergunta devolvida é **aparada** (espaços das bordas removidos).
- `QUOTED_QUESTION` usa a mesma convenção das strings da linha canônica: aspas duplas, com escapes `\\`, `\"`, `\n`, `\t` e `\r`.
- A pergunta precisa ser não vazia depois de descontados espaços e quebras nas bordas. Não pode haver texto antes ou depois da string citada.
- `done` significa: “não há mais passos neste turno”.
- `ask` significa: “falta informação que só o usuário pode dar”. A pergunta deve estar no idioma/localidade do usuário. No ciclo, ela vira pergunta falada/visível e reabre a escuta, conforme `ciclo.md`.
- `not-for-me` significa: “essas palavras não eram para o app”. Só existe na resposta a uma fala sem o nome, dita logo depois de uma troca (`GoingOn.perhaps`, [`contratos.md`](contratos.md) §6.1), porque só esse pedido a oferece. Em qualquer outro, é uma linha que não diz nada. A primeira linha dessa resposta tem 3 s para chegar inteira (`TextModelWaitLimits.firstLineInDoubt`), sem nova tentativa. Uma resposta que não deu para ler não diz de quem são as palavras: é pedida de novo, uma vez, como a de qualquer pedido, com os mesmos 3 s, sem a imagem da tela e sem nada na pílula. Se a segunda também não der para ler, silêncio.

Exemplos válidos:

```text
click @e12
type "voos para Lisboa" @e7
done
ask "Para qual data devo pesquisar?"
```

Exemplos inválidos:

```text
done "terminou"
ask Para qual data?
ask ""
ask"sem espaço"
```

São aceitos, por tolerância de robustez: `DONE`, `Ask "…"` e `  done  `.

## 4. Formato de saída exigido do modelo

O prompt instrui o modelo a produzir **somente** linhas de plano:

- uma ação ou controle por linha;
- sem prosa, marcadores, numeração, comentários ou cercas de código;
- nunca inventar uma referência de elemento que não esteja no snapshot atual;
- no máximo 12 passos de ação e dentro do orçamento de 90 s do turno;
- terminar com `done` quando o objetivo estiver completo ou com `ask "…"` quando faltar informação;
- não usar `ask` como confirmação de segurança, porque essa aprovação é do SafetyGate no ciclo.

O parser é tolerante porque modelos reais às vezes adicionam cercas ou comentários, mas essa tolerância não faz parte da gramática ensinada ao modelo.

## 5. Iteração observar → agir

Cada chamada ao parser é válida para um snapshot específico. Como o ciclo re-observa depois de cada ação, IDs antigos ficam inválidos fora daquela iteração. O coordenador deve:

1. construir um prompt com o snapshot vigente e o histórico curto, e iniciar o parser com a `snapshotGeneration` dessa observação;
2. para cada passo, **antes do gate**: validar o par `(ElementID, snapshotGeneration)` de `step.provenance` contra a observação vigente (referência velha de geração anterior é erro de execução esperado, não surpresa) e derivar dele a proveniência do `StepGateContext` (`referencedElementIDs` como conjunto, `textFromScreen`), que é o que o portão de segurança usa para o taint;
3. consumir passos em ordem, passando cada um por validação, SafetyGate e executor;
3. re-observar a tela depois de cada ação que altere a interface;
4. iniciar uma nova iteração do planejador com o snapshot novo quando precisar de mais passos;
5. parar em `done`, em `ask`, em erro fatal do stream, na interrupção do usuário ou no limite de 12 passos/90 s.

Esta peça não implementa esse laço; ela entrega apenas prompt e parser em streaming para o coordenador do ciclo.

## 6. Limites e não objetivos

- Não chama SafetyGate, executor, overlay, voz ou observador.
- Não usa tool calling nativo; o planejador da v1 continua em linhas canônicas.
- Não valida se uma ação é segura nem se semanticamente cumpre o pedido do usuário. A proveniência que ele entrega (`textFromScreen`, referências e geração) é evidência para o coordenador e para o gate decidirem; o parser não decide. Em particular, `"type"` com texto igual ao da tela **pode** ser o fluxo legítimo de copiar um código que o usuário pediu para usar — por isso o gate trata `textFromScreen` como contaminação só para aquela avaliação, nunca como bloqueio automático.
- A estimativa de tokens é interna e não verificada contra tokenizer de provedor (ver §2); se o limite virar contrato com algum provedor, precisará de medição real.
- Não mantém memória própria entre turnos; o histórico vem do `ActionJournal`.
- Não resolve IDs depois que o snapshot muda; essa invalidação é responsabilidade do observador/ciclo.
