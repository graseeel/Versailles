# Lambert — últimos testes de tempo que falham no CI

**Data:** 20/12/2026 · **Cópia de trabalho:** `~/work/versailles-lambert` · **Build:** `~/.versailles-build/lambert` (`--jobs 2`) · **Dados brutos:** `~/versailles-data/lambert/` (`load.sh`, `repeat.sh`, `suite.sh`, logs em `runs/`)

## Resumo

Seguindo o modelo do Charpentier ([`charpentier.md`](charpentier.md)): relógio injetado, evento ou tempo de CPU no lugar do tempo de parede. **Nenhum prazo foi aumentado, nenhum teste foi desligado, nenhuma linha de código do app mudou.** Só testes.

| Teste | Causa | Correção | Antes | Depois |
|---|---|---|---|---|
| `ScreenObserverTests.prefetchDoesNotBlock…` (o urgente) | O app reusa o snapshot por `snapshotReuseWindow` = 500 ms de relógio **real**. Se o runner parar >500 ms entre as duas chamadas, a segunda refaz o snapshot (geração 2, 2 leituras): exatamente as 3 asserções que falharam. | `ManualObservationClock` que nunca avança (já existia no arquivo). | 2/60 suítes | 0/98 |
| `ScreenObserverTests.imageFrameInPointsMatchesDeliveredImageFrameExactly` (irmão, mesmo defeito) | Idem. Apareceu na minha série (6/60 suítes) e não estava na lista. | Idem. | 6/60 | 0/68 |
| `ScreenObserverTests.hitTestScalesLinearlyNotQuadratically` | Medianas de tempo de **parede** de 200 chamadas `await observer.hitTest` (um salto de ator por sonda), preempção e tipo de núcleo. | Mede o `RawHitTestIndex.hitTest` (a varredura de fato) direto, com o mesmo método do Charpentier: tempo de CPU da thread, escalas intercaladas, rodada mais rápida, thread `.userInteractive`. Medidor extraído para `fastestThreadCPUTimes`, usado também pelo teste do `classify`. Limites 3×/8× inalterados. | 27/50 isolado, 8 laços | 0/50 |
| `SessionCoordinatorCorrectionTests` "Interrupt during highlight…" | **Não reproduzi** (0 em 60 suítes a 32 laços e 0/200 repetições a 64 laços). Pela leitura, duas dependências de relógio: o `waitUntil` de 3 s para `highlightCount >= 1` (explica `highlightStarted` falso num runner parado) e o `highlight` falso que dormia 150 ms (qualquer parada >150 ms entre a entrada e o `interrupt` deixa o highlight terminar sozinho e o executor rodar). | O overlay avisa a entrada por continuação (sem prazo) e fica parado até o cancelamento (`Task.sleep(60 s)` é só teto contra travamento). `.timeLimit(.minutes(1))` guarda contra travamento. | não reproduzido | 0/50 isolado; 0/98 suítes |
| `AgentTestDriverTests.timeoutFinishesPromptly…` (pedido do orquestrador) | `elapsed < .seconds(2)` em tempo de parede com prazos de 80 ms. | `InstantTimeoutAgentTestClock`: todo temporizador dispara na hora e registra a duração pedida. O teste afirma que toda espera armada é ≤ 80 ms (a configurada) e que houve espera. O `run()` voltar com tudo travado já prova que nada espera sem limite. | 4/60 (e 4/60, 3/39 nas séries seguintes, ainda sem a correção) | 0/50 isolado; 0/30 suítes |

"Suítes" = `swift test --parallel --filter VersaillesRuntimeTests` com laços de CPU (`suite.sh`). "Depois" soma as séries com a correção correspondente. Cargas: 8 laços (isolado), 32 laços (séries grandes), 12 laços (série final de 30). A de 32 laços levou o load do iMac a 54 e foi interrompida a pedido do orquestrador; as séries seguintes usaram no máximo 12.

## Prova

