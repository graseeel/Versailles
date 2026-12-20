# Le Brun · Composição do Versailles no macOS

## Como usar

O executável fica na barra de menus. Na primeira abertura, a janela Dobra apresenta as boas-vindas, as permissões, a voz, os provedores e o teste final. A configuração é retomada por `OnboardingFlow.restoreIfPresent()`. Antes de concluir, **Ajustes…** reabre a etapa atual. Depois de concluir, abre as abas de provedores, voz, atalho e permissões.

- **⌥Espaço** ativa a escuta. Pressionar de novo interrompe a sessão. Quem pulou a voz recebe o campo de texto. **Digitar comando…** também está disponível no menu.
- Para mudar a combinação, escreva, por exemplo, `Command+Shift+V` e clique em **Aplicar**. O registro exclusivo usa `RegisterEventHotKey` e dispara ao soltar a tecla, sem repetição. Exige Option, Control ou Command, preserva Esc para interrupção e usa as posições ANSI de `CGInputMapping`. Tenta registrar o novo atalho antes de soltar o anterior. Em combinações longas usa as abreviações aceitas pelo fluxo. O atalho em si dispensa Monitoramento de Entrada.
- **Ativar demonstração** conserva a simulação visual. **Teste local · abrir Calculadora** faz um turno real com o comando fixo, sem microfone, chaves ou rede. No onboarding, **Concluir** depende de um atalho registrado e de uma nova ação bem-sucedida da Calculadora no diário.
- O modo silencioso desativa a fala de saída. A opção de usar só o FastPath controla a decisão. A transcrição em nuvem é uma escolha separada e requer o provedor de voz ativo, com chave. Não há troca automática do Apple Speech para a nuvem.

## Arquivos e composição

- `Sources/VersaillesApp/AppComposition.swift` instancia os adaptadores Mac, as fábricas Jev, Gemini Decision e Apple, o transporte, as janelas, o atalho e o HUD. `MenuController.swift` usa os estados do barramento, liga as ações do menu e mantém os modos de demonstração. `main.swift` inclui as descrições de uso do microfone e do reconhecimento de fala junto de `LSUIElement` no executável SwiftPM com Swift 6.4. Um futuro pacote .app também precisa dessas chaves no Info.plist.
- Em `Sources/VersaillesMac/AppShell/`, `SessionAssembly.swift` aceita portas reais ou fakes, compartilha o leitor AX com o executor e compõe observação, voz, gate, diário, barramento e coordenador. A sessão inicia o monitor de entrada somente depois de conferir as permissões. Se o monitor real não iniciar, o turno é recusado. Cada acionamento cria novas assinaturas e a parada encerra o áudio e a observação. Um pedido do planejador em turno de texto não reabre o microfone.
- O roteador do Colbert chegou durante a integração. `InvokedRouter` usa `TurnRouterEngine` com sessão explicitamente aberta pelo usuário e oferece a continuação pelo planejador do Le Vau. O registro escolhe provedores por capacidade e prioridade. A demonstração e o modo local passam um registro vazio ao roteador. Os nomes “Calculadora” e “Calculator” viram o identificador `com.apple.calculator` na configuração do FastPath.
- A composição retém o `ScreenObserver` do Le Nôtre em `screenObserver`, expõe `DetailedObserver` em `detailedObserver` e aceita um `Observer` injetado apenas em testes. Nenhum caminho usa mais o `ShellObserver`, que foi removido. A instância padrão compartilha o leitor AX com o executor. O coordenador consome o protocolo único `DetailedObserver`, de onde recebe a geração e os metadados de cada observação. Os metadados de dono e foco sobrevivem à remoção dos controles próprios na árvore enviada ao planejador. O observador invalida as referências anteriores à ação e exclui as janelas próprias da captura.
- Cada chamada de `makeSession` cria um `SafetyStepGate(taintTracker:ownProcessIdentity:)` do Vauban com seu próprio `TaintTracker`. O `SafetyGateAdapter` provisório não existe mais.
- `SessionGateEnrichment.swift` implementa `StepGateContextEnrichmentProvider` e é entregue ao coordenador em `gateContextEnrichmentProvider`. Lê a área de transferência apenas num atalho de colar, classifica o texto em memória (segredo, número de cartão, sintaxe de shell, tamanho) e não guarda o conteúdo. Apps de mensagem marcam o fluxo `messaging`. Os fatos só endurecem o gate: o que a composição não sabe fica `nil`. Probabilidade de injeção, URL da página e entrada efetiva continuam ausentes; uma entrada efetiva estimada enfraqueceria `reconstructedInput`. O diário pertence à composição e pode atravessar sessões. O gate e o observador conhecem o PID atual, o identificador do pacote em execução, quando presente, `dev.versailles.app` e `dev.versailles.testhost`. A barra, o HUD, a confirmação e os ajustes rodam no mesmo processo do app.
- `GlobalShortcut.swift` encapsula o Carbon. `ShellWindow.swift`, `ProviderList.swift` e `ShellModel.swift` apresentam a lógica do Racine. O campo seguro é descartado ao fechar a janela. A chave segue para `SecretStore` no Keychain. Os arquivos de configuração e progresso usam os stores do Runtime. Só a preferência de silêncio fica em UserDefaults. **Testar conexão** salva alterações indicadas no painel e verifica a montagem local do provedor selecionado. Não atesta autenticação nem disponibilidade do servidor.
- O HUD mantém o atraso de 0,85 s para exibir os controles de confirmação. A aprovação continua exigindo o botão físico pressionado e solto no mesmo controle, com a filtragem de eventos da Fase 1b.

## Troca das pontes na Fase 2

