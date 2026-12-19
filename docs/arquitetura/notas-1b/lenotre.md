# Notas da Fase 1b — Le Nôtre (Olhos)

Data: 19/12/2026. Escopo: `ScreenCaptureKitSource`, `AXAccessibilityReader`, separação da lógica pura e testes marcados com `.requiresTCC` (tag compartilhada do alvo de testes, definida pelo módulo de Input na integração). Esta versão incorpora as correções da revisão `~/versailles-briefs/revisao-1b-lenotre.md`.

## 1. O que foi implementado

### Tela

- `ScreenCaptureKitSource` lista displays como `DisplayInfo`, captura sob demanda e em fluxo e aplica `setActivity`.
- A geometria usa pontos globais com origem no canto superior esquerdo, a mesma convenção consumida por AX/CGEvent. `CGDisplayBounds` é a fonte preferida; o frame do ScreenCaptureKit é fallback.
- `maxDimension` é tratado como orçamento de **pixels de saída**. O tamanho nativo é estimado por pontos × `pointPixelScale`; a captura nunca amplia além do nativo. A captura sob demanda ainda passa por um resize defensivo antes da codificação, para garantir o contrato mesmo se o ScreenCaptureKit devolver outro tamanho.
- O overlay/próprio processo do Versailles é excluído por aplicação quando o bundle/pid aparece em `SCShareableContent`; fallback por janelas próprias.
- O fluxo usa BGRA, fila pequena, `SCFrameStatus.complete/started` e diff reduzido em tons de cinza (largura 96, limiar 12/255). O diff de streaming amostra o `CVPixelBuffer` diretamente; `.idle`, `.blank`, `.suspended` e `.stopped` não viram frames.
- `idleFPS = 0` vira 0,2 fps porque o ScreenCaptureKit não tem um modo real de zero fps. Isso é o mínimo prático, não “zero trabalho”.
- A sessão de stream retém explicitamente o `SCStreamOutputHandler` enquanto o `SCStream` vive. `stop()` remove o output, para o stream e publica o fim da `AsyncThrowingStream` uma única vez.
- Erros do ScreenCaptureKit são normalizados por `ScreenCaptureErrorMapper` para `VersaillesError`, com descrição truncada/redigida.

### Acessibilidade

- `AXAccessibilityReader` implementa `frontmostApplication`, `snapshot`, `element(at:)`, `perform`, `setValue`, `focus` e `changes`.
- A lógica pura ficou separada em:
  - `AccessibilityRoleMapper` — papéis crus AX → `ElementRole` e heurística de interatividade;
  - `AccessibilityGeometry` — validação/conversão de geometria;
  - `AccessibilityTreePruner` — profundidade, offscreen, interatividade, papéis, limite de elementos, truncamento e integridade de `parent`;
  - `AccessibilityTimeBudget` — prazo de wall-clock compartilhado por todas as chamadas AX de um snapshot.
