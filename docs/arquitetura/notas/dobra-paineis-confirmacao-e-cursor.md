# Dobra: painéis, confirmação, erros e cursor

## Painéis

- A pílula, o realce e o cursor usam painéis sem borda, não ativáveis e transparentes ao mouse. Um quarto painel recebe eventos só nos controles e no resumo rolável da confirmação. Todos recusam foco e usam o nível `.screenSaver`, para ficar acima das janelas comuns, inclusive em tela cheia.
- A âncora é o vão do notch. Sem recorte, fica no centro, abaixo da barra de menus.
- Com Reduzir Movimento, a queda e a retração viram dissoluções de 160 ms e o cursor vai direto ao destino.

## Confirmação por mouse

- Os controles não têm atalho, ação `AXPress` nem foco de teclado. O botão tem de ser pressionado e solto no mesmo controle.
- São rejeitados eventos sem `CGEvent`, com a marca do agente, ou de fonte diferente de `hidSystemState`. Isso usa metadados do evento e não autentica o hardware.
- Os controles só passam a aceitar clique depois de 0,85 s, para um clique já em curso não acertar uma ação recém-apresentada. O prazo corre desde o pedido.
- Só um pedido de confirmação cria a tela de confirmação, com identificador novo a cada vez. Cancelar, ocultar, substituir, expirar, resumo vazio ou risco bloqueado respondem `false`.
- O detalhe e o resumo passam pelo redator antes de calcular a largura e criar as vistas. Quem chama continua responsável por omitir dados sensíveis.

## Erros

O erro é anunciado ao VoiceOver e exibido em até duas linhas por seis segundos, em português e sem interpolar dados do provedor. Fechar dispensa o aviso sem acionar Parar. Um novo estado ativo ou uma confirmação cancela a expiração anterior. A limpeza normal da sessão preserva o aviso.

## Cursor (`AzougueCursor`)

Usa os pontos globais da acessibilidade. Mantenha uma instância e chame `show(at:)`, `move(to:milliseconds:)` e, na chegada, `click()` ou `typing()`; termine com `hide()`. Os métodos retornam na hora e uma nova animação interrompe a anterior. Chame `show` de novo após reconfigurar monitores. Reduzir Movimento elimina o trajeto de 200 ms.

Falta testar fisicamente entre vários monitores e com Reduzir Movimento ligado.

## Demonstração

`VersaillesApp --demo` roda um ciclo simulado (fala, alvo e envio de e-mail) e encerra. Não abre o microfone, não move o mouse real e não envia nada.
