# Versailles no Linux

Só Ubuntu 26.04 com o GNOME dele (GNOME Shell 50, Wayland). O app é o mesmo núcleo do Mac e do Windows com outro adaptador.

## As três partes

| Parte | Onde | O que faz |
|---|---|---|
| App em Swift | `Sources/VersaillesLinux`, `Sources/VersaillesLinuxApp` | Tudo o que decide: sessão, trava de segurança, voz, Ajustes |
| Extensão do GNOME | `Resources/linux/versailles@versailles.dev` | O que o Wayland só deixa ao shell: janelas, mouse, teclas, foto da tela, atalho, pílula, barra e perguntas |
| Janela de Ajustes | `Resources/linux/settings.js` | Desenha as páginas que o app descreve. É outro processo, só enquanto está aberta |

A leitura da tela é por AT-SPI, o barramento dos leitores de tela, falado direto pelo D-Bus (`AccessibilityBus`).

## O que veio do Windows e o que é dividido com o Mac

`Sources/VersaillesLinux/FromWindows` tem a sessão, a voz e os Ajustes, tirados da versão Windows quando ela era menor. Os arquivos de mesmo nome em `Sources/VersaillesWindows` mudaram muito desde então e pedem o que o Linux ainda não tem, então por enquanto cada sistema tem os seus. Um arquivo sai dessa pasta quando o Linux passa a usar o do Windows ou o do Mac. `LinuxSharedNames.swift` dá aos tipos daqui os nomes que eles usam. O alvo `CWinNative`, no Linux, é só a pasta `Sources/CWinNative/linux`: as funções em C que eles chamam, feitas com PulseAudio, SQLite e GLib.

`sharedWithMac`, no `Package.swift`, lista os arquivos do Mac que compilam aqui como estão, e `sharedTests` os testes deles que rodam aqui também.

Para usar mais um arquivo do Mac ou do Windows sem mudar o `Package.swift`, basta um link simbólico dele em `Sources/VersaillesLinux/Shared`. O teste dele entra igual, em `Tests/VersaillesLinuxTests/Shared`, quando importa também o `VersaillesLinux` (veja o começo de `CleanSpeechTests`). Continua a existir um arquivo só: quem muda a regra no Mac muda aqui também.

## Quem liga o quê na sessão

`WindowsSessionAssembly` só monta, começa e encerra a sessão. Cada parte liga o que é dela em um arquivo próprio, com o que guarda entre uma sessão e outra:

| Arquivo | O que liga |
|---|---|
| `LinuxVoiceSession` | Quem ouve e quem fala, a conversa aberta e o que a pessoa faz com a voz, a barra e o atalho (`heard`) |
| `LinuxWake` | A chamada pelo nome |
| `LinuxHoldToTalk`, `LinuxInvocation`, `LinuxLiveSpeech` | Segurar o atalho para falar, para que serve a barra aberta e as palavras enquanto a pessoa fala. Ainda vazios |
| `LinuxSpeech` | Por que a voz falhou, nas palavras da pessoa. Nada ainda: a sessão usa as dela |
| `LinuxAgentTest` | O teste do microfone |
| `LinuxPresence` | Se a pessoa está no computador (`confirmPresent`). Ainda vazio: só o aviso de bloqueio da extensão conta |
| `LinuxScreenSession` | A leitura da tela, os programas instalados e abertos e quem executa cada passo |
| `LinuxMenuCommand`, `LinuxItems`, `LinuxMedia` | Menus e tela cheia, item novo, e o que está tocando |
| `LinuxTabSearch` | A busca de abas. Ainda não encontra nenhuma e não está ligada |
| `LinuxProviderSession` | Os serviços escolhidos, ou nenhum, e o motivo quando ninguém decide |

