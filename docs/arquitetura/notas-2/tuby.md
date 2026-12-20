# Nota do Tuby — issue #61 (recomendação de voz por hardware, sem padrão fixo)

Data: 20/12/2026.

## O que já estava feito

Antes desta tarefa, a estrutura base já existia:

- `Sources/VersaillesRuntime/Onboarding/SpeechRecommendation.swift`:
  - já definia `SpeechEngineOption` (`appleSpeech`, `parakeetLocal`, `cloudBYOK`), `SpeechOptionDescriptor` e `SpeechRecommendation`;
  - já avaliava `osVersion.major >= 26` para Apple Speech e `arm64 + hasNeuralEngine` para Parakeet.
- `Sources/VersaillesRuntime/Onboarding/OnboardingFlow.swift`:
  - já mantinha `selectedSpeechEngine: SpeechEngineOption? = nil` (nenhuma voz pré-selecionada como padrão fixo);
  - já exigia escolha explícita ou pular a etapa (`isStepSatisfied(.voice)`), revalidava no `restoreIfPresent()` e barrava Parakeet sem o modelo `.ready` na porta `ParakeetModelAvailabilityProvider`.
- `Sources/VersaillesRuntime/Onboarding/OnboardingStrings.swift`:
  - já centralizava títulos, resumos e rótulos da etapa de voz em `pt-BR` e `en`.
- `Sources/VersaillesMac/AppShell/ShellModel.swift`:
  - já chamava `flow.evaluateSpeechRecommendation()` no `load()`, não pré-selecionava nenhuma voz e falhava com `missingCapability("speech")` em `voiceProviders()` quando nada foi escolhido (sem fallback automático para nuvem).

## O que faltava e foi fechado

1. **Regra real de recomendação (sem padrão fixo em Apple Speech):**
   - Antes, o código sempre marcava `appleSpeech` no macOS 26+ (`isRecommended: false` fixo no Parakeet) e jogava Macs Apple Silicon no macOS < 26 para `cloudBYOK`.
   - Agora a recomendação segue regras explícitas e testadas:

| Sistema | Hardware | Memória | Recomendado | Motivo |
|---|---|---|---|---|
| qualquer | Apple Silicon (`arm64` + Neural Engine) | ≥ 16 GiB | `parakeetLocal` | roda local com folga no Neural Engine, sem chave |
| macOS 26+ | Apple Silicon (`arm64` + Neural Engine) | 7,5–15,9 GiB (8 GB arredondado) | `appleSpeech` | já vem no sistema, sem download e sem pesar na RAM |
| macOS 26+ | Intel, sem Neural Engine ou < 7,5 GiB | qualquer | `appleSpeech` | já vem no sistema, sem chave e sem download |
| macOS < 26 | Apple Silicon (`arm64` + Neural Engine) | ≥ 7,5 GiB | `parakeetLocal` | Apple Speech exige macOS 26+; Parakeet roda local sem chave |
| macOS < 26 ou não-macOS | Intel, sem Neural Engine ou < 7,5 GiB | qualquer | `cloudBYOK` | nenhum dos dois locais está disponível |

   - `parakeetLocal` agora só fica `isAvailableNow` quando há Apple Silicon + Neural Engine **e** memória ≥ 7,5 GiB (antes marcava disponível mesmo abaixo de 8 GB enquanto a nota exigia 8 GB).
   - A nota de 8 GB não menciona mais "modo compacto" (que não existe no provedor); informa de forma honesta que o modelo usa até cerca de 1,3 GB de memória (valor conservador medido em `docs/arquitetura/notas-2/lully-parakeet.md`).

2. **Nada pré-selecionado + selo claro:**
   - Confirmado em `OnboardingState`, `OnboardingFlow` e `ShellModel` que `selectedSpeechEngine` começa `nil` e só muda por escolha da pessoa.
   - `OnboardingStrings.recommendedBadge` passou de `"recomendado"` para **`"recomendado para o seu Mac"`** (en: `"recommended for your Mac"`).
   - Opções indisponíveis usam o novo `OnboardingStrings.unavailableBadge` (`"indisponível"` / `"unavailable"`), em vez de `"em breve"` no Parakeet para Intel / < 8 GB (`comingSoonBadge` foi mantido como API pública por compatibilidade).

