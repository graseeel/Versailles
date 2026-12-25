# Configurações do Versailles no Windows

Proposta de 23/12/2026, aprovada e já programada. O texto é o de antes de programar: "a janela de hoje" é a que saiu.

Abra [index.html](index.html) direto no navegador, sem servidor ou rede. As seções, os interruptores e as opções respondem ao clique. **Trocar tema** alterna entre claro e escuro. Os dados são inventados.

## Por que trocar

A janela de hoje tem 580 px de largura, uma página só e tamanho fixo. Nela:

- não cabem os ajustes que o Windows já obedece e que só o Mac mostra: como escrever, onde agir, confirmações, idioma da fala e tempo de escuta;
- provedor, voz, privacidade e permissões ficam misturados, e tudo depende de um único **Salvar**, que reinicia a sessão e interrompe o pedido em andamento, mesmo quando muda só um interruptor;
- o Tab não anda entre os campos, e o leitor de tela não sabe se um interruptor está ligado;
- ela é sempre escura e só existe em português.

## Como fica

- As seções numa barra no alto, como no Mac e na mesma ordem, e uma página por vez embaixo, na largura toda. A barra fica parada enquanto a página rola.
- 860 × 680, com mínimo de 760 × 520, em que as nove seções ainda cabem. Pode ser redimensionada, e tudo acompanha a escala de cada monitor.
- Segue o tema claro ou escuro do Windows, e as cores de alto contraste quando estão ligadas.
- Em português ou inglês, conforme o idioma do Windows.
- **Cada mudança vale na hora.** Só o provedor tem botão, porque os campos dele só fazem sentido juntos.

| Seção | O que tem | Novo no Windows |
|---|---|---|
| Provedores | Provedor, modelo, chave de API, endereço, usar a mesma chave para decidir, **Salvar e testar** | Os nomes que o Mac usa no lugar dos códigos (`openAICompatible` vira "OpenAI Compatible") |
| Voz | Modelos deste computador, voz pela internet, idioma, continuar ouvindo, abaixar o som, palavras, modo silencioso | Idioma da fala, tempo de escuta, andamento do download na própria linha |
| Atalho | Atalho atual e **Gravar outro** | Tudo |
| Ações | Como escrever e onde agir | Tudo |
| Confirmações | As oito perguntas, **Restaurar padrão** e o que é sempre bloqueado | Tudo |
| Aparência | Tema da barra: como o Windows, escuro ou claro | Tudo |
| Permissões | Microfone, com botão para as Configurações do Windows | Página própria |
| Privacidade | Histórico do navegador | Página própria |
| Geral | Versão, este computador, assistente inicial | Versão |

## Regras

**Abrir.** Existe uma janela só. Pedir de novo traz a aberta para a frente, sem perder o que foi digitado. Ela abre em Provedores. Na primeira vez, e pelo "Assistente inicial", uma linha de boas-vindas aparece no alto.

**Provedor.**
- Mudar um campo não mexe no que está salvo: aparece "Ainda não salvo" ao lado do botão. Trocar de seção guarda o rascunho, e fechar a janela o descarta.
- **Salvar e testar** grava e depois testa. Durante o teste aparece "Testando…", e outro clique não faz nada. Se o teste falhar, o que foi gravado fica, e o motivo aparece no lugar da mensagem.
- Se faltar o modelo, o endereço não for aceito ou a gravação falhar, a página diz o motivo, não grava nada e não testa. Hoje isso passa em silêncio: um endereço `http://` da rede local, por exemplo, não é salvo e ninguém avisa.
- Cada provedor tem a sua chave, e o campo diz se já existe uma guardada. Em branco, ela é mantida.
- Trocar de provedor preenche o endereço e o modelo dele, mas só se o campo estiver vazio ou ainda com o valor padrão de outro. Um endereço próprio não é apagado.
- Campos que o provedor não usa somem: o OpenCode tem endereço fixo, e a assinatura do Claude não tem chave nem endereço. O aviso de risco da assinatura continua a aparecer antes de gravar, e recusar não grava nada desta página.
- A voz pela internet usa o endereço e a chave do provedor salvo, e acompanha quando ele muda. Só empresta quem tem endereço próprio ou é "OpenAI Compatible": a chave de outro (Gemini, TypeSafe Jev, assinatura do Claude) iria parar no endereço padrão da OpenAI. Nesse caso a linha diz o motivo no lugar do interruptor, e a voz que já estava configurada fica como está.

