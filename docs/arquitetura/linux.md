# Versailles no Linux

Só Ubuntu 26.04 com o GNOME dele (GNOME Shell 50, Wayland). O app é o mesmo núcleo do Mac e do Windows com outro adaptador.

## As três partes

| Parte | Onde | O que faz |
|---|---|---|
| App em Swift | `Sources/VersaillesLinux`, `Sources/VersaillesLinuxApp` | Tudo o que decide: sessão, trava de segurança, voz, Ajustes |
| Extensão do GNOME | `Resources/linux/versailles@versailles.dev` | O que o Wayland só deixa ao shell: janelas, mouse, teclas, foto da tela, atalho, pílula, barra e perguntas |
| Janela de Ajustes | `Resources/linux/settings.js` | Desenha as páginas que o app descreve. É outro processo, só enquanto está aberta |

A leitura da tela é por AT-SPI, o barramento dos leitores de tela, falado direto pelo D-Bus (`AccessibilityBus`).

## O que é dividido com o Windows

`sharedWithWindows`, no `Package.swift`, lista os arquivos de `Sources/VersaillesWindows` que não têm nada de Windows além do nome. `LinuxSharedNames.swift` dá aos tipos daqui os nomes que eles usam. O alvo `CWinNative`, no Linux, traz as mesmas funções em C feitas com PulseAudio, SQLite e GLib (`Sources/CWinNative/linux`). Os testes desses arquivos rodam nos dois sistemas.

## Segurança

- A extensão só atende programas de `/usr/lib/versailles`, conferidos pelo processo de quem chama (`/proc/<pid>/exe`). Limite conhecido: um programa da mesma pessoa que injete código nesse processo passa por ele.
- O que se faz na barra e nas perguntas é dito só ao app, nunca a todo o barramento.
- Um clique do próprio agente nunca responde a uma pergunta: a extensão ignora nos botões dela o que ela mesma injetou, e o mouse do agente passa por baixo da pílula.
- Nada é clicado, digitado ou fotografado enquanto o sistema pede uma senha. Isso vale também para o que passa por fora da extensão, pelo AT-SPI: `ShellState.whenFree` recusa antes.
- O teclado e o mouse da pessoa só são escutados enquanto há um pedido em andamento (`LinuxInputDriver.setWorking`), e só chegam ao app como "tecla", "clique" ou "Esc", nunca qual tecla.
- A foto é tirada fora da visão geral, onde as janelas aparecem pequenas e a tarja das senhas cairia no lugar errado.
- O Chrome só monta a árvore da página quando alguém pede os atributos de uma janela (`GetAttributes`). Sem isso, um campo de senha não seria conhecido nem coberto. `AccessibilityBus.wake` faz esse pedido em todo caminho que olha uma janela.
- O Chrome conta as posições a partir da sombra da janela; a maioria, da borda. `ShellWindow.place` descobre pelo tamanho que o programa informa. Sem isso, a tarja das senhas e os cliques saem deslocados quando a janela não está maximizada.
- O GTK 4 esquece o recheio das caixas em volta quando diz onde um elemento está. A tarja vai do lugar informado até o verdadeiro, calculado pela sobra de cada caixa (`AccessibilityBus.cover`); às vezes cobre mais que o campo. Limite conhecido: recheio bem maior de um lado que do outro.
- Com a tela bloqueada a extensão sai, o app esquece a conversa, e os dois se encontram de novo no desbloqueio.

## Protocolo da extensão

Nome `dev.versailles.Shell`, objeto `/dev/versailles/Shell`. `Call(método, argumentos em JSON)` devolve JSON; `Picture(arquivo, cursor)` escreve um PNG no arquivo recebido; o sinal `Event(tipo, detalhes em JSON)` vai só para quem chamou `Watch` ou `Attach`. Os métodos estão em `METHODS`, no `extension.js`.

## Testar sem uma tela

```sh
gnome-shell --headless --wayland-display versailles-0 --virtual-monitor 1600x900
```

Com `VERSAILLES_SHELL_TRUSTS=<pasta da compilação>/` (a barra no fim conta) no ambiente do shell, a extensão atende a compilação local. `VERSAILLES_RESOURCES=Resources/linux` diz ao app onde está o `settings.js`.

## O que ainda falta

- Planilhas são lidas como um elemento só.
- A voz das respostas é a do eSpeak NG, robótica.
- Outras versões do GNOME, KDE e outras distribuições.
