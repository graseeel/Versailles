# Destouches · Fn e atalhos só de modificadoras (issue #58)

**Data:** 20/12/2026

## O que muda para quem usa

- O gravador reconhece o **Fn (🌐)** e mostra "Fn" nas teclas grandes e no rótulo.
- Duas ou mais modificadoras juntas já formam um atalho: **Fn + Control**, Control + Option, Fn + Shift. A gravação termina quando todas são soltas. Antes disso, ainda dá para juntar uma tecla comum (⌃⌥V).
- O atalho só de modificadoras funciona no sistema inteiro e **não pede permissão nova**. Ele dispara quando a última tecla é solta.
- Se o macOS usa o Fn para outra coisa, aparece um aviso com o caminho: Ajustes do Sistema › Teclado › "Pressionar a tecla 🌐 para" › "Não Fazer Nada". O app só lê esse ajuste, nunca o altera.

Continua proibido:

| Tentativa | Resultado |
|---|---|
| Uma modificadora sozinha, inclusive o Fn | Aviso; a gravação segue aberta |
| Fn + tecla comum (Fn + V, Fn + Control + V) | Aviso próprio. Antes o Fn era descartado em silêncio e outro atalho era gravado |
| Tecla comum sem Command, Option ou Control | Como antes |
| Reservados do macOS (⌘Espaço, ⌘Q etc.) | Como antes; soltar as teclas depois da recusa não grava as modificadoras |

Em F1 a F20, setas, Home, End, Page Up, Page Down e Forward Delete, o Fn é ignorado, porque o próprio teclado o liga.

## Como o atalho global funciona

| Caminho | Medido no macOS 27.3 | Decisão |
|---|---|---|
| `RegisterEventHotKey` só com modificadoras | Retorna sucesso e nunca dispara | Segue em uso só para atalhos com tecla |
| Monitor global `NSEvent` de `flagsChanged` | Recebe Fn e Control **sem permissão nenhuma**, mas não vê teclas comuns | Descartado: ⌃⌥V pareceria ⌃⌥ e abriria o painel |
| O mesmo, com `CGEventSource.counterForEventType` para notar teclas | O contador só é publicado a cada **500 ms** | Implementado, reprovado na medição e descartado |
| `CGEventTap` só de escuta | Vê tudo em ordem, inclusive teclas consumidas por outro app | **Escolhido** |

**Permissão.** O tap usa o Monitoramento de Entrada, que já é obrigatório no passo Permissões, antes do passo Atalho. Nenhuma permissão nova é pedida. Se ela for revogada, o gravador diz que o atalho precisa dela. Existe um caminho sem permissão alguma (segunda linha da tabela), ao custo de aberturas por engano.

- **`ModifierChord`** (puro) decide quando disparar. Cancela se entrar outra modificadora, tecla, clique, rolagem ou tecla de mídia. Trata a soltura perdida e as teclas já pressionadas.
- **`ModifierChordMonitor`** liga o tap ao acorde. Ignora os eventos com a marca do agente: a digitação dele não impede a pessoa de interromper, e as teclas dele não abrem o painel.
- **Privacidade.** De uma tecla comum, o código usa só o fato de ter sido pressionada. Não lê nem guarda qual foi.
- **Em repouso não há timer.** O tap só existe com um atalho desse tipo ativo ou durante uma gravação. Com o atalho pressionado, vale o limite único de 2 s do desenho, que já existia.

## Arquivos

- `Sources/VersaillesMac/AppShell/ModifierChord.swift` (novo)
- `Sources/VersaillesMac/AppShell/FnKeyUsage.swift` (novo)
- `Sources/VersaillesMac/AppShell/GlobalShortcut.swift`
- `Sources/VersaillesMac/AppShell/ShortcutRecorder.swift`
- `Sources/VersaillesMac/AppShell/ShortcutEditor.swift`: texto de ajuda, rótulo "Fn" e o aviso, com o componente `SetupWarning` que já existia
- `Sources/VersaillesRuntime/Onboarding/OnboardingFlow.swift`: **fora da lista do briefing, mas necessário**. O validador recusava `Fn+Control` ao salvar. A gramática continua fechada.
- Testes: `ModifierChordTests.swift` (novo), `ShortcutRecorderTests.swift`, `GlobalShortcutGrammarTests.swift`

## Validação

Cópia em `~/work/versailles-destouches`, scratch `~/.versailles-build/destouches/build`, Swift 6.4.

| Verificação | Resultado |
|---|---|
| Build estrito (`--build-tests -warnings-as-errors`) | verde |
| Suíte inteira | Runtime 628, Mac 370, Providers 166, Platform 23, Core 116: verde |
| Aqua pelo TestHost (`AppShell\|Dobra\|Invocation`) | 163: verde |
| `scripts/check-portable.sh` | verde |