**Sessão.** Provedor, modelo de voz, voz pela internet, idioma da fala e palavras são peças montadas junto com a sessão. A troca espera o pedido em andamento terminar, como já acontece com o modelo de voz. O resto vale na hora e não reinicia nada.

**Textos.** Um campo de texto fora de Provedores vale ao sair dele, no Enter e ao fechar a janela. Num campo de Provedores, Enter é o mesmo que **Salvar e testar**.

**Atalho.**
- Aceita duas modificadoras (Ctrl, Alt, Shift) com uma tecla, Ctrl ou Alt com Espaço, ou F1 a F24 sozinhas, menos F12, que o Windows reserva. Uma modificadora só é dos programas (Ctrl+C, Alt+F4), e a tecla Windows é do sistema: as duas são recusadas.
- Uma combinação que escreve um caractere em algum teclado instalado é recusada. Ctrl+Alt é o mesmo que AltGr: no EUA Internacional, Ctrl+Alt+E escreve "é".
- O antigo só é solto depois que o Windows aceita o novo. Se outro programa já usa a combinação, o antigo continua valendo e a página avisa.
- Esc cancela a gravação. Apertar o atalho atual durante a gravação o mantém, sem abrir a barra. **Voltar ao padrão** aparece quando o atalho não é o de fábrica.

**Permissões.** O microfone mostra "Liberado", "Bloqueado" ou "Nenhum microfone encontrado". O estado é lido de novo quando a janela volta à frente.

**Teclado e leitor de tela.** Tab passa por todos os controles, as setas trocam de seção e de opção, Espaço liga e desliga. Esc fecha uma lista aberta, mas não a janela, para não perder o que foi digitado. O foco sempre aparece e traz o item para a vista. Cada controle diz nome, tipo e estado ao leitor de tela, e o resultado do teste é anunciado sem mover o foco.

**Contraste.** Texto com pelo menos 4,5:1, e borda de campo e de interruptor com pelo menos 3:1. As cores da maquete já cumprem isso nos dois temas.

**Repouso.** A janela é criada ao abrir e destruída ao fechar. Não há temporizador: o andamento do download e o resultado do teste chegam quando mudam.

**Privacidade.** A chave de API vai da janela para o Gerenciador de Credenciais e nunca volta. Até salvar, ela fica só na memória. Nenhum valor digitado entra em registro.

## Ordem do trabalho

A janela antiga continua no ar até o passo 4, e até lá a nova só abre nos testes. Cada passo termina com os testes passando.

1. **Base e páginas simples:** Ações, Confirmações, Aparência, Permissões, Privacidade e Geral.
2. **Campos e listas:** Voz e Provedores.
3. **Atalho:** gravar, recusar, voltar ao padrão e lembrar ao abrir o app.
4. **Troca:** a bandeja e a primeira abertura usam a janela nova, e a antiga sai (cerca de 800 linhas de `win_ui.cpp`).

## Fora desta etapa

Vários provedores ao mesmo tempo, lista de modelos do provedor, entrar com a conta do ChatGPT, chamar pelo nome, atualizações, registro de erros, "Relatar um problema", assistente inicial próprio, e inglês na bandeja, na barra e na pílula. Cada um é um pedido à parte. A janela já deixa o lugar deles pronto.

## Alternativas recusadas

- **Só retocar a janela atual.** Mais barato, mas não abre espaço para o que falta.
- **WebView2 ou WinUI.** Mais fácil de deixar bonito, mas exige uma dependência, e o projeto não aceita.

---

# Para quem for programar

## Divisão

O Swift descreve as páginas e o C++ desenha. Assim os textos usam `appText`, as regras são testadas sem janela, e uma linha nova não pede código de desenho.