- **Privacidade.** `InvokedRouter.externalSnapshot` mantém uma segunda filtragem na saída, inclusive para observadores injetados. Descarta a árvore inteira se o app em primeiro plano é próprio. Em árvores mistas, remove controles próprios, descendentes e referências de foco que apontem para eles. Suprime também o valor de campos seguros. A filtragem de AX não mascara pixels de outros apps.
- **Roteamento.** O coordenador já repassa `PreparedRoute`. A especulação devolve o pedido preparado sem acionar o provedor. A rota final usa `sessionOpen` e o histórico do contexto. Em decisão visual o lote inclui uma única evidência `screen_img` e a pergunta `target_box`. Provedores sem `.imageInput` ou sem `.decisionBox` ficam com a decisão textual.
- **Ajustes.** `ShellModel.save` respeita o resultado de `OnboardingFlow.saveAPIKey`. A chave de decisão habilitada desliga o modo só FastPath e a escolha sobrevive à reabertura. Uma chave apenas de voz preserva o modo local.
- **Resultado (R3).** `TurnCompletion` assina os tempos antes de iniciar texto, escuta ou demonstração. Exige `turnFinished` com detalhe `done` e pelo menos um `actionFinished` bem-sucedido do mesmo turno. Uma ação que falhou invalida o resultado. Um planejador que devolve apenas `done` conta como nada feito. A espera pelos eventos já produzidos é limitada a 250 ms. A Calculadora exige também uma nova entrada de sucesso no diário.
- **Mouse (R4 e R5).** A ponte `SessionMouseDown` saiu, junto com o tap próprio e a fonte de run loop. `SessionMouseDown.swift` mantém o nome para a entrega sem `--delete`, mas agora só assina `CGEventInputDriver.userActivityWithMouseDownPoint`, do Bontemps, que traz o ponto do próprio `CGEvent`, e repassa `event.portable` ao coordenador depois de `acceptsInput`. O tap e a fonte pertencem ao driver: nascem com o primeiro assinante e saem com o último. Se o Monitoramento de Entrada não estiver ativo, `makeSession` falha e a assinatura é descartada, o que remove o tap. Se a sessão for descartada sem `start()`, o fim do fluxo também remove o tap. Fakes continuam usando o fluxo portátil.
- **Frame da imagem.** O `ScreenObserver` preenche `imageFrameInPoints` com o mesmo `ScreenFrame` da imagem. O coordenador o repassa em `RoutingContext.screenImageFrameInPoints`, e `InvokedRouter` o entrega ao motor em `RouterSessionContext`. Sem frame, a caixa normalizada não vira clique. O teste usa uma tela com origem em x = −1200.
- **Geração do plano.** A rota inicial e `continuePlanner` passam a `StreamingPlanParser.parse` a geração da observação usada no prompt. Sem geração, vai o marcador `0`, que o gate trata como não verificável.
- **Imagem por capacidade.** O motor do Colbert já filtra a imagem na decisão, no planejador e no fallback. As pontes `DecisionWithImage` e `GeneratorWithImage` foram removidas. Na continuação do planejador, que é da composição, a imagem só vai para gerador com `.imageInput`.

### Pendências

- O `TurnRouter` próprio do `TurnRouterEngine` ainda passa `screenImageFrameInPoints: nil` (`TODO(port)` do Colbert). A composição não usa esse caminho: `InvokedRouter` repassa o frame.
- A composição não fornece classificador de injeção nem URL da página ativa. Os dois dependem de peças que ainda não existem.
- Os testes de transcrição por arquivo do Lully falham no macmini porque falta a gravação `~/versailles-data/lully/audio/pt01_v1.wav`. Não fazem parte desta área.

## Permissões e revisão manual

O retorno ao primeiro plano atualiza os estados. **Abrir Ajustes** usa os links do Vauban. **Solicitar** chama a API do sistema por ação explícita nos casos de estado desconhecido ou ainda não determinado. Nenhum controle aprova o pedido.

O app precisa de Acessibilidade, Gravação de Tela e Monitoramento de Entrada para o ciclo interrompível. No macOS 27.3, use **Privacidade e Segurança → Ignorar Proteção do Sistema e dos Apps** para controle de apps comuns. Do 27.0 ao 27.2, procure **Controle de Dispositivo e Acesso a Dados**. No 26 ou anterior, procure **Acessibilidade**. O link de controle nessas versões é `x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?Privacy_Accessibility`. Os outros destinos usam `Privacy_ScreenCapture`, `Privacy_ListenEvent`, `Privacy_Microphone` e `Privacy_SpeechRecognition`.

Gabriel precisa conceder as permissões ao app quando executado fora do TestHost. Para validar com voz real, conceder também Microfone e, para Apple Speech, Reconhecimento de Fala. Testar ⌥Espaço, ditado, interrupção, áudio de saída e uma confirmação com mouse físico. A validação de BYOK no Keychain real depende de uma identidade de assinatura com acesso ao chaveiro de proteção de dados e de uma chave inserida pelo usuário. Nesta rodada, voz e credenciais foram testadas com fakes. Nenhuma chave real foi usada.

## Validação no macmini

Cópia em `~/work/versailles-lebrun`, Xcode 27.2, com Core, Loop, Routing, Observation, Safety, Planner e Input trazidos da pasta sincronizada. Os alvos VersaillesMac, VersaillesApp e VersaillesMacTests compilaram com avisos tratados como erros.

```sh
cd ~/work/versailles-lebrun
build="$HOME/.versailles-build/lebrun"
for target in VersaillesMac VersaillesApp VersaillesMacTests; do
  swift build --scratch-path "$build" --jobs 2 --target "$target" -Xswiftc -warnings-as-errors
done
swift test --scratch-path "$build" --jobs 2 --filter 'AppShell|Dobra' -Xswiftc -warnings-as-errors
~/.local/bin/versailles-testhost run -- "$build/swiftpm-testing-helper" \
  --test-bundle-path "$build/debug/VersaillesMacTests.xctest/Contents/MacOS/VersaillesMacTests" \
  --filter 'AppShell|Dobra' --testing-library swift-testing
~/.local/bin/versailles-testhost run -- "$build/debug/VersaillesApp" --demo-fastpath
~/.local/bin/versailles-testhost run -- "$build/debug/VersaillesApp" --demo
```

| Ambiente | Passaram | Pulados | Falhas |
| --- | ---: | ---: | ---: |
| Background | 40 | 13 | 0 |
| Aqua pelo TestHost | 53 | 0 | 0 |
| Captura de tela em Aqua (`Screen/`) | 13 | 0 | 0 |

O TestHost do macmini agora tem as quatro permissões. Os três testes reais do ScreenCaptureKit rodaram sem pular, assim como a captura real do microfone. Na mesma execução, os testes do Lully com arquivo de áudio falharam por falta da gravação, como descrito nas pendências.

Testes novos desta rodada: o observador padrão é o `ScreenObserver` e entrega geração e metadados; colar com segredo na área de transferência é bloqueado mesmo com o overlay aprovando; colar número de cartão ou texto comum pede confirmação; a área de transferência só é lida no atalho de colar; apps de mensagem marcam `messaging`. Continuam válidos os testes de R6: provedor sem `.imageInput` não recebe imagem, e `type` sem alvo em campo seguro focado é bloqueado pelo gate oficial.

As demonstrações registraram `Dobra FastPath calculator=true` e a simulação terminou com a confirmação expirada e nenhum painel visível.

## Pedidos de contrato

Nenhuma alteração nos contratos congelados. O orquestrador aprovou a variante de entrada exclusiva do Mac com posição global do clique. A implementação do driver cabe ao Bontemps.

## Rodada 3 — ressalvas da Sévigné (iMac)

Atendidos os itens da seção "Re-revisão 2 (Sévigné)" em `~/versailles-briefs/revisao-f2-app.md`:

- **Achado 3 (R6), campos seguros e ocultos em `InvokedRouter.externalSnapshot` (`SessionAssembly.swift`).** A função agora aceita `metadata: ObservationMetadata? = nil`, une `metadata.secureElementIDs`, `metadata.hiddenValueElementIDs` e `metadata.focusedElement?.id ?? snapshot.focusedElement` (quando `focusedElementIsSecure`) ao teste de `SurfaceClassifier.isSecureTextField`, e omite `placeholder` e `help` além de `value`. Quando o Bontemps expuser `observationMetadata` em `RoutingContext`, o `InvokedRouter` deve repassá-lo tanto para `externalSnapshot` quanto para `RouterSessionContext`.
- **Achado 2, gatilhos e ponto único de clipboard (`SessionGateEnrichment.swift`).** O gatilho deixou de olhar apenas `press cmd+v` e agora também lê a área de transferência para ações `AXPaste`/`AXPasteAndMatchStyle` (e variantes `paste`/`paste:`) e cliques/ações em itens de menu `"Colar"`/`"Paste"` (incluindo `"Colar…"`, `"Paste and Match Style"` e variantes normalizadas sem acento) ou controles que declarem ação AX de colar. A API pública única de classificação de clipboard do Vauban ainda não havia chegado em `~/Developer/Versailles/Sources/VersaillesCore/Safety/` durante esta rodada; o método `SessionGateEnrichment.assess(_:)` ficou marcado como ponto único de substituição. Observação para o Vauban: `AbsoluteBlockDetector` e `RiskClassifier` hoje só avaliam `clipboard` em `press cmd+v`; quando ampliar para `AXPaste`/menu, o enriquecimento já estará entregue.
- **Info, alinhamento de `ShellIdentity` (`SessionAssembly.swift`).** Removido o prefixo genérico `"dev.versailles"` de `ShellIdentity.agent.bundleIDPrefixes`, que agora usa exatamente `bundles.sorted()` (`dev.versailles.app`, `dev.versailles.testhost` e `Bundle.main.bundleIdentifier`, quando presente), a mesma lista passada ao `ScreenObserver`. Permanece apenas a diferença estrutural entre os alvos externos: `AgentProcessIdentity.matches` aplica prefixo por limite de ponto (e `processNames`), enquanto `ObservationMetadataExtractor.isOwnVersailles` aplica igualdade exata.
- **Achado 5, testes permanentes em `AppShellTests.swift`.**
  - `tccAndPrivilegedDialogsAreBlockedEvenWithApprovingOverlay` (`com.apple.tcc.authorizationpromptservice`, `com.apple.UserNotificationCenter`, `com.apple.SecurityAgent`, com overlay aprovador).
  - `maliciousOpenURLIsBlockedEvenWithApprovingOverlay` (`javascript:alert(1)` e URL com token `sk-ant-…`, com overlay aprovador).
  - `screenTextTaintsSessionAndRequiresConfirmationForLowRiskStep` (mesmo `move 10,10` sem texto executa direto; com `AXStaticText`, exige confirmação `.low` e não executa).
  - `defaultObserverIsTheOfficialScreenObserverAndFeedsTheCoordinator` agora passa pelo `SessionCoordinator` real, validando geração propagada (`confirmation.step.provenance?.snapshotGeneration > 0`), snapshot no gerador e taint vindo da observação padrão.
  - `decisionBoxUsesGlobalFrameAndNeverClicksWithoutGeometry` (caso sem frame em sessão completa via `ImageWithoutFrameObserver`) e `decisionBoxRejectsInvalidBoxesInFullSession` (`oob`, `inverted` e `nan` em sessão completa).
  - `inputDriverTapStartsLazilyAndStopsOnDiscardOrStop` (em Aqua, `AppShellPanelTests`): descarte após `makeSession` sem `start()` (R5) e duas sessões sequenciais `start → stop` com `CGEventInputDriver` real.
  - Também cobertos: remoção de `value`/`placeholder`/`help` em `externalSnapshot` (com `metadata.hiddenValueElementIDs` e `SurfaceClassifier`), não-bloqueio de `dev.versailles.other` e novos gatilhos de colar em `SessionGateEnrichment`.

### Achado lateral para o Vauban (fora do escopo do Le Brun)

Durante a escrita do teste de diálogos TCC/privilegiados, apareceu uma lacuna real em `Sources/VersaillesRuntime/Safety/SurfaceClassifier.swift`: `securityDialogBundlePrefixes` lista `"com.apple.security"` com correspondência por limite de ponto, que **não** casa `"com.apple.securityagent"`. Se `AppRef.name` não for `"SecurityAgent"` (por exemplo, nome vazio ou localizado), `isSystemSecurityDialog` devolve `false` e o clique é apenas confirmado em vez de bloqueado. O teste passa os nomes reais dos processos do macOS (`AuthorizationPromptService`, `UserNotificationCenter`, `SecurityAgent`) e não tocou em `SurfaceClassifier.swift`.

### Validação no iMac (rodada 3)

Cópia limpa em `~/work/versailles-lebrun/`, build em `~/.versailles-build/lebrun` com `--jobs 2` e `-Xswiftc -warnings-as-errors`, `sh scripts/check-portable.sh` verde.

| Ambiente | Passaram | Pulados | Falhas |
| --- | ---: | ---: | ---: |
| Background (`AppShell\|Dobra`) | 47 | 12 | 0 |
| Aqua pelo TestHost (`AppShell\|Dobra`) | 59 | 0 | 0 |

As três compilações (`VersaillesMac`, `VersaillesApp`, `VersaillesMacTests`) concluíram sem avisos. As duas demos via TestHost encerraram com código 0: `--demo-fastpath` imprimiu `Dobra FastPath calculator=true` (Calculadora encerrada ao final) e `--demo` registrou `accessory=true LSUIElement=true`, `template=true` em todos os 7 estados, `nonactivating=true focus=false active=false` em todos os painéis visíveis, `confirmed=false simulated=true` e `panels=0 interactive=0` ao recolher.

### Pendência mantida

- Troca de `SessionGateEnrichment.assess(_:)` pela API pública única de classificação de clipboard do Vauban quando ela chegar em `VersaillesCore`.
- Repasse de `context.observationMetadata` pelo `InvokedRouter` quando o Bontemps o adicionar em `RoutingContext`.
- Validação manual pelo Gabriel (clique físico em monitor secundário, voz real, Keychain assinado).

## Rodada 4 — ressalvas da re-revisão 3 da Sévigné (iMac)

Atendidos os itens do briefing `~/versailles-briefs/lebrun-app-r4.md` (seção "Re-revisão 3 (Sévigné)" em `~/versailles-briefs/revisao-f2-app.md`):

- **Achado 1 (importante), repasse de `context.observationMetadata` em `InvokedRouter` (`SessionAssembly.swift`).** Com `RoutingContext.observationMetadata` já sincronizado (Bontemps, rodada 5: `Sources/VersaillesRuntime/Loop/LoopPorts.swift:89`), as três chamadas a `Self.externalSnapshot` em `speculate`, `route` e `continuePlanner` agora passam `metadata: context.observationMetadata`, e o `RouterSessionContext` montado em `route` recebe `observationMetadata: context.observationMetadata`.
  - Novo teste pela composição real (`SessionAssembly` → `SessionCoordinator` → `InvokedRouter` → `DecisionBatchBuilder` e `StreamingPlanParser`/`PlannerPromptBuilder`): `observationMetadataPreventsLeaksInRouteDecisionAndContinuePlanner(kind:)` (`"secure"` e `"hidden"`), com dois `AXTextField` neutros (um com rótulo `"Obs"` e outro sem `label`/`title` para que o `DecisionBatchBuilder` tente usar `placeholder`) marcados apenas por `ObservationMetadata`, via `MetadataOnlyDetailedObserver`. Confirma que `value`, `placeholder` e `help` não vazam para o lote de decisão, para o gerador em `route`, para o gerador em `continuePlanner` nem para `speculate`.
  - Mutação confirmada na cópia (removendo os quatro repasses de `context.observationMetadata` em `SessionAssembly.swift` e restaurando em seguida): o teste falhou com **24 asserções** nos dois casos (`"secure"` e `"hidden"`), detectando vazamento de `META_PLACEHOLDER`/`META_PLACEHOLDER_2` no lote de decisão e em `speculate`, e de `META_VAL`/`META_PLACEHOLDER`/`META_VAL_2`/`META_PLACEHOLDER_2` no gerador em `route` e em `continuePlanner`.
