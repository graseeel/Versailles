# Bateria de pedidos de verdade (Windows)

Roda o app como a pessoa usa — um pedido digitado, a tela montada antes,
conferência pelo que ficou na tela ou no arquivo — e anota certo, meio certo
ou errado, com o tempo até a primeira ação, o tempo até o fim, o que a
pílula disse e a foto do depois (`after.png`, gravada pelo próprio app).

## Como rodar (máquina Windows, área de trabalho)

Do seu checkout (a máquina recebe o código a cada `win.sh`):

```sh
bash ~/versailles-briefs/ferramentas/win.sh labrouste compilar   # uma vez, se o exe mudou
bash ~/versailles-briefs/ferramentas/win.sh labrouste rodar 'bash scripts/windows/bateria/rodar-tela.sh labrouste -Only rola-baixo,hora'
```

O `rodar-tela.sh` põe a bateria na área de trabalho interativa pela fila
`tela` (tarefa agendada `/it`, como a suíte de tela): sem isso o app roda
sem sessão e a captura falha. O resto dos argumentos é do `bateria.ps1`.

- Sem `-Only`, roda todos os pedidos com `needsModel: false`.
- Lotes de poucos pedidos por vez: a área de trabalho é uma só.
- Saída em `C:\a\labrouste\bateria-out\<data-hora>\` da máquina:
  `resultado.md`, `resultado.json` e uma pasta por pedido (`report\`,
  com `result.json`, `before.png`, `after.png`, `log.txt`).
- No fim de cada pedido o roteiro fecha só as janelas que ele abriu
  (pelo título/handle e pelo número do processo dele). Se o Edge já estava
  aberto antes da bateria, a aba de teste fica aberta: feche-a à mão no fim.

## Os pedidos (`pedidos.json`)

Cada item: `id`, `pedido` (português ou inglês), `needsModel`,
`timeoutSec`, `setup` (como deixar a tela antes) e `expect` (o que tem de
ser verdade depois, lendo a tela/arquivo).

Setup (`do`): `notepad` (com `texto`), `file` (`nome`, `texto`), `edge`
(`pages`, arquivos de `paginas/`), `folder` (abre no Explorador a pasta
`<id>-pasta` do pedido, onde `file` põe os arquivos com `nome`
`<id>-pasta/x.txt`), `recycle` (põe na Lixeira um arquivo de teste chamado
`nome`), `calc`, `focus` (`process`), `typeFront`
(digita na janela da frente), `keyFront` (teclas, sintaxe do SendKeys),
`scrollTop`, `scrollBottom`, `wait` (`sec`).

Conferência (`expect.type`): `outcome`, `outcomeIn`, `windowForeground`,
`windowExists`, `windowCountDelta`, `windowTitleContains`, `windowMaximized`,
`windowMinimized`, `tabCountDelta`, `edgeFrontTabTitleContains`, `scrollMoved`,
`scrollPercentMin`, `answerMatches` (regex), `answerTimeNow`, `actionsCount`,
`durationMsMax`, `notepadContains`, `notepadNotContains`, `fileContains`,
`fileMissing`.

Classificação: **certo** = tudo confere; **meio certo** = o app terminou bem
mas algo não confere, ou a conferência não conseguiu ler a tela; **errado** =
o relatório diz erro/bloqueio/tempo esgotado, ou não há relatório.

## Com modelo (parte 3, outra máquina)

- Pedidos com `needsModel: true` só rodam com `-WithModel` (chaves do dono
  nessa máquina, via `--agent-test-keys`; nunca ler nem imprimir chave).
- Um pedido com `script` (ex.: `roteiros/abre-fecha-calc.json`) roda com o
  provedor roteirizado do modo de teste: sem rede e sem chave. Serve para
  provar o caminho antes da máquina com chave.
- Tetos: o app limita cada execução do modo de teste a 3 chamadas pagas
  (`PaidCallLimitedTransport.defaultLimit`); o roteiro soma `paidCalls` de
  todos os relatórios e, com `-MaxPaidCalls N`, para de lançar pedido novo
  ao atingir o total. O resumo final imprime o total, sem nenhum texto de
  chave (o relatório nunca traz chave).
- Nada de conta de ninguém, nada que envie, pague ou apague coisa de
  verdade: páginas são os arquivos locais de `paginas/`, arquivos ficam na
  pasta do pedido e somem com a limpeza.

Um comando só, na máquina das chaves (`versailles-windows`) — ela é ligada
pelo orquestrador e desligada em seguida (teto de 35 minutos ligados):

```sh
MAQUINA=versailles-windows bash ~/versailles-briefs/ferramentas/win.sh labrouste rodar 'bash scripts/windows/bateria/rodar-tela.sh labrouste -Everything -LoadKeys'
```

`-Everything` roda a lista inteira como a pessoa usa (os 33, com e sem
`needsModel`), com Jev 1.16 decidindo e Haiku 5.5 escrevendo conforme o
`keys.env` da máquina (Gemini e QuebraGalho fora). Tetos: 200 chamadas pagas
no total (`-MaxPaidCalls`, padrão do `-Everything`) e 35 minutos
(`-MaxMinutes`). Cada pedido grava o resultado na hora
(`resultado.json`/`resultado.md` reescritos a cada um): se a máquina cair no
meio, o que passou está salvo. Rodando de novo, o que já deu certo na rodada
anterior é pulado (`pulado (ja certo)`); `-NoResume` desliga isso. Para só
alguns, acrescente `-Only <id1,id2>`.

A compilação fica na máquina 1: o pacote pronto (exe + DLLs) é montado lá
com `scripts/package-windows.ps1 -SkipBuild -Configuration debug` e vai para
a máquina das chaves com um `scp` (ver o comando final entregue pelo
Labrouste na 13-3), para os 35 minutos serem só de bateria. Sem o pacote,
`win.sh compilar` na máquina das chaves leva alguns minutos do teto.

## Problemas já vistos

- Se tudo der `erro-roteiro` ou "sem result.json", o exe provavelmente não
  foi compilado (`win.sh compilar`) ou outra instância do Versailles está
  aberta na máquina (o modo de teste recusa a segunda).
- Edge com a tela de boas-vindas: passe por ela uma vez à mão na máquina de
  teste; depois as páginas locais abrem direto.