```
WindowsSettings.swift                     win_settings.cpp
  páginas (textos, valores)   ── linhas ──►  desenha, cuida de foco, rolagem e tema
  muda(id, valor)             ◄── ação 16 ─  avisa o que a pessoa mudou
  grava onde o app já lê
```

- `Sources/VersaillesWindows/WindowsSettings.swift` monta as páginas, guarda o rascunho de Provedores e aplica cada mudança nos lugares que o app já lê: `ActionStyle`, `ConfirmationPreferences`, `SpeechLanguage`, `WakeSettings`, `ListeningVolume`, `PersonalWords`, `PrivacySettings`, `PillThemeSettings`, `Versailles.silentMode` e `providers.json`.
- Vem de `WindowsSessionAssembly`, sem mudar as regras, a parte que reconhece qual provedor da lista é o salvo, preenche os campos dele e sabe em que nome cada chave está guardada.
- `Sources/CWinNative/win_settings.cpp` conhece só tipos de linha, nenhum ajuste. Roda na mesma thread das outras janelas.

## Descrição

Uma linha por item, campos separados por tabulação, como o menu de voz já faz. `row` abre uma linha da página, e os controles dela vêm em seguida. Tabulação e quebra de linha dentro de um valor viram espaço.

```
page	voice	Voz	Como o Versailles ouve e responde.
group	Enquanto você fala
row	Continuar ouvindo depois do pedido	Fale de novo sem usar o atalho.
list	followUp.seconds	60	150
item	30	30 segundos
item	60	1 minuto
item	120	2 minutos
switch	followUp.enabled	1
```

Controles: `switch`, `option`, `list`, `text`, `secret`, `button`, `status`, `progress` e `keys`. Um `button` pode ser o principal da página. `note` é o texto miúdo abaixo de um grupo.

- A ação 16 leva `id`, tabulação e valor. Um botão manda só o `id`. A própria janela avisa `window.activated`, para o Swift reler o microfone, e `window.closed`, para ele descartar o rascunho e a chave digitada. O valor de uma lista é estável e nunca é o texto mostrado. O de provedor é o rótulo usado hoje (`QuebraGalho`, `anthropic`), porque o nome da chave guardada depende dele.
- As ações 16 são tratadas numa fila só, na ordem em que chegam. Hoje cada ação abre uma tarefa própria, e o clique em **Salvar e testar** poderia passar na frente do campo que acabou de mudar.
- Um valor salvo que não está entre as opções da lista entra nela. O tempo de escuta, no Mac, é um número livre de 10 a 300.
- Numa atualização, controles com o mesmo `id` na mesma ordem são mantidos, e só muda o que é diferente. Um campo com texto ainda não confirmado não é reescrito. Se a ordem mudou, a página é refeita e o foco volta ao mesmo `id`. Mudar um valor pelo código não dispara a ação 16.
- Com a janela fechada, uma atualização não faz nada.

## Interface C

| Função | O que muda |
|---|---|
| `versailles_win_ui_open_settings` | Nova. Recebe a descrição e a seção a abrir. A linha de boas-vindas é só mais uma linha da descrição. Nos testes, abre fora de todas as telas e sem ficar ativa |
| `versailles_win_ui_update_settings` | Nova. Atualiza a janela aberta |
| `versailles_win_ui_set_theme` | Nova. Tema da barra: como o Windows, escuro ou claro |
| `versailles_win_ui_set_hotkey` | Registra o novo com uma segunda identificação e só então solta o antigo |
| `versailles_win_ui_hotkey` | Nova. O atalho que está valendo |
| ação 16 | Nova. `id` e valor do que mudou |
| `show_settings`, `settings_set_test_result`, `settings_set_voice`, ações 10, 11 e 14 | Saem junto com a janela antiga |

## Atalho

