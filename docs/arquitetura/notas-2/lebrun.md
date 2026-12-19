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
