# Notas do Lully — Parakeet local

## Parakeet: interface para onboarding e UI

Implementação em `Sources/VersaillesMac/Speech/Parakeet/`. Não altera `Onboarding/` nem `AppShell/` e não baixa nada na inicialização, na consulta de estado nem na criação de sessão. Só `download()` inicia rede, sempre após ação explícita da pessoa.

```swift
let manager = ParakeetModelManager()
let estado = await manager.state
// .notDownloaded | .downloading(progress: Double) | .ready | .error(String)
let mudanças: AsyncStream<ParakeetModelState> = await manager.states
let tamanho: Int64 = manager.expectedDownloadSize // bytes; rótulo público: "630 MB"
let destino: URL = manager.modelDirectory
// ~/Library/Application Support/Versailles/Models/parakeet-ultra-coreml/

try await manager.download() // começa ou retoma o .partial; emite progresso
let estadoCancelável = try await manager.refreshedState() // como `state`, mas propaga CancellationError
await manager.cancelDownload() // conserva bytes parciais para retomar
try await manager.remove() // remove somente o modelo desta variante
let provider = ParakeetSpeechToTextProvider(modelManager: manager)
try await provider.warmUp() // carrega os 4 modelos e roda 1 s de silêncio; cancelável (ver "Cancelamento")
// ParakeetSpeechToTextProvider: SpeechToTextProvider, id "parakeet-local".
// "Usar" = registrar provider após state == .ready; makeSession falha se não estiver pronto.
```

`ParakeetModelAttribution` expõe `displayText` para a interface:
"Parakeet Ultra · FluidInference / Moondream / NVIDIA · CC BY 4.0".

A consulta `state` confere todos os arquivos e seus SHA-256, não apenas a presença da pasta, mas o SHA é calculado **uma vez por processo** (primeira leitura ou depois do download) e guardado com tamanho, mtime (ns) e inode de cada arquivo; leituras seguintes só fazem `stat` (~0,1 ms contra ~0,25 s). Mudança de tamanho, mtime ou inode refaz o SHA; `remove()` zera o cache. Limite aceito: alteração no mesmo lugar que preserve tamanho, mtime e inode não é vista entre as verificações completas. Uma leitura cancelada durante o SHA não grava `.notDownloaded`: `state` devolve o último estado conhecido e `refreshedState()` propaga o `CancellationError`. Download usa requisições `Range` e `.partial`; arquivo com digest incorreto falha e não é aceito como pronto. Remover não está disponível durante um download ativo.

## Medição real em pt-BR (macmini, M1 8 GB)

Modelo verificado em `~/Library/Application Support/Versailles/Models/parakeet-ultra-coreml`, fora do repositório. Áudios `say` (Luciana, Eddy), WAV mono 16 kHz; as três frases com números vêm do Dangeau. **Amostra pequena e sintética** (nove frases curtas + um áudio de 15 s, vozes de síntese): serve para regressão e para comparar com o Apple Speech nos mesmos arquivos, não é estimativa de WER de produto. A alegação anterior de "12,5%" foi retirada.

WER por distância de Levenshtein em palavras, minúsculas, sem pontuação. A coluna "números" também normaliza números por extenso para dígitos nos dois lados ("vinte e sete" ↔ "27"; o "e" só é absorvido entre dois números, nunca em "horas e trinta"). `finishInput()` inclui a inferência.