- **Achado 4 (menor), variantes de rótulos pt-BR e sufixos de atalho em `SessionGateEnrichment.swift`.** Adicionados `"colar e ajustar estilo"` e `"colar e combinar estilo"` a `pasteMenuLabels`. A nova `normalizeMenuLabel(_:)` também remove sufixos de atalho de teclado no fim do rótulo (ex.: `"⌘V"`, `"⌥⇧⌘V"`, `"(⌘V)"`) e reticências antes/depois do sufixo. Coberto por `pasteMenuLabelsAndShortcutSuffixesTriggerClipboardRead(title:shouldRead:)` com 10 casos: `"Colar e Ajustar Estilo"`, `"Colar e Combinar Estilo"`, `"Colar ⌘V"`, `"Paste ⌘V"`, `"Colar… ⌘V"`, `"Colar (⌘V)"`, `"Colar e Ajustar Estilo ⌥⇧⌘V"`, `"Paste and Match Style ⌥⇧⌘V"` (acionam leitura) e `"Pasta ⌘V"`, `"Colar imagem"` (não acionam).
- **Achado 5 (menor), registro de cobertura.** A propagação de `snapshotGeneration` em `continuePlanner` está coberta por `initialAndContinuedPlansUseTheirOwnSnapshotGenerations` (enquanto `defaultObserverIsTheOfficialScreenObserverAndFeedsTheCoordinator` cobre a rota inicial). O caminho real de `ObservationMetadata` (pela composição completa, além do teste direto de `externalSnapshot`) agora está coberto por `observationMetadataPreventsLeaksInRouteDecisionAndContinuePlanner(kind:)`.

### Validação no iMac (rodada 4)

Cópia em `~/work/versailles-lebrun/`, build em `~/.versailles-build/lebrun` com `--jobs 2` e `-Xswiftc -warnings-as-errors`, `sh scripts/check-portable.sh` verde (`portable targets have no forbidden imports or unallowlisted traps`).

| Ambiente | Passaram | Pulados | Falhas |
| --- | ---: | ---: | ---: |
| Background (`AppShell\|Dobra`) | 49 | 12 | 0 |
| Aqua pelo TestHost (`AppShell\|Dobra`) | 61 | 0 | 0 |

Build completo (`swift build --build-tests`) sem avisos.

### Pendência mantida

- Troca de `SessionGateEnrichment.assess(_:)` pela API pública única de classificação de clipboard do Vauban quando ela chegar em `VersaillesCore` (fora do escopo desta rodada).
- Validação manual pelo Gabriel (clique físico em monitor secundário, voz real, Keychain assinado).

## Rodada 5 — troca do detector de área de transferência pelo `ClipboardClassifier` (iMac)

Atendidos os itens do briefing `~/versailles-briefs/lebrun-clipboard.md`:

- **Ponto único de classificação (`SessionGateEnrichment.swift`).** `assess(_:)` agora delega diretamente para `ClipboardClassifier.classify(_:)` (entregue pelo Vauban em `Sources/VersaillesCore/Safety/ClipboardClassifier.swift`), mapeando `isEmpty`, `textLength`, `containsSecret` e `containsSensitiveData` (`containsSecret || containsPaymentCard`). Nenhuma regra local de cartão, segredo, tamanho ou vazio permaneceu duplicada; apenas os marcadores de sintaxe de shell (`shellMarkers`) continuam locais, conforme o contrato da API do Vauban. O texto bruto continua sem ser retido.
- **Gatilhos de colar preservados.** Nenhuma alteração em `isPasteAction`, `pasteActionIdentifiers`, `pasteMenuLabels`, `normalizeMenuLabel` ou `isPasteControl` (⌘V, `AXPaste`, `AXPasteAndMatchStyle`, menus Colar/Paste, variantes pt-BR e sufixos de atalho da rodada 4).
- **Testes das evasões pelo enriquecimento real (`AppShellTests.swift`).**
  - Novo `pasteDetectsClipboardEvasionsThroughRealEnrichment(caseName:clipboard:expectedSecret:)` com `card-dot` (`"4111.1111.1111.1111"`), `card-prefix-digits` (`"123 4111 1111 1111 1111"`) e `secret-zwsp` (`"sk\u{200B}-ant-0123456789abcdef"`), passando pelo `SessionGateEnrichment` real e pelo `SessionCoordinator`/`SafetyStepGate` completos.
  - Novo helper `focusedTextFieldSnapshot()` (campo `AXTextField` focado não seguro) usado tanto no novo teste quanto em `pasteIsClassifiedByTheSessionEnrichment`: sem foco conhecido, o `RiskClassifier` já escalava colar texto comum para `.high`, mascarando regressões na detecção de cartão. Com foco conhecido, texto comum fica em `.medium`, cartões sobem para `.high` e segredos (inclusive com ZWSP) bloqueiam com `.safety` mesmo com o overlay aprovando.
  - `pasteIsClassifiedByTheSessionEnrichment` foi atualizado para conferir o mapeamento unificado `containsSensitiveData` da API do Vauban (segredo também marca `containsSensitiveData == true`) e os riscos exatos (`.high` para cartão, `.medium` para nota curta).
  - **Mutação verificada:** revertendo temporariamente `assess(_:)` ao detector local antigo e rodando `pasteDetectsClipboardEvasionsThroughRealEnrichment|pasteIsClassifiedByTheSessionEnrichment`, os dois testes falharam com **11 asserções** (10 no teste de evasões: `card-dot` e `card-prefix-digits` perderam `containsSensitiveData` e caíram de `.high` para `.medium`; `secret-zwsp` perdeu `containsSecret`/`containsSensitiveData` e deixou de bloquear, chegando a apresentar confirmações `.medium`; 1 no teste base de `secret`). Em seguida o arquivo foi restaurado e os testes voltaram a passar.

### Validação no iMac (rodada 5)

Cópia em `~/work/versailles-lebrun/`, build em `~/.versailles-build/lebrun` com `--jobs 2` e `-Xswiftc -warnings-as-errors`, `sh scripts/check-portable.sh` verde (`portable targets have no forbidden imports or unallowlisted traps`).

| Ambiente | Passaram | Pulados | Falhas |
| --- | ---: | ---: | ---: |
| Background (`AppShell\|Dobra`) | 50 | 12 | 0 |
| Aqua pelo TestHost (`AppShell\|Dobra`) | 62 | 0 | 0 |