- **Antes/depois** (mesmo harness): ver tabela. Série final `final-rt12`: 30 suítes a 12 laços, **0 falhas nos seis testes**.
- **Mutações** (fonte do app restaurada byte a byte depois de cada uma; conferido com `cmp`):
  - reuso do snapshot desligado (`reusableCachedObservation` devolve `nil`): os dois testes de reuso falham (3 e 4 asserções);
  - `RawHitTestIndex.hitTest` quadrático: falha 3/3, medianas 0,61 s → 2,32 s → 9,08 s (~3,8× por passo);
  - `ObservationValuePolicy.classify` quadrático: o teste do `classify`, agora no medidor compartilhado, falha 3/3;
  - guardas de cancelamento antes do executor removidas no `SessionCoordinator`: o teste do highlight falha. (As duas guardas são redundantes entre si: removendo só uma, o teste passa.)
  - prazo do turno trocado por 90 s no `AgentTestDriver`: falha com `armed waits: [0.08, 90.0, 0.08, …]`.
- **Gates:** build estrito (`-warnings-as-errors`) verde; `scripts/check-portable.sh` verde; suíte inteira (`--parallel`, `--skip OwnProcessAccessibilityAquaTests`, que falha em 100% das rodadas nesta máquina, ver Charpentier) verde **duas vezes**.
- **Não verificado:** compilação no Linux (sem contêiner `swift:6.4`). O helper usa as mesmas APIs que o Charpentier já usou (`clock_gettime`, `Thread.qualityOfService`); `.timeLimit` e `CheckedContinuation` existem no Swift Testing/Linux.

## `/code-review`

- Aceitei: `fastestThreadCPUTimes` agora aborta se `clock_gettime` falhar (senão tudo daria 0 e os testes passariam à toa); o teto do highlight subiu para 300 s, acima do `.timeLimit` de 1 min, para uma regressão falhar como travamento e não disputar o limite.
- Não mudei: o piso de 1 ms só atrapalharia se a menor escala levasse bem menos que 1 ms. Não leva (o `classify` de 2000 elementos ~3,5 ms, segundo o Charpentier), e as mutações quadráticas foram pegas com folga (3/3).
- Mantido de propósito: o teste do `hitTest` mede o índice e não o ator (ver abaixo).

## Limites que sobraram

- O teste do `hitTest` não passa mais pelo ator `ScreenObserver.hitTest`, que só repassa ao último índice; os outros testes de hit-test continuam cobrindo isso.
- No `AgentTestDriver`, o relógio instantâneo só vale quando tudo que o driver corre contra um temporizador está travado, porque o temporizador ganha na hora. Está dito no comentário da classe.

## Fora do escopo, visto nas rodadas (a 12–32 laços)

`StreamingPlanParserTests.longLineInSingleCharacterDeltasParsesInLinearTime` (a mais frequente: 3/30 a 12 laços, 11 ocorrências em 60 suítes a 32), `VoiceInputSettingsTests` (`reduceNoise`, estado compartilhado de `UserDefaults`), `ActionExecutorTests.singleEscapeDoesNotInterruptButDoubleEscapeWithinOneSecondDoes` (1 a 4 vezes); o resto da lista do Charpentier segue. O `GeminiDecisionProvider` ainda tem o embrulho de `URLError.timedOut` (nota dele).

## Documentação consultada

Nenhuma página decidiu nada: as decisões vêm das medições e do código. Não busquei a documentação nesta sessão, e a anterior (Charpentier) já registrou que as páginas só renderizam com JavaScript.

## Arquivos

- `Tests/VersaillesRuntimeTests/Observation/ScreenObserverTests.swift`
- `Tests/VersaillesRuntimeTests/Loop/SessionCoordinatorCorrectionTests.swift`
- `Tests/VersaillesRuntimeTests/AgentTest/AgentTestDriverTests.swift`
- `docs/arquitetura/notas-2/lambert.md`
