# Rigaud · Gravador de atalho

## O que muda para quem usa

Na etapa **Atalho**, o campo de texto e o botão **Aplicar** saíram. No lugar entra um botão: **Clique e pressione o novo atalho**. Ao clicar, ele passa a mostrar **Pressione as teclas…** e os modificadores aparecem conforme são apertados. A tecla final completa o atalho, que é aplicado na hora.

- **Esc** cancela. **Delete/Backspace** sem modificador cancela. Nos dois casos o atalho anterior continua valendo.
- Exige Command, Option ou Control. **F1 a F20** servem sozinhas.
- Recusados, com aviso curto na própria etapa (a gravação continua aberta): ⌘Espaço, ⌃Espaço, ⌘Tab, ⌘Q, ⌘W, ⌘H, ⌘M, ⌘⇧3, ⌘⇧4, ⌘⇧5 e ⌃⌘Q. Só a combinação exata é reservada; ⌘⇧Espaço, por exemplo, passa.
- Se outro app já usa a combinação: "Esse atalho já está em uso por outro app". O atalho anterior segue ativo.
- Correntes longas (quatro modificadores, ou três com Espaço, Return, Delete, setas) agora gravam normalmente, depois da correção do validador descrita em Achados.

## Escopo

Só lógica. Por regra do Gabriel, o visual é da Astra/Neon e o Le Brun o aplica depois. Não toquei em `ShellView.swift`.

### Visual que ficou (mínimo)
`ShortcutEditor.swift` parte do arquivo original (uma versão estilizada minha foi descartada). Mudanças:
- `TextField` + `Aplicar` viraram um `Button` do sistema, sem estilo próprio, mais um `Text` laranja para o aviso e o texto de ajuda novo.
- As teclas grandes seguem com o desenho original. Só trocaram a fonte dos dados: durante a gravação usam `recorder.liveKeys` e ficam apertadas. Efeito colateral para o Le Brun: a animação de queda roda uma vez por linha (`landed`), então teclas novas aparecem sem cair. Para cair uma a uma, cada tecla precisa do próprio `@State`.

### Estado ao vivo para o visual
`ShortcutRecorder` (`@Observable`, `@MainActor`) expõe `phase` (`idle`, `recording`, `captured`, `applying`), `isRecording`, `heldModifiers`, `pressedKey`, `liveKeys` (símbolos ⌃⌥⇧⌘ e a tecla final, "Espaço" para a barra) e `warning`. `ShortcutStrings` reúne os textos do botão e do VoiceOver.

## Como funciona

- **Captura.** `NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .flagsChanged])`. Só vê eventos enviados ao próprio app, então não pede Acessibilidade nem Monitoramento de Entrada (AB-02). O monitor engole os eventos (a ⌘W do botão Fechar e o Return do botão padrão não disparam durante a gravação) e ignora repetição de tecla (`isARepeat`), porque o Espaço que abriu o gravador pode repetir.
- **Teclas.** `keyCode` é o código virtual `kVK_*`, independente de layout. A tabela vem de `CGInputMapping` filtrada pelo mesmo parser que registra o atalho (`GlobalShortcut.Combination`), então uma tecla gravável nunca é recusada depois. F20 (0x5A) foi acrescentada porque `CGInputMapping` para na F19. Fn, Caps Lock e o flag de teclado numérico são ignorados: setas e F-keys os ligam sozinhas.
- **Suspensão.** `GlobalShortcut.suspend()` solta o hot key mantendo `value`, para a UI não piscar. `resume()` registra de novo e, se outro app tomou a tecla, deixa `value` nulo e lança `unavailable`. Registrar durante a suspensão só guarda o valor (vale na retomada). Retoma em todas as saídas: aceitar, Esc, Delete, clique no botão, fechar a janela (`willClose`), perder o foco (`didResignKey`), sumir da tela (`onDisappear`) e `deinit`.
- **Aplicação.** Passa um instante (340 ms) para as teclas aparecerem apertadas. Depois o hot key anterior volta e só então roda `ShellModel.applyShortcut()`, o mesmo caminho do antigo Aplicar (registra o novo antes de soltar o antigo, valida no Runtime, persiste). Assim um conflito nunca deixa o usuário sem atalho. Em falha, `shortcutDraft` volta ao valor salvo.
- **F-key sozinha.** `GlobalShortcut.Combination` agora aceita F1 a F20 sem modificador. As demais teclas continuam exigindo Command, Option ou Control.

