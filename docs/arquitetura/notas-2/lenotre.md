# Notas da Fase 2 — Le Nôtre (observador do ciclo)

**Data:** 19/12/2026 · **Peça:** observador em tempo real (`Sources/VersaillesRuntime/Observation/`)

## O que foi entregue

Arquivos novos em `Sources/VersaillesRuntime/Observation/`:

- `ScreenObserver.swift` — actor portátil conforme à porta `Observer` do Bontemps, implementado somente sobre `AccessibilityReader` e `ScreenSource`:
  - **pré-busca não bloqueante:** `beginActiveObservation()` liga a captura em fps ativo, inicia os monitores de quadros e de notificações AX e dispara o primeiro snapshot sem esperar a travessia AX terminar;
  - **captura em paralelo:** o stream reduzido de `ScreenSource.frames` roda enquanto o snapshot AX é montado; as transições `active`/`idle` são enfileiradas e serializadas sem bloquear a escuta nem permitir que um `idle` atrasado ultrapasse um `active` mais novo;
  - **snapshot vigente com geração:** cada observação publicada recebe uma geração monotônica; `reobserve(after:)` incrementa um epoch interno antes da espera de assentamento, cancela/descarta qualquer snapshot em voo iniciado antes da ação e impede que ele publique uma geração velha;
  - **validação de `@eN`:** `validateElementReferences(in:generation:)` extrai as referências de `click`, `scroll`, `typeText`, `performElementAction` e `setValue`, rejeita geração antiga com `ScreenObserverError.staleElementReference` e rejeita elemento ausente com `VersaillesError.elementNotFound`;
  - **assentamento sem espera fixa longa:** depois da ação o observador aguarda o primeiro sinal entre diff de quadro reduzido estável e notificação AX, com teto configurável (`settleTimeout`, padrão 450 ms). O diff exige razão de mudança baixa (`frameSettleChangeRatio`, padrão 1%) depois de uma janela quieta (`frameSettleQuietWindow`, padrão 30 ms) medida desde a ação ou desde o último quadro instável;
  - **re-observação fresca:** depois do assentamento um snapshot AX novo é capturado. Um quadro já recebido antes da chamada de `reobserve` nunca é reutilizado como evidência visual pós-ação; a sequência de recepção dos quadros, não o relógio de parede, decide essa frescura;
  - **ociosidade:** `endActiveObservation()` derruba a captura para `.idle`, cancela o monitor AX e agenda a parada do stream de tela (`idleStopDelay`, padrão 30 s). Reentrar em sessão antes do prazo cancela a parada e mantém o stream vivo;
  - **cancelamento:** `stop()` cancela snapshot em voo, monitores, espera de assentamento e timer de ociosidade. A espera de assentamento também é cancelável sem vazar continuations, inclusive quando o cancelamento ganha a corrida do registro da continuation.
- `ObservationMetadata.swift` — formato detalhado aditivo (`ScreenObservation`) com o `ObservationUpdate` exigido pela porta, geração, metadados brutos para o gate e medição.
- `SettleSignalCenter.swift` — registro thread-safe das esperas de assentamento e da corrida entre diff, notificação AX, timeout e cancelamento.

A conformidade à porta congelada continua simples: `currentObservation()` e `reobserve(after:)` devolvem `ObservationUpdate`. Os detalhes ficam em `currentDetailedObservation()` e `reobserveDetailed(after:)`, sem exigir mudança de implementações antigas nem editar contratos.

## Formato dos metadados combinado com Vauban e Bontemps

A negociação foi fechada com os dois: o transporte para o gate privilegia **fatos brutos**, não semântica pré-classificada. `ObservationMetadata` carrega:

- `focusedApp: AppRef?` — app em primeiro plano reportado pelo leitor, com fallback factual para `snapshot.app`;
- `focusedElement: ObservedFocusedElement?` — id, dono (`pid`/bundle/nome), `rawRole`, `subrole` e dica `isSecure` do elemento com foco. Esse item atende ao pedido da revisão do app para `type`/`press` sem alvo explícito;
- `elementOwners: [ElementID: AppRef]` — dono por elemento. Como a árvore AX concreta é de uma aplicação, `element.app ?? snapshot.app` é fato da raiz da árvore; não fabricamos pid desconhecido;
- `secureElementIDs` e `focusedElementIsSecure` — dicas conservadoras derivadas principalmente de `rawRole`/`subrole` (`AXSecureTextField`) e, secundariamente, de rótulos localizados de senha/OTP. O gate continua sendo autoridade e pode fazer união com os fatos brutos;
- `ownVersaillesElementIDs` — somente diagnóstico/auditoria; não deve alimentar o gate como booleano pré-computado;
- `containsScreenReadText` — marca conservadora de que a observação entregue ao roteador/planejador contém texto de tela em AX ou imagem da qual um modelo visual possa ler texto;
- `screenTextSource` — fica `nil` nesta rodada. Não inventamos `.webPage`/`.document` por heurística de app; o evento de taint continua sendo gravado pela composição/coordenador somente quando esse conteúdo entra no canal de instrução.

Os sinais derivados são dicas de diagnóstico. Vauban deriva as decisões do gate deterministicamente dos fatos brutos, conforme a posição anti-F1 fechada com Bontemps.

## Exclusão da UI do próprio Versailles

Pedido confirmado pela revisão do app/Dangeau: o snapshot que vai ao roteador/planejador não deve conter as janelas do próprio Versailles. O observador agora:

1. força `captureConfiguration.excludeOwnWindows = true`, mesmo se o chamador passar `false`;
2. remove do snapshot entregue em `ObservationUpdate` todos os elementos cujo dono combina com a identidade própria injetável (`ownProcessID` ou `ownBundleIdentifiers`);
3. limpa `focusedElement` e arestas `parent` que apontariam para elementos removidos;
4. remove `windowTitle` quando a própria aplicação do snapshot é Versailles;
5. mantém os fatos brutos no metadata (`focusedElement`, `elementOwners`, `ownVersaillesElementIDs`) para que o gate saiba quando o foco está numa UI própria de confirmação, sem expor esses controles ao planejador.

A identidade própria é injetável porque pid/bundle dependem da composição do app. O padrão cobre o processo atual e `Bundle.main`; se a janela de confirmação viver em outro processo/helper, a composição precisa injetar o bundle correspondente.

## Geração e invalidação

- `generation` começa em 1 na primeira observação publicada; zero significa que ainda não há snapshot.
- Toda chamada de `reobserve(after:)` invalida a geração anterior antes de esperar a interface assentar.
- Um prefetch ou `current` em voo iniciado antes da ação é cancelado e protegido por epoch: mesmo que o leitor AX não respeite cancelamento cooperativo, ele não publica uma geração velha.
- `elementsInvalidated` volta `true` nas observações depois que já existia geração anterior, refletindo a semântica combinada: referências antigas não são reutilizáveis.
- Há uma janela curta de reuso de prefetch/current (`snapshotReuseWindow`, padrão 500 ms) somente enquanto a geração não foi invalidada.

## Medição para `bench/LoopLatency`

`ObservationMeasurement` traz, para cada observação nova:

- tipo (`prefetch`, `current`, `reobserve`) e geração;
- instantes monotônicos de início/fim da operação e início/fim do snapshot AX;
- `snapshotDuration`;
- `settleDuration` e `settleEvidence` (`frameDiff`, `accessibilityChange`, `timeout`, `cancelled`) quando houver re-observação;
- quantidade de elementos entregues, truncamento, presença de imagem, id do quadro e flag de reuso.

`measurementEvents()` expõe um `AsyncStream` multiassinante com buffer limitado. Não usei `EventBus` porque o contrato de eventos está congelado e não tem caso de métrica de observação.

## Testes

`Tests/VersaillesRuntimeTests/Observation/ScreenObserverTests.swift` usa apenas test doubles locais e determinísticos, sem hardware/TCC. Cobertura atual: **15/15 passando, 0 pulados**:

1. pré-busca não bloqueia, `current` compartilha o snapshot em voo e depois reutiliza a janela curta de cache;
2. geração, invalidação e rejeição de `@eN` antigo;
3. assentamento por diff de quadro reduzido;
4. assentamento por notificação AX;
5. teto de tempo;
6. queda para `idle` e parada posterior do stream;
7. metadados de app em foco, elemento focado, dono, campo seguro e proveniência de texto de tela;
8. elisão de snapshot composto só por UI própria do Versailles;
9. imagem marcando potencial texto de tela mesmo sem texto AX;
10. emissão de medições de snapshot e assentamento;
11. prefetch em voo nunca reutilizado através de uma ação;
12. cancelamento durante assentamento sem vazamento de waiter;
13. reentrada em sessão antes do prazo de ociosidade mantendo o stream vivo;
14. `excludeOwnWindows` sempre forçado na configuração efetiva;
15. um único quadro estável cedo assenta no prazo da janela quieta, sem exigir outro quadro nem cair no timeout.

## Validação

Na cópia `~/work/versailles-lenotre`:

- `swift build --scratch-path ~/.versailles-build/lenotre --jobs 2 --target VersaillesRuntime -Xswiftc -warnings-as-errors` ✅
- `swift test --scratch-path ~/.versailles-build/lenotre --jobs 2 --filter ScreenObserverTests` ✅ **15/15**, 0 pulados
- `sh scripts/check-portable.sh` ✅ `portable targets have no forbidden imports or unallowlisted traps`

`Package.swift` e os contratos foram comparados/atualizados a partir do sync antes da validação final.

## Limites conhecidos

1. **Cobertura AX da UI própria:** a porta `AccessibilityReader.snapshot` representa a árvore de uma aplicação/janela. A remoção de elementos próprios é completa quando eles aparecem nessa árvore; se uma janela auxiliar própria de outro processo ficar sobre um app de terceiro sem entrar na árvore observada, o AX não a vê. A captura de imagem continua protegida por `excludeOwnWindows`, e o pid/bundle do helper precisa ser injetado na configuração.
2. **Diff baixo não é prova absoluta de assentamento:** um quadro quase idêntico pode significar tanto interface estável quanto efeito visual ainda não iniciado. A janela quieta reduz esse falso positivo e o teto limita a espera; essa incerteza é inerente ao sinal visual.
3. **Notificação AX assenta imediatamente:** por decisão do formato, a primeira evidência vence. Uma notificação AX pode chegar antes do fim de uma animação; quem precisar de mais conservadorismo pode aumentar a janela/ajustar a política, sem espera fixa longa.
4. **Campo seguro por rótulo é heurística:** `AXSecureTextField`/subrole são fatos fortes; rótulos como “senha”, “password” e “OTP” são apenas dicas conservadoras e podem ter falso positivo/negativo. O gate deve usar a união conservadora, não depender só da heurística.
5. **Sem teste de hardware nesta suíte:** os testes são portáteis e não exigem TCC. A integração com `AXAccessibilityReader` e `ScreenCaptureKitSource` reais fica para composição/TestHost.
6. **Fakes locais de teste:** os fakes públicos existentes não expõem ganchos suficientemente determinísticos para corrida de prefetch/cancelamento e streams diretos. Como `VersaillesTestSupport` está fora dos meus caminhos nesta fase, os test doubles controlados ficaram privados ao arquivo de teste.

## Pendências de contrato/integração

1. **Transportar geração no planejamento:** `PlannedStep` e/ou a proveniência produzida pelo parser/roteador precisam carregar `snapshotGeneration`. Então o coordenador poderá validar pares `(ElementID, generation)` em vez de validar somente contra o snapshot vigente. Bontemps já registrou essa pendência; a API local `validateElementReferences` está pronta.
2. **Transportar fatos brutos até o gate:** o ciclo precisa de um caminho tipado para levar `focusedApp`, `focusedElement`, `elementOwners`, sinais seguros e `containsScreenReadText` ao `StepGateContext`/adaptador do Vauban sem depender de tipo concreto do observador. Hoje eles estão disponíveis em `ScreenObservation` detalhado.
3. **Fonte honesta de texto de tela:** apoiar o pedido do Vauban por um caso `.screen` (ou `.other`) em `ExternalContentSource`; enquanto isso `screenTextSource=nil` é deliberado.
4. **Identidade própria injetável na composição:** Le Brun precisa preencher `ownProcessID`/`ownBundleIdentifiers` com todos os processos/helpers que apresentam UI de confirmação do Versailles, além de manter `excludeOwnWindows` ativo.
5. **Integração do Le Brun:** o `ScreenObserver` pode substituir o `ShellObserver` provisório recebendo os adaptadores concretos de `AccessibilityReader`/`ScreenSource`. Para aproveitar os metadados, a composição deve reter também a referência concreta/detailed, não apenas o existential `Observer`.

## Dependência do Gabriel

Nenhuma dependência nova. Esta entrega é portátil, testada com fakes e não exige concessão adicional de TCC.

## Correções da re-revisão do Saint-Simon (OBS1–OBS11) e residuais pós-entrega

Retomada em 19/12/2026 (sessão anterior encerrada no meio; o trabalho parcial na cópia foi conferido, a cópia foi atualizada a partir da pasta sincronizada sem sobrescrever a área `Observation/` e compilou antes de prosseguir). O relatório é `~/versailles-briefs/revisao-f2-observer.md`.

### Bloqueantes

- **OBS1 — `@eN` velho aceito durante o assentamento: corrigido.** `validateElementReferences` agora rejeita qualquer referência quando `latestGenerationInvalidated` está ativo, mesmo que `generation` ainda seja a antiga (ela só avança na publicação). Teste: `staleReferenceIsRejectedDuringTheSettleWindow` — invalida, espera o waiter de assentamento registrar e valida a referência antiga ainda assentando.
- **OBS2 — valor de campo seguro no snapshot do planejador: corrigido.** `plannerFacingSnapshot` zera o `value` de todo elemento seguro com o mesmo predicado que alimenta `secureElementIDs` no metadata — portanto vale em `current`, `reobserve` e especulação (o snapshot entregue é construído uma única vez, em `captureSnapshotBody`). O fato continua no metadata para o gate. Teste: `secureFieldValuesAreStrippedFromThePlannerFacingSnapshotOnEveryPath`, cobrindo `AXSecureTextField` por papel, por subrole e pela heurística de rótulo (password, senha, PIN, CVV, token, código de verificação), com campo normal preservando o valor. O matcher de rótulo passou a casar por tokens alfanuméricos inteiros (`Senha:` casa; `typing` não casa `pin`).

### Importantes

