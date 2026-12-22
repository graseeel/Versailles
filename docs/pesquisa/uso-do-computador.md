# Uso do computador: como dois projetos fazem e o que recomendamos para o Versailles

## Resumo

1. Estudamos dois projetos abertos que controlam o Mac: agent-desktop (Vercel) e cua (trycua). Só lemos o código.
2. O jeito mais rápido e seguro de "clicar" quase nunca usa o mouse: o app pede ao macOS "aperte este botão".
3. Assim, o cursor da pessoa não sai do lugar e o botão certo é apertado mesmo que a janela tenha mudado de posição.
4. Para escrever, dá para inserir o texto inteiro de uma vez, com acentos, em vez de tecla por tecla.
5. Arrastar, passar o mouse por cima e clicar em desenhos (Figma, jogos) ainda exigem o mouse de verdade.
6. Nesses casos, o Versailles deve avisar, agir rápido, devolver o cursor ao lugar e parar se a pessoa mexer no mouse.
7. Há truques não oficiais da Apple que fazem mais coisas em segundo plano. Eles quebram quando o macOS muda; a recomendação é não usar.

## 1. O que cada projeto faz

### 1.1 Como enxergam a tela

| | agent-desktop | cua |
|---|---|---|
| Fonte principal | Árvore de acessibilidade (AX), em JSON com referências | Árvore AX **e** captura juntas, por padrão (`CUA-docs:rust/Skills/cua-driver/MACOS.md:176-220`) |
| Captura | Comando separado, com `/usr/sbin/screencapture` e arquivo temporário (`AD:system/screenshot.rs:16-64`) | ScreenCaptureKit em memória, com plano de captura reaproveitado por 2 s (`CUA:capture.rs:4-24`) |
| Limite da árvore | Esqueleto primeiro, depois só um ramo (`--root`) | 250 nós por padrão, 2.000 na árvore completa, e só as diferenças com `since` (`MACOS.md:176-220`) |
| Leitura AX | Em lote | Em lote: 17 atributos por ida e volta (`CUA:ax/batch.rs:6-12,41-75`) |

**Chromium e Electron** só montam a árvore completa quando alguém pede, e os dois projetos pedem:

- O CUA espera 0,5 s de acomodação e até 4 s para a árvore aparecer (`CUA:ax/enablement.rs:4-42`).
- O AD registra uma armadilha: a árvore pode estar legível sem que as *ações* funcionem, porque o Chromium espera cerca de 2 s depois do pedido (`docs/solutions/runtime-errors/chromium-readable-tree-with-inactive-ax-actions.md:14-35`).

**Canvas** (Figma, WebGL, Monaco, terminais xterm) tem árvore inútil. Só resta a imagem (`MACOS.md:221-236`).

### 1.2 Como agem em segundo plano

| Técnica | Pública? | Onde funciona, segundo eles | Referência |
|---|---|---|---|
| Ação AX (`AXPress`, `AXOpen`, `AXShowMenu`) | Sim | Nativos e a maior parte dos controles web expostos | `AD:actions/window_click.rs:205-270`; `CUA:tools/click.rs:693` |
| Escrever `AXSelectedText` ou `AXValue` | Sim | Campos Cocoa e WebKit; não serve para Chromium/Electron nem terminais | `CUA:tools/type_text.rs:4-24`; `AD:actions/type_text.rs:108-131` |
| Teclas com `CGEvent.postToPid` | Sim | Apps em geral, se o foco interno estiver no campo certo | `blog/inside-macos-window-internals.md:71-73`; `AD:actions/background_keyboard.rs:1-60` |
| Mouse com `CGEvent.postToPid` | Sim, mas os dois projetos completam o evento com dados privados | O conteúdo do Chromium descarta o evento simples | `blog/inside-macos-window-internals.md:41`; `AD:input/mouse/window_click_pid.rs:81-139` |
| Mouse com `SLEventPostToPid` (SkyLight) | **Não** | Também Chromium e Catalyst | `CUA:input/mouse.rs:4-62`; `CUA:input/skylight.rs:8-20` |
| Foco sem trazer a janela (`SLPSPostEventRecordTo`) | **Não** | Prepara a janela para receber o evento | `CUA:input/skylight.rs:1134-1207` |

Detalhes úteis:

- **O AD nunca troca de modo em silêncio.** Se o caminho de fundo falha, ele devolve erro e não usa o mouse (`AD-docs:guides/headed-mode.mdx:9-13,78-86`).
- **O clique de fundo do AD tem duas etapas:** primeiro `AXPress` no elemento sob o ponto, depois o evento ao processo. Ele recusa um ponto coberto por outra janela, uma janela que se moveu ou que está fora da tela (`AD:actions/window_click.rs:1-8,102-151`). Se faltar o símbolo privado, não envia nada.
- **A receita do CUA para o Chromium** inclui um clique falso fora da tela em (-1,-1), uma espera de 100 ms e campos internos do evento (`CUA:input/mouse.rs:647-795`).

Cobertura declarada pelo CUA no macOS, em segundo plano (`CUA-docs:docs/action-support.md:35-37,67-69`):

| Tipo de app | Entregue | Recusado ou sem prova |
|---|---|---|
| AppKit | Clique esquerdo, direito e duplo, valor, texto, rolagem e arraste de slider | Arrastar e soltar itens |
| SwiftUI | Clique esquerdo, valor e botão de menu | O restante não foi provado |
| WKWebView e Tauri | Cliques, texto, teclas e rolagem | Arrastar (no Tauri; no WKWebView os documentos divergem) |
| Electron | Cliques, texto e teclas; arrastar só com o inspetor ligado | Rolagem |

**Ressalva:** a descrição da ferramenta de digitação do CUA diz que o conteúdo web do Electron *recusa* entrega em segundo plano (`CUA:tools/type_text.rs`, descrição da ferramenta), enquanto a tabela diz que entrega. Uma leitura possível é que depende de foco confirmado. Trate o Electron como "testar app por app".

### 1.3 Quando precisam tomar a tela

| Situação | Motivo |
|---|---|
| Passar o mouse por cima | O AppKit usa a posição do ponteiro real (`CUA:input/hover.rs:4-18`) |
| Arrastar e soltar | O AD só faz no modo físico; o CUA falhou em 5 de 5 no benchmark |
| Menus e pop-ups | Abrir o menu pode trazer a janela para a frente por alguns quadros e tomar o teclado (`CUA:tools/menu_raise.rs:4-22`) |
| Canvas, jogos, Blender | Só aceitam o evento global (`blog/inside-macos-window-internals.md:129`) |

Sequência do CUA (`CUA:input/mouse.rs:148-309`):

1. guarda a posição do cursor;
2. move o cursor, com teto de 40 ms para confirmar a chegada;
3. envia um movimento e espera 12 ms;
4. aperta, espera 28 ms e solta;
5. espera 40 ms e devolve o cursor.

O CUA só usa o evento global depois de confirmar o app da frente **e** a janela exata (`CUA:input/skylight.rs:1668-1676`). O AD confere o alvo antes de apertar e tem uma trava que sempre solta o botão (`AD:actions/physical_click.rs:14-62`; `AD:input/mouse/mod.rs:130-185`).

**Devolver o foco.** Os dois devolvem, e os dois param se foi a pessoa que mudou de janela. O CUA não desfaz nada se houve clique ou tecla modificadora no último segundo (`CUA:focus_arbiter.rs:4-25,152-176`). O AD tenta no máximo 3 vezes (`AD-core:system/front_guard_machine.rs:1-23,86-90`).

### 1.4 Como digitam

| | agent-desktop | cua |
|---|---|---|
| Primeira opção | Inserir via `AXSelectedText` | Inserir via `AXSelectedText` |
| Alternativa | Texto Unicode em blocos de até 32 unidades UTF-16, só para o processo (`AD:input/keyboard/keyboard_event.rs:8-11,41-70`) | Blocos de até 16 unidades, 8 ms entre teclas, Return e Tab como teclas reais (`CUA:input/keyboard.rs:25-26,164-206`) |
| Conferência | Verifica o foco antes de **cada** bloco | Recusa se não confirmar o foco; relê o valor quando pode |
| Terminais | Sem caso especial visto | Pula o AX: o terminal aceita a escrita, mas o shell não vê o texto (`CUA:tools/type_text.rs:16-24`) |