## Acessibilidade

VoiceOver lê o rótulo "Atalho atual: Option Espaço", o papel "botão" e a dica "Clique para gravar um novo". Isso reproduz "Atalho atual: Option Espaço. Botão, clique para gravar um novo". Durante a gravação o rótulo é "Gravando atalho", que também é anunciado (`NSAccessibility.post` com `.announcementRequested`). Avisos de recusa também são anunciados. O botão usa `.focusable(interactions: .activate)` para o Tab chegar a ele. Dentro da gravação o Tab é capturado (recusado como tecla sem modificador); Esc ou clique saem.

## Linhas fora do meu domínio

- `ShellModel.swift`: duas funções, `suspendShortcut()` e `resumeShortcut()` (3 linhas com o comentário), logo acima de `applyShortcut()`. Refeito sobre a versão do Mignard (md5 `ec974ef3…`).
- `ShellView.swift`: nenhuma. `ShortcutEditor` manteve a assinatura.

## Correção no validador do Runtime

`OnboardingStateValidator.isValidGlobalShortcut` (em `Sources/VersaillesRuntime/Onboarding/OnboardingFlow.swift`; não existe arquivo `OnboardingStateValidator.swift`) passava o texto por `SecretHeuristics.containsSuspectedSecret`. A heurística lê strings de 16 caracteres ou mais como segredo, e recusava 71 combinações válidas (quatro modificadores, ou três com Espaço, Return, Delete, setas), mesmo com os apelidos curtos.

O orquestrador autorizou trocar a heurística por validação estrutural. A gramática já era uma lista fechada, então a heurística era redundante e só dava falso positivo. Mudanças:
- Removida a chamada à heurística. Continuam valendo: comprimento máximo de 64, sem espaços nas pontas, partes não vazias sem espaço, modificadores da lista fechada e uma tecla conhecida (nome da lista ou uma letra/dígito ASCII).
- Repetição agora é detectada por nome canônico: `Command+Cmd+V`, `Option+Alt+V` e `Ctrl+Control+V` passam a ser recusados. Antes só a repetição literal era.
- `allowedModifiers`, que ficou sem uso, deu lugar a `canonicalModifier`.
- O gravador deixou de recusar essas combinações. `Refusal.tooLong` foi removido.

Testes novos em `Tests/VersaillesRuntimeTests/Onboarding/GlobalShortcutGrammarTests.swift`:
- as 15 correntes de modificadores × 10 teclas, com nomes longos e com apelidos curtos (300 valores), todas aceitas;
- os casos de 71 combinações anteriormente recusadas, incluindo quatro modificadores;
- os atalhos comuns continuam válidos;
- texto livre e segredos continuam recusados: chaves `sk-proj-`, `sk-ant-`, `ghp_`, `AKIA…`, hex longo, base64, segredo colado a um atalho, quebra de linha, repetição por apelido, tecla fora da lista, ordem trocada, 65 caracteres.

No lado do app, `ShortcutRecorderTests` percorre os 16 conjuntos de modificadores × todas as teclas e exige que tudo que o gravador aceita registre no `GlobalShortcut`.

Observação: a gramática aceita `Function`/`Fn`, mas `GlobalShortcut.Combination` não registra; o gravador nunca produz esses modificadores.

## Validação

Cópia em `~/work/versailles-rigaud`, Xcode 27.2 com Swift 6.4, scratch `~/.versailles-build/rigaud`, `--jobs 2`, `-warnings-as-errors`, sobre a pasta sincronizada com as versões novas do Mignard. `scripts/check-portable.sh` passa.

```sh
build="$HOME/.versailles-build/rigaud"
swift build --build-tests --scratch-path "$build" --jobs 2 -Xswiftc -warnings-as-errors
swift test --scratch-path "$build" --jobs 2 --filter 'AppShell|Dobra' -Xswiftc -warnings-as-errors
~/.local/bin/versailles-testhost run -- "$build/run-tests.sh" --filter 'AppShell|Dobra'
```