Build completo (`swift build --build-tests --scratch-path ~/.versailles-build/lebrun --jobs 2 -Xswiftc -warnings-as-errors`) concluído sem avisos em 66,94 s. Após a restauração da mutação, rebuild incremental de `VersaillesMacTests` (2,61 s) e reexecução dos testes de colar verdes (2/2 testes, 6/6 casos).

### Pendência mantida

- Validação manual pelo Gabriel (clique físico em monitor secundário, voz real, Keychain assinado).

## Maré · onboarding nativo da v2

A referência aprovada é [onboarding-v2](../../design/propostas/lebrun-astra/onboarding-v2/README.md). A primeira execução mostra a flecha reta se dobrando em V, a entrada no notch ou no centro da barra e a gota se abrindo no painel. A abertura dura cerca de 4,53 s. Clique ou Esc conclui a abertura. Para rever sem perder o progresso, inicie o executável do pacote com `VERSAILLES_REPLAY_ONBOARDING=1`. Ao fim do voo aparece a etapa salva. Reduzir Movimento troca o voo por uma transição de opacidade.

### Janela e etapas

- O painel sem título ocupa 864 × 554 pontos ou menos em telas pequenas. O estágio temporário do voo usa a área visível da tela. O painel volta ao retângulo de destino e o host não deriva o tamanho do conteúdo. Cabeçalho e ações ficam fora da rolagem. O arraste pelo cabeçalho e o fechamento por teclado continuam disponíveis.
- O calendário vira de quinta para sexta e o relógio muda para 10h. As permissões preenchem o anel conforme o estado real. A onda responde ao sinal local apenas com autorização do microfone e um clique em **Testar microfone**. Perder a janela ativa ou sair da etapa encerra a prévia.
- As teclas respondem ao atalho registrado. **Ir ao teste** e **Voltar** alternam duas vistas da etapa `shortcutAndDemo`. O FastPath abre a Calculadora real. Só após sucesso a ilustração faz 6 × 7, sem enviar teclas à Calculadora. **Concluir** mantém as condições do Runtime. Depois do selo a janela volta à barra. Com VoiceOver, o fechamento é manual.
- Controles de vidro usam estilos SwiftUI, foco de teclado e rótulos de acessibilidade. Reduzir Transparência usa fundo sólido. A trilha opcional e a paisagem de demonstração ficaram no HTML. O app usa a Mesa e o material do sistema.

### Vidro e empacotamento para o Mansart

- Por autorização do orquestrador, a única mudança em `Package.swift` é o `exclude` de `AppShell/Shaders/Mare.metal` no alvo VersaillesMac. O script `scripts/package-app.sh` verifica se `xcrun metal` e `xcrun metallib` executam, compila a fonte e inclui `Contents/Resources/Mare.metallib` antes da assinatura. Se as ferramentas faltarem, avisa como instalar com `xcodebuild -downloadComponent MetalToolchain` e continua. O binário gerado fica fora do repositório.
- `MareOptics` busca a biblioteca em `Bundle.main` e confere a função antes de usar `ShaderLibrary(url:)`. O `layerEffect` desloca os três canais da arte local na borda e calcula o reflexo pela posição do ponteiro. O fundo real é responsabilidade do Liquid Glass no macOS 26+ ou do material no 14 e 15. Sem biblioteca, inclusive via SwiftPM, o contorno e o material continuam presentes. Nenhuma captura da Mesa é usada pelo shader.

### Provedores e voz

- A interface usa `groupedForUI()`, `move(providerID:toIndex:)`, principal e reservas por função, arraste, setas e ajuste acessível. O botão **+** oferece QuebraGalho nos dois formatos e os compatíveis com OpenAI e Anthropic. Os presets vêm da configuração real. A consulta de modelos é explícita e aceita edição manual. Um endereço novo só recebe a chave do próprio rascunho.
- O teste local do Jev usa a verificação offline do fluxo. Só **Testar com chamada real (pode custar centavos)** invoca `testProviderWithRealCall`, que delega a `testJevWithRealCall`. Os outros provedores usam os relatórios em português do Runtime.
- O cartão do Parakeet Ultra observa o gerenciador do Lully. **Baixar (630 MB)** é explícito, com progresso, cancelamento e retomada de parciais. O tamanho arredonda a estimativa em bytes para a dezena de MB. Em Ajustes → Voz, escolha outra voz antes de remover o modelo selecionado. A atribuição vem de `ParakeetModelAttribution.displayText`.
- **Usar** exige o modelo pronto. A primeira inferência carrega o Core ML. A preparação chama `warmUp()` no mesmo provedor usado nas sessões reais. O cartão mostra **Preparando o modelo…**, indicador indeterminado e a estimativa de cerca de 20 s. Não usa o microfone. A escolha é enviada a `selectSpeechEngine` depois do preparo. O Runtime consulta a disponibilidade pelo mesmo gerenciador. Após o descarregamento por inatividade do provedor pode haver nova latência na primeira fala.

### Textos

`OnboardingStrings.swift` ficou intacto. Na apresentação em português, os títulos de boas-vindas e conclusão ganharam ponto final. A abertura divide a explicação em “Fale ou digite um pedido. O Versailles vê sua tela e age por você.”, lembrete de confirmação e interrupção por voz, mouse e Esc duas vezes. “Voz” aparece como “Sua voz.”. O texto de provedores resume a escolha entre chave do Jev ou Gemini Decision e modo local, com texto e voz opcionais. “Atalho e teste final” se apresenta como “Atalho” e “Teste final”, com instrução para pressionar as teclas, ação “Ir ao teste” e explicação do teste local sem rede nem microfone. A seta de retorno mantém o nome acessível “Voltar”. Os rótulos do Parakeet e os dois testes do Jev estão descritos acima.

### Verificação no iMac

- Build Swift 6 dos executáveis e testes com `swift build --build-tests --scratch-path ~/.versailles-build/lebrun --jobs 2 -Xswiftc -warnings-as-errors` e `scripts/check-portable.sh` sem erros.
- Aqua pelo TestHost, filtro `AppShell|Dobra`, 69 testes verdes. A regressão percorre os provedores, abre os editores, salva e testa o Jev localmente, injeta um aviso longo e verifica frame, host e área visível. Há casos de monitor secundário, tela pequena, ausência da biblioteca, voo, proteção de rascunhos e preparo local.
- Mais 48 testes do Runtime de grupos, conexões e onboarding do Parakeet e 10 testes locais de download, tokenizer e TDT. O teste de chamada tarifável usa transporte em memória. O download usa servidor de teste local. A preparação foi verificada com provedor simulado e a consulta inicial com gerenciador real em pasta vazia.
- O trecho de empacotamento compilou o shader no iMac. A simulação de ferramentas ausentes retornou sucesso com aviso. O ImageRenderer mostrou reflexos em posições diferentes e o material alternativo. Pré-visualizações estáticas das sete vistas em claro e escuro ficaram fora do projeto, em `~/versailles-data/lebrun/onboarding/`. O ensaio estático substitui rolagem e campo de atalho por conteúdo fixo. O ensaio AppKit usou a janela real e uma variante local com movimento habilitado para conferir o voo, os dois modos de pular e o fechamento.
- Faltam a montagem e a assinatura do pacote pelo orquestrador, a inspeção visual no Mac do Gabriel, a medição de 120 Hz, a leitura por VoiceOver e o teste de hardware com o modelo real. Nesta rodada não houve chamada paga nem download externo do modelo.