- **OBS3 — cancelamento compartilhado: corrigido por contagem de interessados.** Cada chamador de `currentDetailedObservation`/`reobserveDetailed` registra um interesse (`testingInflightInterestCount`); o cancelamento de um chamador só o desliga da espera (`ObserverValueWaiter` local) e a task compartilhada só é cancelada quando o último interessado sai, além de `stop()`/invalidação. Teste: `cancellingOneSharedCallerDoesNotCancelTheSiblingOrTheSnapshot` (2 chamadores no mesmo snapshot bloqueado em gate, cancela 1, o outro recebe a observação; 1 traversal AX).
- **OBS4 — geração/metadados até coordenador e gate: API estável exposta do meu lado.** Novo protocolo público `DetailedObserver` (em `ObservationMetadata.swift`), sem exigir o tipo concreto: `currentGeneration()`, `validateElementReferences(in:generation:)`, `currentDetailedObservation()`, `reobserveDetailed(after:)` e `measurementEvents()`. `ScreenObserver` conforma a ele além da porta `Observer`. Teste: `detailedSurfaceIsUsableThroughTheProtocolWithoutTheConcreteType` (uso via `any DetailedObserver`). O transporte de `(ElementID, generation)` pelo `PlannedStep` e dos fatos brutos ao `StepGateContext` continua dependência registrada de Bontemps/Le Vau/Le Brun (itens 1–2 das pendências acima), como o briefing já previa.
- **OBS5 — testes das corridas e relógio falso: corrigido.** Novo `ObservationClock` interno (produção: relógio contínuo; testes: `ManualObservationClock`, que só avança quando o teste avança) usado no teto de assentamento, no fim da janela quieta, no `idleStopDelay` e no timeout do lookup do frontmost. Os três `sleep` fixos apontados saíram: prefetch usa `testingInflightInterestCount`, o frame instável usa `testingSettleWaiterVersions` e o idle usa relógio manual. Cobertura nova: OBS1 acima, OBS2 acima, OBS3 acima, `stop()` durante assentamento (`stopDuringSettlementCancelsTheWaiterAndFinishesMeasurementStreams`: waiter zerado, stream de medições terminada), monotonicidade dos instantes (`measurementInstantsNeverGoBackwards`) e limite do buffer de 64 do broadcast com assinante lento (`measurementBroadcastKeepsOnlyTheNewestBufferForSlowSubscribers`, direto no `ObservationMeasurementBroadcast`).

### Menores (OBS6–OBS11)

- **OBS6 — descendente de UI própria sem dono próprio: corrigido.** A poda propaga por ancestralidade (filhos/netos de elemento próprio removidos mesmo com `app == nil`). Teste: `descendantOfOwnUIWithoutOwnAppIsElided`.
- **OBS7 — `stop()` e transições enfileiradas: corrigido.** `CaptureActivityController` mantém todas as tarefas pendentes (`pendingTasks`), confere `stopped` antes de cada `setActivity` e o `stop()` cancela todas (antes só a cauda); `deinit` do observador também chama `stop()`. Teste: `queuedActivityTransitionDoesNotRunAfterStop`.
- **OBS8 — sinal AX anterior à ação: corrigido.** Cada waiter carrega `baselineAccessibilityChangeAt` (instante da chamada de `reobserve`); notificações com `at` anterior ao baseline são ignoradas, como os quadros pré-ação. Teste: `accessibilitySignalPredatingTheActionDoesNotSettle` (notificação velha de um kind ignorada; a nova, de outro kind, assenta).
- **OBS9 — `frontmostApplication()` pendurado: corrigido.** Lookup limitado por `frontmostLookupTimeout` (padrão 75 ms) via `FrontmostApplicationLookup` sobre o `ObservationClock`; ao estourar, vale o fallback factual `snapshot.app`. Teste: `hungFrontmostLookupTimesOutAndFallsBackToTheSnapshotApp`.
- **OBS10 — medições/configuração: corrigido nos três itens.** (a) `idleFPS` padrão do observador é **0,2** (contrato de `ScreenSource.setActivity(.idle)`), não 1. (b) O reuso de cache carimba `measurement.reusedAt` (instante monotônico do reuso) sem alterar os instantes da operação original. (c) As tasks de conclusão da janela quieta ficam registradas no waiter (`quietTasks`) e são canceladas quando outra evidência vence ou o waiter completa — sem órfãs dormindo. A nota sobre `complete` trocar a evidência reportada na borda do teto permanece: o primeiro a completar vence, sem double-resume (correto, só ruidoso).
- **OBS11 — `screenTextSource` sempre `nil`: mantido e justificado.** É a escolha honesta já registrada (o enum `ExternalContentSource` não tem caso de tela; inventar `.webPage`/`.document` por app seria falsa precisão). O pedido de contrato (caso `.screen`/`.other`) segue nas pendências, a cargo de Vauban/orquestrador. Não é defeito e nenhuma ação de código foi tomada.

### Validação desta retomada (cópia `~/work/versailles-lenotre`, macmini)

- `swift build --scratch-path ~/.versailles-build/lenotre --jobs 2 --target VersaillesRuntime -Xswiftc -warnings-as-errors`: limpo;
- `swift test --scratch-path ~/.versailles-build/lenotre --jobs 2 --filter ScreenObserverTests`: **26/26 passando, 0 pulados, 3 rodadas seguidas** (antes: 15);
- `sh scripts/check-portable.sh`: passa.

### Arquivos desta rodada

- `Sources/VersaillesRuntime/Observation/ObservationClock.swift` (novo),
- `Sources/VersaillesRuntime/Observation/ScreenObserver.swift`,
- `Sources/VersaillesRuntime/Observation/ObservationMetadata.swift` (inclui o protocolo `DetailedObserver` e `reusedAt`),
- `Sources/VersaillesRuntime/Observation/SettleSignalCenter.swift`,
- `Tests/VersaillesRuntimeTests/Observation/ScreenObserverTests.swift` (26 testes),
- estas notas.

## Rodada 2 do observador (OBS2b, OBS4b, OBS3b, OBS5b, R2b/R3b e `imageFrameInPoints`)

Data: 19/12/2026 · Briefing: `~/versailles-briefs/lenotre-observer-r2.md` e re-revisão em `~/versailles-briefs/revisao-f2-observer.md`.

### OBS2b (bloqueante) — política de lista branca falhando para o lado seguro

A heurística de lista negra foi substituída por `ObservationValuePolicy` (`Sources/VersaillesRuntime/Observation/ObservationValuePolicy.swift`), fonte única e testável da política de exposição de `value`:

- **(a) Lista branca de editáveis:** `value` de elemento editável só sai ao roteador/planejador quando **todas** valem:
  - `rawRole` está na lista branca (`AXTextField`, `AXTextArea`, `AXSearchField`, `AXComboBox`);
  - nem `rawRole` nem `subrole` têm evidência de papel seguro (`secure` + `text|field|edit|input|entry|box`, `password`, `passwd`, `passcode`, `secret`, etc.);
  - nenhum sinal de segredo aparece no próprio elemento (`title`, `label`, `placeholder`, `help`), em ancestrais/grupo pai (subindo por contêineres até antes de `.window`) nem nos irmãos do mesmo grupo (e, em snapshots planos com `parent == nil`, nos irmãos não editáveis imediatamente anteriores até o editável prévio — inclui `value` dos irmãos `AXStaticText`).
- **(b) Sinais de segredo multilíngues (13 línguas + emojis):** `pt`, `en`, `es`, `fr`, `de`, `it`, `nl`, `ja`, `zh` (simplificado e tradicional), `ko`, `ru`, `ar` e `hi`, cobrindo `senha`, `palavra-passe`, `password`, `passwd`, `pwd`, `contraseña`, `clave`, `mot de passe`, `motdepasse`, `Passwort`, `パスワード`, `密码`, `비밀번호`, `пароль`, `كلمة المرور`, `पासवर्ड`, `PIN`, `CVV`, `CVC`, `código`, `token`, `OTP`, `2FA`, `chave`, `secret` e marcadores de emoji (`🔒`, `🔐`, `🔏`, `🔑`, `🗝`, `🛡`, `🪪`). Termos latinos fazem separação de camelCase e fronteira letra/dígito (`Password123`, `userPassword`) sem falso positivo em `typing`, `opinion` ou `tango`; scripts não latinos (ja, zh, ko, ru, ar, hi) usam substring normalizada por NFKC para não fragmentar marcas combinantes de devanágari/árabe ou texto CJK sem espaço.
- **(c) Sem rótulo textual / papéis customizados:** elemento editável sem rótulo alfabético (vazio, só espaço, só emoji ou só símbolos) e qualquer papel desconhecido/customizado (`AXSecureField`, `AXSecureText`, `Secure-TextField`, `AXCustomInput`, `.other`) falham fechado.
- **(d) Serialização e metadata:** todo valor ocultado não-nulo é serializado como `<hidden len=N>` (`nil` permanece `nil`). O `ObservationMetadata` ganhou `hiddenValueElementIDs: Set<ElementID>` (padrão `[]` para compatibilidade) e mantém todos os elementos secretos ou ocultados também em `secureElementIDs` (e em `focusedElementIsSecure` quando em foco), preservando o comportamento fail-closed do gate.
- **(e) Não editáveis e redação:** elementos não editáveis de papéis conhecidos (ex.: `AXStaticText`, `AXButton`) preservam `value` passando por `PrivacyRedactor().redactText(value).text`. Valores editáveis liberados pela lista branca também passam por `PrivacyRedactor` como defesa em profundidade (deixando intactos `"Maria Silva"`, `"Versailles"`, `"Meeting at 3pm"`, `"Brazil"`, `"hello"`).

