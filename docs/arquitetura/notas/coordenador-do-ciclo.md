# Coordenador do ciclo em tempo real

`Sources/VersaillesRuntime/Loop/`. O desenho geral do ciclo está em [`ciclo.md`](../ciclo.md); aqui ficam as decisões de concorrência e de segurança do `SessionCoordinator`.

## Peças e portas

- `SessionCoordinator` (actor): estados `idle`, `listening`, `thinking`, `acting`, `awaitingConfirmation`, `interrupted` e `error`, publicados no `EventBus` e no `Overlay`.
- `LoopPorts.swift`: `TurnRouter`, `StepGate`, `StepExecutor`, `Observer`/`DetailedObserver` e `VoiceIO`.
- `LoopTimingBus`: tempos por etapa (`trigger`, `firstPartial`, `routeDecided`, `firstPlannerLine`, `gateEvaluated`, `actionStarted`, `turnFinished` etc.) com `ContinuousClock`; o `detail` leva só rótulos estruturais, nunca texto do usuário.
- Limites padrão por turno: 12 passos e 90 s.

Cada passo segue o mesmo caminho: valida a ação e as referências `@eN` → `StepGate` → confirmação ou bloqueio, se for o caso → execução serial → diário (`ActionJournal`) → nova observação.

## Concorrência

- **Um turno por vez.** Antes de abrir outro (inclusive por fala sobre a resposta), o anterior é cancelado e aguardado. Duas ações de entrada nunca rodam em paralelo.
- **Estado monotônico.** `state` e `stateSequence` mudam antes de qualquer `await`; um `overlay.show` atrasado não sobrescreve estado mais novo.
- **Geração de turno.** Todo efeito posterior a um ponto de suspensão revalida cancelamento, geração ativa e expiração. Abrir uma nova janela de escuta incrementa a geração, para que um turno expirado não derrube a escuta seguinte.
- **Interrupção dupla publica um único `.interrupted`.** A marca (`lastInterruptedGeneration`) é gravada no mesmo trecho síncrono que troca a geração.
- **Prazo que não depende da cooperação dos filhos.** O corpo do turno corre contra o limite em tarefas não estruturadas; o perdedor é abandonado, não aguardado (`Task.value` ignora cancelamento, e um `TaskGroup` esperaria o filho travado). O estado final e o aviso são publicados primeiro; encerrar a observação e falar o aviso rodam destacados, com teto de 100 ms e um token que impede a fala atrasada de sair no turno seguinte.
- **Uso único.** Depois de `stop()`, `start()` recusa e registra `startError`.

## Planejador e replanejamento

- Depois de uma ação que invalida os elementos, o coordenador pede `continuePlanner` com o snapshot novo e o histórico.
- As chamadas de continuação têm teto, e duas respostas seguidas sem nenhuma ação executável encerram o turno (`nothing-done`). Sem isso, respostas vazias geraram 277.826 chamadas em cerca de 700 ms num teste.

## Confirmação e interrupção

- O canal de voz é instalado antes de publicar o pedido de confirmação; overlay, voz e tempo limite disputam, e o primeiro cancela os demais.
- Palavras de parada têm precedência. Energia de voz durante a confirmação só cala a assistente; quem decide é a transcrição.
- Só frases curtas de sim/não respondem. Um "sim" que a política não aceita (risco alto, confirmação física) não aprova nem abre turno novo. Uma frase composta recusa a ação pendente e vira turno novo, com a recusa registrada no diário antes.
- Eventos de entrada sintéticos (marca própria, fonte que não é HID ou PID do próprio processo) não contam como ação da pessoa.
- O tap de entrada é único e só para quando sai o último assinante de qualquer um dos fluxos.

## Segurança por passo

- **Frescor falha fechado.** Passo com `@eN` sem proveniência, ou com geração desconhecida (`0`) no passo ou na observação, é rejeitado: igualdade sem geração não prova que o identificador não foi reciclado.
- **Contexto de uma observação só.** Snapshot, imagem, geometria, metadados e geração vêm da mesma captura, lida antes de qualquer suspensão.
- **Ações por ponto** fazem hit-test antes do gate. Num arrasto, vale a ponta mais restritiva (campo seguro, depois UI própria).
- Digitação e teclas sem alvo resolvem o elemento focado antes do gate.
- Uma especulação de rota só é reaproveitada se o texto final normalizado for idêntico ao parcial. "apaga" não vale para "apaga tudo".