## Maré após a revisão da Sévigné

### Abertura

A flecha preserva o pivô (200, 250) e a escala de 0,55. O Canvas de 448 × 424 pontos acomoda o percurso da mola, a ponta, a cauda arredondada, o contorno e a sombra. O preenchimento e o contorno seguem a união da fita com a ponta. A sombra fica atrás da peça inteira. O reflexo da dobra se dissipa na junção.

O teste com ImageRenderer percorreu 193 quadros de 0 a 3,2 s com passo de 1/60 s. Em cada quadro houve conteúdo visível no interior e alfa zero nas quatro bordas. A inspeção dos quadros intermediários, inclusive na formação do V, ficou fora da pasta sincronizada.

### Teclado, voz e desempenho

- A1 e B1. Return no campo de chave salva ou avisa o que falta, inclusive quando outra chave já habilita Continuar. O atalho de ação padrão fica suspenso durante a edição. Esc funciona sem campo em foco, pula o voo, dispensa primeiro um editor aberto ou fecha a janela.
- A2. O Shell deixa a verificação por turno para a abertura da sessão do provedor. Removi a consulta redundante de `voiceProviders`. A implementação de `Speech/Parakeet` continua com o Lully.
- B3 e B4. O cartão informa cerca de 20 s e 1,2 GB de memória antes de Usar e durante a primeira carga. A atribuição abre a licença CC BY 4.0. Escolhi 60 s como limite da preparação. Cancelar ou atingir o limite libera a interface e cancela a tarefa de aquecimento. Uma operação nativa que já começou pode terminar depois. O resultado tardio não seleciona a voz.
- N1 e N2. O indicador de progresso pausa quando a janela fica oculta ou o movimento é reduzido. Só as vistas que desenham o reflexo e a demonstração leem a posição do ponteiro.
- N3 e N4. O carregamento da biblioteca Metal ocorre fora da thread principal. O material alternativo aparece até a biblioteca estar pronta ou se ela faltar. O empacotamento avisa e segue sem o shader quando faltam ferramentas ou falha a compilação ou a ligação. Remove também os arquivos parciais.
- N5. Se o evento de soltar se perder, o realce da tecla expira em dois segundos sem disparar o atalho.

### Verificação desta rodada

- B2. Adaptei as sondas da Sévigné. Reintroduzi localmente as mutações M2a (chave mantida no rascunho), M3b (cancelamento de download inoperante) e M4a (rodapé dentro da rolagem). Os três testes detectaram as respectivas falhas. Restaurei os arquivos e repeti a compilação e os testes. O teste do rodapé confere pixels com lista extensa, aviso longo e editor aberto ou fechado em 864 × 554 e 640 × 480.
- `scripts/check-portable.sh` e build com testes e `-warnings-as-errors` passaram. Com o filtro `AppShell|Dobra|Parakeet`, passaram 9 testes do Runtime e 87 do Mac no Aqua, incluindo cancelamento e limite de tempo com inferência simulada travada. Só o benchmark opcional com o modelo real ficou de fora. A execução em segundo plano também passou, com os casos de janela reservados ao Aqua.
- Conferi o trecho Metal com ferramentas reais, ferramentas ausentes e falhas simuladas de compilação e ligação. Renderizei o vidro com duas posições do ponteiro e sem biblioteca. As imagens e os registros estão em `~/versailles-data/lebrun/onboarding/` no iMac.
- A montagem do aplicativo e a conferência em 120 Hz no Mac do Gabriel ficam com o orquestrador. A navegação completa por Tab e VoiceOver e o consumo de memória no modelo real ainda precisam de verificação manual. Não houve download externo do modelo nem chamada paga.

## Estado de conexão por provedor

O onboarding e os Ajustes leem `OnboardingFlow.connectionStatuses(in:)` ao restaurar o Shell, salvar, reordenar e terminar cada teste. O Runtime controla a validade do resultado, inclusive para provedores que compartilham a mesma chave. A verificação local do Jev continua sem rede e preserva o resultado da chamada real. Só o clique no botão com o aviso de custo inicia essa chamada.

A lista e o editor usam o mesmo selo. O rótulo vem de `labelPtBR` e a ajuda de `detailPtBR`. A chave azul indica “Chave salva”, o círculo verde com marca de verificação indica “Testado e funcionando” e o triângulo laranja indica “Falhou no último teste”. Cada cor tem uma variante clara e uma escura. Desativação, chave ausente e indisponibilidade têm precedência. Para um provedor sem referência de chave, como Apple Speech, o estado inicial diz “Ainda não testado”. O editor oculta o resultado anterior enquanto há mudanças por salvar.

A lista mostra uma linha da mensagem com o texto integral na ajuda, preservando os 65 pontos usados no arraste. O editor mostra a mensagem completa e selecionável junto ao nome. O rodapé continua anunciando o resultado. A mensagem detalhada do Runtime fica só em memória, por ID. Ao reabrir, o Shell recompõe a explicação a partir do código persistido. A troca de chave ou modelo invalida o selo e a mensagem afetados.

### Verificação dos selos

- Passaram o build com `-warnings-as-errors`, `scripts/check-portable.sh`, 90 testes Mac em Aqua, 46 do Runtime e 5 de codificação das perguntas de decisão. O benchmark opcional com o modelo real do Parakeet ficou de fora.
- Os três testes novos cobrem falha 422 com motivo, isolamento por ID, reordenação, recarga, troca de chave e modelo, teste local do Jev antes e depois de uma falha 429 e recuperação com sucesso. O teste visual renderiza a lista a 427 pontos em claro e escuro e verifica as três cores. Conferi também a disposição do erro longo no editor por ImageRenderer, que não desenha os campos AppKit.
- Os testes de conexão usaram respostas simuladas ou servidor local. Nenhuma chamada paga. As prévias ficaram fora do repositório em `~/versailles-data/lebrun/onboarding/status-*.png`.

## Parakeet, revisão r2

- **R3.** O `ShellModel` aceita um `ParakeetModelManager` injetado e usa o gerenciador padrão em produção. A seleção e a restauração validam o modelo. Em `voiceProviders()`, o serviço lê o primeiro valor de `manager.states`, que é o estado já conhecido pelo gerenciador. Se o modelo deixou de estar pronto, o Shell lança `missingCapability("speech")` mesmo com transcrição em nuvem ativa. O provedor continua verificando os arquivos em `makeSession` uma vez por turno. Uma alteração feita por fora do gerenciador pode ser percebida só nessa última verificação.
- **N4.** O cartão chama `ParakeetSpeechToTextProvider.warmUp()` na mesma instância que atende as sessões. O Shell deixou de criar uma sessão e enviar áudio sintético. Cancelar e o limite de 60 s cancelam a tarefa que executa o aquecimento. A interface ignora conclusões tardias.
- **Cobertura.** O teste configura OpenAI Speech-to-Text com prioridade maior que a do Parakeet e confirma que a opção de nuvem está disponível. Restaura a escolha local antes de abrir o cartão, exige o tipo concreto, o ID `parakeet-local` e a mesma instância em duas consultas. Remove o modelo pelo gerenciador e exige o erro exato. Usa um manifesto mínimo em pasta temporária, com gerenciador e provedor reais. Os testes de aquecimento verificam a recusa sem modelo, uma única chamada quando pronto e cancelamento e expiração mesmo com uma operação bloqueada.
- **Verificação.** Passaram `scripts/check-portable.sh`, o build com testes e `-warnings-as-errors`, 126 testes Mac em Aqua, 46 do Runtime e 5 de codificação de perguntas. Três testes opcionais exigem o modelo completo e ficaram de fora. Esta rodada não baixou o modelo nem usou o microfone. Os arquivos de `Speech/Parakeet` permaneceram sob responsabilidade do Lully.