- **Acentos.** O Unicode vai dentro do evento, sem depender do layout do teclado. Exceção: o Chrome em segundo plano ignora o Unicode na tecla 0, e o CUA passa a usar códigos reais de tecla, deixando o Unicode só para caracteres sem tecla (`CUA:input/keyboard.rs:262-314`). **Inferência:** acentos são o ponto frágil do Chrome em segundo plano. Testar "ação", "você" e "às".
- **Colar.** Nenhum dos dois usa a área de transferência para digitar. O CUA só sugere `Cmd+V` quando o app não aceita outra coisa e recusa colar se o foco estiver na barra do navegador (`CUA:tools/hotkey.rs:68-72,353-374`). O benchmark deles conta mudança na área de transferência como incômodo.
- **Senhas.** Os dois aceitam escrever em campo seguro. O AD não lê o valor (`AD:tree/properties/echo_readback.rs:29-34`). O CUA grava `AXValue` sem mandar teclas e não trata a releitura mascarada como prova de falha (`CUA:tools/set_value.rs:61,1431-1433`). **O Versailles bloqueia campos seguros, e deve continuar assim** (`Sources/VersaillesCore/Safety/AbsoluteBlockDetector.swift:95-117`).

### 1.5 Como mostram o que estão fazendo

| | agent-desktop | cua |
|---|---|---|
| Visual | Cursor próprio, onda no clique, contorno do elemento e etiqueta | Cursor próprio com temas, rastro e onda |
| Duração do trajeto | 90 a 320 ms, conforme a distância (`AD-core:cursor_overlay/motion_profile.rs:5-6`; `hand_path.rs:61-76`) | Mínimo de 450 ms no padrão (`crates/cua-cursor-motion/README.md:64-72`) |
| A ação espera? | Sim, com teto de 900 ms (`AD-core:cursor_overlay/timing.rs:1-7`) | **Não:** "Cursor motion never stalls an interaction" (`CUA-core:step_pacing.rs:27-29,82-86`) |
| Janela | Transparente a cliques, acima dos menus (`AD:system/cursor_overlay/cursor_overlay_chrome_bridge.m:92-95`) | Transparente a cliques, nível normal, logo acima da janela-alvo (`CUA:cursor/overlay.rs:990-1011`) |

O README da biblioteca de movimento do CUA ainda diz que o clique acontece na chegada; o código atual não espera. Seguimos o código.

### 1.6 Quando a pessoa mexe no mouse ou no teclado

- **AD:** não encontramos detecção de mouse ou teclado da pessoa durante a ação. Há só uma trava entre agentes e a guarda de foco.
- **CUA:** antes de uma ação que pode piscar uma janela, espera 3 s sem teclas nem botões e 0,5 s sem movimento, por no máximo 8 s. Depois devolve `user_busy` (`CUA-core:user_activity.rs:41-62`). Não vimos interrupção no meio de uma ação de fundo.
- **Versailles:** já é mais cuidadoso, porque mouse, clique e tecla interrompem a ação em curso.

### 1.7 Velocidade

| O quê | Valor | Origem |
|---|---|---|
| Apertar via AX | cerca de 80 ms | Citado: `CUA:step_latency_bench.rs:22-23` |
| Ler o Xcode, elementos interativos | 262 ms (p50) | Citado: `docs/solutions/runtime-errors/2026-09-20-xcode-project-disclosure.md` (AD) |
| Ler o Xcode, só o esqueleto | 175 ms (p50) | Mesma fonte |
| Ler o SF Symbols, interativo e esqueleto | 3.064 ms e 306 ms (p50) | Citado: `.../2026-09-20-shared-clipping-state.md` (AD) |
| 185 caracteres por teclas | cerca de 3.650 ms no padrão, 980 ms no modo rápido | Citado: `CUA-docs:rust/Skills/cua-driver/EMBEDDING.md:306-308` |
| Clique de fundo em app nativo (CUA) | cerca de 40 ms, mais 50 ms de preparo | **Estimado** pelas esperas |
| Clique de fundo no Chromium (CUA) | cerca de 120 ms, mais 50 ms de preparo | **Estimado** |
| Clique físico (CUA) | 80 a 120 ms, sem contar a troca de app | **Estimado** |

As medidas do AD têm só três rodadas, e o próprio projeto avisa que não são conclusão estatística.