A extensão conta o que a pessoa fez em um `WindowsUIAction`. A pergunta aberta responde primeiro (`WindowsOverlay.handleAction`), depois a voz (`heard`), e o app fica com Ajustes e “Sair”. Um caso novo não obriga a mudar os outros. `.shortcut(fase, at:)` leva as teclas do atalho como se movem, no relógio do `MicrophoneTail`; por enquanto a extensão só manda `.hotkeyPressed`.

**Só no computador.** Quem escolheu isso tem `fastPathOnlyUserChoice` no `onboarding.json`, ao lado do `providers.json`. A sessão então nasce sem serviço nenhum: ninguém decide, escreve, ouve nem fala fora daqui, nem adianta nada. Um `onboarding.json` que não dá para ler vale como “sim”. A escolha fica em Configurações › Provedores, e guardar uma chave que decide a desliga, como no Mac. `LocalOnlySessionTests` monta a sessão do app com todos os serviços configurados e conta o que tentou sair.

**Quem decide vem primeiro.** Um modelo de texto só é oferecido quando há um de decisão que funciona (`models(in:)`), como no Mac: sem ele, nenhum pedido sai, e a pessoa lê o que falta.

**O chaveiro fechado não é chave que falta.** A `libsecret` responde “nada” nos dois casos, então `versailles_secret_read` pergunta de novo se há uma guardada. A recusa vira um `SecretAccessProblem`, que a pessoa ouve (`DecisionProblem.unreadableKey`), e nada é salvo por cima do que não deu para ler. Fechar a pergunta do chaveiro também não dá erro: por isso `setSecret` lê a chave de volta antes de dizer que guardou.

## Segurança

- A extensão só atende programas de `/usr/lib/versailles`, conferidos pelo processo de quem chama (`/proc/<pid>/exe`). Limite conhecido: um programa da mesma pessoa que injete código nesse processo passa por ele.
- O que se faz na barra e nas perguntas é dito só ao app, nunca a todo o barramento.
- Um clique do próprio agente nunca responde a uma pergunta: a extensão ignora nos botões dela o que ela mesma injetou, e o mouse do agente passa por baixo da pílula.
- Nada é clicado, digitado ou fotografado enquanto o sistema pede uma senha. Isso vale também para o que passa por fora da extensão, pelo AT-SPI: `ShellState.whenFree` recusa antes.
- O teclado e o mouse da pessoa só são escutados enquanto há um pedido em andamento (`LinuxInputDriver.setWorking`), e só chegam ao app como "tecla", "clique" ou "Esc", nunca qual tecla.
- A foto é tirada fora da visão geral, onde as janelas aparecem pequenas e a tarja das senhas cairia no lugar errado.
- O Chrome só monta a árvore da página quando alguém pede os atributos de uma janela (`GetAttributes`). Sem isso, um campo de senha não seria conhecido nem coberto. `AccessibilityBus.wake` faz esse pedido em todo caminho que olha uma janela.
- O Chrome conta as posições a partir da sombra da janela; a maioria, da borda. `ShellWindow.place` descobre pelo tamanho que o programa informa. Sem isso, a tarja das senhas e os cliques saem deslocados quando a janela não está maximizada.
- O GTK 4 esquece o recheio das caixas em volta quando diz onde um elemento está. A tarja vai do lugar informado até o verdadeiro, calculado pela sobra de cada caixa (`AccessibilityBus.cover`); às vezes cobre mais que o campo. Limite conhecido: recheio bem maior de um lado que do outro. O contorno do que vai ser clicado usa o lugar informado: numa lista do gerenciador de arquivos fica até uns 30 pontos acima e à esquerda. O `GetAccessibleAtPoint` do GTK faz a mesma conta e não serve de prova.
- Com a tela bloqueada a extensão sai, o app fecha o microfone, desiste da pergunta que esperava resposta e esquece a conversa. Os dois se encontram de novo no desbloqueio.

## O que cada programa conta de um jeito