### OBS4b (importante) — porta única e fail-closed

- `DetailedObserver` (em `ObservationMetadata.swift`) permanece a **única porta detalhada** do lado do observador (é a adotada pelo Le Brun).
- `validateElementReferences(in:generation:)` agora rejeita explicitamente em fail-closed quando `referenceGeneration == 0` (ausente/desconhecida), `generation == 0`, `latestGenerationInvalidated == true` (janela de assentamento) ou divergência de geração.
- `ShellObserver` provisório **não** foi tocado (troca em andamento pelo Le Brun).
- **Pedido exato para o Bontemps (`Sources/VersaillesRuntime/Loop/` — fora dos caminhos do Le Nôtre):**
  1. Remover o protocolo duplicado `DetailedObservationProvider` e `extension ScreenObserver: DetailedObservationProvider {}` em `Sources/VersaillesRuntime/Loop/LoopPorts.swift:9-17`;
  2. Trocar os casts `as? any DetailedObservationProvider` em `Sources/VersaillesRuntime/Loop/SessionCoordinator.swift:632,639` por `as? any DetailedObserver`;
  3. Em `SessionCoordinator.swift:1148` / `1633-1650`, substituir a comparação local fail-open `validateElementReferenceGeneration` pela chamada `try await detailed.validateElementReferences(in: action, generation: stepProvenance?.snapshotGeneration ?? 0)` quando o observer conformar a `DetailedObserver`, tratando geração ausente/zero como rejeição fail-closed para ações com `@eN`.

### OBS3b (menor)

- Em `ScreenObserver.removeInterest`, ao zerar `interestedWaiters`, `inflightObservation` é limpo **sincronamente** antes de cancelar a task compartilhada; além disso `currentDetailedObservation()` só reutiliza `inflightObservation` se `!existing.task.isCancelled`. Novo teste `cancellingAllCallersDoesNotLeakCancelledTaskToNextCaller` prova ausência de `CancellationError` espúrio na chamada seguinte.

### OBS5b (menor)

- `ManualGate` em `ScreenObserverTests.swift` deixou de fazer polling de 1 ms e passou a usar continuações com cancelamento imediato via `withTaskCancellationHandler`.
- `queuedActivityTransitionDoesNotRunAfterStop` deixou de usar 20 `Task.yield()` fixos e passou a aguardar o término real das tarefas canceladas via `observer.testingAwaitStoppedActivityTasks()`.

### Item extra do orquestrador — `imageFrameInPoints`

- `ScreenObservation` agora expõe `public var imageFrameInPoints: Rect?` (padrão `nil`), preenchido em `ScreenObserver.captureSnapshotBody` com o `frame.frameInPoints` do **mesmo** `ScreenFrame` local que forneceu `update.image` (e `nil` sempre que `image == nil`, inclusive com `includeImageInUpdates == false`), e preservado no reuso de cache.
- Como `ObservationUpdate.imageFrameInPoints: Rect?` ainda **não** existe em `LoopPorts.swift` na pasta sincronizada (fora dos caminhos do Le Nôtre), deixei um `TODO(OBS-frame)` no ponto exato da construção de `ObservationUpdate` em `ScreenObserver.swift` para repassar `imageFrameInPoints: imageFrameInPoints` assim que o Bontemps adicionar o campo.
- Novo teste: `imageFrameInPointsMatchesDeliveredImageFrameExactly`.

### R2b e R3b dos Olhos (`revisao-1b-lenotre.md`) — análise

- **R2b (corrida de cancelamento no startup de `ScreenStreamSession`):** no caminho `addStreamOutput`/`startCapture`, a corrida já está fechada: `ScreenStreamSession.stop()` recebe `.waitForStart` enquanto `startInProgress == true`, e `clearFailedStart` chama `emitter.recordStartupFailure(error)` **antes** de limpar `startInProgress` e acordar os waiters. O cenário residual citado na revisão ocorre apenas se o consumidor cancelar durante `makeStreamSession` (antes de a sessão existir — fim limpo esperado) ou se algum teste chamar `emitter.finishForStop()` diretamente sem passar por `requestStop()`. Nenhuma mudança de código foi necessária em `ScreenCaptureKitSource.swift`.
- **R3b (`start()` real sem cobertura sem TCC):** cobrir o corpo completo de `start()` sem TCC exigiria introduzir uma abstração de `SCStream` falso sobre o caminho de streaming já validado em Aqua no imac (0,447 s). Por não ser correção pequena, fica anotado para uma futura fixture dedicada de SCK falso.

### Validação (cópia `~/work/versailles-lenotre`, macmini)

> Nota de ambiente: na cópia sincronizada havia duas divergências pré-existentes de outras áreas (registradas em `notas-2/bontemps.md`): `SafetyStepGate.swift` (Vauban) lia flags antigas removidas de `StepGateContext`, e `TurnRouterEngine.swift:639` (Colbert) retornava `Void` em vez de `PreparedRoute?` (além dos testes antigos `TurnRouterSpeculationTests.swift` e `SafetyStepGateTests.swift`). Para validar `Observation/` localmente sem tocar em arquivos alheios na pasta sincronizada, apliquei dois shims mínimos **somente** em `~/work/versailles-lenotre/` e isolei temporariamente os dois testes alheios durante o `swift test` (restaurados logo após; **nada fora dos caminhos do Le Nôtre foi copiado de volta**).

- `swift build --scratch-path ~/.versailles-build/lenotre --jobs 2 --target VersaillesRuntime -Xswiftc -warnings-as-errors` ✅ (`Build complete! (2,10 seg)`)
- `swift build --scratch-path ~/.versailles-build/lenotre --jobs 2 --target VersaillesMac -Xswiftc -warnings-as-errors` ✅ (`Build complete! (9,12 seg)`)
- `swift test --scratch-path ~/.versailles-build/lenotre --jobs 2 --filter ScreenObserverTests` (3× seguidas) ✅ **32/32, 0 pulados** nas 3 rodadas (0,036 s / 0,035 s / 0,036 s)
- `sh scripts/check-portable.sh` ✅ `portable targets have no forbidden imports or unallowlisted traps`

### Arquivos entregues nesta rodada

- `Sources/VersaillesRuntime/Observation/ObservationValuePolicy.swift` (novo)
- `Sources/VersaillesRuntime/Observation/ObservationMetadata.swift`
- `Sources/VersaillesRuntime/Observation/ScreenObserver.swift`
- `Tests/VersaillesRuntimeTests/Observation/ScreenObserverTests.swift` (32 testes)
- `docs/arquitetura/notas-2/lenotre.md`

## Rodada 3 do observador (OBS2c, OBS2d, OBS6b e OBS7b)

Data: 19/12/2026 · Briefing: `~/versailles-briefs/lenotre-observer-r3.md` (re-revisão 2 do La Bruyère).

### OBS2c (bloqueante) — vizinhança plana nos dois sentidos e ancestral em qualquer profundidade