**Cua Driver Bench, macOS em segundo plano** (40 tentativas por ferramenta). "Passe completo" é tarefa feita sem incomodar a pessoa (`blog/cua-driver-bench.md`, seção 2):

| Ferramenta | Passes completos | Quem rodou |
|---|---|---|
| cua-driver | 23 (58%) | Scale AI |
| Codex Computer Use | 13 (33%) | Cua |
| agent-desktop | 8 (20%) | Scale AI |
| browser-use | 1 (3%) | Scale AI |

A Cua criou as tarefas e concorre no teste, e os intervalos são largos. Ainda assim, há uma lição: mesmo com APIs privadas, o melhor resultado falhou em 4 de cada 10 tentativas.

### 1.8 Permissões do macOS

| Permissão | AD | CUA | Versailles |
|---|---|---|---|
| Acessibilidade | Obrigatória | Obrigatória | Obrigatória (AX e envio de eventos) |
| Gravação de Tela | Só para captura | Pedida por padrão | Para captura |
| Monitoramento de Entrada | Não listada | Não listada | Para perceber a pessoa |
| Automação | Opcional | Para scripts | Não é necessária para este desenho |

Fontes: `AD-docs:platforms/macos.mdx:9-13,37`, `MACOS.md:120-134,284-316` e `docs/pesquisa/maos-input.md`. O desenho recomendado **não pede permissão nova**.

## 2. Diferença de contexto

**Inferência.** AD e CUA foram feitos para um agente que trabalha *atrás* da janela da pessoa. No Versailles, a pessoa fala sobre o app que está *na frente*, quase sempre. O foco já está certo, e a parte mais difícil e frágil dos dois projetos deixa de ser necessária. Para nós, "segundo plano" significa sobretudo **não mexer no cursor**.

## 3. Desenho recomendado

### 3.1 Ordem de preferência

| Nível | Meio | Mexe no cursor? | Uso |
|---|---|---|---|
| 1 | **Ação AX** | Não | Clique (`AXPress`), menu de contexto (`AXShowMenu`), abrir (`AXOpen`) |
| 2 | **Texto via AX** (`AXSelectedText`; `AXValue` para trocar tudo) | Não | Campos nativos e WebKit, com releitura |
| 3 | **Teclas para o processo** (`CGEvent.postToPid`, pública) | Não | Chromium, Electron, terminais e atalhos, com foco confirmado |
| 4 | **Tomar a tela** (evento global) | Sim | Hover, arrastar, canvas e o que os níveis 1 a 3 não cobrem |
| — | APIs privadas (SkyLight) | Não | **Não adotar agora** (seção 3.5) |

Regras:

- **Nunca descer para o nível 4 em silêncio.** O resultado do passo diz qual nível foi usado e por quê.
- **Não repetir uma ação que talvez tenha acontecido.** Se o `AXPress` expirou, o botão pode ter sido apertado. Primeiro reler a tela; só trocar de nível se for certo que nada ocorreu.
- **`AXShowMenu` pede cuidado.** O AD relata que a chamada pode ficar presa enquanto o menu está aberto e manda não repetir (`AD-docs:platforms/macos.mdx:117`).
- **Clique por `postToPid` fica como experimento.** Os dois projetos completam esse evento com dados privados, então não há prova de que a versão só pública baste.

### 3.2 Como tomar a tela

1. O app-alvo está na frente? Se não, ativar e confirmar, com prazo.
2. Conferir que o elemento no ponto ainda é o esperado e que nada o cobre (`element(at:in:)` já existe).
3. Guardar a posição do cursor e o app da frente.
4. Mostrar o cursor do Versailles chegando ao ponto.
5. Mover, apertar, esperar de 10 a 28 ms e soltar. Garantir que o botão sempre seja solto.
6. Devolver o cursor e o foco, **a menos que** a pessoa tenha mexido ou que a ação devesse mudar de app.

No arraste: pontos intermediários com `leftMouseDragged`, não um salto.

### 3.3 Interrupção