| Áudio | Ultra: WER bruto / números / final | Apple Speech: WER bruto / números / final |
|---|---|---|
| abre-safari | 33,3% / 33,3% / 0,549 s | 33,3% / 33,3% / 0,189 s |
| clica-enviar | 0% / 0% / 0,130 s | 33,3% / 33,3% / 0,074 s |
| para | 0% / 0% / 0,084 s | 0% / 0% / 0,059 s |
| versailles | 0% / 0% / 0,108 s | 20% / 20% / 0,105 s |
| frase Luciana | 16,7% / 16,7% / 0,108 s | 0% / 0% / 0,109 s |
| frase Eddy | 25% / 25% / 0,113 s | 91,7% / 91,7% / 0,113 s |
| Safari + "versão vinte e sete do macOS" | 30,8% / 9,1% / 0,107 s | 23,1% / 27,3% / 0,117 s |
| Xcode + "quatorze horas e trinta minutos" | 11,8% / 0% / 0,121 s | 23,5% / 17,6% / 0,134 s |
| Calculadora + "cento e vinte e cinco mais trinta e sete" | 53,3% / 0% / 0,102 s | 46,7% / 66,7% / 0,113 s |
| **média simples, 9 curtos** | **19,0% / 9,3%** | **30,2% / 32,2%** |
| longo 15,07 s (2 janelas) | 3,03% / 3,03% / 0,230 s | 9,09% / 9,09% / 0,194 s |

Falhas que continuam: "macOS" vira "Méquius", "Abre" vira "Abreu", "e" no lugar de "em" na frase longa. Com 9 frases, uma palavra errada move a média em pontos percentuais; não há intervalo de confiança aqui.

### Memória (processos novos; `ri_lifetime_max_phys_footprint`, RSS atual e `/usr/bin/time -l`)

O teste antigo lia `ri_resident_size` (RSS **atual**, no início) e o chamava de pico. Agora `MemorySnapshot` lê `ri_lifetime_max_phys_footprint` (pico real do footprint) e separa RSS atual e footprint atual. "Frio" = cópia do modelo em um diretório novo (cache de carga do CoreML vazio para esse caminho: primeiro final em 18,7–20,0 s). "Quente" = mesmo diretório de novo (0,29–0,42 s).

| Estado | Primeiro final | Pico de footprint | RSS máximo (`time -l`) | RSS após o final | RSS após 64 s ocioso |
|---|---:|---:|---:|---:|---:|
| frio, frase curta | 19,96 s / 18,71 s | 703 MB | 747 MB | 134 MB / 131 MB | 98 MB / 95 MB |
| frio, áudio de 15 s | 19,14 s | 705 MB | 852 MB | 127 MB | 90 MB |
| quente, frase curta | 0,29 s | 670 MB | 743 MB | 743 MB | 707 MB (footprint 670 → 381 MB) |
| quente, áudio de 15 s | 0,42 s | 676 MB | 746 MB | 746 MB | 709 MB (footprint 673 → 383 MB) |

- O descarregamento de 60 s derruba o footprint em ~290 MB, mas o RSS cai pouco (~37 MB no quente): as páginas dos pesos mapeados continuam residentes até o sistema pedir memória.
- **Não reproduzi o pico frio de ~1,2–1,3 GiB** do Dangeau em processo só-Parakeet: aqui o pico frio é ~0,7 GB de footprint e 0,75–0,85 GB de RSS. O processo do benchmark completo (Parakeet + Apple Speech nas dez frases) chega a **1,31 GB de footprint**, e a medição do Dangeau no processo com Apple Speech deu 1,17 GiB de RSS. Enquanto a diferença não for explicada (o cache de compilação do ANE do sistema pode estar parcialmente quente para o conteúdo idêntico do modelo, o que um diretório novo não limpa), **o planejamento deve usar ~1,3 GB como teto conservador no M1 de 8 GB** e a UI de preparação pode dizer "até cerca de 1,3 GB".
- O número antigo de 743 MB (709 MiB) é o RSS quente, não o pico frio.
- Brutos em `~/versailles-data/lully/parakeet/{benchmark,memory,cancel}.tsv`.

## Validação

- Build `--build-tests --jobs 2 -Xswiftc -warnings-as-errors`: verde.
- Filtro `Parakeet` cinco vezes: 50 testes em 11 suítes, 5/5 verdes (logs em `~/versailles-data/lully/parakeet/runs/`); hardware pulado por padrão.
- `VersaillesMacTests` inteira com os mesmos skips do CI: 192 testes, 28 suítes, zero falhas.
- Teste real (`VERSAILLES_PARAKEET_REAL=1`): benchmark, memória fria/quente e cancelamento, com os números acima.
- Sem downloads automáticos; modelos nunca entram no repositório.

