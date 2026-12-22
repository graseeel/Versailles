# Ciclo em tempo real: desenho da Fase 2

**Data:** 19/12/2026 · **Autor:** orquestrador · **Estado:** desenho aprovado para execução

## Metas

O ciclo junta as peças da Fase 1b num agente que ouve, decide e age enquanto o usuário fala. O usuário pode interromper a qualquer momento.

| Caminho | Do fim da fala à primeira ação | Quando |
|---|---|---|
| Local (FastPath) | ~110 ms, sem rede | comando instantâneo com um único alvo |
| Decisão (Jev, um lote por turno) | ~290 ms | escolha entre alvos, ambiguidade, sim/não |
| Planejador (gerador em streaming) | primeira ação assim que a primeira linha canônica fecha | objetivo aberto, vários passos, texto a compor |
| Parar | ≤ 10 ms até o cancelamento; ≤ 50 ms até o overlay mostrar "interrompido" | voz ("para"), Esc×2, mouse/teclado do usuário |

Os números vêm de `docs/pesquisa/latencia-jev.md` e `docs/arquitetura/fastpath.md`.

## 1. Peças e onde moram

Tudo o que compõe protocolos de plataforma fica no alvo portátil `VersaillesRuntime` (`contratos.md` §2).

| Peça | Caminho | Dono | Função |
|---|---|---|---|
| Planejador | `Runtime/Planner/` | Le Vau | prompt compacto e parser de linhas canônicas em streaming (`planner.md`) |
| Roteador | `Runtime/Routing/` | Colbert | junta FastPath, Decisão e Planejador num `RouteDecision`; especulação sobre transcrição volátil |
| Coordenador da sessão | `Runtime/Loop/` | Bontemps | máquina de estados, árvore de `Task`, interrupção, ciclo observar → agir |
| Pipeline de voz | `Runtime/Voice/` | Lully | sessão de STT, fim de fala (endpointing), interrupção pela fala (barge-in), respostas faladas (TTS) |
| Observador | `Runtime/Observation/` | Le Nôtre | snapshot de AX e quadro, pré-busca, diff depois de cada ação, invalidação de `@eN` |
| Portão de segurança no ciclo | `Runtime/Loop/` (chamada) + `Core/Safety/` (regra) | Vauban | toda ação passa pelo gate; a confirmação vai ao overlay e à voz |
| Composição do app | `VersaillesApp/` | Le Brun | liga as peças concretas do Mac, atalho global, ajustes e onboarding |
| Latência ponta a ponta | `bench/LoopLatency/` | Colbert | mede cada etapa com eventos de tempo no `EventBus` |

## 2. Fluxo de um turno

1. **Acionamento.** Pelo atalho global, pela palavra "Versailles" com o microfone aberto (sessão aberta, `fastpath.md` §1.2) ou por texto.
   - O coordenador passa a `listening`. O overlay faz a gota sair do notch.
   - **Pré-aquecimento em paralelo:**
     - o observador tira um snapshot de AX e liga a captura em fps ativo;
     - o `warmUp()` do provedor de decisão é chamado;
     - a conexão do gerador fica pronta.
   - Nada disso bloqueia a escuta.
