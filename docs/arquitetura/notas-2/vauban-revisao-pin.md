# Vauban: revisão independente da correção de segurança do Houasse (pin de elemento aprovado)

**Data:** 20/12/2026
**Escopo:** revisão só-leitura da correção descrita em `docs/arquitetura/notas-2/houasse.md` (origem: `docs/pesquisa/uso-do-computador.md`, seção 4.1).
**Veredito:** **aprovado com ressalvas**

A correção elimina a falha principal: nenhum caminho que referencia `ElementID` no `ActionExecutor` volta a ler a árvore para procurar o id, o protocolo `AccessibilityReader.pin(_:)` falha fechado por padrão (`VersaillesError.unsupported`), o `AXAccessibilityReader` emite ids exclusivos (`pin-N`) separados do mapa de snapshots, e a redecisão em lote (`index == 0`) passa novamente pelo `SafetyGate`. Ainda assim, restam **3 achados de gravidade alta** (um deles — V2 — introduzido diretamente em `AXAccessibilityReader.pin`, e V1/V3 em caminhos de teclado e ponto que escapam do pin), **3 de gravidade média** e **5 de gravidade baixa** / cobertura de testes.

> [!NOTE]
> Recomendo corrigir **V1** e **V2** antes de habilitar o teste real com Acessibilidade, e tratar **V3–V6** na rodada seguinte. Nenhum arquivo do projeto foi alterado nesta revisão; nenhum comando `git` foi executado.

---

## Verificações executadas

- `swift test --test-product VersaillesRuntimeTests --filter ApprovedTargetTests --scratch-path ~/.versailles-build/vauban`: **passou** (8 testes / 19 casos em 0,009 s).
- `swift test --test-product VersaillesPlatformTests --filter ElementIdentityTests --scratch-path ~/.versailles-build/vauban`: **passou** (4 testes em 0,001 s).
- `VersaillesMacTests`: **não executado nesta máquina** (o Command Line Tools local não inclui o plugin `SwiftUIMacros`, então `VersaillesMac` falha ao compilar `AppShell/ChatGPTSignIn.swift`, `GlassControls.swift`, `MareGlass.swift` e `MareScenes.swift`). A revisão de `AXAccessibilityReader.swift` e `AXAccessibilityReaderTests.swift` foi feita por leitura estática.
- Busca por chamadores de `ActionJournal.undoAction` / `popUndo` em `Sources/`: **nenhum chamador em produção** (apenas testes).

---

## Resumo por categoria do briefing

| Ponto revisado | Situação | Achados |
|---|---|---|
| Caminhos que ainda resolvem por id ou escapam do pin | Nenhum caminho por `ElementID` relê a árvore; porém há falha aberta em `confirmFocus(nil)`, lacuna em `typeText(_, into: .point)`, falta de checagem de foco após `focus(id)` e fallback silencioso para clique físico. | V1, V3, V4, V5 |
| Furos em `ElementIdentity` e `AXAccessibilityReader.pin` | `comparesTextValue: false` incondicional em `AXAccessibilityReader.pin`, folga proporcional sem teto nem comparação de tamanho, `app?.pid` opcional e ausência de `placeholder`/`help`. | V2, V6, V8 |
| Replanejamento após `targetChanged` | Não entra em laço, não repete ação já aplicada em lote (`index == 0`) e **sempre** reavalia segurança/confirmação. Transição `.local`/`.decision` → `.planner` permite um segundo replanejamento. | V7 |
| Leitores que não implementam `pin` | Padrão do protocolo lança `VersaillesError.unsupported` (falha fechado e sem marcar `targetChanged`); exceto o caso `approvedTarget == nil` em `confirmFocus` (V1). | V1, V10 |
| Testes e mutação | Suíte portátil verde e boa cobertura do fluxo principal, mas faltam casos importantes e os fakes não reproduzem `comparesTextValue: false` nem a emissão de `pin-N`. | V9, V10, V11 |

---

## Achados

### V1 — Alta — `confirmFocus(nil)` falha aberta para entrada de teclado

- **Onde:** `Sources/VersaillesRuntime/Execution/ActionExecutor.swift:674-679` (chamado por `typeText` em `:450` / `focusTarget(.focused)` em `:622` e por `press` em `:470`).
- **O que acontece:**
  ```swift
  private func confirmFocus(_ approvedTarget: ScreenElement?) async throws {
      guard let approvedTarget else { return }
      guard try await accessibility.pin(approvedTarget).isFocused else {
          throw TargetResolutionError.focusMoved(approvedTarget.id)
      }
  }
  ```
  Ao contrário de `pinFocusedElement` (usado por `click(.focused)` e `scroll(.focused)`, que recusa com `noFocusedElement`), `confirmFocus(nil)` retorna sem verificar nada.