- A travessia é DFS pré-ordenada. Os IDs são determinísticos dentro do snapshot (`e1`, `e2`, …) e são atribuídos antes da poda; assim filtros não renumeram os elementos que permanecem. Os handles AX ligados a esses IDs valem somente até o próximo snapshot.
- Snapshots são serializados por uma seção crítica interna. Isso preserva o formato contratual `e1…` e impede que dois snapshots concorrentes troquem os handles por baixo de IDs idênticos.
- O snapshot usa a janela focada da aplicação, depois a janela principal e depois a primeira janela como raiz. Apps sem janela produzem snapshot vazio, não erro.
- Os atributos escalares e `AXChildren` são lidos em uma única chamada `AXUIElementCopyMultipleAttributeValues` quando o AX permite; ações continuam em chamada própria e filhos têm fallback para `AXVisibleChildren`/`AXWindows`. Em falha total da chamada múltipla há fallback para leituras individuais.
- Cada chamada AX usa como timeout o menor valor entre 80 ms e o tempo restante do snapshot; nenhuma chamada nova começa quando resta menos de 1 ms. Seleção da raiz, travessia e leitura do título compartilham o mesmo relógio. Uma pequena reserva de até 5 ms do orçamento de 150 ms paga poda/publicação depois da última chamada AX cancelável.
- Em consultas `interactiveOnly`, a leitura extra de `AXUIElementCopyActionNames` é omitida apenas para papéis normalmente passivos (`AXStaticText`, `AXImage`, `AXColumn`, `AXScrollBar`, `AXSplitter`, `AXValueIndicator`). Papéis interativos, linhas/células, grupos, janelas, containers e papéis desconhecidos continuam com leitura de ações. Em consultas não interativas, todas as ações são lidas como antes.
- A travessia para assim que encontra `maxElements` elementos que já satisfazem os filtros da poda; os elementos excedentes não mudariam a saída. Atingir o teto marca `truncated=true` de forma conservadora.
- O orçamento padrão de snapshot é 150 ms, com clamp público entre 10 ms e 150 ms. O teto de varredura é 2.000 nós, com clamp entre 100 e 2.000. O truncamento é sinalizado em `AccessibilitySnapshot.truncated`.
- `perform` valida que a ação existe no elemento; `setValue`/`focus` verificam `AXUIElementIsAttributeSettable`. `focus` só funciona quando `AXFocused` é configurável — limitação do próprio AX.
- `element(at:)` usa `AXUIElementCopyElementAtPosition` em coordenadas globais topo-esquerda. Se o elemento pertence ao último snapshot, retorna o `ElementID` desse snapshot; caso contrário materializa um elemento `hit-N` e registra o handle.
- `changes` é best-effort com `AXObserver` em run loop dedicado. Para `app == nil`, os processos regulares/acessórios são observados e a lista é reexaminada a cada 3 s para cobrir apps novos e remover processos mortos. `AccessibilityChangeCenter.stop()` invalida observers, termina streams abertas e encerra o run loop; o `deinit` do reader chama esse `stop`.
- Sem permissão de Acessibilidade, `changes` devolve stream vazia/finita imediatamente e registra um warning em `LogSink` quando o consumidor usa a implementação concreta com sink. Observers que não conseguem ser instalados (por exemplo, app que já morreu) também viram warning.

## 2. Correções da revisão, achado por achado

1. **Orçamento AX (importante) — corrigido.** O relógio agora é compartilhado de ponta a ponta entre seleção da raiz, lote de atributos, ações, filhos e título; o timeout de cada chamada é capado pelo tempo restante. `AXChildren` entrou no lote, ações de papéis passivos são omitidas só no caminho interativo, há corte cedo em `maxElements` e reserva de pós-processamento. Testes: `accessibilityTimeBudgetCapsNextCallByRemainingTime`, `accessibilityReaderClampsDiagnosticLimitsToPhaseCeilings` e o teste vivo de latência, que agora afirma `p50 <= 225 ms` (150 ms × margem 1,5 sugerida pelo revisor). Medição de estresse no macmini caiu de p50 152,78 ms/125 nós/17 elementos para **p50 147,23 ms/244 nós/48 elementos**; ainda trunca porque a árvore é maior que o orçamento, mas devolve quase 3× mais elementos úteis dentro do mesmo teto. No imac, com uma janela pequena em frente, a medida final foi **p50 3,88 ms**, sem truncamento.
2. **Corrida entre snapshots (importante) — corrigida.** `SynchronousCriticalSection` serializa a travessia e a troca do mapa de handles. Teste: `synchronousCriticalSectionDoesNotOverlapConcurrentWork` com oito tarefas concorrentes e máximo observado de uma seção ativa.
3. **Run loop/observers órfãos (menor) — corrigido.** O center tem `stop()` idempotente, invalida observers no próprio run loop, cancela refresh, termina continuations e o reader chama `stop()` no `deinit`. Testes: `accessibilityObserverRunLoopStopsAfterStopRequest` e `accessibilityChangeCenterStopFinishesOpenStreams`.
4. **Stream de mudanças silenciosa (menor) — corrigido.** O caminho concreto aceita `LogSink`; ausência de permissão e falha ao instalar observer geram warning. Teste: `changesWithoutAccessibilityPermissionLogsAndFinishesImmediately`.
5. **Tetos configuráveis demais (menor) — corrigido.** O init faz clamp para 10–150 ms e 100–2.000 nós. Teste: `accessibilityReaderClampsDiagnosticLimitsToPhaseCeilings`.
6. **Corrida start/stop e atividade perdida (menor) — corrigida.** `ScreenStreamSession` agora guarda `startInProgress`, `started`, `stopped`, `stopRequested`, `requestedActivity` e waiters de start. `stop()` espera um start em voo terminar antes de parar o stream; `setActivity` durante startup fica pendente e é aplicada ao concluir. O teste vivo fortalecido `screenCaptureKitStreamsFirstFrameThenHonorsCancellation` cancela o consumidor depois do primeiro frame e exige que a sessão saia do registro em até 2 s.
7. **Erros crus do ScreenCaptureKit (menor) — corrigido.** `ScreenCaptureErrorMapper` mapeia permissão, parâmetro inválido, operação não suportada, cancelamento e falhas internas para `VersaillesError`. Teste: `screenCaptureErrorMapperNormalizesFrameworkErrors`.
8. **Streaming sem frames (bloqueante) — corrigido e validado no imac.** `ScreenStreamSession.State.output` retém o `SCStreamOutputHandler` desde antes de `addStreamOutput` até `removeStreamOutput`/parada. No imac em Aqua, `screenCaptureKitStreamsFirstFrameThenHonorsCancellation` passou isolado em **0,487 s** e depois na suíte final em **0,316 s**; antes dava timeout de 5 s sem nenhum frame.
9. **Retenção de janela no macOS 27.3 (importante de documentação/risco) — documentada.** Ver a seção 4. Não há correção possível dentro do `ScreenCaptureKitSource`, porque a retenção pertence ao subsistema ScreenCaptureKit; a mitigação pertence ao lifecycle do app.

