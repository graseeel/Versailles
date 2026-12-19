# Fase 1b — Le Brun · Dobra

## Como ver

No iMac com o build validado, execute um ciclo na sessão Aqua. O processo termina sozinho.

```sh
versailles-testhost run -- ~/.versailles-build/lebrun/debug/VersaillesApp --demo
```

Sem argumentos, o app fica na barra de menus. Use **Ativar demonstração** para começar, **Parar demonstração** para interromper e **Sair do Versailles** para encerrar. **Preferências…** fica desabilitado nesta fase. O roteiro simula a fala, o alvo e o envio de um e-mail. Não abre o microfone, não move o mouse real e não envia mensagens. A confirmação vence em 3 s no ciclo automático e em 10 s pelo menu. O cancelamento ou a expiração mostra **Interrompido**. A última etapa simula um erro de conexão para demonstrar **Tentar de novo**.

## Decisões de implementação

- `NotchOverlay` implementa `Overlay` no ator principal. A pílula, o realce e o cursor usam painéis sem borda, não ativáveis e transparentes a eventos do mouse. Um quarto painel recebe eventos apenas dentro da cápsula, nos controles e no resumo rolável da confirmação. Todos recusam foco e usam o nível `.screenSaver` para ficar acima das janelas comuns, inclusive em tela cheia.
- A âncora usa o vão entre as áreas superiores do `NSScreen` e o recuo seguro do notch. Sem recorte, usa o centro abaixo da barra de menus. Os pontos de ação seguem a convenção global do contrato. Para posicionar o retângulo no AppKit, subtraímos seu Y máximo do topo da tela primária, sem aplicar a escala Retina. O realce aceita `outline`, `fill` e `pulse`.
- A gota usa em `Canvas` a união suave entre a borda e o círculo do HTML. A animação pode inverter durante a queda. A cápsula usa Liquid Glass no macOS 26 ou superior, material fino no 14 e 15 e fundo opaco com Reduzir Transparência. Reduzir Movimento substitui a queda e a retração por dissoluções de 160 ms, fixa as barras do medidor e posiciona o cursor diretamente no destino.
- Passe `audioLevels: audioInput.level` na criação do overlay. A demonstração alimenta `updateAudioLevel(_:)` com a curva de fala da proposta. Os callbacks locais `onStop` e `onRetry` permitem ao app controlar o roteiro. O ciclo real será integrado em outra fase.
- Os sete ícones template são desenhados com Core Graphics. O ícone do aplicativo foi preservado. O executável SwiftPM com Swift 6.4 incorpora a chave `LSUIElement` na seção Mach-O `__TEXT,__info_plist`. A política `.accessory` também é aplicada na inicialização. Em compiladores anteriores a 6.4, vale apenas a política em tempo de execução. Na montagem de um futuro pacote `.app`, manter a chave no plist do pacote.
- Nenhum arquivo de recurso ou dependência foi adicionado.

## Ressalvas da revisão 1b

1. **Repouso.** A pílula usa `TimelineView` nas transições e em **Pensando** com movimento normal. Depois da transição, **Ouvindo** redesenha apenas quando o RMS muda. As outras fases ficam estáticas. O realce `pulse` faz um único pulso. Ao recolher, removemos as vistas dos painéis e cancelamos o voo do cursor. Em espera ou com o painel oculto não há quadros periódicos da Dobra.
2. **Confirmação por mouse.** Os dois controles recebem eventos diretamente em `NSView`, sem atalho, ação `AXPress` ou foco de teclado. O botão esquerdo deve ser pressionado e solto no mesmo controle. Rejeitamos eventos sem `CGEvent`, com a marca `CGInputMapping.defaultAgentEventTag` (`0x5645_5253_0000_0001`), de fonte diferente de `hidSystemState` ou do próprio processo. Um arrasto inválido cancela o clique. A verificação usa os metadados do evento e não autentica hardware. Atalho global e voz ficam fora do painel, na Fase 2.
3. **Pedido obrigatório.** `show(state: .awaitingConfirmation, detail:)` é ignorado e preserva a apresentação atual. Apenas `requestConfirmation(_:)` cria a confirmação, com um identificador novo a cada apresentação. Cancelamento, ocultação, substituição, expiração, resumo vazio e risco bloqueado devolvem `false`. Conferimos o prazo novamente ao responder.
4. **Privacidade.** Aplicamos `Redactor.redact` ao detalhe e ao resumo antes de calcular a largura e criar as vistas. O resumo mantém a rolagem. A proteção cobre os padrões conhecidos do redator. O chamador continua responsável por omitir dados sensíveis.
5. **Painéis.** A suíte serializada `DobraPanelTests` usa a tag `.requiresAqua` e verifica `launchctl managername`. Os testes usam janelas reais e eventos locais, sem postar cliques na sessão nem mudar as preferências do sistema.

Os controles de confirmação só entram após **0,85 s** para evitar que um clique já em curso acerte uma ação recém-apresentada. A proteção vale também na troca de estado e com Reduzir Movimento, cuja transição dura apenas 160 ms. O prazo corre desde o pedido. Se vencer antes da liberação dos controles, o pedido é negado.

