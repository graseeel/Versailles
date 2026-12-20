# Couperin — correções da revisão da lista de apps (issue #11)

**Data:** 20/12/2026 · **Base:** `~/versailles-briefs/revisao-apps.md` e `docs/arquitetura/notas-2/vatel.md`.

## Alterações por achado

- **Achado 2 (importante — empate exato em `AppNameMatcher.match()`):**
  - `AppNameMatcher.match()` já retornava `nil` para empates de nome exato (`if !exactMatches.isEmpty { return nil }`), mas faltava o teste correspondente (por isso a mutação M2 sobrevivia).
  - Adicionados testes em `Tests/VersaillesRuntimeTests/Apps/AppNameMatcherTests.swift` cobrindo empate exato de `displayName` com bundle IDs distintos, empate após remoção de acento/caixa (`"Café"` × `"Cafe"`) e empate de bundle ID com caminhos distintos. `matchExact` também passou a retornar `nil` imediatamente para entradas vazias após trim.
- **Achado 3 (médio — privacidade da lista inteira de apps):**
  - Criados `SpeechVocabularyDestination` (`.onDeviceRecognizer` / `.cloudRecognizer`) e `OnDeviceSpeechVocabulary` em `Sources/VersaillesRuntime/Apps/InstalledAppsCatalog.swift`.
  - `OnDeviceSpeechVocabulary` **não** conforma a `Codable` (`Encodable`/`Decodable`); `description` e `debugDescription` redigem a lista (`OnDeviceSpeechVocabulary(<redacted count=N>)`); `names(for:)` devolve os nomes apenas para `.onDeviceRecognizer` e `nil` para `.cloudRecognizer`.
  - `InstalledAppsCatalog.speechRecognitionNames()` (sem chamadores em produção) foi substituído por `onDeviceSpeechVocabulary()`. `snapshot()` recebeu contrato explícito de uso estritamente local no Mac.
  - Adicionado `Tests/VersaillesRuntimeTests/Apps/InstalledAppPrivacyTests.swift` provando que `PlannerPromptBuilder.makeRequest(...)` mantém apenas o app escolhido (e o bloco `<user>` literal), sem nenhum outro app do catálogo.
- **Achado 4 (médio — `RiskClassifier` por bundle ID):**
  - `RiskClassifier.classify(step:context:policy:bundleIdentifier:)` ganhou o parâmetro opcional `bundleIdentifier: String? = nil` (totalmente compatível com os chamadores existentes). Não alterei `SafetyGate`, `SessionCoordinator`, `AppShell/*` nem `VersaillesApp/*` (a ligação até o gate fica com o Lully em paralelo).
  - Reconhece por bundle ID (sem diferenciar caixa e com trim):
    - gerenciadores de senha (`com.apple.passwords`, `com.apple.keychainaccess`, `com.agilebits.onepassword7`, `com.1password.1password`, `com.bitwarden.desktop`, `org.keepassxc.keepassxc`) → `(.high, [.passwordManager])`;
    - instaladores (`com.apple.installer`) → `(.high, [.install])`.
  - O `bundleIdentifier` explícito (não vazio) tem prioridade sobre `name` (incluindo quando o nome exibido é localizado ou enganoso). Quando `bundleIdentifier` é `nil` ou vazio, verifica se `name` é um bundle ID conhecido. Se o bundle ID for desconhecido, cai de volta nas heurísticas existentes de nome exibido e contexto (fail-safe: não rebaixa `"1Password"` ou `"Installer"` para `.low`).
  - Testes em `Tests/VersaillesCoreTests/Safety/RiskClassifierBundleIDTests.swift`.
- **Achado 5 (médio — thread de configuração do `NSMetadataQuery`):**
  - Consultei o header `NSMetadata.h` do SDK macOS instalado (`/Library/Developer/CommandLineTools/SDKs/MacOSX.sdk/System/Library/Frameworks/Foundation.framework/Headers/NSMetadata.h`) e a documentação da Apple (`NSMetadataQuery.startQuery`).
  - O contrato explícito em `NSMetadata.h` diz que `startQuery` *"must be called from the receiver's operationQueue or on the main thread"*; para `predicate`, alerta que alterar enquanto a query está rodando para a query e inicia outra. Não há exigência explícita de thread para `init`, `predicate`, `operationQueue` ou `notificationBatchingInterval` antes do start.
  - Mesmo assim, movi a criação do `NSMetadataQuery`, a configuração (`predicate`, `operationQueue`, `notificationBatchingInterval`), o registro dos observadores no `NotificationCenter` e a chamada a `start()` para dentro da fila serial `queue`, mantendo **todo** acesso ao `NSMetadataQuery` confinado à fila própria e fora do `NSLock`. Checagens de `stopped` e `generation` garantem descarte seguro se `stop()` ocorrer durante a inicialização.