Não ficou nenhum achado menor intencionalmente sem correção.

## 3. Métricas

### Medição real de AX depois das correções

O teste `accessibilityReaderRecordsSnapshotLatencyMeasurements` executa 10 snapshots e grava somente números em `~/versailles-data/lenotre/ax-snapshot-performance.json` da máquina onde roda. Nenhum texto da árvore AX nem pixel de tela é salvo.

**macmini 27.2.1, TestHost Aqua, janela complexa em frente (19/12/2026):**

- original da revisão: p50 **152,78 ms**, p95 **171,01 ms**, 125 nós varridos, 17 elementos emitidos, truncado;
- depois da correção: p50 **147,233625 ms**, p95 **152,1935 ms**, último **149,659041 ms**, 244 nós varridos, 48 elementos emitidos, truncado;
- orçamento configurado: 150 ms; timeout AX configurado: 80 ms; asserção de regressão: p50 ≤ 225 ms.

Leitura dos números: nessa janela grande a árvore não cabe no orçamento, então `truncated=true` é esperado. A correção não finge completeza; ela faz o orçamento ser compartilhado e aumenta muito a quantidade de elementos úteis emitidos antes do corte. O p95 residualmente acima de 150 ms cobre variância de escalonamento/IPC depois do último ponto cancelável e continua muito abaixo da margem de regressão. O p50, que é a métrica travada pelo teste, ficou abaixo de 150 ms.

**imac 27.3, TestHost Aqua, janela pequena em frente, build final (19/12/2026):**

- p50 **3,88425 ms**;
- p95 **16,739083 ms**;
- último **3,88425 ms**;
- 6 nós varridos, 3 elementos emitidos, `truncated=false`.

Essa segunda medição não é uma árvore de estresse; ela valida o caminho rápido e a integração no macOS 27.3. A medição de estresse acima é a do macmini.

### Baselines sem TCC

- Poda pura do fixture Mail (`ax-mail.json`, 45 drafts, consulta interativa com até 50 elementos), 1.000 iterações no Mac mini M1/8 GB:
  - p50 **0,0585 ms**;
  - p95 **0,0606 ms**.
  - Isso mede apenas CPU da poda em memória; não inclui IPC AX, leitura de atributos ou processos remotos.
- Baseline sintético de imagem do spike (sem captura de tela):
  - resize + JPEG q0.8 em `maxDimension=1280`: p50 **4,099 ms**, p95 **4,778 ms**;
  - resize + JPEG q0.8 em `maxDimension=1568`: p50 **6,048 ms**, p95 **6,133 ms**;
  - diff reduzido: **0,773 ms**/frame via `CGImage`, **1,417 ms**/frame por amostragem direta BGRA.
  - Esses números não incluem compositor, ScreenCaptureKit, IOSurfaces, captura real nem rede/modelo.

## 4. Limitação do ScreenCaptureKit no macOS 27.3

Dado validado pelo Bontemps no macOS 27.3: a primeira captura ou stream do ScreenCaptureKit em um processo retém para sempre a primeira `NSWindow` visível naquele instante (`retainCount` 3 mesmo depois de `close()`).