## Validação

Após atualizar contratos e manifesto, executei na cópia de trabalho do iMac com Swift 6.4 e macOS 27.3 os comandos abaixo.

```sh
cd ~/work/versailles-lebrun
swift build --scratch-path ~/.versailles-build/lebrun --jobs 2 --target VersaillesMac -Xswiftc -warnings-as-errors
swift build --scratch-path ~/.versailles-build/lebrun --jobs 2 --target VersaillesApp -Xswiftc -warnings-as-errors
swift test --scratch-path ~/.versailles-build/lebrun --jobs 2 --filter Dobra -Xswiftc -warnings-as-errors
```

Ambos os alvos compilaram sem avisos. Para executar as quatro suítes Dobra em Aqua, usei o auxiliar do SwiftPM e os frameworks do Xcode na área de build autorizada pelo TestHost.

```sh
build="$HOME/.versailles-build/lebrun"
developer=/Applications/Xcode.app/Contents/Developer
platform="$developer/Platforms/MacOSX.platform/Developer"
frameworks="$build/debug/PackageFrameworks"
cp "$developer/Toolchains/XcodeDefault.xctoolchain/usr/libexec/swift/pm/swiftpm-testing-helper" "$build/"
mkdir -p "$frameworks"
ln -sfn "$platform/Library/Frameworks/XCTest.framework" "$frameworks/XCTest.framework"
ln -sfn "$platform/Library/Frameworks/Testing.framework" "$frameworks/Testing.framework"
ln -sfn "$platform/usr/lib/libXCTestSwiftSupport.dylib" "$frameworks/libXCTestSwiftSupport.dylib"
versailles-testhost run -- "$build/swiftpm-testing-helper" \
  --test-bundle-path "$build/debug/VersaillesMacTests.xctest/Contents/MacOS/VersaillesMacTests" \
  --filter Dobra --testing-library swift-testing
```

| Sessão | Aprovados | Pulados | Falhas |
| --- | ---: | ---: | ---: |
| Background | 16 | 5 | 0 |
| Aqua via TestHost | 21 | 0 | 0 |

As suítes cobrem geometria, recorte e tela plana, interrupção da queda, RMS com `FakeAudioInput`, metadados HID e a lógica de confirmação. Em Aqua, verificamos também cinco ciclos de exibição e ocultação com liberação do painel, contagens por estado, foco, texto mascarado, movimento reduzido, pedido obrigatório, atraso de segurança, expiração e rejeição de cliques sintéticos em **Confirmar** e **Cancelar**.

### CPU em espera

Executei `versailles-testhost run -- ~/.versailles-build/lebrun/debug/VersaillesApp --demo-idle`. Esse modo mostra a pílula em espera por 20 s e encerra. Com um painel visível e sem foco, colhi dez amostras de `ps -p "$pid" -o etime,%cpu,time` a intervalos de um segundo, do segundo 8 ao 17. Todas indicaram **0,0% de CPU** para o processo do app. O tempo de CPU acumulado permaneceu em **0,17 s** na resolução do `ps`. A medição exclui a abertura e a retração.

### Demonstração completa

No TestHost, a execução automática terminou com código 0. Os logs registraram `LSUIElement=true`, `accessory=true` e `template=true` nos sete estados. Em todas as amostras com janelas, `nonactivating=true`, `focus=false` e `active=false`.

| Amostra | Painéis visíveis | Painéis que recebem cliques |
| --- | ---: | ---: |
| Em espera | 1 | 0 |
| Ouvindo | 2 | 1 |
| Agindo com realce e cursor | 4 | 1 |
| Confirmação | 2 | 1 |
| Erro | 2 | 1 |
| Após recolher | 0 | 0 |

A confirmação expirou sem intervenção e registrou `confirmed=false`.

## Limites e participação do Gabriel

O TestHost do iMac já tinha as permissões concedidas. Nenhuma captura foi feita. Para a revisão manual, Gabriel pode abrir a demonstração pelo menu, testar **Confirmar** e **Cancelar** com o mouse físico em ciclos separados e conferir a gota em um Mac com notch, o realce e o cursor. A suíte automatizada verifica a geometria e os filtros de entrada. O clique físico e a aparência no recorte real seguem pendentes.

## Pedidos de contrato

Nenhuma alteração em `Package.swift` ou nos protocolos portáteis. Na revisão da Fase 2, o orquestrador aprovou uma variante exclusiva do Mac em `CGEventInputDriver` para expor a posição global do evento de clique. O Bontemps é o responsável pelo driver.

## Atualização da composição na Fase 2

O filtro de interrupção da Dobra usa o ponto do evento que iniciou o clique e mantém a validação física do controle. A ponte de entrada, as demais decisões da revisão, as limitações do gate atual e os locais exatos de substituição estão nas [notas da composição](../notas-2/lebrun.md#trocas-para-a-próxima-rodada).