- **Cenário concreto:**
  1. Na leitura da aprovação, `snapshot.focusedElement` e `observation.metadata?.focusedElement` vêm `nil` (por exemplo, elemento focado podado por `interactiveOnly`, app com foco não exposto em AX, ou transição rápida de janela).
  2. O gate aprova `press(return)` ou `typeText("texto", into: nil)` com `resolvedElement == nil`.
  3. Entre aprovação e execução, o foco muda para um campo de senha, terminal ou diálogo sensível.
  4. `confirmFocus(nil)` retorna silenciosamente e `input.execute(.typeText/press)` envia as teclas ao novo foco. O mesmo ocorre se um leitor **não implementar `pin`** (o método padrão nunca é chamado) ou se o futuro desfazer executar `.press(cmd+z)` sem `approvedTarget`.
- **Sugestão:** distinguir explicitamente "aprovado sem foco conhecido" de "chamador omitiu aprovação" — ou falhar fechado por padrão quando `approvedTarget == nil` em `typeText(into: nil/.focused)` e `press`, exigindo um elemento aprovado (ou uma prova explícita de que o foco continua vazio/externo via `pin`/verificação do app da frente).

---

### V2 — Alta — `AXAccessibilityReader.pin` desliga `comparesTextValue` incondicionalmente

- **Onde:** `Sources/VersaillesMac/Accessibility/AXAccessibilityReader.swift:421-427`.
- **O que acontece:**
  ```swift
  // The approved copy went through the observer, which redacts values.
  if let attribute = ElementIdentity.mismatch(
      approved: approved,
      live: entry.recorded,
      comparesTextValue: false
  ) {
      throw ApprovedElementError.changed(approved.id, attribute: attribute)
  }
  ```
  Para `AXStaticText` sem `title` nem `label`, `approved.value` nunca é comparado com `entry.recorded.value`. A segunda checagem (`:433`) compara apenas `entry.recorded` com `live`.
- **Cenário concreto:**
  1. Um `AXStaticText` sem `title`/`label` com `value = "Confirmar envio"` (`e5`) é aprovado a partir da leitura S1.
  2. Antes de `pin`, uma leitura S2 substitui `latestSnapshot` e `e5` (no mesmo retângulo, ainda `AXStaticText` sem `title`/`label`) passa a ter `value = "Cancelar"` ou `"Apagar tudo"`.
  3. `pin(approved)` compara `approved` × `entry.recorded` com `comparesTextValue: false` → `nil`. Em seguida compara `entry.recorded` × `live` (ambos `"Apagar tudo"`) → `nil`. A ação prossegue no texto trocado.
  4. Como `ObservationValuePolicy` **não** oculta `value` de `AXStaticText` (apenas aplica `PrivacyRedactor` — `ScreenObserver.swift:760-765`), na maioria dos casos o valor não está mascarado como `<hidden len=N>`. Mesmo quando um valor tivesse sido redigido, um prefixo/texto distinto continua sendo ignorado.
  5. Os testes em `ApprovedTargetTests` não pegam isso porque `LiveTreeAccessibilityReader.pin` (`:98`) e `FakeAccessibilityReader.pin` (`:153`) usam `comparesTextValue: true`.
- **Sugestão:** manter `comparesTextValue: true` sempre que possível: por exemplo, passar ao executor o `ScreenElement` cru retido internamente pelo `ScreenObserver` (sem expô-lo ao planejador/gate/logs), ou aplicar `PrivacyRedactor` apenas no lado de `entry.recorded` e só pular a comparação quando `approved.value` for literalmente um marcador `<hidden len=N>`.

---

### V3 — Alta — `typeText(_, into: .point(p))` escapa de `pointEndpoints` e ações por ponto não revalidam o alvo

- **Onde:** `Sources/VersaillesRuntime/Loop/SessionCoordinator.swift:1791-1801` (`pointEndpoints(in:)`) e `Sources/VersaillesRuntime/Execution/ActionExecutor.swift:525-527, 597-601, 626-629`.
- **O que acontece:**
  - `pointEndpoints(in:)` trata `.click(.point)`, `.scroll(.point)` e `.drag`, mas **omite `.typeText(_, into: .point(point))`** (que também não entra em `elementReferences(in:)` nem em `targetsFocusedElement(_:)`).
  - Além disso, `click(.point)`, `scroll(.point)`, `drag` e `typeText(.point)` não passam `approvedTarget` e não revalidam o elemento sob o ponto antes de agir.