Impacto para este módulo:

- `ScreenCaptureKitSource` não cria janelas e não tem como liberar uma referência retida pelo próprio subsistema. Portanto não há correção local possível neste código.
- O objeto retido é uma janela do app que estiver visível na primeira captura do processo. No desenho atual do overlay, os painéis são reutilizados, `isReleasedWhenClosed = false` e `dismiss()` remove o conteúdo pesado; reter a casca de um painel reutilizado tem impacto pequeno.
- Se a primeira captura acontecer com onboarding, ajustes ou outra janela SwiftUI pesada visível, aquela hierarquia pode ficar retida pelo tempo de vida do processo. É um vazamento limitado a uma janela, mas sem teto de tamanho.
- A mitigação é de lifecycle do app, não do source: garantir que a primeira janela visível seja barata/reutilizada (na prática, o painel do overlay) ou aceitar/documentar o vazamento. Uma janela-isca de 1×1 px absorveria a retenção, mas é uma gambiarra de lifecycle que não pertence ao `ScreenCaptureKitSource`.
- Isso não tem relação causal com o bug de streaming corrigido no achado 8: são retenções opostas. O subsistema retém a mais uma janela; o `SCStream` não retém o `SCStreamOutput` do cliente.
- A limitação se aplica ao imac/imac2 em macOS 27.3. O macmini em 27.2.1 não apresenta esse comportamento segundo o dado do Bontemps.

## 5. Checklist TCC atualizado para macOS 27

No macOS 27.3 (imac/imac2), **Privacidade e Segurança › Acessibilidade** passou a aceitar somente apps assistivos com entitlement/designação da Apple. Apps comuns que controlam outros apps — caso do Versailles/TestHost — ficam em **Privacidade e Segurança › System & App Protection Override**. No macOS 27.0–27.2 esse mesmo controle se chama **Device Control and Data Access**; o macmini está em 27.2.1.

A parte depois de `?` nas URLs é sensível a maiúsculas/minúsculas. Não automatizar aprovação nem cliques; a URL serve apenas para orientação manual do usuário.

| macOS | Painel correto para controlar apps | URL de System Settings |
|---|---|---|
| até macOS 26 | Privacidade e Segurança › Acessibilidade | `x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility` |
| macOS 27.0–27.2 (inclui macmini 27.2.1) | Privacidade e Segurança › **Device Control and Data Access** / **Controle de Dispositivo e Acesso a Dados** | `x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility` |
| macOS 27.3+ (imac/imac2) | Privacidade e Segurança › **System & App Protection Override** | `x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility` |

Para captura de tela no macOS 27, o painel é **Screen & System Audio Recording** / **Gravação de Tela e Áudio do Sistema**:

```text
x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture
```

### Passos manuais para Gabriel no macmini 27.2.1

Objetivo: destravar as medições reais **sem dar controle à sessão SSH**. Nunca conceder essas permissões a `/usr/libexec/sshd-keygen-wrapper`: isso daria controle da tela a qualquer sessão SSH. O único alvo do grant deve ser o `VersaillesTestHost` (`~/Applications/VersaillesTestHost.app`), que existe exatamente para executar testes na sessão Aqua.

1. Entrar na sessão gráfica de `laboratorio1` no macmini.
2. Confirmar/instalar o `VersaillesTestHost` seguindo `docs/arquitetura/testhost.md`; o app deve ficar em `~/Applications/VersaillesTestHost.app` e rodar via LaunchAgent na sessão Aqua.
3. Opcionalmente registrar o app nos painéis com `versailles-testhost request-permissions`; isso não aprova nada automaticamente.
4. Abrir manualmente **Ajustes do Sistema → Privacidade e Segurança → Device Control and Data Access** (ou a URL de controle acima, apenas para chegar ao painel) e ligar/adicionar `VersaillesTestHost.app`.
5. Abrir **Screen & System Audio Recording** / **Gravação de Tela e Áudio do Sistema** (ou a URL de captura acima) e ligar/adicionar `VersaillesTestHost.app`.
6. Ler qualquer aviso do sistema e decidir manualmente. Não automatizar essa aprovação.
7. Confirmar por qualquer terminal com `versailles-testhost status`.
8. Rodar os testes `.requiresTCC` somente através do host Aqua, apontando para o executável produzido no scratch path fora do Sync:

   ```bash
   versailles-testhost run -- <executável em ~/.versailles-build/...>
   ```