2. **Transcrição volátil.** O roteador recebe cada parcial e chama o FastPath sobre ela. A meta é especular, nunca executar:
   - em ~50% do enunciado, "é comigo?", que acertou 17/18 na pesquisa;
   - em ~75%, a rota provável. Se for decisão, o lote de perguntas é pré-montado; se for planejador, o prompt é pré-montado.
   - Ação especulada **nunca** executa antes da transcrição final.
   - **Decisão (19/12/2026, achado B6 do Dangeau):** a fração do enunciado não é medida. Durante a fala não há como saber quanto falta, e estimar por parcial contra final é frágil. Os "50%" e "75%" são heurísticas do roteador sobre cada parcial (rota incerta → pergunta "é comigo?"; rota provável → pré-monta). A voz não emite fração. O parâmetro `utteranceFraction` do roteador fica opcional, para testes e bench, e nenhum produtor o preenche hoje. O reaproveitamento continua exigindo igualdade exata do texto final (RT3b).
   - **Rascunho do planejador (21/12/2026):** quando o reconhecedor marca que a pessoa fez uma pausa (`Transcript.endsSegment`), o planejador já começa a responder. Sem a marca não há rascunho, por mais que as palavras fiquem paradas. São no máximo 2 por fala, somando todos os trechos que rodam com o atalho apertado (`RoutingContext.speech`). No atalho, a parcial é lida como o final será: só ruído ("hum", "ok") fica de fora. Vale também para a rota de decisão, em paralelo com o Jev.
     - **Pílula do atalho:** ela tem microfone próprio, então avisa a sessão ao abrir (`beginPanelSpeech`) e ao desistir (`cancelPanelSpeech`). A abertura lê a tela, sem esperar. As conexões com os modelos já abrem no aperto do atalho (`PressedRouter`), uma vez por aperto; sem chave, nenhuma.
     - **O final manda:** ele sempre lê o áudio inteiro, e o texto da pausa nunca o substitui: um "não" dito baixo passa por silêncio. Nenhum passo do rascunho sai antes dele. Um trecho que roda com o atalho apertado (`runClauseTurn`) faz o próprio plano.
     - **O que espera soltar:** fechar aba, janela ou app, sair e apagar nunca rodam na pausa (`LiveSpeechCoordinator`), para "fecha a aba… não, cancela" não fechar nada.
     - **Quando serve:** mesmas palavras, mesmo histórico, mesmo app, mesma janela, mesmos diálogos e mesma página (`DraftScreen`). A página é a mesma quando o endereço, se houver, não mudou e tudo o que estava escrito nela continua lá, fora das listas. O que conta sozinho ("0:42", "há 2 min", "40%") não é comparado. Na dúvida, descarta. A imagem não é comparada. Pontuação diferente entre as palavras também descarta, menos no fim do pedido e depois da palavra de chamada (`SpokenWords`).
     - **Quando não serve inteiro:** chamada que falhou antes do final é refeita. "Não dá", pergunta ou linha ilegível sobre uma tela que mudou não encerram o turno. Texto ditado sai como no final, ou o passo é cortado (`DictatedText`).
     - **Cada passo** é reendereçado para a tela da frente (`PlannerRoundPolicy.draftCarriedOver`) ou cortado, e aí o app replaneja. Um botão que se repete é conferido pelo texto próprio da linha (`TargetIdentity`); um botão só, ou uma tecla, exige também que os textos das listas continuem lá. Tecla ou texto sem alvo exige o foco planejado, até um passo do próprio rascunho mudar o foco de propósito. Depois passa pelo portão de segurança, como qualquer outro.
     - **Nunca começa** com gerenciador de senhas na frente ou foco em campo seguro.
     - **Registro:** `speculation started`, `reused saved-ms=…`, `discarded reason=…`, `cut answer`, `cut text` e `skipped reason=…`, sem palavras da pessoa.
3. **Fim da fala.** O pipeline de voz detecta o fim (endpointing do SpeechAnalyzer mais silêncio) e entrega o `Transcript` final. O roteador decide:
   - **local:** os passos saem do FastPath;
   - **decisão:** um `DecisionRequest` em lote (o `state` define a semântica de todas as perguntas, regra do Colbert), e a resposta vira passos;
   - **planejador:** o `StreamingPlanParser` emite `PlannedStep` conforme as linhas fecham;
   - **ignorar:** nada acontece; a sessão volta a `idle` ou continua aberta.
4. **Cada passo**, em ordem:
   1. Validação: `Action.validate()`, e cada `@eN` precisa existir no snapshot vigente.
   2. `SafetyGate` decide entre três saídas:
      - **permitir:** segue;
      - **confirmar:** estado `awaitingConfirmation`; a pílula mostra o resumo redigido e a voz pergunta. A resposta vem por clique físico (painel do Le Brun) ou por voz ("sim"/"não"). Expirar equivale a "não";
      - **bloquear:** fala o motivo curto; o turno termina.
   3. `ActionExecutor` executa (estado `acting`). O overlay realça o alvo e mostra o cursor fantasma.
   4. `ActionJournal` registra.
   5. O observador re-observa: novo snapshot, mais o diff do quadro quando o passo mexe na tela. As referências `@eN` antigas ficam inválidas.
5. **Ciclo do planejador.** Para tarefas de vários passos, o planejador segue em iterações observar → agir:
   - com o snapshot novo e o histórico curto, até `done`, até `ask "…"` (que vira pergunta falada e reabre a escuta) ou até o limite;
   - o limite padrão é de 12 passos e 90 s por turno; ao atingi-lo, o agente fala e para.
6. **Resposta.** Uma frase curta falada no fim, ou quando há algo a dizer. Ela respeita o modo silencioso e para na hora se o usuário falar.

## 3. Concorrência e interrupção

- O coordenador é um `actor`. Cada turno é **uma** `Task` raiz com filhas estruturadas: roteamento, geração, execução e fala.
- **Interromper = cancelar a raiz.** A interrupção chega:
  - pelo Esc×2 (detector vivo durante a sessão, já implementado pelo Bontemps);
  - pelo mouse ou teclado do usuário (eventos não sintéticos);
  - pela voz;
  - pela UI;
  - pelo `SafetyGate`.