- **Cenário concreto:**
  1. Um passo `typeText("segredo", into: .point(x, y))` passa pelo `SessionCoordinator` com `pointHits == []` e `resolvedElement == nil`.
  2. O `SafetyGate` não recebe informação de campo seguro nem de interface própria do Versailles sob `(x, y)`.
  3. O `ActionExecutor` clica em `(x, y)` e digita imediatamente, sem pin nem hit-test.
  4. Em `click(.point)`/`scroll(.point)`, mesmo quando o gate viu um `pointHit`, um diálogo/botão que apareça sobre `(x, y)` entre a aprovação e o clique recebe o evento. (Gap pré-existente no coordenador, incluído aqui por fazer parte da superfície de ações.)
- **Sugestão:** incluir `.typeText(_, into: .point(point))` em `pointEndpoints(in:)` imediatamente; e, em etapa própria (item 8 de `uso-do-computador.md`), revalidar `element(at:in:)` antes do clique físico por ponto.

---

### V4 — Média — `typeText(_, into: .element(id))` não confere o foco depois de `focus(element.id)`

- **Onde:** `Sources/VersaillesRuntime/Execution/ActionExecutor.swift:449-468, 597-620`.
- **O que acontece:** após `accessibility.focus(element.id)` (ou clique de fallback em `frame.center`), o executor chama `input.execute(.typeText(text))` sem verificar se `element.isFocused` passou a ser `true`. (O próprio Houasse registrou este ponto como limite.)
- **Cenário concreto:** um app recusa ou ignora `AXFocused = true` (ou um campo de senha/modal mantém o foco); `pin` confirmou a identidade do campo `"Assunto"`, `focus` não lançou erro, e o texto é digitado via teclado global dentro do campo de senha.
- **Sugestão:** reler `pin` / `isFocused` após `focus(element.id)` (e antes de cada bloco em `typeText`) e falhar com `focusMoved` (`targetChanged = true`) se o foco não estiver no elemento aprovado.

---

### V5 — Média — Fallback silencioso para clique físico em `frame.center` após falha de `AXPress` ou `AXFocused`

- **Onde:** `Sources/VersaillesRuntime/Execution/ActionExecutor.swift:546-573` (`clickElement`) e `:605-619` (`focusTarget(.element)`).
- **O que acontece:** quando `accessibility.perform(preferred, on: element.id)` ou `accessibility.focus(element.id)` falha com qualquer erro diferente de `Cancelled` e `elementNotFound` (inclusive `VersaillesError.timeout` ou `invalidInput`), o executor cai automaticamente para `input.execute(.click(button: button, at: frame.center, count: count))` sem revalidar `pin` nem o que está cobrindo `frame.center`.
- **Cenário concreto:**
  1. Um popover ou diálogo de confirmação abre sobre `frame.center` exatamente enquanto `AXPress` expira (`timeout`).
  2. O fallback clica fisicamente em `frame.center` e aciona o botão errado no diálogo — ou clica uma segunda vez caso o `AXPress` tenha sido processado antes do timeout.
- **Sugestão:** não fazer fallback silencioso (especialmente após `timeout`, alinhado ao item 2 de `uso-do-computador.md`); se houver tentativa por coordenada, revalidar identidade/oclusão via `pin` + `element(at:in:)` antes do clique.

---

### V6 — Média — Folgas e campos ausentes em `ElementIdentity.mismatch`

- **Onde:** `Sources/VersaillesPlatform/ElementIdentity.swift:25-59`.
- **Três pontos concretos:**
  1. **Folga de posição sem teto e sem comparação de tamanho (`:47-55`):**
     `toleranceX = max(8.0, approved.size.width / 2)` e `toleranceY = max(8.0, approved.size.height / 2)`. Para um `AXGroup`, `AXScrollArea`, `AXWebArea` ou `AXWindow` de `1200×800`, o centro pode saltar **±600 px / ±400 px** e ainda passar. Uma linha/campo largo de `800×24` aceita deslocamento lateral de `400 px` (sem sobreposição dos retângulos). Além disso, `live.size` nunca é verificado (um controle encolhido para `1×1` ou expandido para `2000×1000` com o mesmo centro passa), e `approved.size == .infinity` tornaria a tolerância infinita.
  2. **Checagem de aplicativo pulada quando `app == nil` em um dos lados (`:34-36`):**
     `if let approvedPID = approved.app?.pid, let livePID = live.app?.pid, approvedPID != livePID`. Se qualquer lado tiver `app == nil`, passa sem erro. `bundleID` também não é comparado.
  3. **Campos ausentes para elementos sem `title`/`label` (`:29-41`):**
     `placeholder` e `help` não são comparados (nem `value` para não-`staticText` sem `title`/`label`, como links/células). Dois `AXTextField` sem `title`/`label`, diferenciados apenas por `placeholder` (`"Assunto"` vs `"Senha"`, sem subrole `AXSecureTextField`), passam como idênticos.
