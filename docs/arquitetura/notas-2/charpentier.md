# Charpentier — testes instáveis

**Data:** 20/12/2026 · **Cópia de trabalho:** `~/work/versailles-charpentier` · **Build:** `~/.versailles-build/charpentier` (`-j 4`) · **Dados brutos:** `~/versailles-data/charpentier/` (logs por rodada, amostras de pilha, scripts `repeat.sh`, `full.sh`, `hunt.sh`, `buildload.sh`)

## Resumo

| Teste | Causa | Onde estava | Correção | Antes | Depois |
|---|---|---|---|---|---|
| `JevRealCallTests.timeoutIsTransient` | Dois relógios de 300 ms disputavam o mesmo prazo. Quando o URLSession vencia, o `URLError.timedOut` virava "não conseguiu falar com o servidor". | **App** (`JevDecisionProvider`) | `URLError.timedOut` vira `VersaillesError.timeout`, como o `GeneratorSupport` já fazia. Teste novo e determinístico. | 29/50 | 0/50 |
| `ScreenObserverTests.classifyingFlatElementsScalesLinearlyNotQuadratically` | Razão entre tempos de **parede** (preempção) e entre **tipos de núcleo** (eficiência ≈ 2× o tempo de CPU da performance). | Teste | Tempo de CPU da própria thread, escalas intercaladas, a rodada mais rápida de cada escala, thread dedicada `.userInteractive`. Limites 3×/8× inalterados. | 22/50 | 0/50 |
| `DobraPanelTests.repeatedShowAndHideReusesAndReleasesPanels` | `waitFor` com prazo de **parede**. Outro teste segurou a main thread por 3,1 s, e o prazo venceu sem a condição ter tido uma vez sequer para rodar. | Teste | O limite conta turnos do main actor (150 × 20 ms), não tempo de parede. A falha aponta a linha de quem chamou. | 5/50 (+1/40 só Mac) | 0/50 |
| `ParakeetStateCacheTests.touchOnlyRehashesOnceAndStaysReady` | **Travamento não reproduzido.** O teste leva 1 ms e não tem espera. A suíte dele tinha um fixture de 96 MB montado byte a byte que segurava toda a suíte do Mac por ~13 s sob carga. | Teste (fixture) | Mesmos bytes, gerados por duplicação de um período de 256 bytes. | 0 travamentos | 0 travamentos |