- O cancelamento cooperativo já existe no executor, no gerador e na fala. A limpeza crítica, como o mouseUp, roda fora do cancelamento, como o Bontemps fez.
- Um enunciado novo endereçado durante um turno ativo cancela o turno anterior (barge-in), **exceto** "sim"/"não" quando há confirmação pendente.
- Depois de uma interrupção:
  - estado `interrupted` por ~1,5 s, depois `idle`;
  - o diário guarda tudo;
  - "desfaz" no turno seguinte usa as estratégias de undo do diário.
- **Nunca há duas ações de entrada ao mesmo tempo.** A execução é serial; só observação e rede rodam em paralelo.
- **Semântica de parada da voz (decisão de 19/12/2026, achado B4 do Dangeau):**
  - `VoicePipeline.stop()` encerra tudo: escuta, STT **e** a fala em curso (cancela o TTS e para o playback).
  - `stopSpeaking()` para só a fala; a escuta continua (é o caminho do barge-in).
  - Cancelar a `Task` de quem chamou `speak()` para o playback. A fala é trabalho estruturado, não `Task` solta.
  - Em qualquer desses caminhos, `speechFinished` sai **exatamente uma vez** por fala iniciada, inclusive quando interrompida.
  - Parar fala é rápido: a meta de Stop ≤10 ms vale para o playback.
- **Final do STT (decisão de 19/12/2026, pedido de contrato nº 2 do Lully):** a sessão de STT garante que `finishInput()` só retorna depois de emitir o transcript final, ou depois de fechar o stream sem final. O `VoicePipeline` não usa espera fixa: aguarda `finishInput()` e drena o stream antes de declarar o fim do enunciado.
- **Geração do turno (decisão de 19/12/2026, rodada 8 do Bontemps):**
  - Todo efeito depois de um `await` (falar, publicar estado, mexer em observação, token ou turno) confere antes se a geração do turno ainda é a ativa. Se não for, o efeito é descartado.
  - Abrir a escuta (`beginListening()`) começa uma geração nova.
- **Coordenador de uso único (decisão de 19/12/2026, L-R7-3):**
  - Depois de `stop()`, o `SessionCoordinator` não volta a funcionar. Cada sessão cria um coordenador novo (`SessionAssembly.makeSession`).
  - Um `start()` depois de `stop()` é recusado e registra `SessionCoordinatorStartError.alreadyStopped` em `startError`. Não lança erro, para não mudar a assinatura usada pela `AppComposition`.
  - Se um dia alguém precisar reiniciar a mesma instância, essa recusa tem de virar erro lançado, com log.

## 4. Estados

`idle → listening → thinking → acting ⇄ awaitingConfirmation → idle`

`interrupted` e `error` podem vir de qualquer estado. O coordenador publica `stateChanged` no `EventBus`, e o overlay e o ícone da barra de menus só refletem esse estado.

## 5. Observabilidade e latência

- Cada etapa publica um evento com tempo monotônico:
  - acionamento;
  - primeira parcial;
  - especulação;
  - fim da fala;
  - rota decidida;
  - primeira linha do planejador;
  - gate;
  - início e fim da ação;
  - snapshot novo.
- O `bench/LoopLatency` reproduz turnos com áudio de arquivo e apps de teste, e mede p50/p95 de "fim da fala → início da primeira ação" por caminho.
- Logs passam pelo `Redactor`. Nenhum texto do usuário vai para disco fora do que o diário já permite.

## 6. Ordem de execução da Fase 2

1. **Em paralelo:**
   - Planejador (Le Vau, em andamento);
   - Roteador (Colbert, depois do FastPath);
   - Pipeline de voz (Lully, depois da 1b);
   - Observador (Le Nôtre, depois da revisão).
2. **Coordenador** (Bontemps). Pode começar contra fakes de todas as peças, porque os contratos já fixam as interfaces.
3. **Composição do app**, com atalho e onboarding (Le Brun e Vauban).
4. **Medição ponta a ponta e ajuste** (Colbert). Cada peça passa por revisor (Saint-Simon ou Dangeau) antes de entrar no ciclo.

## 7. Fora do escopo da Fase 2

- MCP, modos Padrão/Rápido e avaliação estilo OSWorld: Fase 3.
- Parakeet local: entra como outro `SpeechToTextProvider` quando houver tempo, sem mudar o ciclo.
- Tool calling nativo dos geradores: só se o planejador por linhas canônicas mostrar limite real.