A decisão de produto (issue #59) vale e combina com este desenho: ouvindo ou pensando, o mouse não interrompe; **agindo**, mouse ou teclado reais param tudo. Não propomos mudar isso.

Pergunta para depois: quando a ação for toda por AX e não usar o mouse, um simples *movimento* do mouse ainda deve cancelá-la? Para o nível 4, a resposta deve continuar sendo sim.

### 3.4 O cursor animado

Ele cabe na janela que já existe, atrás de `Overlay.showPointerIntent(at:)`: transparente a cliques, acima de tudo e já fora das nossas capturas (`OverlayPanel.swift:11-23`; `ScreenCaptureKitSource.swift:225-242`).

| Ponto | Hoje | Proposta |
|---|---|---|
| Duração | 1,13 s | 90 a 200 ms, conforme a distância |
| Origem | Sempre a pílula | Última posição do cursor do Versailles; a pílula só na primeira vez |
| Ação por AX | Só contorno | O cursor viaja **junto** com a ação, sem atrasá-la |
| Ação com mouse real | Não espera | Espera a chegada, com teto de 150 ms |
| Reduzir Movimento | Aparece direto no ponto | Manter |

**Armadilha encontrada.** A segurança trata qualquer ponto coberto por uma janela nossa como "interface do próprio Versailles", mesmo se ela for transparente a cliques (`OwnProcessAccessibility.swift:28-38`). Consequências:

- **não** usar uma janela do tamanho da tela para o cursor, como faz o CUA: todo clique por ponto cairia em "interface própria";
- antes de testar o ponto seguinte, esconder o cursor ou usar `element(at:in:)`, que pergunta só ao app-alvo.

Qualquer exceção nessa regra precisa de revisão de segurança.

### 3.5 APIs privadas: o custo

O que dariam: clique em segundo plano dentro do Chromium e foco sem trazer a janela. O que custam:

- **Quebram entre versões.** O CUA registra mudança na mensagem de autenticação entre o macOS 14 e o 15 (`CUA:input/skylight.rs:752-789`) e na posição da janela no macOS 27 (`CUA:input/mouse.rs:691-702`).
- **Dependem de detalhes internos,** como a posição de um campo numa estrutura privada (`CUA:input/skylight.rs:713-728`).
- **Podem atrapalhar a pessoa.** Um dos registros de foco fazia a digitação dela se perder, e o CUA deixou de enviá-lo (`CUA:input/mouse.rs:623-645`).
- **Exigem manutenção permanente:** testar a cada atualização do macOS, detectar símbolo ausente e ter plano B.
- **Não passam na Mac App Store,** que só aceita APIs públicas. Pesa pouco se a distribuição for fora da loja.

**Recomendação:** não adotar. Reavaliar só se os testes mostrarem um caso frequente que os níveis 1 a 4 não resolvem, e então atrás de uma chave desligada por padrão.

## 4. Regras que passaram ao contrato

- **Agir só sobre o elemento aprovado** pelo portão de segurança: um identificador como `e12` é só a ordem de leitura e pode nomear outro controle na leitura seguinte.
- **Um `AXPress` que talvez tenha acontecido não vira clique físico.**

O detalhe está em [`contratos.md`](../arquitetura/contratos.md) §6.

## 5. Licenças

**Nenhum código foi copiado**, e este documento recomenda técnicas, não trechos. Se um dia quisermos usar código (não é aconselhamento jurídico):

| Projeto | O que a licença pede |
|---|---|
| agent-desktop, Apache 2.0 | Incluir a licença, manter os avisos de autoria, marcar os arquivos alterados e repassar o conteúdo do `NOTICE`, **se houver**. Neste commit não há `NOTICE` na raiz; mesmo assim, registraríamos a origem no nosso |
| cua, MIT | Manter o aviso de copyright e o texto da licença |

Ideias muito específicas, que pedem crédito e cuidado extra:

- **CUA:** o clique falso em (-1,-1) para o Chromium e a lista de campos internos do evento.
- **yabai, via CUA:** focar sem trazer a janela. O CUA credita o [yabai](https://github.com/koekeishiya/yabai) (MIT) em `rust/THIRD_PARTY_NOTICES.md:20`; usar esse trecho exigiria creditar os dois.
- **AD:** a fórmula exata da duração do cursor. A nossa faixa de 90 a 200 ms é uma meta própria, a ser ajustada por teste.

**Evitar:** a extensão opcional de percepção visual do CUA traz componentes **AGPL-3.0** (`README.md:306-318`), que pode obrigar a abrir o código de quem a incorpora.