- A regra do que é aceito fica no Swift, que pergunta a cada teclado instalado se a combinação escreve algo (`ToUnicodeEx`). A função C só responde se o Windows aceitou registrar. Assim a página sabe dizer qual foi o motivo da recusa.
- Uma combinação que outro programa registrou normalmente nem chega à janela. Quando as modificadoras são soltas sem outra tecla, a página mostra o aviso de combinação ocupada.
- Hoje `set_hotkey` solta o atalho antigo antes de tentar o novo, e escreve o resultado numa variável local que pode não existir mais se a espera de 3 s acabar. Ninguém a chama ainda. O passo 3 corrige as duas coisas.
- Fica em `Versailles.hotkey`, no formato já reservado (`modificadoras,tecla`), e `main.swift` o registra ao abrir o app. Sem valor, ou se outro programa o tomou, valem os dois de hoje: Ctrl+Alt+Espaço e, se ocupado, Ctrl+Shift+Espaço. A barra passa a mostrar o nome do que estiver valendo.

## Win32

Dois experimentos fora do projeto, em 23/12/2026, confirmaram os itens marcados com ✓.

- **Controles nativos com pintura própria** ✓ `BS_AUTOCHECKBOX`, `BS_AUTORADIOBUTTON`, `BS_PUSHBUTTON`, `EDIT` e `COMBOBOX` continuam dizendo nome, tipo e estado ao leitor de tela, e ele consegue acioná-los. Campo e lista recebem o nome por `IAccPropServices`, porque o rótulo é desenhado.
- **Página numa janela filha** ✓ com `WS_EX_CONTROLPARENT` e `WS_CLIPCHILDREN`. O Tab vai das seções para a página e volta, as setas não saem do grupo, rolar move todos os controles juntos sem perder o foco, e pintar o fundo não repinta os controles. As seções são criadas antes da página, para o leitor de tela seguir essa ordem.
- **Botões pintam fora do `WM_PAINT`** ✓ em `BM_SETCHECK`, `BM_SETSTATE`, `WM_ENABLE` e parecidas: o controle fica invisível enquanto o sistema trata a mensagem, e depois é redesenhado.
- **Enter e Esc** ✓ chegam à janela como `IDOK` e `IDCANCEL`, e o Enter chega assim mesmo com o foco num botão. A janela aciona o botão com foco. Num campo, aciona o botão principal da página ou, se ela não tem, grava o campo. Nos outros controles, inclusive nas seções, não faz nada.
- **Resultado anunciado** ✓ com `LiveSetting_Property_GUID` e `EVENT_OBJECT_LIVEREGIONCHANGED` na linha de estado.
- **Laço de mensagens:** `IsDialogMessage` só para a janela de ajustes, então a barra não é afetada.
- **Roda do mouse** sobre uma lista fechada rola a página, não troca o valor.
- **Escala:** as medidas são lógicas. Em 150%, a janela nasce com 1290 × 1020, limitada à área útil do monitor. Ao mudar de monitor, usa o retângulo que o Windows sugere.
- **Tema:** relido em `WM_SETTINGCHANGE`, com a janela aberta. Em alto contraste (`SPI_GETHIGHCONTRAST`), usa as cores do sistema.

## Tema da barra e versão

- "Como o Windows" é o `PillTheme.liquidGlass` que já existe e já é o padrão. `main.swift` passa o tema salvo ao abrir o app.
- A versão vem de um `version.txt` que `scripts/package-windows.ps1` põe ao lado do programa (passo 1). Sem ele, aparece "Versão de desenvolvimento".

## Testes

1. As nove seções existem, na ordem, em português e em inglês, e nenhum texto fala de Mac, macOS, Cmd ou Safari.
2. Cada controle muda o valor que o app lê, e só ele. O teste percorre todos, então um controle novo já entra coberto.
3. Provedor: nada é gravado antes do botão, mudar um campo e clicar em seguida grava o valor novo, endereço recusado avisa e não grava nem a chave, chave em branco mantém a salva, teste com falha não desfaz, endereço próprio sobrevive à troca de provedor, recusar o aviso não grava, e a chave nunca aparece na descrição.
4. Atalho: combinação ocupada mantém a antiga, e são recusadas a que escreve um caractere, a de uma modificadora só e a que usa a tecla Windows.
5. A janela abre cada página, e o leitor de tela do próprio app encontra cada controle com nome, tipo e estado. O Tab passa por todos. Atualizar a página não apaga o que está sendo digitado. Abrir e fechar vinte vezes não deixa janelas nem desenhos na memória.
6. Imagens das nove páginas nos dois temas, em 100% e 150%, para o pedido de revisão.