- **Escala da tela.** O shell trabalha em pontos. O Chrome diz em pixels os lugares da página, e em pontos o resto da janela; os programas de X11 dizem tudo em pixels; o Firefox diz em pontos, mas quer em pixels o ponto que se pergunta a ele (`GetAccessibleAtPoint`). `WindowLayout` e `AccessibilityBus.scale(ofPage:in:)` cuidam disso. Errar aqui põe a tarja da senha no lugar errado.
- **Listas do GTK 3 e planilhas do LibreOffice** não entregam as linhas como filhos: são tabelas a que se pergunta por ponto ou por linha e coluna (`cellsShown`). Só entra na leitura o que aparece.
- **Busca de senhas.** `Collection.GetMatches` só é usado no Firefox e nos Chromium. No LibreOffice ele anda por todas as células possíveis e trava o programa; nos outros a árvore é percorrida.
- **Células** são clicadas com o mouse. Selecionada pelo AT-SPI, a célula fica só marcada, e o texto seguinte iria para a célula onde o cursor estava. O LibreOffice também cria outro objeto para a mesma célula a cada pergunta, por isso ela é reconhecida pelo lugar na tabela.
- **Documento do Writer** é um campo só, com o texto dos parágrafos que aparecem. No AT-SPI cada parágrafo tem o foco sozinho, e cada Enter cria outro.
- **Tocador de vídeo do Chrome** (`<video controls>`) responde “vídeo” no lugar de cada um dos seus controles, e a barra guarda um tempo velho enquanto o vídeo toca. A regra é a do Mac, no mesmo arquivo (`SettledHitTest`): nesse tocador a barra conta como descoberta, e um passo para a frente e outro para trás, com as ações do próprio Chrome, dizem onde o vídeo está antes de pular.
- **Menus fechados** têm a árvore inteira montada em programas grandes; a leitura para no estado do que não aparece.

## Voz

- **O modelo** (Parakeet, pelo sherpa-onnx) é um só para o app inteiro e sai da memória 5 min depois do último uso. Fica enquanto “Manter a voz sempre pronta” ou “Acionar pela voz” está ligado (cerca de 1 GB). A sessão que o usa é a do Mac, `ParakeetSpeechSession`.
- **Uma thread.** Com mais, o motor gira meio segundo depois de cada leitura: quatro gastavam 4,9 s de processador para ler 3 s de som, e uma gasta 0,18 s.
- **O idioma.** O modelo descobre o idioma pelo som, e uma frase curta não basta: “para” saía “But”, e o nome, “Версай”. `ParakeetOpening` põe antes do som algumas palavras do eSpeak no idioma da pessoa e tira do texto o que veio delas.
- **Voz das respostas.** Sem nada baixado, fala o eSpeak NG do Ubuntu. Com a “Voz natural” dos Ajustes, falam duas vozes do Piper (Cadu em português, Norman em inglês), uma frase por vez, em uns 0,25 s cada (`LinuxAnswerVoice`). O eSpeak só escreve como as palavras soam, como programa à parte, porque a licença dele é GPL. Quem faz o som é o ONNX Runtime que já vem com o motor da escuta, chamado direto (`piper.c`).
- **Por que não o Piper do sherpa-onnx.** Ele corta o primeiro som de cada frase (“Versalhes” saía “Era Salles”), porque esquece a pausa depois da marca de começo. E os dados de pronúncia do eSpeak do Ubuntu são mais velhos que os do treino: com eles o reconhecedor errava 28 palavras em 276, e com os do pacote `piper-tts` erra 6. Por isso o download traz esses dados.
- **Chamar pelo nome.** `NameListening` é o `WakeListener` do Mac com o microfone daqui. Parado, só mede o volume (1% de um núcleo); o modelo só lê quando alguém fala. Fecha com a tela bloqueada e nunca usa um reconhecedor de fora.
- **O nome pelo som.** `SoundOfTheName` faz em C as contas da rede do Mac (`docs/pesquisa/som-do-nome.md`), com os mesmos pesos e limites. Com cinco vozes naturais, 192 de 234 chamadas foram ouvidas; só pelo texto eram 118. Enquanto algo toca, uma chamada só pelo som precisa da prova de que foi uma pessoa.
- **O som do próprio computador.** Enquanto algo toca numa caixa de som, `audio.c` ouve também a saída padrão, e `PlayedSound` tira esse som do microfone. Um aviso do servidor de som diz quando começa e quando para; com fone ou em silêncio, nada é aberto. As contas são as do Mac: `EchoCanceller`, `CleanSpeech`, `VoiceEvidence`, `PlayedSilence` e `NearbyVoice` compilam aqui sem mudança, sobre o `PortableAccelerate`, o mesmo do Windows.
- **Quem falou.** Primeiro pelo som, como no Mac. Sem certeza, o mesmo modelo lê o que tocou, e `PlayedWords` compara as palavras e o ritmo. Mais rígido que no Mac: o ritmo conta também quando não se leu nada do que tocou. O que veio da caixa de som é ignorado; o que ficou em dúvida segue a regra de quando há som tocando.
- **Um microfone só.** `RoomMicrophone` abre o microfone uma vez para todos que escutam. Cada abertura alinha de um jeito o microfone com o que toca, e o filme vazava 1 a 2 s depois de cada chamada.
- **O que vem antes da voz** não é lido (`ParakeetOpening.beforeTheVoice`): numa conversa aberta eram até 13 s de resto de filme junto com o pedido.
- **Sem segunda leitura.** O `SecondReader` do Mac relê com o modelo escolhido o que o reconhecedor da Apple escreveu. Aqui é o próprio modelo que ouve desde o nome.
- **Durante um pedido** feito pela voz, `StopOnlyListener` escuta só o que o interrompe e a resposta de uma pergunta.