- **Sugestão:**
  - Limitar a tolerância proporcional (ex.: teto absoluto além de `size/2`) e exigir sobreposição razoável ou razão mínima/máxima de tamanho, rejeitando dimensões não finitas.
  - Comparar `approved.app?.pid == live.app?.pid` (falhando se apenas um for `nil`) e também `bundleID` quando ambos estiverem presentes.
  - Incluir `placeholder` (e `help` quando `title` e `label` forem vazios) na comparação de identidade.

---

### V7 — Baixa — Redecisão de `.local`/`.decision` pode virar `.planner` e replanejar uma segunda vez

- **Onde:** `Sources/VersaillesRuntime/Loop/SessionCoordinator.swift:963-975, 1047, 1058, 1145, 1222-1231`.
- **O que acontece:** quando o passo 0 de `.local`/`.decision` falha com `targetChanged`, `performTurn` chama `routeAndExecute` uma segunda vez com `redecisionReason != nil`. Se a nova rota for `.local` ou `.decision`, `mayRedecide` é `false` (limite de 1 respeitado). Porém, se o roteador escolher `.planner`, `executePlannerLoop` inicia com `failureReplanUsed = false`, permitindo mais um replanejamento no mesmo turno.
- **Impacto:** não há laço infinito (limitado por `failureReplanUsed` e `maxContinueCalls`), e toda tentativa passa pelo `SafetyGate`, mas excede a regra "no máximo uma vez" de `contratos.md`.
- **Sugestão:** propagar `redecisionUsed: Bool` para `executePlannerLoop` (iniciando `failureReplanUsed = (redecisionReason != nil)`).

---

### V8 — Baixa — `draftRead` em fallback não sinaliza `vanished` quando o elemento morre

- **Onde:** `Sources/VersaillesMac/Accessibility/AXAccessibilityReader.swift:429-435, 1108-1180`.
- **O que acontece:** se `copyDraftAttributeValues` falhar (por exemplo, elemento invalidado por `invalidUIElement` entre `snapshot` e `pin`), `draftRead` cai para leituras individuais que retornam `nil` e produz `rawRole: "AXUnknown"`, `frame: nil`, `isEnabled: true`. Para elementos normais, `ElementIdentity.mismatch` reporta `changed(id, attribute: "role")` (em vez de `vanished`), falhando fechado. No caso raro de o elemento aprovado ter `rawRole == "AXUnknown"`, `title == nil`, `label == nil` e `frame == nil`, `pin` pode aceitar o handle morto e só falhar depois em `perform`/`setValue`/`focus`.
- **Sugestão:** se o erro de leitura em `pin` (lote ou `AXRole` no fallback) for `.invalidUIElement`, lançar `ApprovedElementError.vanished(approved.id)`.

---

### V9 — Baixa — `implicitFocusedElement` sintetizado falha sempre em `AXAccessibilityReader.pin`

- **Onde:** `Sources/VersaillesRuntime/Loop/SessionCoordinator.swift:2220-2263` e `Sources/VersaillesMac/Accessibility/AXAccessibilityReader.swift:417-427`.
- **O que acontece:** quando o elemento focado foi podado do `snapshot.elements`, `implicitFocusedElement` sintetiza um `ScreenElement` com `title: nil`, `label: nil` e `frame: nil`. Em `AXAccessibilityReader.pin`, ele não é encontrado em `latestSnapshot.elements` (`vanished`) e, mesmo que estivesse, divergiria em `title`/`label`/`position`. Falha fechado (seguro), mas pode impedir digitação/teclas legítimas em elementos focados podados e gerar uma redecisão inútil.
- **Sugestão:** documentar a limitação ou preservar metadados de identidade mínima (ou o próprio `ScreenElement`) quando o elemento focado for mantido fora do snapshot do planejador.

---

### V10 — Baixa — Divergências nos fakes de `pin`