- **Ramo plano (`parent == nil`) em `ObservationValuePolicy.classify`:** duas passadas lineares (esquerda→direita e direita→esquerda) agora verificam os vizinhos anteriores **e** seguintes até e **incluindo** o rótulo/sinal do elemento editável adjacente (ignorando elementos com `parent != nil` no meio). Isso fecha:
  - **N2:** `[campo("Value"), staticText("Password")]` oculta `Value`;
  - **N3/E2E:** `[campo("Password"), campo("Confirm")]` oculta `Confirm` de ponta a ponta (valor `<hidden len=N>`, presente em `secureElementIDs` e `hiddenValueElementIDs`), mantendo campos distantes não vizinhos (ex.: `"Nome"`) expostos.
- **Ramo agrupado (`parent != nil`):** contagem pré-calculada `groupSecretCounts[parentID]` em O(1) por elemento (`groupCount - selfCount > 0`), mantendo N3b/N4 verdes.
- **Ancestral em qualquer profundidade (N5/N5b/N5c):** a subida em `hasSecretAncestor(at:)` agora percorre a cadeia de `parent` até a raiz (`-1`), sem parar em `.window` nem exigir papel contêiner dos intermediários (`staticText` etc.), com guarda de ciclo e memoização.

### OBS2d (importante) — substring forte, termos faltantes e normalização do árabe

- **Palavras coladas / ALLCAPS / PascalCase (N1/N20):** adicionada `latinStrongSubstrings` (casada sobre o texto em minúsculas com diacríticos dobrados), cobrindo `USERPASSWORD`, `XMLPassword`, `UserPwd`, `Passwortfeld`, `Wachtwoordveld`, `senhanova` etc. Termos curtos ambíguos (`pin`, `tan`, `cle`, `cid`, `csc`, `cvn`) continuam por token exato para preservar `Pineapple`, `Shipping`, `Typing notes`, `Opinion`, `Tango`.
- **Termos adicionados (N6/N8):** `authentication`, `authenticator`, `two factor`/`twofactor`, `parola d'ordine` (`parola d ordine` / `paroladordine`), além de `2FA`/`2-FA`.
- **Árabe com diacríticos e tatweel (N7):** `normalizeForNonLatin` aplica NFKC (mantendo katakana halfwidth `ﾊﾟｽﾜｰﾄﾞ` → `パスワード`), remove tatweel (`U+0640`), marcas combinantes árabes (`U+064B–U+065F`, `U+0670`, `U+06D6–U+06ED`) e caracteres de largura zero (`U+200B–U+200F`, `U+FEFF`), e dobra formas de alef (`أ إ آ ٱ` → `ا`), fechando `"كلمة المَرور"`, `"كلمـة المرور"` e `"رمز التَّحَقُّق"`.
- **Sem force unwrap:** alef árabe (`"\u{0627}"`) declarado como constante estática (`check-portable` limpo).

### OBS6b (desempenho) — 2,27 s → 19 ms para 5.000 elementos em debug

- Cache por texto distinto (`textSignalCache`) e por `(rawRole, subrole)` (`secureRoleCache`) dentro de `classify`.
- Tabelas estáticas pré-compiladas para frases latinas (`phrasesByFirstToken` e `compactedPhraseTokens`) eliminando o `split` por elemento.
- Atalho ASCII (`utf8.allSatisfy { $0 < 0x80 }`) evitando NFKC/diacríticos/emoji/non-Latin em textos ASCII.
- Passada única por índice (`[Bool]`/`[Int]` em vez de múltiplos lookups por `ElementID`), ancestral memoizado em O(1) amortizado, `groupSecretCounts` em O(1) e vizinhança plana em duas passadas O(N).
- Teste `classifyingFiveThousandFlatElementsMeetsPerformanceBudget`: **0,019–0,020 s em debug** (meta < 600 ms debug / < 150 ms release; antes: 2,27 s).

### OBS7b — `imageFrameInPoints` no `ObservationUpdate`

- Já está repassado em `ScreenObserver.captureSnapshotBody` (`imageFrameInPoints: imageFrameInPoints`, pareado ao mesmo `ScreenFrame` de `update.image`, com o `TODO(OBS-frame)` já removido) e coberto pelos testes `imageFrameInPointsMatchesDeliveredImageFrameExactly` e `imageFrameInPointsFollowsNewCaptureNotPreviousFrame`.

### Validação (cópia `~/work/versailles-lenotre`, macmini)

> Nota de ambiente: `VersaillesRuntime` compilou limpo sem nenhum shim. Em `VersaillesMac`, `SessionAssembly.swift:198` (Le Brun) ainda referenciava `SafetyGateAdapter` (substituído por `SafetyStepGate`); usei um shim local de 1 linha **somente** em `~/work/versailles-lenotre/` para validar o build de `VersaillesMac` e rodar `swift test` (nada fora dos caminhos do Le Nôtre foi sincronizado de volta).

- `swift build --scratch-path ~/.versailles-build/lenotre --jobs 2 --target VersaillesRuntime -Xswiftc -warnings-as-errors` → **limpo** (1,24 s)
- `swift build --scratch-path ~/.versailles-build/lenotre --jobs 2 --target VersaillesMac -Xswiftc -warnings-as-errors` → **limpo** (5,53 s, com shim local em `SessionAssembly.swift`)
- `swift test --scratch-path ~/.versailles-build/lenotre --jobs 2 --filter ScreenObserverTests` (3×) → **36/36, 0 pulados** nas 3 rodadas (0,031 s / 0,030 s / 0,031 s; perf 5.000 elementos: 0,019 s / 0,020 s / 0,019 s)
- `sh scripts/check-portable.sh` → **passa**

### Bordas conhecidas (OBS2e do La Bruyère)

- **N9** (texto estático com segredo fora dos padrões do `PrivacyRedactor`), **N10** (sinal de segredo apenas no `value` do próprio campo) e **N17** (fixture com `role` divergindo de `rawRole`) permanecem fora do escopo pedido nesta rodada (decisões (a) e (e) inalteradas).

### Arquivos desta rodada

- `Sources/VersaillesRuntime/Observation/ObservationValuePolicy.swift`
- `Tests/VersaillesRuntimeTests/Observation/ScreenObserverTests.swift` (36 testes)
- `docs/arquitetura/notas-2/lenotre.md`
- **OBS-frame (depois da re-revisão do La Bruyère, 19/12/2026):** resolvido o `TODO(OBS-frame)` — `ScreenObserver.captureSnapshotBody` agora passa `imageFrameInPoints: imageFrameInPoints` ao `ObservationUpdate`, sempre o `frameInPoints` do mesmo `ScreenFrame` local que forneceu a imagem e `nil` sem imagem; testes cobrem o pareamento exato, o `nil` sem imagem e a troca para o frame da captura nova via `reobserve` (nunca o da anterior), com `ScreenObserverTests` 33/33, build `VersaillesRuntime -warnings-as-errors` limpo e `check-portable` passando — o `swift test` na cópia exigiu um shim local temporário (removido antes da entrega e não copiado de volta) para o `SafetyGateAdapter` ainda ausente no `SessionAssembly.swift` sincronizado, divergência alheia a esta entrega.

## Rodada 4 do observador (OBS2f, normalização Unicode unificada)

Data: 19/12/2026 · Briefing: `~/versailles-briefs/lenotre-observer-r4.md` (re-revisão 3 do Saint-Simon).

### Decisão: última rodada de heurística de rótulo e fronteira documentada

- **A garantia forte vem de papel (`rawRole`), `subrole` e da lista branca de papéis editáveis** (`AXTextField`, `AXTextArea`, `AXSearchField`, `AXComboBox`). Papéis seguros conhecidos, papéis desconhecidos/customizados e campos editáveis sem rótulo alfabético falham fechado (`<hidden len=N>` + presença em `secureElementIDs` e `hiddenValueElementIDs`).
- **A heurística de rótulo é defesa em profundidade.** Ela reduz o risco de vazamento em controles editáveis comuns que não declaram `AXSecureTextField`, mas não substitui a semântica de papel/subrole.
- **Um rótulo adversarial fora das classes normalizadas abaixo é limitação conhecida** (ex.: sinônimo arbitrário fora do léxico, homóglifos exóticos fora do conjunto conservador, ofuscação visual sem texto AX ou inserção de caracteres invisíveis misturados com separação não coberta pela compactação de letras isoladas).