## “Listar modelos” no onboarding e nos Ajustes

### Reprodução e correção

Reproduzi no Aqua a apresentação antiga com dois estados, um para os nomes e outro para abrir o popover. Ao entregar três nomes depois da primeira renderização, o documento interno media 32 pontos, só as duas margens de 16. O problema também apareceu com 500 nomes. A nova apresentação usa `.popover(item:)`. O próprio catálogo recebido abre a janela e fornece os dados às linhas. Não há uma segunda variável indicando se a lista deve aparecer.

A consulta só começa por clique. Enquanto espera, o botão mostra “Carregando…” e fica desabilitado. Fechar o editor cancela a tarefa. Listar não salva o rascunho nem altera o selo do teste de conexão. Uma falha aparece junto ao campo Modelo, no rodapé e na linha do provedor já cadastrado. A consulta seguinte limpa o erro. O campo continua aceitando um identificador digitado manualmente.

### Uso e aparência

“Buscar modelos” recebe o foco ao abrir e filtra localmente o catálogo por parte do identificador. O contador acompanha o filtro. As setas percorrem os resultados, Return escolhe e Esc dispensa o popover. Uma marca indica o modelo atual. Sem correspondência, aparece “Nenhum modelo encontrado.”. As linhas usam texto explícito sobre fundo claro ou escuro, realce discreto e ajuda com o identificador completo. A lista usa uma pilha comum, mostra até sete linhas e mantém a busca fixa durante a rolagem.

### Verificação

O teste do Aqua abre o popover pelo campo real com respostas simuladas do QuebraGalho de 3 e 500 modelos. Nos dois temas, verifica os identificadores, a altura total da lista (96 e 16.000 pontos), a presença de texto com contraste de pelo menos 4,5 para 1 em cada linha visível, a busca pelo último item e a escolha pelo teclado. A medição usa a camada da janela de teste em memória. Outro teste verifica o bloqueio de clique repetido, o erro 401 com chave de rascunho e chave salva, a recuperação, a remoção de duplicatas e o filtro sem resultados. Nenhuma chave do usuário foi usada. Prévias locais ficam em `~/versailles-data/lebrun/onboarding/`.

## Continuação pelo Mignard

O Le Brun ficou sem créditos na rodada final de testes. O Mignard retomou a partir da cópia dele (`~/work/versailles-lebrun`), sobre uma cópia nova da pasta sincronizada (`~/work/versailles-mignard`), depois das entregas do Racine (`listModels` com paginação), do Lully (Parakeet) e do Rigaud (atalho).

- **Mesclagem.** Só os arquivos do Le Brun foram trazidos: `NewProvider.swift`, `ProviderList.swift`, `ProviderBridge.swift`, `ShellModel.swift`, `ModelPicker.swift` (novo), `AppShellTests.swift` e esta nota. Em cada um, a versão sincronizada só diferia da dele pelas mudanças dele, então não houve conflito. `ShortcutEditor`, `GlobalShortcut` e o restante de `VersaillesRuntime` ficaram intactos. `ProviderBridge` agora separa `fetchModelList` (que só reutiliza a chave guardada quando o endereço não mudou) de `ShellModel.availableModels`, que guarda o erro por provedor.
- **Conferido sem alterar o código dele.** A lista visível nos temas claro e escuro, a busca com foco inicial, as setas, Return e Esc, o “Carregando…” com o botão desabilitado, o erro na linha do provedor e o rodapé, e os testes com 3 e 500 modelos.
- **Verificação.** Build com `swift build --build-tests --scratch-path ~/.versailles-build/mignard --jobs 2 -Xswiftc -warnings-as-errors` sem avisos (109,7 s). `swift test --filter 'AppShell|Dobra'` com 83 testes verdes. No Aqua pelo TestHost, 83 de 83, incluindo `modelListingShowsErrorsByProviderAndRecoversWithoutSaving` e `modelPopoverDrawsContrastingRowsAndSelectsTheLastSearchResult`. Para o TestHost achar o XCTest, foi preciso copiar `PackageFrameworks` e `swiftpm-testing-helper` da pasta de build do Le Brun.
- **Pendente.** O `/code-review` do skill não rodou: a cópia de trabalho não tem `.git` e git é só do Mansart. A revisão do diff foi feita à mão. O encaixe do componente “Entrar com ChatGPT” do Le Vau fica para quando o orquestrador avisar.

## Revisão visual da Maré após Mignard e Rigaud

### Catálogo de modelos

Em `ModelPicker.swift`, a lupa e o contorno indicam o foco. A contagem mostra o número de resultados e, quando o filtro reduz o catálogo, o total disponível. **Limpar busca** repõe a lista e devolve o foco. A marca circular identifica o modelo atual do campo. As setas destacam o destino de Return com um contorno e o símbolo da tecla. Os identificadores preservam a truncagem central e a ajuda com o nome inteiro. Mantive a apresentação por catálogo, as linhas de 32 pontos e o limite de sete linhas visíveis.

Em `NewProvider.swift`, a largura do botão fica estável durante a consulta. O indicador da Maré acompanha **Carregando…** e a mensagem mantém o contraste enquanto o botão está desabilitado. `GlassControls.swift` reúne a apresentação dos avisos. O editor mostra o texto completo e selecionável com triângulo âmbar. `ProviderList.swift` usa a versão de uma linha com ajuda e preserva os 65 pontos do arraste. Uma falha ao listar continua independente do selo de conexão.

### Gravador

Em `ShortcutEditor.swift`, o onboarding e os Ajustes mostram as mesmas teclas grandes. A área reservada evita deslocar o botão ao começar a gravar. Um teclado tracejado aparece enquanto nenhuma tecla está pressionada. O botão ganha fundo azul, símbolo de gravação, instrução e indicação de Esc. Durante a captura, o atalho anterior aparece com o símbolo de pausa. O texto de `ShellView.swift` explica como experimentar e trocar o atalho.

Cada tecla tem sua própria animação de entrada e pressão. A inclinação é plana porque a prévia da camada AppKit sobrepunha as teclas com a rotação 3D. Com Reduzir Movimento, o desenho aparece imediatamente. Preenchimento, profundidade e contorno distinguem a pressão. A combinação ⌃ ⌥ ⇧ ⌘ Espaço ocupa 336 pontos. Testei com o validador atualizado pelo Rigaud, já sem a recusa por comprimento descrita na primeira nota dele.