- **Achados 6 e 6b (baixo — testes de filtros e limites de busca):**
  - `InstalledApplicationScannerTests.swift`: testes para `bundleID` vazio, `displayName` vazio (filtro direto), `Info.plist` ausente, `CFBundlePackageType` diferente de `"APPL"` (`"FMWK"`) e `InstalledApplicationScanner.defaultRoots`.
  - `AppNameMatcherTests.swift`: recusa de distância de edição 2 para consultas de 4 a 7 caracteres (`figz`, `fxgmz`, `safxxi`, `spxtifz`), aceitação de distância 1 (`xxode`) e distância 2 para 8+ caracteres (`txrminzl`), além de prefixo mínimo de 2 caracteres com inicial única (`f`/`fi`, `x`/`xc`).
- **Achado 7 (baixo — empate em `fuzzyAlias` do `CommandGrammar`):**
  - Novo `Tests/VersaillesCoreTests/FastPath/CommandGrammarFuzzyAliasTests.swift` cobrindo recusa em empate entre alvos distintos (`.decision(.unresolvedTarget)`), aceitação quando chaves empatadas apontam para o mesmo alvo e caso não ambíguo.
- **Achado 8 (nit — cache do resolvedor e pré-normalização):**
  - `InstalledAppsCatalog` agora guarda `cachedResolver` junto com `apps` e só reconstrói o `InstalledAppResolver` em `replaceApps` quando a lista muda (`sorted != apps`).
  - `AppNameMatcher` pré-normaliza `displayName` e `bundleID` em `init`, evitando re-normalizar a lista inteira a cada busca.

## Mutações (em cópia isolada)

- **M2 (aceitar empate exato em `AppNameMatcher.match()` escolhendo o menor bundle ID):** **morta**. `refusesAmbiguousOrMissingMatches()` falhou com 4 erros (`exactTie.match("Notes")`, `exactTie.match("notes")`, `accentTie.match("cafe")`, `accentTie.match("Café")`).
- **M3 (injetar lista de apps em `redactedTranscript.text` dentro de `PlannerPromptBuilder.userPrompt`):** **morta**. `plannerPromptNeverContainsFullInstalledAppList()` falhou com 5 erros (divergência no bloco `<user>\nabre o chrome\n</user>` + vazamento dos nomes não escolhidos).

## Validação

- Build estrito e testes com `--scratch-path ~/.versailles-build/couperin --jobs 2 -Xswiftc -warnings-as-errors`: compilação limpa, zero avisos.
- Suíte direcionada (9 suítes): **48 testes, todos aprovados**.
- Suíte completa: **1.262 testes executados** (`VersaillesCoreTests`: 116/116, `VersaillesPlatformTests`: 23/23, `VersaillesProvidersTests`: 166/166, `VersaillesMacTests`: 332/332, `VersaillesRuntimeTests`: 624/625).
  - Única falha: `JevRealCallTests.swift:136-137` (`timeoutIsTransient`), falha intermitente de tempo não relacionada a apps (já registrada no `revisao-apps.md`).
- `./scripts/check-portable.sh`: aprovado.
- Revisão própria linha a linha nos arquivos alterados; nenhuma referência restante a `speechRecognitionNames` em `Sources/` ou `Tests/`.
- Caminhos proibidos (`AppShell/*`, `VersaillesApp/*`, `Overlay/*`, `Runtime/Voice/*`, `Runtime/Invocation/*`, `SessionCoordinator.swift`) não foram tocados.

## Documentação consultada

- `NSMetadata.h` do SDK macOS instalado: `/Library/Developer/CommandLineTools/SDKs/MacOSX.sdk/System/Library/Frameworks/Foundation.framework/Headers/NSMetadata.h`
- `NSMetadataQuery.start()` / `operationQueue` / `predicate` / `notificationBatchingInterval`: https://developer.apple.com/documentation/foundation/nsmetadataquery/start()