### OBS2f (bloqueante) — normalização única antes de todas as comparações

Em `Sources/VersaillesRuntime/Observation/ObservationValuePolicy.swift`, a normalização de caracteres invisíveis que antes rodava apenas em `normalizeForNonLatin` foi unificada em `normalizeForComparison(_:)` e aplicada antes de **todas** as comparações (latinas, não latinas e `isSecureRoleOrSubrole`):

1. **NFKC** (`precomposedStringWithCompatibilityMapping`), cobrindo katakana halfwidth (`ﾊﾟｽﾜｰﾄﾞ`) e formas de compatibilidade latinas (`ｐａｓｓｗｏｒｄ`, símbolos matemáticos);
2. **Remoção de todos os controles de formato da categoria `Cf`**: checagem explícita de `U+00AD` (soft hyphen), `U+200B–U+200F`, `U+202A–U+202E`, `U+2060–U+2064`, `U+2066–U+2069` e `U+FEFF`, além de `scalar.properties.generalCategory == .format`. Também mantém a remoção de tatweel/marcas combinantes árabes e dobra de alef (`أ إ آ ٱ` → `ا`);
3. **Preservação da visão não latina fiel ao script** (`nonLatinLowercased`) para emojis e `nonLatinSecretSubstrings` (assim `пароль` e `パスワード` continuam íntegros e sem perder marcas de katakana ou letras cirílicas, já limpos de `Cf`);
4. **Dobra conservadora de homóglifos cirílicos e gregos comuns em rótulos latinos** (`latinSource`), incluindo maiúsculas correspondentes: `а→a`, `е→e`, `о→o`, `р→p`, `с→c`, `у→y`, `х→x`, `ѕ→s`, `і→i`, `ј→j`, `ο→o`, `ρ→p`, `α→a`, seguida de dobra de caixa e diacríticos (`latinFolded`);
5. **Forma compactada secundária (`compactIsolatedLetters`)**: sequências de duas ou mais letras (ou dígitos) isoladas separadas por espaço/whitespace, ponto (`.`), hífen (`-`) ou sublinhado (`_`) viram uma palavra só (`p a s s w o r d` → `password`, `c.v.v` → `cvv`, `P-I-N` → `pin`, `p_a_s_s_w_o_r_d` → `password`), sem afetar palavras multiletra (`E-mail`, `Passageiros`, `Passport`).

### Testes E2E e falsos positivos

Adicionados dois testes em `Tests/VersaillesRuntimeTests/Observation/ScreenObserverTests.swift`:

- `allSixSaintSimonUnicodeBypassVariantsAndVariationsFailClosedEndToEnd`: promove as **6 variantes E2E do Saint-Simon** (`Pass\u{200B}word`, `p\u{200D}assword`, `S\u{200B}enha`, `Pass\u{202E}word`, `p a s s w o r d`, `раssword`) e cobre variações óbvias: dois zero-width (`Pass\u{200B}\u{200C}word`), soft hyphen, word joiner, invisible times, bidi isolates, BOM, RLM+ZWNJ, homóglifo + espaço + soft hyphen (`р a s\u{00AD} s w ο r d`), homóglifos cirílicos/gregos minúsculos e maiúsculos (`ѕесrеt`, `ріn`, `соdіgo`, `οtр`, `ραsswοrd`, `РАSSWОRD`, `ΡΑSSWΟRD`), separadores `.`/`-`/`_`/mistos, `2 F A`, `O T P`, `fullwidth password`, `パスワード` e `пароль` com `Cf`, além de `rawRole` `AXS\u{200B}ecureTextField`. Todos conferem `<hidden len=N>`, `secureElementIDs` e `hiddenValueElementIDs`.
- `benignFieldsIncludingPassSubstringsStayExposedAfterUnicodeNormalization`: garante que `Nome`, `Busca`, `E-mail`, `Passageiros`, `Passport`, `Passport number`, `N o m e`, `T e l e f o n e` e `Pineapple` permanecem expostos e sem flags de segurança/ocultação.

### Validação (cópia `~/work/versailles-lenotre`, macmini)

- `swift build --scratch-path ~/.versailles-build/lenotre --jobs 2 --target VersaillesRuntime -Xswiftc -warnings-as-errors` → **limpo** (9,16 s, sem shims)
- `swift build --scratch-path ~/.versailles-build/lenotre --jobs 2 --target VersaillesMac -Xswiftc -warnings-as-errors` → **limpo** (4,43 s, sem shims)
- `swift test --scratch-path ~/.versailles-build/lenotre --jobs 2 --filter ScreenObserverTests` (3×) → **38/38, 0 pulados** nas 3 rodadas (0,032 s / 0,032 s / 0,033 s; benchmark de 5.000 elementos em debug: **0,019 s / 0,017 s / 0,019 s**)
- `sh scripts/check-portable.sh` → **passa**

### Arquivos desta rodada

- `Sources/VersaillesRuntime/Observation/ObservationValuePolicy.swift`
- `Tests/VersaillesRuntimeTests/Observation/ScreenObserverTests.swift` (38 testes)
- `docs/arquitetura/notas-2/lenotre.md`

## Rodada 5 — `hitTest(_:)` para cliques por ponto (achado 1 da Sévigné)

Data: 19/12/2026 · Briefing: `~/versailles-briefs/lenotre-hittest.md` (re-revisão 2 em `~/versailles-briefs/revisao-f2-app.md`, achado 1).

### Problema

Num passo `click x,y` ou `drag` por ponto (alvo `.point`), o `plannerFacingSnapshot` já havia removido os elementos próprios do Versailles antes da publicação. Com isso, o coordenador chegava ao `SafetyStepGate` com `resolvedElement == nil` e `elementOwner == nil`, e uma árvore mista (por exemplo, botão próprio `"Confirmar"` sobre o Finder) caía em confirmação genérica em vez de bloqueio.

### API entregue (`ObservedHit` e `DetailedObserver.hitTest(_:)`)

Em `Sources/VersaillesRuntime/Observation/ObservationMetadata.swift`:

- Novo tipo público `ObservedHit: Hashable, Sendable`:
  - `id: ElementID` — identificador do elemento dentro de `generation`;
  - `owner: AppRef` — dono factual (`element.app`, herdando o dono do ancestral em árvores mistas quando `app == nil`, ou `snapshot.app`);
  - `isOwnVersaillesUI: Bool` — se `owner` casa com `ownProcessID` ou `ownBundleIdentifiers` configurados no observador;
  - `isSecure: Bool` — classificação da política de valor da rodada 4 (`ObservationValuePolicy.classify`, isto é, `hiddenElementIDs`);
  - `role: ElementRole` — papel normalizado;
  - `rawRole: String` — papel bruto da plataforma (ex.: `"AXButton"`, `"AXSecureTextField"`);
  - `subrole: String?` — subpapel bruto, quando existir;
  - `generation: UInt64` — geração do snapshot publicado de onde o acerto veio.
  - **Contrato explícito:** `ObservedHit` nunca expõe `value`. Ele carrega apenas fatos para o gate.
- Novo requisito no protocolo `DetailedObserver`:
  ```swift
  func hitTest(_ point: Point) async -> ObservedHit?
  ```
  - Consulta o **snapshot cru, sem filtro**, da observação **mais recente** publicada, incluindo UI própria do Versailles e diálogos de sistema (como TCC/SecurityAgent).
  - Usa a mesma convenção de coordenadas globais em pontos do snapshot (`Rect.contains(_:)`, com bordas máximas inclusivas e suporte a origens negativas em monitores secundários).
  - Devolve `nil` antes da primeira observação, para pontos não finitos (`NaN`/`Inf`) ou quando nenhum elemento com `frame` finito e área estritamente positiva contém o ponto.