3. **Medição real do modelo no disco:**
   - `SpeechRecommendation` agora expõe `defaultModelsDirectory()` (`~/Library/Application Support/Versailles/Models` no macOS, portátil via `PortableStorageDirectory`), `defaultParakeetModelDirectory()`, `measureDirectoryBytes(at:)`, `measureParakeetModelBytes(in:)`, `formatByteSize(_:locale:)` e o campo opcional `installedParakeetBytes: Int64?`.
   - A medição soma apenas arquivos regulares e ignora symlinks.
   - Nesta máquina, `~/Library/Application Support/Versailles/Models/parakeet-ultra-coreml` mede **632.163.378 bytes** (**632 MB** em base decimal, igual a `ParakeetModelManifest.totalBytes`).
   - `OnboardingFlow.init` aceita `parakeetModelDirectory` (padrão `SpeechRecommendation.defaultParakeetModelDirectory()`) e `evaluateSpeechRecommendation()` mede o diretório fora do ator via `Task.detached(priority: .utility)`.

4. **Textos em português simples em `OnboardingStrings.swift`:**
   - Toda a redação de `reason`, notas de hardware do Parakeet, indisponibilidade do Apple Speech, texto da etapa de voz e `speechNoDefaultNotice` foi concentrada em `OnboardingStrings.swift`, em `pt-BR` e `en`.

5. **Uso no `ShellModel.swift` (onboarding e ajustes):**
   - `ShellModel.init` passa `parakeetModelDirectory: parakeetManager.modelDirectory` para o `OnboardingFlow`, garantindo que produção e testes meçam o diretório exato daquele gerenciador.
   - Adicionado `refreshSpeechRecommendation()` e chamado após `choose(_:)` para manter onboarding e aba de Voz nos ajustes atualizados.

## O que precisa ser passado para quem cuida do visual (não editei UI)

Não alterei `ShellView.swift`, `SetupChoices.swift` nem `ParakeetCard.swift` (cores/layout/views fora do meu escopo):

1. **Exibir `recommendation.reason`:** hoje nem `ShellView.swift:179-181` (onboarding) nem `SetupChoices.swift:67` (ajustes) mostram a frase explicativa do porquê; ambos mostram só `recommendation.hardwareSummary`.
2. **Selo e nota no card do Parakeet:** `SetupChoices.swift:70-78` e `ParakeetCard.swift` não exibem `option.badge` (`"recomendado para o seu Mac"` / `"indisponível"`) nem `option.note` (tamanho medido no disco e aviso honesto de ~1,3 GB em 8 GB). Quando `!option.isAvailableNow`, `SetupChoices.swift:78` mostra uma frase fixa só sobre Apple Silicon/Neural Engine e omite o caso de memória < 8 GB.
3. **Atualizar a recomendação nos ajustes:** quando o download ou a remoção do Parakeet terminar (ou ao abrir a aba Voz nos ajustes), a view pode chamar `await model.refreshSpeechRecommendation()` para refletir imediatamente o tamanho medido no disco.

## Documentação oficial do Swift consultada

- Fórum oficial / documentação de concorrência do Swift (`swift.org`, restrição `noasync` em `NSEnumerator`/`FileManager.DirectoryEnumerator` e `FileManager` não ser `Sendable`): a contagem de bytes usa `FileManager.default.contentsOfDirectory(at:includingPropertiesForKeys:options:)` com pilha explícita dentro de função síncrona chamada via `Task.detached(priority: .utility)`, sem iterar `DirectoryEnumerator` em contexto `async` e sem guardar `FileManager` entre domínios de isolamento.

## Validação (TDD)

- Testes adicionados/atualizados primeiro em `ParakeetOnboardingTests.swift`, `OnboardingTests.swift` e `AppShellTests.swift`; falha inicial confirmada antes da implementação.
- `scripts/check-portable.sh`: passou (`portable targets have no forbidden imports or unallowlisted traps`).
- `swift test --scratch-path ~/.versailles-build/tuby --filter VersaillesRuntimeTests`: **633 testes em 47 suítes passaram**.
- `swift test --scratch-path ~/.versailles-build/tuby -Xswiftc -warnings-as-errors --filter AppShellTests`: **69 testes em 2 suítes passaram**, zero avisos.