Contagens "Antes"/"Depois": rodadas da **suíte inteira** (`swift test --parallel`) com oito laços de CPU ocupando os núcleos (`hunt.sh … 8`). Detalhes em [Prova](#prova).

## 1. Jev: `timeoutIsTransient` (causa no app)

- **Reprodução:** falhava em 136/137 (`report.failure == .timeout`) em 29 de 50 suítes sob carga. Sozinho e sem carga, quase sempre passava.
- **Causa:** `ProviderConnectionTester.testJevWithRealCall` corre a chamada contra o próprio prazo (`Task.sleep(for: timeout)`). O `JevDecisionProvider` monta o pedido com o **mesmo** valor em `timeoutInterval`. São dois relógios de 300 ms:
  - Vence o `Task.sleep`: `VersaillesError.timeout`, resultado `.timeout`. Esse é o caso que passa.
  - Vence o URLSession: `URLError.timedOut`. O `decide` embrulhava todo erro que não fosse `VersaillesError` em `.network(…)`, e o `mapError` respondia `.unreachable` ("Confira o endereço do provedor e sua internet").
- **Bug real do app:** com um servidor Jev lento, o usuário recebia a mensagem errada (endereço/internet em vez de "tente de novo"), e a decisão real (`SessionCoordinator`) via um erro de rede em vez de um timeout.
- **Correção:** em `Sources/VersaillesProviders/Decision/JevDecisionProvider.swift`, `catch let error as URLError where error.code == .timedOut { throw VersaillesError.timeout }`.
  - É o mesmo mapeamento que `GeneratorSupport` já faz.
  - Entrou também o `import FoundationNetworking` condicional, para o Linux.
- **Teste novo:** `transportTimeoutBeforeTheDeadlineIsTransient`. O transporte lança `URLError(.timedOut)` na hora, sem relógio. Falhou com 2 issues sem a correção e passou com ela.
- **O `/code-review` apontou**, com razão, que na primeira versão eu também mapeava `URLError.cancelled` para `VersaillesError.cancelled`. O `SessionCoordinator` trata `.cancelled` como cancelamento do usuário e encerra o turno sem avisar, então um cancelamento do próprio URLSession sumiria em silêncio. Retirei esse ramo, que a causa não exigia.
- **Fora do escopo:** o `GeminiDecisionProvider.decide` (linha ~94) tem o mesmo embrulho e o mesmo defeito. Não mexi.

## 2. Escala linear do `classify` (causa no teste)

- **Reprodução:** falhava na linha 1862 (passo 3×) em 22 de 50 suítes sob carga. Exemplo: medianas `[5,5 ms; 8,3 ms; 27,5 ms]`, onde o salto final vinha só da preempção.
- **Primeira correção:** tempo de CPU da própria thread (`clock_gettime(CLOCK_THREAD_CPUTIME_ID)`, que existe no Darwin e no Glibc), escalas intercaladas por rodada e a rodada mais rápida de cada escala. Caiu para **1/50**. A falha restante: o tempo mais rápido da escala 8000 ficou 3,0× o da 4000.
- **Causa do resíduo, medida:** instrumentei as 21 medições por suíte sob carga (`runs/scalediag`). Os tempos de CPU são **bimodais**:
  - escala 2000: ~3,5 ms ou ~5–7 ms;
  - escala 8000: ~13 ms ou ~18–20 ms.

  É a assinatura de núcleo de performance contra núcleo de eficiência. Na falha, todas as rodadas da 8000 caíram em núcleo de eficiência.
- **Correção final:** as rodadas rodam numa `Thread` dedicada com `qualityOfService = .userInteractive`, que o macOS mantém nos núcleos de performance. No Linux o QoS é ignorado e o resto continua valendo. A razão máxima entre passos em 40 suítes sob carga:
  - só tempo de CPU: p50 2,23, p90 2,62, máx. 2,71;
  - com QoS: p50 2,06, p90 2,30, máx. 2,56.

  Testei 15 rodadas em vez de 7 e não mudou nada (p90 2,27), então ficaram 7.
- **Os limites 3× e 8× não mudaram.** Prova de mutação: com um passo quadrático injetado no `classify` (`elements[0..<index].contains`), o teste falhou 3/3 nas três asserções. As razões medidas foram ~4,0×, o que confirma que a medição continua sensível. Restaurei a fonte do app idêntica à original.
- **Fora do escopo:** `hitTestScalesLinearlyNotQuadratically`, no mesmo arquivo, mede do mesmo jeito (tempo de parede) e falhou em 1 de 50 suítes. Não mexi.

## 3. Dobra: `repeatedShowAndHide` (causa no teste)

- **Reprodução:** 5 de 50 suítes sob carga, e 1 de 40 rodadas só do alvo do Mac. Sempre no `waitFor { pill?.signals.settled == true }` logo depois do `show(.idle)`.
- **Diagnóstico** (instrumentação temporária no `waitFor`): `iterations=1 maxGap=3.10s readyAfterYield=true`.
  - O laço acordou **uma vez só**, 3,1 s depois de dormir 20 ms. A main thread estava ocupada por outro teste: vários testes `@MainActor` de outras suítes terminaram juntos em ~3,34 s.
  - Quando o `waitFor` voltou, o prazo de parede já tinha vencido, e ele decidiu a falha antes de a transição do overlay, já pronta na fila, rodar.
  - Logo depois de um `Task.yield()`, a condição era verdadeira.
  - O overlay não tem defeito: ele simplesmente não pode avançar enquanto a main thread está ocupada.
- **Correção:** o `waitFor` agora limita por **turnos** (até 150 suspensões reais de 20 ms) em vez de prazo de parede.
  - Sem carga, o limite mínimo é o mesmo de antes (3 s). O tempo em que outro teste segura a main thread deixa de contar contra a condição, porque nesse tempo nem ela nem o overlay podem rodar.
  - Não é aumento de tempo limite: cada verificação acontece depois de o main actor ter tido a chance de rodar o trabalho pendente.
  - O `#require` passou a receber `sourceLocation`, então a falha aponta a linha de quem chamou e não a linha 47.
  - Vale para os outros testes da suíte: `bareConfirmationIsIgnoredAndShortRequestExpiresWithoutControls` falhou uma vez pelo mesmo motivo.

## 4. Parakeet: `touchOnlyRehashesOnceAndStaysReady`

- **Não reproduzi o travamento.** Foram 263 rodadas da suíte inteira ou só do alvo do Mac, com três tipos de carga (laços de CPU, sem carga e um `swift build -j 4` limpo em laço ao mesmo tempo). Também rodei repetições isoladas. O `hunt.sh` tira `sample` das pilhas se uma rodada passa de 120 s; nenhuma rodada real passou.
- **O teste não pode travar:** é hash síncrono de 1 KB dentro de um actor, sem espera, sem rede e sem laço. Levou 0,001 s em todas as rodadas.
- **Por que o log apontava para ele:** a saída do `swift test` num pipe chega em blocos. Vi uma linha cortada no meio da palavra (`◇ Test repeatedReadsAreMuchCheap`). Num processo travado ou morto por timeout, a "última linha" visível é o fim do último bloco gravado, não o teste que travou.
- **O que achei de concreto na suíte dele:**
  - `repeatedReadsAreMuchCheaperThanTheFirst`, que roda antes dele na mesma suíte `.serialized`, levava **13,0 s em média e até 15,9 s** sob carga, e 120 de 120 vezes era a última coisa rodando no alvo do Mac.
  - O `sample` mostrou 89% do tempo em `Data((0..<size).map { … })`: 96 milhões de closures num build debug.
  - Com 100 repetições, a suíte passou de 15 min.
  - Corrigi gerando os mesmos bytes: o padrão `(i·31+7) mod 256` tem período 256, então basta duplicar um bloco. O teste caiu para **0,11 s**. O hash de 96 MB que o teste mede continua igual (primeira leitura ~39 ms).
- **Outro "travamento" visto, de fora do código:** quando duas sessões usam o mesmo `--scratch-path`, o `swift test` fica parado em `Another instance of SwiftPM … is already running`, sem imprimir nada. Aconteceu numa rodada minha, porque uma repetição anterior ainda segurava o lock. Se o travamento original veio de uma pasta de build compartilhada, é isso.

## Prova

Todas as rodadas usam `--parallel` e `timeout`. Carga = oito laços de CPU (`hunt.sh`), salvo quando indicado. Os logs ficam em `~/versailles-data/charpentier/runs/<rótulo>/`.

| Rodada | Suítes | Jev | Escala | Dobra | Parakeet (travou) |
|---|---|---|---|---|---|
| Antes: `base-load` + `hunt-load` | 50 inteiras | 29 | 22 | 5 | 0 |
| Antes: `mac-load` (só alvo do Mac) | 40 | — | — | 1 | 0 |
| Intermediária: `fix-all-build`, com `swift build -j 4` limpo em laço, sem laços de CPU | 39 válidas | 0 | 0 | 0 | 0 |
| **Depois: `final2-load`, binário final** | **50 inteiras** | **0** | **0** | **0** | **0** |
| **Depois: isolado, `--maximum-repetitions 50`, sob carga** | 50 por teste | **0** | **0** | **0** | **0** |

Gates, com o binário final:

- `swift build --build-tests -Xswiftc -warnings-as-errors -j 4`: verde, sem avisos.
- `scripts/check-portable.sh`: verde.
- Suíte inteira duas vezes seguidas, sem carga e com `-warnings-as-errors`: tudo verde **menos** os dois testes de `OwnProcessAccessibilityAquaTests`. Eles falham em 100% das rodadas nesta máquina, antes e depois das minhas mudanças (ver abaixo).
- Repetida duas vezes com `--skip OwnProcessAccessibilityAquaTests`: **verde nas duas** (`rc=0`; 624 + 166 + 23 + 327 + 106 testes).
- `/code-review` em duas passadas. A primeira apontou o mapeamento de `URLError.cancelled` (retirado). A segunda apontou o `import FoundationNetworking` que faltava no `JevRealCallTests` para o Linux (adicionado).
- **Não verificado:** a compilação no Linux, porque não há contêiner `swift:6.4` nesta máquina. As APIs novas (`clock_gettime(CLOCK_THREAD_CPUTIME_ID)`, `Thread.qualityOfService`, `URLError` via `FoundationNetworking`) existem no Glibc e no swift-corelibs-foundation, e os imports seguem o padrão do `LocalHTTPServer` e do `GeneratorSupport`.

## Documentação consultada

- [Concorrência em Swift](https://docs.swift.org/swift-book/documentation/the-swift-programming-language/concurrency/): suspensão em `await` e o ator principal.
- [`Task.sleep(for:tolerance:clock:)`](https://developer.apple.com/documentation/swift/task/sleep(for:tolerance:clock:)) e [`ContinuousClock`](https://developer.apple.com/documentation/swift/continuousclock).
- As três páginas só renderizam com JavaScript e o fetch trouxe apenas os títulos. Por isso, nenhuma decisão aqui se apoia no texto delas. As decisões vêm das medições acima (`maxGap`, tempos bimodais e o `sample`).

## Fora do escopo, visto nas rodadas

Não mexi em nenhum destes. Ficam para o orquestrador distribuir.

- `OwnProcessAccessibilityAquaTests` (`readerNeverEntersOwnWindowsOffTheMainThread` e `hitTestBehindTheDock…`): falham **em 100% das rodadas** nesta máquina com `No free screen area for the AX probe window` (`OwnProcessAccessibilityTests.swift:345`). A sonda procura um retângulo da tela sem janela de outro processo, e a tela do Gabriel (1512×982) está cheia de janelas. **Por isso a suíte do Mac nunca fica verde aqui,** com ou sem as minhas mudanças.
- `VoiceInputSettingsTests` (`aChoiceIsRememberedByTheNextLaunch`, `anUnreadableStoredValueFallsBackToTheDefault`, `reduceNoiseStartsOnWhenNothingWasChosen`): ~2 a 6% das rodadas, todos em `reduceNoise`. Sugere estado compartilhado de `UserDefaults` entre testes.
- `VoicePipelineTests` (`withTheMinimumDisabledTheSameClickStartsAndEndsATurn`, `eachTurnPublishesItsOwnUserSpeechStart`, `aNoiseBurstRaisesNeitherSpeechStartNorEndpoint`): até 10% sob carga.
- `ScreenObserverTests.hitTestScalesLinearlyNotQuadratically`, `ParakeetEngineTests.cancelledCallerReturnsAtOnceAndNextCallDoesNotDoubleLoad` e `AXAccessibilityReaderTests.accessibilityReaderRecordsSnapshotLatencyMeasurements`: 1 ou 2 vezes cada.

## Arquivos

- `Sources/VersaillesProviders/Decision/JevDecisionProvider.swift` (app)
- `Tests/VersaillesRuntimeTests/Configuration/JevRealCallTests.swift`
- `Tests/VersaillesRuntimeTests/Observation/ScreenObserverTests.swift`
- `Tests/VersaillesMacTests/Overlay/DobraPanelTests.swift`
- `Tests/VersaillesMacTests/Speech/Parakeet/ParakeetStateCacheTests.swift`
- `docs/arquitetura/notas-2/charpentier.md`