- **Onde:** `Sources/VersaillesTestSupport/Fakes/Platform/FakeAccessibilityReader.swift:148-159` e `Tests/VersaillesRuntimeTests/Execution/LiveTreeAccessibilityReader.swift:94-113`.
- **O que acontece:**
  - `FakeAccessibilityReader.pin` sempre chama `selectSnapshot(..., queryApp: nil, ...)` (ignora `approved.app` em cenários multi-app) e mantém o id original em vez de gerar `pin-N`.
  - Tanto `FakeAccessibilityReader.pin` quanto `LiveTreeAccessibilityReader.pin` usam `comparesTextValue: true`, não reproduzindo o comportamento de `AXAccessibilityReader.pin` (V2).
- **Sugestão:** filtrar snapshot por `approved.app` em `FakeAccessibilityReader.pin` e adicionar teste direto da lógica de `AXAccessibilityReader.pin` (incluindo o caso `comparesTextValue`).

---

### V11 — Baixa — Lacunas nos testes e análise da mutação

- **Sobre a mutação descrita em `houasse.md`:** o documento afirma que "seis dos oito testes de `ApprovedTargetTests` ficaram vermelhos (34 falhas)" ao voltar a resolver por id numa leitura nova. Pela leitura estática, **todos os 8** testes de `ApprovedTargetTests` deveriam detectar uma mutação que relê e age sobre o id novo (inclusive `changeAfterAnAppliedActionNeverRepeatsTheBatch` e `screenThatKeepsChangingStopsAfterOneNewDecision`, que verificam `reader.effects.isEmpty` usando a chave estável `"Arquivar"` — embora o título mude). Como o diff exato da mutação não está no repositório, não foi possível confirmar qual subconjunto deixou 2 testes verdes.
- **Casos que faltam em `ApprovedTargetTests`, `ElementIdentityTests` e `AXAccessibilityReaderTests`:**
  1. `.scroll(.element(id))` e `.scroll(.focused)`.
  2. `.press(combo)` quando o foco muda de `"Assunto"` para `"Senha"`.
  3. `typeText(into: nil/.focused)` e `press` com `approvedTarget == nil` e mudança de foco (V1).
  4. `typeText(into: .element(id))` quando `focus(id)` não transfere o foco de fato (V4).
  5. `click(.element(id))` quando `AXPress` falha com `timeout` após o elemento ser coberto (V5).
  6. `typeText(_, into: .point(p))` (V3).
  7. Leitor que **não** implementa `pin` (extensão padrão): confirmar recusa `VersaillesError.unsupported` e ausência de redecisão (`targetChanged == false`).
  8. Chamada a `reader.capture()` **entre** `pin()` e `perform()`/`setValue()`/`focus()`, provando o isolamento de `pin-N` quando uma leitura posterior recicla `e2`.
  9. Re-confirmação obrigatória quando um passo `.confirm` aprovado sofre `targetChanged` e é decidido de novo.
  10. Transição `.local`/`.decision` → `.planner` após `targetChanged` (V7).
  11. `ElementIdentityTests`: `app == nil` vs `app != nil`, contêiner grande (`width=1200`), mudança drástica de `size` com mesmo centro, `placeholder` diferente em `AXTextField` sem `title`/`label` (V6), e `rawRole` `AXTextField` → `AXSecureTextField` (mesmo `role`).
  12. `AXAccessibilityReader.pin` com `AXStaticText` sem `title`/`label` cujo `value` mudou entre S1 e S2 (V2).
  13. Em `changeAfterAnAppliedActionNeverRepeatsTheBatch` (`ApprovedTargetTests.swift:200-222`): trocar `.wait(milliseconds: 1)` por uma ação que registre efeito colateral (provando que o passo 0 não é repetido) e evitar hardcodar `snapshotGeneration: 2`.

---

## Observações positivas

- O desenho central está sólido: `ActionExecutor` não faz mais leitura completa da árvore (confirmado por `executingAnApprovedStepTakesNoSnapshot`), e o contrato em `ScreenAndAccessibility.swift` falha fechado por padrão.
- `pin-N` fica separado de `handles` em `AXAccessibilityReader.swift:62-66` e é limpo em `ownProcessSnapshot` (`:610`), respeitando o isolamento do próprio processo (issue #5).
- `ApprovedElementError` carrega apenas o `ElementID` e o nome do atributo alterado, sem vazar texto de tela para logs ou para `replanReason`.
- Em `SessionCoordinator`, toda redecisão volta a executar validação de geração, `pointHits`, `SafetyGate.evaluate` e fluxo de confirmação.
- Os testes portáteis (`ApprovedTargetTests` e `ElementIdentityTests`) são rápidos e determinísticos.