Não usar o `swift test` disparado diretamente da sessão SSH para validar permissões reais: esse processo continua no contexto Background/TCC da sessão SSH mesmo depois do grant do TestHost. Para imac/imac2 em 27.3, usar **System & App Protection Override** e adicionar manualmente o mesmo `~/Applications/VersaillesTestHost.app`. Não usar `TCC.db`, `tccutil reset`, SIP nem perfis ocultos.

## 6. Limites conhecidos

- O snapshot cobre uma janela raiz por vez, como o contrato descreve. Apps sem janela visível retornam `elements == []`.
- `includeOffscreen == false` descarta elementos sem `AXPosition`/`AXSize` válidos. Alguns elementos visíveis mas incompletos podem ser omitidos por causa disso.
- Handles e IDs de ação são efêmeros: um novo snapshot substitui o registro. Um consumidor deve repetir o snapshot em vez de guardar IDs entre ciclos. Snapshots concorrentes agora são serializados, então não há troca de handles entre apps, mas IDs antigos continuam sem garantia depois do snapshot seguinte.
- Em `interactiveOnly`, os papéis explicitamente passivos listados na seção 1 podem ter `actions == []` mesmo se uma app incomum lhes adicionar ações; essa é a troca de desempenho sugerida pela revisão. Consultas não interativas continuam lendo ações de todos os nós.
- `AXUIElementCopyElementAtPosition` depende das janelas realmente visíveis no momento; sobreposições do sistema podem produzir um elemento fora do app consultado.
- `focus` não pode forçar foco em elementos cujo `AXFocused` não seja settable; o erro é propagado.
- `cannotComplete` do AX é mapeado para `VersaillesError.timeout` por ser a categoria portátil mais próxima, embora também possa indicar falha de IPC do processo remoto.
- Observers AX são best-effort e não garantem entrega de todas as mutações; consumidores devem continuar fazendo snapshot após mudanças relevantes.
- O modo `idleFPS = 0` ainda captura aproximadamente um frame a cada 5 s. Um modo de trabalho realmente zero exigiria pausar/reconfigurar o stream, o que não foi assumido no contrato atual.
- No macmini o TestHost já tem Acessibilidade, mas ainda não tem Gravação de Tela. Por isso os testes de tela pulam no macmini e foram validados no imac.

## 7. Pedidos de contrato

Nenhum pedido bloqueante. Os contratos atuais foram suficientes.

Observação não bloqueante para revisão futura: `CaptureActivity.idle` diz semanticamente “zero trabalho ou fps mínimo” nos documentos, mas o contrato não define se `setActivity(.idle)` deve pausar o stream ou apenas reduzir fps. A implementação escolheu fps mínimo. Se a arquitetura quiser zero trabalho real, o contrato deve explicitar essa expectativa.

## 8. Testes e validação final

Depois de atualizar `Package.swift`, `Sources/VersaillesCore/{Model,Events,Logging}` e `Sources/VersaillesPlatform` a partir da pasta sincronizada:

- `swift build --scratch-path ~/.versailles-build/lenotre --jobs 2 --target VersaillesMac -Xswiftc -warnings-as-errors`: **passa**, zero avisos;
- `scripts/check-portable.sh`: **passa**;
- testes próprios em SSH/Background:
  - Screen: **6 passando, 3 pulados por falta de Screen Recording, 0 falhas**;
  - Accessibility: **11 passando, 4 pulados por falta de Accessibility no SSH, 0 falhas**;
  - total dos Olhos: **17 passando, 7 pulados, 0 falhas**;
- os 7 pulados são exatamente os testes `.requiresTCC` que dependem de Aqua/TCC. No SSH, `CGPreflightScreenCaptureAccess()` é falso; `AXIsProcessTrusted()` também é falso para o processo SSH mesmo que o TestHost tenha Acessibilidade em Aqua.

Validação Aqua final no imac (macOS 27.3, TestHost com AX/Screen Recording/Input Monitoring todos `true`), usando o build final transferido para `~/.versailles-build/lenotre-aqua-correcao1` (tar SHA-256 `509a8e2cf9f5fc86a6cb9ecd36f914cce66d98613e6fcf08183df89a6ffc74bf`):