**Eventos reais.** Sondas locais, não entregues, postaram eventos HID pelo TestHost com o app fora de foco:
- Fn + Control disparou uma vez por toque. Suspenso, ou com a marca do agente, não disparou.
- ⌃⌥ com F13 no meio: 12 repetições em ritmos variados, nenhum disparo. Com a thread principal travada, também acertou.
- ⌃⌥J consumido por um atalho Carbon: o atalho dele disparou 2 de 2 e o acorde ⌃⌥, nenhuma. Em seguida, ⌃⌥ sozinho disparou.
- ⌃⌥⌘J (Carbon) disparou 2 de 2 com o código antigo e com o novo.

**`/code-review`** (nível alto) achou sete problemas, todos corrigidos:
1. Os valores de `AppleFnUsageType` estavam deslocados em um.
2. ⌘⇧4 ou um atalho de outro app deixava só as modificadoras gravadas. Agora há aviso.
3. O primeiro acorde depois de uma tecla recusada era ignorado.
4. Acordes longos, como Control+Option+Shift, não salvavam: a heurística de segredos os tomava por credencial. Um atalho válido na gramática fechada agora pula essa varredura.
5. A digitação do agente podia impedir a interrupção.
6. Arraste, rolagem e teclas de mídia não cancelavam o acorde.
7. Com a thread principal ocupada, a contagem de teclas chegava atrasada.

A revisão não foi repetida depois das correções; elas foram cobertas pelos testes e sondas acima.

**Não feito:** `scripts/verify-app.sh imac2`. O nome `imac2` não resolve a partir desta máquina, e o modo de teste digita o comando, sem passar pelo atalho. O Fn de um teclado físico também não foi testado.

## Roteiro para o Gabriel (teclado físico)

1. Abra o passo **Atalho**, clique no gravador, segure **Fn + Control** e solte. Deve aparecer "Fn ⌃" e o atalho fica ativo.
2. Se surgir o aviso do 🌐, siga o caminho indicado, escolha "Não Fazer Nada" e volte ao app. O aviso deve sumir.
3. Em outro app (Safari, Terminal), toque **Fn + Control**. O painel deve abrir ao soltar. Toque de novo: deve interromper.
4. Com o aviso ainda ativo (🌐 em emoji ou ditado), veja se o macOS também reage ao Fn + Control, e se tocar só o Fn durante a gravação a cancela.
5. Segure Fn + Control, aperte uma seta e solte tudo. O painel não deve abrir.
6. Grave **Control + Option** e use ⌃⌥ com outra tecla em outro app. O painel não deve abrir.
7. Com um campo de senha em foco, teste o atalho. O macOS pode esconder as teclas ali; nesse caso ele não abre.

## Limites

- O texto "Atalho indisponível. Escolha outra combinação.", mostrado na abertura do app, também aparece se o Monitoramento de Entrada for revogado (`ShellModel.swift`, fora do meu escopo).
- O macOS não informa se outro app observa as mesmas modificadoras. O aviso "em uso por outro app" só vale para atalhos com tecla.
- Com o VoiceOver ligado, ⌃⌥ é a tecla dele: prefira Fn + Control.
- Uma versão antiga do app não lê um estado salvo com `Fn+Control`.
- Se `AppleFnUsageType` nunca foi gravado, o app não sabe o padrão em vigor e mostra um aviso genérico. A chave não é documentada pela Apple.

## Documentação consultada

- [`CGEvent.tapCreate`](https://developer.apple.com/documentation/coregraphics/cgevent/tapcreate(tap:place:options:eventsofinterest:callback:userinfo:)): mesma API já usada em `CGEventInputDriver`.
- [`addGlobalMonitorForEvents`](https://developer.apple.com/documentation/appkit/nsevent/addglobalmonitorforevents(matching:handler:)): não vê eventos do próprio app e exige Acessibilidade para teclas. Pesou no descarte.
- [`ModifierFlags.function`](https://developer.apple.com/documentation/appkit/nsevent/modifierflags-swift.struct/function): teclas F e de navegação também ligam o flag. Decidiu a lista de exceções.
- [`counterForEventType`](https://developer.apple.com/documentation/coregraphics/cgeventsource/counterforeventtype(_:eventtype:)): contagem desde o início do window server; a página não menciona o intervalo de 500 ms, que foi medido.
- [`MainActor.assumeIsolated`](https://developer.apple.com/documentation/swift/mainactor/assumeisolated(_:file:line:)): uso no callback síncrono do tap, que roda na thread principal.
- `CarbonEvents.h` do SDK: contrato de `RegisterEventHotKey`.
- [Ajustes de Teclado, Apple](https://support.apple.com/pt-br/guide/mac-help/kbdm162/mac): opções da tecla 🌐. Os nomes em pt-BR foram conferidos no macOS 27.3.
- [nix-darwin](https://github.com/nix-darwin/nix-darwin/blob/master/modules/system/defaults/hitoolbox.nix) e [macos-defaults](https://macos-defaults.netlify.app/keyboard/applefnusagetype.html) (não oficiais): valores de `AppleFnUsageType`.
- A página de concorrência em docs.swift.org não abriu de forma legível; usei a referência de `MainActor` acima.
