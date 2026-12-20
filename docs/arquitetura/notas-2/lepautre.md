# Azougue no onboarding e no HUD

A marca em `Overlay/AzougueStateMark.swift` usa as curvas de `mercuryClip` do SVG aprovado. O cursor vem de `AzougueArt`. Os nomes DobraRibbon e DobraPointer continuam como adaptadores para o HUD e o editor de invocação. Os ícones de controles mantêm símbolos do sistema sobre metal escuro com aro polido. O painel conserva o Liquid Glass e o fundo opaco alternativo.

No fechamento, o painel se contrai e a gota se alonga até desaparecer na borda. SetupGeometry usa o intervalo entre as áreas auxiliares da tela ou a abscissa central da tela atual. Reduzir Movimento usa a transição de opacidade de ShellWindow. Com VoiceOver, a conclusão aguarda fechamento manual.

## Ligação para Desportes

Em `Overlay/DobraPill.swift`, dentro de `face(time:)`, troque a chamada `mark(time: time)` e sua sombra azul por `AzougueStateMark(state: state, level: signals.level)`. Preserve o espaçamento à direita. O componente ocupa 32 × 32 pontos. Remova o antigo método privado `mark(time:)` e seu auxiliar de símbolo se ficar sem uso. Mantenha o rótulo da pílula e oculte o glifo do VoiceOver apenas onde o estado já é anunciado. Se o tema aplicar redução de movimento própria, passe-a também ao componente. O nível já normalizado vai de zero a um. A animação de pensamento pausa com Reduzir Movimento. Os sete fundos são opacos.

A prancha autônoma fica em `~/versailles-data/lepautre/prancha.html`. As sete páginas usam NSHostingView com dados simulados. Os quadros ampliam a chegada ao recorte em fundo sintético. Os estados são renderizados isoladamente. Falta a validação física em tela com recorte, com VoiceOver e com as preferências de acessibilidade do sistema alternadas.

A apresentação segue o isolamento de interface descrito em [Concorrência no Swift](https://docs.swift.org/swift-book/documentation/the-swift-programming-language/concurrency/). A trajetória usa o relógio da apresentação existente.

## Verificação

Swift 6.4 com Xcode no iMac. Na seleção AppShellTests e DobraTests houve uma falha entre 85 testes listados. O executor pulou 20 por exigirem Aqua. A seleção final de 23 terminou sem falhas, com 7 testes pulados pelo mesmo motivo. A sessão atual é Background. A prancha foi conferida separadamente via NSHostingView. O teste `successiveSessionsResubscribeToUserInputAndRestartAudio` falhou na linha 312 nas duas sessões, inclusive em série. A execução isolada com todos os arquivos originais e sem o componente novo reproduziu a mesma falha. O teste esperava o estado interrompido após um clique simulado. O código de sessão ficou intacto.