- `screenCaptureKit*`: **3/3 passando** em 0,316 s;
  - `screenCaptureKitListsDisplaysInGlobalPoints`;
  - `screenCaptureKitCapturesOneJPEGFrameWithinPixelBudget`;
  - `screenCaptureKitStreamsFirstFrameThenHonorsCancellation` — primeiro frame + cancelamento + saída da sessão do registro;
- `accessibilityReader*`: **5/5 passando** em 0,065 s — os 4 testes TCC de reader mais o teste puro de clamp que compartilha o prefixo;
- saídas `screen-exit:0` e `ax-exit:0` registradas em `/tmp/lenotre-aqua-validation-final.log` no imac.

No macmini em Aqua, o teste de latência AX também passou e gravou a medição de estresse citada na seção 3.

O `swift test` completo do projeto já tinha uma falha fora do escopo dos Olhos: `PCMDecodingTests.decodeAndConvert` dá `SIGTRAP` dentro de `Speech.AnalyzerInput.data(from:)`, chamado por `AnalyzerInputBuilder` (`Sources/VersaillesMac/Speech/AppleSpeechTypes.swift`). Esse crash não passa por código de Screen/Accessibility e não foi tratado como regressão desta entrega.

## 9. Arquivos criados/alterados por Le Nôtre

- `Sources/VersaillesMac/Screen/MacLockedState.swift`
- `Sources/VersaillesMac/Screen/ScreenCaptureErrorMapper.swift`
- `Sources/VersaillesMac/Screen/ScreenCaptureKitSource.swift`
- `Sources/VersaillesMac/Screen/ScreenFramePipeline.swift`
- `Sources/VersaillesMac/Screen/ScreenGeometry.swift`
- `Sources/VersaillesMac/Screen/ScreenImageProcessing.swift`
- `Sources/VersaillesMac/Accessibility/AXAccessibilityReader.swift`
- `Sources/VersaillesMac/Accessibility/AccessibilityBudget.swift`
- `Sources/VersaillesMac/Accessibility/AccessibilityChangeCenter.swift`
- `Sources/VersaillesMac/Accessibility/AccessibilityGeometry.swift`
- `Sources/VersaillesMac/Accessibility/AccessibilityMapping.swift`
- `Tests/VersaillesMacTests/Screen/ScreenCaptureKitSourceTests.swift`
- `Tests/VersaillesMacTests/Screen/ScreenImageProcessingTests.swift`
- `Tests/VersaillesMacTests/Accessibility/AXAccessibilityReaderTests.swift`
- `Tests/VersaillesMacTests/Accessibility/AccessibilityPureLogicTests.swift`
- `docs/arquitetura/notas-1b/lenotre.md`

Não foram necessários fakes novos em `Sources/VersaillesTestSupport/Fakes/Eyes/`; os fakes já existentes em `VersaillesTestSupport` cobrem os consumidores portáteis.

## 10. Residuais R1–R4 da re-revisão (19/12/2026)

Feitos depois da entrega acima, ainda na cópia `~/work/versailles-lenotre` e sincronizados sem `--delete`, só nos meus caminhos (`Sources/VersaillesMac/{Screen,Accessibility}`, `Tests/VersaillesMacTests/{Screen,Accessibility}`). Relatório: seção "Re-revisão" de `~/versailles-briefs/revisao-1b-lenotre.md`.