## Correções da revisão do Dangeau (D2–D8) e da Sévigné (A2, N6)

| Achado | O que mudou | Teste que prova |
|---|---|---|
| **D2** cancelamento na carga fria | `ParakeetModelLoading.loadAll` confere `Task.checkCancellation()` antes e depois de cada um dos quatro `MLModel.load` e libera os já carregados. A espera de quem chama é abandonável: cancelar devolve `CancellationError` **na hora**; o `MLModel.load` em andamento não é interrompível e termina em segundo plano (frio: ~18–20 s, dominado pelo encoder), depois os modelos são liberados. A tarefa de carga compartilhada continua registrada até terminar, então a próxima chamada espera o fim em vez de iniciar uma segunda carga (sem pico duplo). `finishInput()` de uma sessão cancelada retorna normalmente (como a sessão da Apple) em vez de lançar. `provider.warmUp()` público e cancelável. | `cancellationBetweenLoadsStopsAndReleasesLoadedModels`, `cancelledCallerReturnsAtOnceAndNextCallDoesNotDoubleLoad`, `cancellingWarmUpDuringLoadReturnsPromptly...`, `concurrentCallsShareOneLoad`; real: cancelar 50 ms depois do `finishInput()` frio retorna em ~70 µs (antes 18,4 s), quente em 44 ms |
| **D3** TDT igual à referência | Duração zero não-blank no frame da emissão anterior ganha duração 1 já na segunda emissão (no máximo duas emissões por frame). Retomada de janela como `TdtDecoderV3`: `timeJump == 0` começa no frame 25, senão no `timeJump`; o `timeJump` agora preserva o estouro de duração (antes era sempre 0 e a janela recomeçava em 0). Janelas alinhadas a frame (238.080 amostras, passo 206.080, overlap 25 frames) e merge de `ChunkProcessor` (sequência contígua, LCS, ponto médio), com ordenação estável. O laço TDT do runtime agora é o mesmo código puro testado (antes eram duas cópias). | `secondZeroDurationEmissionAtSameFrameAdvancesOneFrame` (substitui o teste que validava a divergência), `threeZeroDurationEmissionsSpreadOverTwoFrames`, `resumeFrameFollowsReference`, `multiWindowDecodingKeepsBoundariesAndText` (40 s, 3 janelas, fronteiras e ids exatos, três espaçamentos), `mergeDeduplicatesOverlapAndFallsBackToMidpoint`; real: áudio de 15 s em 2 janelas com 3,03% |
| **D4** memória | `peakResidentMemory()` (RSS atual) virou `MemorySnapshot` com `ri_lifetime_max_phys_footprint`; medição fria/quente em processos novos e RSS antes/depois dos 60 s ociosos (tabela acima). Números da nota corrigidos. | `coldAndWarmMemory` (real); a divergência com os 1,2 GiB do Dangeau está dita acima |
| **D5** path traversal | `ParakeetPathGuard`: rejeita vazio, absoluto, `.`/`..`/componente vazio, `\`, NUL e symlink em qualquer componente (raiz, nível a nível, arquivo e irmão `.partial`); todos os destinos são validados antes de qualquer escrita ou rede. | `unsafePathsAreRejected` (10 casos), `symbolicLinkComponentsAreRejected`, `maliciousManifestWritesNothingOutsideAndNeverTouchesTheNetwork` |
| **D6** cobertura | Testes de `finishInput`, dois enunciados (IDs distintos), cancelamento durante a inferência, timeout ocioso, `remove()` durante o download. **`finishInput()` com buffer vazio fecha o enunciado sem emitir final e sem inferência**; o stream continua aberto (o contrato permite fechar sem final, como a Apple; um final vazio poderia chegar ao pipeline de comandos). | `finishInputEmitsFinalBeforeReturning...`, `twoUtterancesGetDistinctIdentifiers`, `finishInputWithoutAudio...`, `cancelDuringInferenceReturnsPromptly...`, `idleTimeoutUnloadsAndNextCallReloads`, `activityBeforeTheTimeoutKeepsModelsLoaded`, `removeIsRefusedWhileDownloadingThenAllowedAfterCancel` |
| **D7** benchmark | Grava em `~/versailles-data/<VERSAILLES_DATA_OWNER ou usuário>/parakeet/`; lê WAVs de `VERSAILLES_PARAKEET_AUDIO`, do Lully e do Dangeau (só leitura). As três frases do Dangeau entraram; WER bruto e com números lado a lado; alegação "12,5%" trocada por "amostra pequena, sintética". | `numberWordsBecomeDigitsOnBothSides`, `werShowsRawAndNormalizedValues`; real: `portugueseBenchmarkAgainstApple` |
| **D8** fallback | Encoder, decoder e joint tentam `.cpuAndNeuralEngine` e, se o `load` falhar (exceto cancelamento), `.all`; o pré-processador segue `.cpuOnly`. | `rejectedNeuralEngineFallsBackToAllUnits`, `fallbackFailureSurfacesAndCancellationIsNotRetried` |
| **A2** `state` barato | SHA uma vez por processo e por arquivo, invalidado por tamanho/mtime/inode (ver acima). Leitura repetida: ~0,11 ms contra 58 ms na primeira, em arquivo de 96 MB (~0,25 s para os 630 MB). | `repeatedReadsHashOnlyOnce`, `repeatedReadsAreMuchCheaperThanTheFirst`, `modifiedContentWithNewMtimeIsRehashedAndRejected`, `touchOnlyRehashesOnceAndStaysReady`, `truncationAndDeletionAreDetectedWithoutHashing`, `removeInvalidatesTheCache` |
| **N6** | `ParakeetSpeechToTextProvider` é `Sendable` puro (atores e `let`s). Justificativas escritas no `ParakeetTDTRuntime` (modelos imutáveis, estado por chamada) e no `LockedFlag` (tudo sob lock). `validatedState()` só lança `CancellationError`, nunca grava `.notDownloaded` por cancelamento. | `cancelledReadNeverWritesNotDownloaded` |

### Para o Le Brun (não alterei `ParakeetControl`)

`ParakeetControl.prepare()` pode trocar o truque de 1 s de silêncio por `try await provider.warmUp()`: mesma carga e mesma inferência curta, sem criar sessão, e cancelável (cancelar a `Task` que chama devolve na hora; a carga em andamento termina sozinha em segundo plano). Chamar `warmUp()` de novo enquanto a carga anterior termina espera por ela, sem segunda carga.

## Modelo, licença e atribuição

- Escolha: `FluidInference/parakeet-ultra-coreml`, revisão fixa `5656a47892b4a1f6fa2d4234d1f08abc4900a23a`.
- Deriva de `moondream/parakeet-ultra`, pós-treinamento de `nvidia/parakeet-tdt-0.6b-v3`.
- Português consta na lista oficial de 25 idiomas, assim como na v3; a Ultra melhora a média FLEURS publicada de 14,81% para 11,67% WER.
- Licença confirmada no cartão oficial: **CC-BY-4.0**. Atribuição também registrada no `NOTICE` e exposta pela API acima.
- O diretório publicado tem cerca de 630 MB; a API mostra o total exato de bytes dos artefatos necessários antes do download (632.163.378 bytes nesta revisão). O encoder sozinho tem 595 MB.
- Sem dependência externa: CoreML, CryptoKit e Foundation. Partes do pipeline são adaptações do FluidAudio, Apache-2.0; o histórico e a atribuição ficam no `NOTICE`.

## Estudo do Sotto

Código conferido em `Sotto/Core/ParakeetEngine.swift`, `ModelManager.swift`, `AudioCaptureService.swift` e `DictationCoordinator.swift`; licença MIT de Evert Junior. Nenhum trecho foi copiado.

- Usa `AsrModelVersion.ultra` (`parakeet-ultra`, ~630 MB), de `FluidInference/parakeet-ultra-coreml`, com os quatro `.mlmodelc` e `parakeet_vocab.json`; substituiu a v3 pela Ultra.
- Converte para Float32 mono 16 kHz, sem normalizar ganho nem VAD específico no caminho Parakeet. A ditagem é push-to-talk; áudio abaixo de 1 s é preenchido com zeros.
- Passa o idioma primário escolhido (`pt-BR` → `pt`) ao decoder. Não injeta prompt, contexto ou vocabulário e não altera a pontuação do Parakeet. O "polish" posterior é um serviço de IA independente e opcional, não parte do STT.
- Adotado: Ultra, idioma primário, PCM 16 kHz, preenchimento mínimo, sem pós-processamento que mude o comando do usuário. Não adotado: dependência FluidAudio, exclusão do cache ao cancelar (aqui retomamos com Range e SHA), nem IA posterior.
- A comparação abaixo usa exatamente a Ultra e o Apple Speech nos mesmos arquivos.

## Sessão e memória

O TDT é em lote. `append` acumula PCM mono 16 kHz; não há parciais nem retranscrição periódica. `finishInput()` executa o enunciado inteiro, emite exatamente um final no stream e só então retorna; o stream permanece aberto para o próximo enunciado. `cancel()` fecha a sessão. O provedor carrega os quatro modelos sob demanda e descarrega após 60 s ocioso, para conviver com máquinas de 8 GB. A preferência de compute é `.cpuAndNeuralEngine`, com fallback para `.all` quando o `load` falhar (implementado e testado por injeção).

## Ajustes da revisão r2 (Dangeau)

| Item | Correção | Teste |
|---|---|---|
| **R1** retomada de janela | `startFrame = max(0, overlapFrames + previousTimeJump)` (0 → 25, 2 → 27, −4 → 21). Antes a função era descontínua (0 → 25, mas 1 → 1, 2 → 2) e redecodificava ~23 frames com o preditor já alimentado. Segue `TdtDecoderV3` (FluidAudio 80b553cb): o primeiro frame ainda não decodificado é o overlap mais o estouro. | `resumeAfterOvershootDoesNotRedecodeOverlap` (antes a sonda `probeResumeAfterOvershootDoesNotRedecodeOverlap`) e `resumeFrameFollowsReference` atualizado. |
| **R2** descarregamento ocioso | `transcribe` agenda o descarregamento em toda saída com o runtime carregado (`defer`), inclusive a de uma chamada cancelada. `finishLoading` também agenda quando guarda um runtime que ninguém esperava mais. | `cancelledCallerKeepsIdleUnload` (antes `probeCancelledCallerKeepsIdleUnload`). |
| **N1** timer órfão | `scheduleUnload()` cancela o timer anterior antes de criar outro. | `rearmingReplacesThePreviousIdleTimer`. |
| **N2** progresso | O progresso sai por limiar (`written - lastPublished >= 4 MiB`), e não por múltiplo exato; retomar de um `.partial` fora de múltiplo de 64 KiB não congela mais. | `resumeFromUnalignedPartialStillPublishesProgress`. |
| **N3** documentação | `warmUp()` documenta que o chamador cancelado volta na hora e que o pico adotado é ~1,3 GB (~670 MB residentes). | — |

Decisão de concorrência: o `defer` roda isolado no ator (`transcribe` é método do `actor`), então `scheduleUnload()` é chamada síncrona, sem salto. Referência: Swift Language Guide, seções Concurrency e Statements (`defer`), https://docs.swift.org/swift-book/documentation/the-swift-programming-language/.