`run-tests.sh` é um script meu em `~/.versailles-build/rigaud` (a allowlist do TestHost aceita esse diretório). Ele exporta `DYLD_FRAMEWORK_PATH` para o XCTest e chama o `swiftpm-testing-helper` copiado para o mesmo lugar. Sem isso o bundle não carrega pelo TestHost.

| Ambiente | Passaram | Pulados | Falhas |
|---|---|---|---|
| `swift test` direto, `AppShell\|Dobra` | 117 | suíte Aqua pulada | 0 |
| Aqua pelo TestHost, `AppShell\|Dobra` | 117 | 0 | 0 |
| `swift test` direto, Runtime | 454 | 0 | 0 |

`ShortcutRecorderTests.swift` cobre:
- regras: modificador + tecla, F-key sozinha, Esc e Delete cancelando, sem modificador recusado, reservados recusados, tecla sem suporte, correntes longas, e um teste que percorre os 16 conjuntos de modificadores × todas as teclas para garantir que tudo que é aceito registra;
- gravador com eventos `NSEvent` reais: ordem suspender → retomar → aplicar, aviso e gravação aberta após recusa, repetição ignorada, teclas ao vivo (⌥, ⌥⌘, ⌘, vazio, ⌃⌥Espaço), conflito, falha de salvamento, atalho anterior perdido, cancelamento durante a pausa, fechar a janela, perder o foco, `deinit`;
- hot key real no Aqua: segundo `GlobalShortcut` consegue registrar a combinação enquanto o primeiro está suspenso e deixa de conseguir após cancelar e após aceitar; conflito real mostra "em uso"; retomada falha com limpeza; `NSApp.sendEvent` passa pelo monitor local de verdade.

Mutação: com `suspend()` desligado, 4 asserções falham. Restaurado depois.

Nas combinações do Aqua usei `Ctrl+Opt+Cmd+J/K`, porque `AppShellPanelTests` registra `Ctrl+Opt+V/B/N` e as suítes rodam em paralelo.

## Documentação consultada

- [`NSEvent.addLocalMonitorForEvents(matching:handler:)`](https://developer.apple.com/documentation/appkit/nsevent/addlocalmonitorforevents(matching:handler:)): o monitor recebe cópias dos eventos enviados ao app antes do despacho e não vê eventos consumidos por laços de rastreamento (menus, arraste). Decidiu o uso do monitor local, sem Acessibilidade, e a necessidade de `removeMonitor`.
- [`NSEvent.keyCode`](https://developer.apple.com/documentation/appkit/nsevent/keycode): código virtual independente do hardware, igual ao `kEventParamKeyCode` do Carbon, o mesmo espaço do `RegisterEventHotKey`. Decidiu a tabela por `kVK_*`. Levanta exceção em evento que não é de tecla, por isso só leio `keyCode` e `isARepeat` em `keyDown` e `flagsChanged`.
- [`NSEvent.ModifierFlags.deviceIndependentFlagsMask`](https://developer.apple.com/documentation/appkit/nsevent/modifierflags-swift.struct/deviceindependentflagsmask): decidiu filtrar os modificadores a `control/option/shift/command`.
- [`NSEvent.isARepeat`](https://developer.apple.com/documentation/appkit/nsevent/isarepeat): repetição de tecla ignorada.
- Swift 6.4 ([docs.swift.org](https://docs.swift.org/latest/documentation/)): `isolated deinit` (SE-0371) em `ShortcutRecorder`, para soltar monitor e hot key no ator principal. `MainActor.assumeIsolated` no handler do monitor, que o AppKit chama na thread principal. `NSEvent` não é `Sendable`, então o handler devolve só um `Bool` (engolir ou não) ao sair de `assumeIsolated`. Só consegui abrir as páginas da Apple; as de swift.org não foram abertas nesta rodada.

## Pendências

- Validar à mão no app real, com mouse e teclado físicos: gravar ⌥Espaço sobre o atalho ativo (o aplicativo não deve abrir escuta), Esc, Tab, VoiceOver ligado e a anunciação "Gravando atalho". A ordem exata das falas do VoiceOver não foi ouvida.
- Visual: highlight de gravação, queda individual das teclas e estilo do botão ficam para o Le Brun.