### Implementação (`RawHitTestIndex`)

Novo arquivo interno `Sources/VersaillesRuntime/Observation/RawHitTestIndex.swift`, integrado ao `ScreenObserver`:

- Construído **uma vez por observação publicada** em `captureSnapshotBody`, usando o mesmo `rawSnapshot`, `valueClassification` e `generation` que alimentam `ObservationMetadata`.
- **Sem `value` por construção:** cada entrada guarda apenas geometria e fatos para o gate (`id`, `frame`, `area`, `depth`, `owner`, `isOwnVersaillesUI`, `isSecure`, `role`, `rawRole`, `subrole`); o texto de `value` sequer entra no índice.
- **Resolução iterativa O(N) com guarda de ciclo:** calcula `effectiveDepth` e `effectiveOwner` subindo a cadeia de `parent`, preservando herança de `isOwnVersaillesUI` em descendentes próprios com `app == nil`.
- **Consulta O(N) sem alocações:** uma varredura linear sobre as entradas com `frame` válido. Critério para o elemento mais interno:
  1. menor área (`width * height`) — garante que um botão próprio pequeno sobre a barra de ferramentas do Finder vença mesmo se vier com `depth: 0`;
  2. em empate de área, maior `effectiveDepth`;
  3. em empate de área e profundidade, `isOwnVersaillesUI == true` vence (direção fail-closed para autoaprovação);
  4. em seguida, `isSecure == true` vence;
  5. empate total: o elemento mais tardio no snapshot vence (ordem de pintura de sobreposições).

### Como o Bontemps deve chamar no coordenador

Antes de avaliar o `SafetyStepGate` em `SessionCoordinator`:

1. Se `dependencies.observer as? any DetailedObserver`:
   - Para ações com alvo `.point(point)` (`click`, `scroll`, `typeText`, `moveMouse`), chamar `await detailed.hitTest(point)`.
   - Para `.drag(from, to)`, chamar `await detailed.hitTest(_:)` para a origem (`from`) e para o destino (`to`).
2. Quando o retorno for não nulo:
   - Usar `hit.owner` como `elementOwner` e `hit.isOwnVersaillesUI` / `hit.isSecure` / `hit.role` / `hit.rawRole` / `hit.subrole` na construção do contexto do gate (sem nunca exigir `value`).
   - Em `.drag`, se qualquer uma das pontas atingir UI própria, diálogo privilegiado ou campo seguro, deixar o gate avaliar o fato mais restritivo (especialmente bloqueio absoluto para `isOwnVersaillesUI` / TCC).
   - O campo `hit.generation` permite registrar/auditar contra qual snapshot cru a decisão foi tomada.
3. Quando o retorno for `nil`, manter o fallback atual do gate (nenhum elemento conhecido sob o ponto).

### Testes adicionados

5 testes novos em `Tests/VersaillesRuntimeTests/Observation/ScreenObserverTests.swift`:

1. `hitTestReturnsOwnVersaillesButtonInMixedTreeEvenWhenPrunedFromPlannerSnapshot` — árvore mista Finder + botão próprio `"Confirmar"` (`depth: 0`) + filho próprio sem `app`: confirma poda no `update.snapshot`, hit devolvendo `isOwnVersaillesUI = true` via `any DetailedObserver`, herança no filho, Finder fora do botão e ausência do `value` em `String(reflecting:)`.
2. `hitTestReportsSecureFieldUnderPointUsingRoundFourValuePolicy` — `AXSecureTextField` (com `subrole`), bypass Unicode da rodada 4 (`Pass\u{200B}word`) em `AXTextField` e campo benigno (`Nome`) em grupo separado: `isSecure` correto nos três e ausência de `value`.
3. `hitTestReturnsNilForEmptyPointBeforeObservationAndInvalidGeometry` — `nil` antes de qualquer observação, ponto vazio, `NaN`/`Inf`, `frame == nil`, tamanho zero/negativo e origem `NaN`, além de monitor secundário negativo (`x = -1200`) e borda máxima inclusiva.
4. `hitTestTracksGenerationAndSystemDialogsAndBreaksTiesDeterministically` — diálogo TCC visível no hit-test cru, avanço de geração `1 → 2` após `reobserveDetailed` e desempate fail-closed (`isOwnVersaillesUI` vencendo mesmo antes no array).
5. `hitTestOnFiveThousandElementsRunsLinearlyWithinBudget` — 200 consultas lineares sobre 5.000 elementos (1.000.000 de checagens) em **0,186 s** em debug.

### Validação (cópia `~/work/versailles-lenotre`, imac)

- `swift build --scratch-path ~/.versailles-build/lenotre --jobs 2 --target VersaillesRuntime -Xswiftc -warnings-as-errors` → **limpo** (20,74 s, zero avisos)
- `swift build --scratch-path ~/.versailles-build/lenotre --jobs 2 --target VersaillesMac -Xswiftc -warnings-as-errors` → **limpo** (19,38 s, zero avisos)
- `swift test --scratch-path ~/.versailles-build/lenotre --jobs 2 --filter ScreenObserverTests` → **43/43, 0 pulados** (0,187 s; benchmark 200×5.000: **0,186 s**; classificação 5.000: **0,021 s**)
- `sh scripts/check-portable.sh` → **passa**

### Arquivos desta rodada

- `Sources/VersaillesRuntime/Observation/ObservationMetadata.swift`
- `Sources/VersaillesRuntime/Observation/RawHitTestIndex.swift` (novo)
- `Sources/VersaillesRuntime/Observation/ScreenObserver.swift`
- `Tests/VersaillesRuntimeTests/Observation/ScreenObserverTests.swift` (43 testes)
- `docs/arquitetura/notas-2/lenotre.md`

## Rodada 6 — remoção de limites absolutos de tempo instáveis nos testes

Data: 19/12/2026 · Briefing: `~/versailles-briefs/lenotre-flaky-ax.md`.

### Causa e correção principal (`AccessibilityPureLogicTests.swift`)

`snapshotBudgetBornBeforeResolveAndLockWaitIsChargedEndToEnd` usava `Thread.sleep(0.08)`, polling de 1 ms em `DispatchTime.now()` e janela real `20 ms < remaining < 100 ms`. Sob carga, o atraso no agendamento encurtava a espera efetiva pelo lock depois da criação de `secondBudget` e estourava o limite (`remaining = 138_292_083`).

Correção sem perder a prova:
- **`AccessibilityBudget.swift`:** `AccessibilityTimeBudget` agora recebe um relógio injetável `nowNanoseconds: @escaping @Sendable () -> UInt64` (padrão: `DispatchTime.now().uptimeNanoseconds`).
- **`AXAccessibilityReader.swift`:** o `init` público foi preservado (delegando para um `init` interno com `nowNanoseconds`). A ordem de `snapshot(_:)` — nascer o orçamento antes da resolução do app e antes de esperar `snapshotCriticalSection` — foi extraída para `withSnapshotBudget(resolve:body:)`, chamada diretamente por `snapshot(_:)`, além de `testingWithSnapshotLock(_:)`.
- **`AccessibilityPureLogicTests.swift`:** o teste agora injeta `ManualNanosecondClock` e latches de continuação (`AsyncLatch`), segura o lock real de `AXAccessibilityReader` numa `Thread` dedicada (preservando afinidade de `NSLock` e sem bloquear a pool cooperativa) e valida três casos exatos:
  1. `resolve = 20 ms`, `lock wait = 60 ms` → `remaining == 65_000_000`;
  2. `resolve = 0 ms`, `lock wait = 60 ms` → `remaining == 85_000_000`;
  3. `resolve = 0 ms`, `lock wait = 145 ms` → `remaining == 0`, `isExhausted == true` e `timeoutSeconds == nil`.

### Mutação