O botão expõe ao VoiceOver o atalho em palavras e, durante a gravação, o valor ao vivo. A ilustração fica fora da leitura para evitar repetição. Ao cancelar, o editor oculta avisos específicos da tentativa. Falhas de registro, restauração e gravação continuam visíveis. O gravador fornece mensagens como texto, por isso o editor usa as mensagens de `ShortcutRules.Refusal` para identificar os avisos passageiros. O monitor, a suspensão, o registro, a persistência e os anúncios do Rigaud ficaram intactos. O método `cancel()` ainda pode anunciar novamente a recusa anterior ao cancelar. Não validei a fala com VoiceOver ligado nem usei um teclado físico.

### Evidências e referências

- Em `AppShellTests.swift`, o teste do popover mede contraste mínimo de 4,5 para 1 com 3 e 500 itens em claro e escuro. Agora cobre também Return sem resultados, clique em **Limpar busca**, recuperação do foco e seleção do último modelo. O teste de erros e recuperação do Mignard foi mantido.
- Os dois novos testes exercitam a apresentação dos avisos e a renderização das teclas a 360 pontos com movimento reduzido. Eventos locais simulados produzem de zero a cinco teclas pressionadas nos dois temas. O ensaio separado com uma janela AppKit passou do campo de texto ao gravador por Tab e exercitou Espaço, ⌘Espaço, Esc, Return e os quatro modificadores mais Espaço. As prévias e os registros ficaram em `~/versailles-data/lebrun/revisao/`, fora do repositório. Usei respostas simuladas e nenhuma chave pessoal.
- Build com `swift build --build-tests --scratch-path ~/.versailles-build/lebrun-visual --jobs 2 -Xswiftc -warnings-as-errors` e `scripts/check-portable.sh` passaram. O filtro `AppShell|Dobra` passou no TestHost em Aqua com 119 testes. O SwiftPM também passou com o filtro acrescido de `GlobalShortcutGrammar`, que cobre mais cinco testes do Runtime.
- A [documentação do Swift](https://docs.swift.org/latest/documentation/the-swift-programming-language/properties/) orientou a derivação do aviso sem guardar uma segunda cópia do estado. Consultei [FocusState](https://developer.apple.com/documentation/swiftui/focusstate), [interações de foco](https://developer.apple.com/documentation/swiftui/view/focusable(_:interactions:)) e [Reduzir Movimento](https://developer.apple.com/documentation/swiftui/environmentvalues/accessibilityreducemotion) para a busca, Tab e as teclas. As referências de [monitor local de NSEvent](https://developer.apple.com/documentation/appkit/nsevent/addlocalmonitorforevents(matching:handler:)) e [keyCode](https://developer.apple.com/documentation/appkit/nsevent/keycode) fundamentam os testes com eventos de teclado e códigos virtuais.

## Entrar com ChatGPT na tela de provedores

Em **Provedores → + → ChatGPT (seu plano)**, a pessoa pode entrar pelo navegador e escolher o modelo de texto. O menu deixa de oferecer essa opção depois que o provedor é salvo, mesmo se estiver desativado. Para trocar a conta, abra **Configurar**, saia e escolha **Usar outra conta**.

### Sessão e catálogo

- O `ShellModel` guarda o cofre e cria um único `ChatGPTSignInModel` sob demanda. Trocar de aba preserva a tentativa de login. Entrar ou sair invalida o teste anterior, limpa os erros da conta, atualiza o selo e refaz a inspeção dos provedores.
- O menu usa `newProviderChoices` e a criação passa por `addChatGPTSubscription`. Tanto o editor novo quanto o salvo usam `ChatGPTSignInControl` no lugar dos campos de endereço e chave. Os dois enviam `key: nil`. O próprio `save` também descarta uma eventual chave para proteger a sessão.
- Mantive a possibilidade de salvar o modelo digitado antes de entrar. Listar modelos e testar a conexão exigem uma sessão. O catálogo consulta o cofre da aplicação mesmo antes de salvar e preserva a ordem recebida. A tela relê a sessão após listar ou testar para refletir uma recusa HTTP 401.
- O selo usa o texto e o detalhe próprios do provedor. Quando falta a sessão, mostra **Entre com o ChatGPT**. Na lista, o e-mail ganha uma linha abaixo do modelo quando não há erro. A ajuda exibe o texto completo se faltar espaço.

### Apresentação e acessibilidade

O botão **Entrar com ChatGPT** usa o estilo de vidro da Maré e só texto. O link informa **Disponível para planos elegíveis do ChatGPT**. Enquanto o navegador aguarda a autorização, a pessoa pode cancelar. Uma falha oferece **Tente de novo** com a mesma escolha de conta. Ao conectar, a tela mostra o e-mail, **Sair** e **Gerenciar uso**.

O aviso **Você está usando seu plano do ChatGPT** aparece na primeira exibição do controle conectado, inclusive se a autorização terminou em outra aba. Uma preferência booleana registra que o aviso já apareceu. Sair ou trocar de conta mantém essa preferência. O link de uso continua visível. O indicador respeita Reduzir Movimento. O controle anuncia ao VoiceOver o estado inicial, as mudanças de estado e os erros.

A [documentação do Swift sobre propriedades](https://docs.swift.org/latest/documentation/the-swift-programming-language/properties/) e [ObservationIgnored](https://developer.apple.com/documentation/observation/observationignored()) orientaram a inicialização tardia do modelo compartilhado. Usei [ViewThatFits](https://developer.apple.com/documentation/swiftui/viewthatfits) para acomodar os controles em colunas estreitas e [onChange com initial](https://developer.apple.com/documentation/swiftui/view/onchange(of:initial:_:)) para anunciar também o estado ao abrir o editor.

### Verificação e teste manual

Três testes em `AppShellTests.swift` cobrem a opção do menu, os dois editores sem campo de chave, a ordem do catálogo antes e depois de salvar, a preservação da sessão, o aviso único, a saída, a recusa HTTP 401 e o selo. Usei cofre em memória, contas fictícias e respostas simuladas. Nenhuma chamada real à OpenAI.

O build com `--build-tests -Xswiftc -warnings-as-errors` e `scripts/check-portable.sh` passaram. O filtro `AppShell|Dobra|ChatGPT` passou no SwiftPM com 175 testes e no TestHost em Aqua com 133. Na primeira execução conjunta em Aqua, `repeatedShowAndHideReusesAndReleasesPanels` excedeu o limite de três segundos. Passou isolado e em duas execuções completas seguintes, sem alteração na Dobra ou no limite.

As capturas de antes e depois em claro e escuro e o manifesto `entrega.md5` ficam em `~/versailles-data/lebrun/chatgpt/`, fora do repositório. Falta ouvir os anúncios com VoiceOver ligado. Para o login real, Gabriel deve abrir **Entrar com ChatGPT**, autorizar no navegador e conferir o e-mail e o aviso. Depois, seguir o roteiro de conexão, pedido por voz, renovação, saída e recusa na [nota do Le Vau](levau.md#o-que-falta-o-gabriel-testar).