- **R1 — orçamento ponta a ponta sob concorrência: corrigido.** Em `AXAccessibilityReader.snapshot`, o `AccessibilityTimeBudget` agora nasce **antes** de `resolveApplication` e antes da espera pelo lock (construído por `makeSnapshotBudget(startedNanoseconds:)` ancorado no instante em que o snapshot começou), com a reserva de pós-processamento descontada. Resolve e espera pelo lock são cobrados do mesmo teto: um segundo snapshot concorrente não ganha orçamento integral novo. Teste: `snapshotBudgetBornBeforeResolveAndLockWaitIsChargedEndToEnd` — dois snapshots disputando a seção crítica com uma fonte falsa de contenção (segunda tarefa segurando o lock por ~80 ms); o orçamento do segundo, nascido antes da espera, chega ao lock com o restante já descontado em vez dos 145 ms integrais.
- **R2 — falha de startup terminando o stream sem erro: corrigido.** `ScreenStreamEmitter` ganhou `recordStartupFailure`/`finishForStop`: quando `addStreamOutput`/`startCapture` falha, o erro mapeado (`VersaillesError`) é registrado no emitter **antes** de qualquer `stop()`, então o fim do stream carrega o erro em vez do fim limpo que o finish-once engolia. Cancelamento não é registrado como falha (consumidor cancelado vê fim limpo, como antes); o caminho `didStopWithError` segue intocado. Testes sem TCC sobre o emitter: `streamStartupFailureSurfacesAsStreamErrorInsteadOfCleanEnd` e `streamStopWithoutStartupFailureEndsCleanly`.
- **R3 — waiters/atividade sem teste e janela de atividade perdida: corrigidos.** A finalização do start virou `ScreenStreamSession.State.completeStart(appliedActivity:)`, usada pela sessão real: atividade pedida entre a leitura de `desiredActivity` e `requestedActivity = nil` **não é mais descartada** — volta como `pendingActivity` e é aplicada logo após o start (com limpeza condicional `clearRequestedActivity(ifCurrent:)`); atividade igual à aplicada é consumida, e um `setActivity` posterior com outro nível não é apagado. O `requestStop()` também virou método do `State`, reutilizado pelo `stop()` real. Os testes exercitam o `State` diretamente, sem TCC e sem `SCStream`: `screenStartupDoesNotLoseActivityRequestedDuringStart` (atividade durante o startup é aplicada; atividade igual é consumida) e `screenStopDuringStartupWaitsForStartAndIsNotMarkedStarted` (com `startInProgress`, `requestStop` devolve `waitForStart`, o waiter é retomado na conclusão, a sessão não nasce `started` e o próximo `requestStop` para imediatamente).
- **R4 — silêncio de `changes` no default: corrigido.** O `logSink` de `AXAccessibilityReader` e de `AccessibilityChangeCenter` deixou de ser opcional: o padrão é `StderrLogSink()` (não nulo), então `changes` sem permissão (e observer não instalável) sempre deixa um warning em stderr sem nenhum dado de tela/elemento. Quem injeta um sink próprio continua podendo fazê-lo. Teste: `accessibilityReaderDefaultsToANonNilStderrLogSink` (padrão é stderr; sink injetado substitui).

### Validação desta rodada (macmini, cópia de trabalho)

- `swift build --scratch-path ~/.versailles-build/lenotre --jobs 2 --target VersaillesMac -Xswiftc -warnings-as-errors`: limpo;
- testes puros/sem TCC dos Olhos tocados nesta rodada: **13/13 passando** (`accessibilityTimeBudget*`, clamp, `snapshotBudgetBornBeforeResolveAndLockWaitIsChargedEndToEnd`, `synchronousCriticalSection*`, run loop do center, `changesWithout*`, default de `LogSink`, mapper de erros, `streamStartupFailure*`, `streamStopWithout*`, `screenStartupDoesNotLose*`, `screenStopDuringStartup*`);
- testes vivos: no macmini o `VersaillesTestHost` está em Aqua com Acessibilidade concedida, mas `CGPreflightScreenCaptureAccess()` segue **falso** — os 3 testes de `screenCaptureKit*` `.requiresTCC` ficam **pulados** (não contornei; falta o Gabriel conceder Gravação de Tela ao `VersaillesTestHost.app`, §5 acima, nunca ao `sshd-keygen-wrapper`). Tentei rodar os vivos de AX via `versailles-testhost run` com o `swiftpm-testing-helper` do scratch path: a invocação voltou silenciosa/inconclusiva, então **não** reivindico re-execução viva nesta rodada; valem a validação em Aqua no imac da entrega anterior (§2, achado 8) e os testes sem TCC acima;
- o `swift test` completo do alvo `VersaillesMacTests` tem 2 falhas em `RequiresTCCTests` de Speech (área do Lully, transcrição de arquivo) que não passam por código dos Olhos e já existiam neste ambiente; não foram tratadas aqui.

### Observação sobre o observador (R-pos-entrega)

O `ScreenObserver` mudou depois da entrega aos Olhos (correções OBS1–OBS11; ver `docs/arquitetura/notas-2/lenotre.md`, seção da retomada): validação de `@eN` rejeita geração invalidada também durante o assentamento, valores de campos seguros são zerados no snapshot entregue, cancelamento compartilhado usa contagem de interessados, novo protocolo `DetailedObserver`, relógio injetável para testes e lookup do frontmost com teto. Os 26 testes do observador passam 3× seguidas; nenhum contrato foi alterado.