Movendo a criação de `budget` para dentro de `snapshotCriticalSection.withLock` em `withSnapshotBudget` (não cobrando a espera do lock), o teste falhou imediatamente (**8/8 asserções** em 0,003 s: `remaining = 145_000_000` nos três casos, `exhausted = false`, `timeout = 0.08`). Mutação revertida em seguida.

### Auditoria dos demais testes da área

- **`ScreenCaptureKitSourceTests.swift`:** em `screenStopDuringStartupWaitsForStartAndIsNotMarkedStarted`, o loop de polling de `200 × 1 ms` foi substituído por um latch de continuação (`ScreenTestLatch`).
- **`ScreenObserverTests.swift`:**
  - `waitUntil`: teto padrão ampliado de `500 ms` para `5 s` (retorna imediatamente quando a condição fecha);
  - `settlementUsesPostActionReducedFrameDiff`, `oneEarlyStableFrameSettlesAtTheQuietDeadlineWithoutWaitingForAnotherFrame`, `settlementUsesPostActionAccessibilityNotification`, `accessibilitySignalPredatingTheActionDoesNotSettle`, `idleObservationDropsActivityThenStopsTheFrameStream` e `hungFrontmostLookupTimesOutAndFallsBackToTheSnapshotApp`: migrados para `ManualObservationClock` com `settleTimeout: .seconds(5)` onde apropriado, eliminando corridas com o relógio real;
  - `classifyingFiveThousandFlatElementsMeetsPerformanceBudget` e `hitTestOnFiveThousandElementsRunsLinearlyWithinBudget`: os limites absolutos curtos (`< 600 ms` e `< 500 ms`) viraram checagens de razão de escala com mediana de 3 execuções (`n = 1.000` vs `n = 5.000`, teto `max(small * 15, 500 ms)`), continuando a pegar regressão quadrática (25×) sem falhar em runners compartilhados.
- **Mantidos sem alteração (fora do CI sem TCC):** `accessibilityReaderRecordsSnapshotLatencyMeasurements` (`p50 <= 225 ms`, tag `.requiresTCC`) e os helpers de 2 s / 5 s em `screenCaptureKitStreamsFirstFrameThenHonorsCancellation` (tag `.requiresTCC`).

### Validação (cópia `~/work/versailles-lenotre`, macmini)

- `swift build --build-tests --scratch-path ~/.versailles-build/lenotre --jobs 2 -Xswiftc -warnings-as-errors` → **limpo** (51,93 s inicial; 2,28 s incremental após reverter a mutação)
- `sh scripts/check-portable.sh` → **passa**
- `swift test --skip-build --scratch-path ~/.versailles-build/lenotre --filter 'ScreenCaptureKitSourceTests|ScreenImageProcessingTests|FakeAccessibilityReaderTests|FakeScreenSourceTests'` → **9/9** (fakes) e **13/13** (Screen; 3 `.requiresTCC` pulados)
- `swift test --skip-build --scratch-path ~/.versailles-build/lenotre --filter 'AccessibilityPureLogic|ScreenObserver'` **20× seguidas** → **20/20** passando (`VersaillesRuntimeTests`: 43 testes; `VersaillesMacTests`: 14 testes, incluindo todos os 13 `AccessibilityPureLogicTests` + `AppShellTests.defaultObserverIsTheOfficialScreenObserverAndFeedsTheCoordinator`).

### Arquivos entregues

- `Sources/VersaillesMac/Accessibility/AccessibilityBudget.swift`
- `Sources/VersaillesMac/Accessibility/AXAccessibilityReader.swift`
- `Tests/VersaillesMacTests/Accessibility/AccessibilityPureLogicTests.swift`
- `Tests/VersaillesMacTests/Screen/ScreenCaptureKitSourceTests.swift`
- `Tests/VersaillesRuntimeTests/Observation/ScreenObserverTests.swift`
- `docs/arquitetura/notas-2/lenotre.md`

## Rodada B1 — teste de razão que não deixa passar mutante quadrático (classificação de valores)

Data: 19/12/2026 · Briefing: `~/versailles-briefs/lenotre-b1-razao.md` · Conferência da Sévigné, rodada 8, veredito B, achado B1.

### O defeito

`classifyingFiveThousandFlatElementsMeetsPerformanceBudget` comparava 1.000 vs 5.000 elementos com teto `max(pequena * 15, 500 ms)`. O piso absoluto de 500 ms funcionava como teto independente: um mutante O(N²) na passada linear reversa da vizinhança plana (`ObservationValuePolicy.swift`) cabia abaixo dele e o teste passava.

### Correção (`ScreenObserverTests.swift`)

Os dois testes de razão convertidos na rodada 6 — classificação de valores e `hitTest` — foram reescritos no mesmo molde:

- **Várias escalas em dobro**, não duas: classificação em 2.000/4.000/8.000 elementos (`classifyingFlatElementsScalesLinearlyNotQuadratically`); `hitTest` em 1.000/2.000/4.000 elementos com 200 consultas por rodada (`hitTestScalesLinearlyNotQuadratically`). Os nomes antigos foram trocados porque já não descrevem 5.000 elementos.
- **Mediana de 5 execuções** cronometradas por escala, após uma rodada de aquecimento.
- **Razão compatível com linear, incompatível com quadrático:** cada passo de dobro deve ficar abaixo de 3× a mediana anterior (linear ≈ 2×, quadrático ≈ 4×) e o salto total de 4× na entrada abaixo de 8× a primeira mediana (linear ≈ 4×, quadrático ≈ 16×).
- **Sem piso como teto:** o único piso é `1 ms` sobre o *denominador* medido (`max(mediana, 1 ms)`), para estabilizar razões em máquinas muito rápidas. Todo teto é múltiplo de uma mediana medida; nenhum valor absoluto pode abrigar um mutante quadrático.
- As asserções semânticas foram preservadas (elemento oculto por vizinho secreto na classificação; 200 acertos e ponto vazio no `hitTest`).

### Levantamento nos demais testes de razão

Busca por `max(..., piso)` atuando como teto nos dois arquivos indicados:

- `ScreenObserverTests.swift`: só havia os dois tetos acima (linhas 1855 e 2312 na versão anterior); ambos corrigidos. Os demais `max` restantes são exatamente os pisos de denominador novos.
- `AccessibilityPureLogicTests.swift`: nenhum teste de razão nem teto `max(..., piso)` — o único `max` é o contador `observedMaximum`. Nada a corrigir nesse arquivo.

### Mutantes repetidos (só na cópia, produção restaurada byte a byte)

A passada linear reversa da vizinhança plana foi substituída por laços aninhados O(N²) sobre todos os vizinhos planos (sem cortar a varredura no próximo editável), preservando a semântica da vizinhança, com trabalho real por par via `cachedContainsSecret`:

- **Mutante 1 — uma normalização por vizinho:** o teste novo falhou com 3 issues (os dois passos e o salto total) em 45,628 s. Medianas medidas em sonda: 500 → 21,5 ms, 1.000 → 81,1 ms, 2.000 → 317 ms, 4.000 → 1,257 s, 8.000 → 5,053 s (≈3,9× por dobro), contra 3,07/5,18/9,51/18,17 ms do código correto nas mesmas escalas.
- **Mutante 2 — duas normalizações por vizinho** (rótulo e valor, separadamente): falhou com as mesmas 3 issues em 48,967 s.

Restauração confirmada por `cmp` com o repositório; nenhum código de produção integra esta entrega.

### Estabilidade de CI

- `swift test --filter ScreenObserver` sozinho: **20/20** passando (suíte entre 1,211 s e 1,282 s).
- `swift test --filter 'ScreenObserver|SessionCoordinator'` em paralelo: **10/10** passando.

Comandos com `--scratch-path ~/.versailles-build/lenotre --jobs 2 -Xswiftc -warnings-as-errors`; build limpo.

### Arquivos entregues

- `Tests/VersaillesRuntimeTests/Observation/ScreenObserverTests.swift`
- `docs/arquitetura/notas-2/lenotre.md`