## Protocolo da extensão

Nome `dev.versailles.Shell`, objeto `/dev/versailles/Shell`. `Call(método, argumentos em JSON)` devolve JSON; `Picture(arquivo, cursor)` escreve um PNG no arquivo recebido; o sinal `Event(tipo, detalhes em JSON)` vai só para quem chamou `Watch` ou `Attach`. Os métodos estão em `METHODS`, no `extension.js`.

## Testar sem uma tela

```sh
gnome-shell --headless --wayland-display versailles-0 --virtual-monitor 1600x900
```

Com `VERSAILLES_SHELL_TRUSTS=<pasta da compilação>/` (a barra no fim conta) no ambiente do shell, a extensão atende a compilação local. `VERSAILLES_RESOURCES=Resources/linux` diz ao app onde está o `settings.js`.

Um teste do `VersaillesRuntimeTests` que grava um ajuste e o lê em seguida pode falhar ao acaso, cada vez um. É um defeito do Foundation no Linux: com muitos `UserDefaults(suiteName:)` criados ao mesmo tempo, 2 a 3% das gravações se perdem. O app usa um só e não perdeu nenhuma em 40 mil. Sozinho, o teste passa.

## O que ainda falta

- Provar quem falou em toda frase curta dita por cima de um filme com falas: algumas ficam em dúvida e são ignoradas na conversa aberta. Chamar pelo nome resolve. Tudo isso foi medido numa sala simulada, não com caixa de som e microfone de verdade.
- O que o Mac e o Windows têm e aqui ainda não:
  - segurar o atalho para falar, com os pedidos feitos enquanto a pessoa ainda fala, e segurá-lo para responder a uma pergunta;
  - na conversa aberta, mandar ao modelo as palavras que podem ser para ele (`mayGoOn`). Aqui elas são ignoradas;
  - vários provedores em ordem, com o seguinte no lugar de um que falha, e a entrada com a conta do ChatGPT;
  - nos Ajustes: o teste de chamar pelo nome, “Reduzir ruído”, atualizações e “Relatar um problema”. Os dois últimos dependem de uma versão publicada.
- Outras versões do GNOME, KDE e outras distribuições.
