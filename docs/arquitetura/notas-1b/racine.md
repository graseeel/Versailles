# Notas da Fase 1b — Racine (Geradores de texto)

Autor: Racine, 19/12/2026.

## O que foi entregue

Três conectores portáteis `GeneratorProvider`, sobre `HTTPTransport`, com streaming SSE de `GenerationEvent`, zero dependências externas e Swift 6 com concorrência estrita:

1. **`OpenAICompatibleGenerator`** (`Sources/VersaillesProviders/Generators/OpenAICompatibleGenerator.swift`)
   - Chat Completions com `stream: true` e `stream_options.include_usage: true` (configurável via `includeStreamUsage`).
   - Presets para OpenAI (`https://api.openai.com/v1`), OpenRouter (`https://openrouter.ai/api/v1`, com `HTTP-Referer`/`X-Title`), Ollama (`http://localhost:11434/v1`) e LM Studio (`http://localhost:1234/v1`).
   - Chave opcional (`Secret?`): Ollama e LM Studio não enviam cabeçalho `Authorization` quando `apiKey` é `nil` ou vazio.
   - Suporte a imagens multimodais em `data:<mime>;base64,...`.
   - Suporte a `tool_calls` fragmentados via adaptador local `generateRich(_:)` (`RichGenerationRequest` / `RichGenerationEvent`). No método do contrato `generate(_:)`, deltas de `tool_calls` são ignorados silenciosamente para não corromper linhas canônicas em `.textDelta`.

2. **`GeminiGenerator`** (`Sources/VersaillesProviders/Generators/GeminiGenerator.swift`)
   - Endpoint `POST {baseURL}/models/{model}:streamGenerateContent?alt=sse` (remove prefixo `models/` duplicado se fornecido em `model`/`modelOverride`).
   - Autenticação sempre via cabeçalho `x-goog-api-key` (nunca na query string, evitando vazamento em logs/proxies).
   - Mapeamento de `systemInstruction`, papéis `user`/`model`, imagens em `inlineData`, `generationConfig` (`maxOutputTokens`, `temperature`, `stopSequences`) e `usageMetadata` (`promptTokenCount`, `candidatesTokenCount`).
   - Partes marcadas com `thought: true` são ignoradas para não vazar raciocínio interno para o planejador.
   - Suporte a `functionCall` via `generateRich(_:)`.

3. **`AnthropicGenerator`** (`Sources/VersaillesProviders/Generators/AnthropicGenerator.swift`)
   - Endpoint `POST {baseURL}/v1/messages` (evita duplicar `/v1` se já estiver presente em `baseURL`).
   - Cabeçalhos `x-api-key` (quando configurada) e `anthropic-version` (padrão `2023-06-01`).
   - `max_tokens` obrigatório na Messages API usa `defaultMaxOutputTokens = 4096` quando `request.maxOutputTokens` é `nil`.
   - Suporte a `system`, imagens em `source` base64, `message_start`/`content_block_start`/`content_block_delta`/`content_block_stop`/`message_delta`/`message_stop`/`ping`/`error`.
   - `thinking_delta` e `signature_delta` são ignorados silenciosamente.
   - Suporte a blocos `tool_use` + `input_json_delta` fragmentados via `generateRich(_:)`.

### Infraestrutura compartilhada e fakes

- **`SSEParser`** (`Sources/VersaillesProviders/Generators/SSEParser.swift`): parser incremental byte a byte conforme a especificação SSE. Mantém buffer de bytes crus até `\r\n`, `\n` ou `\r`, preservando sequências UTF-8 multibyte (ex.: `á`, `ç`, emojis) e pares `\r\n` partidos entre chunks. Aplica limite padrão de 8 MiB por linha/evento (`VersaillesError.decoding`).
- **`GeneratorSupport`** (`Sources/VersaillesProviders/Generators/GeneratorSupport.swift`): montagem segura de URLs sem `!`, codificação/decodificação JSON, mapeamento e normalização de erros (`VersaillesError`) sempre redigidos e truncados em 300 caracteres via `Redactor.httpBodyPreview`, contagem de `timeToFirstToken` e `total`, e cancelamento imediato via `continuation.onTermination`.
- **`GeneratorToolCalls`** (`Sources/VersaillesProviders/Generators/GeneratorToolCalls.swift`): tipos locais `ToolDefinition`, `ToolChoice`, `RichGenerationRequest`, `ToolCallDelta`, `ToolCall`, `RichGenerationEvent` e `ToolCallAccumulator`.
- **`ScriptedSSEHTTPTransport`** (`Sources/VersaillesTestSupport/Fakes/Generators/ScriptedSSEHTTPTransport.swift`): fake de `HTTPTransport` com chunks em offsets arbitrários ou tamanho fixo em bytes, atrasos, `.waitUntilCancelled`, falhas no meio do stream e sincronização de cancelamento (`waitForCancellation`).

## Decisões e limites conhecidos

- **Erros no meio do stream**:
  - `OpenAICompatibleGenerator` e `GeminiGenerator` mapeiam objetos `error` com código HTTP numérico (`400..<600`) para `VersaillesError.http(status:bodyPreview:)`; caso contrário, usam `VersaillesError.providerUnavailable`.
  - `AnthropicGenerator` mapeia eventos `event: error` (ou `type: "error"`) usando `status` quando numérico (`400..<600`), ou `VersaillesError.providerUnavailable` com `<error.type>: <error.message>` redigido e truncado em 300 caracteres (sem inventar código HTTP inexistente no JSON).
- **Erros HTTP sem enquadramento SSE**: quando um servidor responde HTTP não-2xx, `URLSessionTransport` já encerra o stream com `VersaillesError.http` redigido. Se um servidor responder 200 OK com JSON cru sem nenhum evento SSE com `data:`, os três geradores agora lançam `VersaillesError.decoding` em vez de emitir `.finished` vazio.
- **Query e fragmento da `baseURL`**: ao montar o endpoint, `GeneratorSupport.makeURL` descarta quaisquer `queryItems` e `fragment` herdados da `baseURL` (evitando vazamento de chaves como `?api_key=...` na URL final). Caso algum provedor futuro precise de query fixa (ex.: `api-version` no Azure OpenAI), ela deve vir de uma opção explícita na configuração.
- **Cancelamento no meio do stream**: no `AsyncThrowingStream` do Swift, cancelar a `Task` consumidora enquanto aguarda `next()` pode encerrar o loop com `nil` antes que `finish(throwing:)` entregue `.cancelled` (embora a `Task` interna e o transporte sejam sempre cancelados imediatamente). Quando a `Task` já nasce cancelada, o stream lança `VersaillesError.cancelled` de forma determinística antes de acionar o transporte.
- **`reasoningEffort`**: enviado como `reasoning_effort` no `OpenAICompatibleGenerator`. Omitido em `GeminiGenerator` (varia entre `thinkingBudget` e `thinkingLevel` conforme o modelo) e `AnthropicGenerator` (exige bloco `thinking` com `budget_tokens`) para evitar HTTP 400 espúrio.
- **Tokens no Gemini**: `outputTokens` registra `candidatesTokenCount` de `usageMetadata` (não soma `thoughtsTokenCount`).
- **Teste ao vivo**: `LiveGeneratorTests` só é habilitado com `VERSAILLES_LIVE=1` e lê `VERSAILLES_OPENROUTER_API_KEY`, `VERSAILLES_GEMINI_API_KEY` e `ANTHROPIC_API_KEY` diretamente do ambiente, pulando silenciosamente quando a chave não está definida. Nenhuma chave é impressa ou gravada.

## Correções da revisão da Fase 1b (Saint-Simon)

Todos os achados sob escopo de `Generators/` foram tratados e travados por testes de regressão:

1. **[importante] Stream truncado sem `[DONE]` / `message_stop`** — **corrigido**: `GeneratorSupport.runStream` recebeu `requiredTerminator`; `OpenAICompatibleGenerator` exige `[DONE]` e `AnthropicGenerator` exige `message_stop`, lançando `VersaillesError.decoding` se o EOF chegar antes do terminador (sem emitir `.finished`). `GeminiGenerator` mantém EOF como fim legítimo.
2. **[importante] Segredo opaco ecoado verbatim em erros** — **corrigido**: `GeneratorSupport.preview` substitui o valor literal de `configuration.apiKey` por `<redacted>` *antes* de `Redactor.redact` e *antes* do truncamento em 300 caracteres. Aplicado em `mapErrorPayload`, `normalizeError` e `parseSSEJSON` nos três geradores.
3. **[importante] `normalizeError` sem redação/truncamento em `invalidInput`, `unsupported` e `missingCapability`** — **corrigido**: `switch` exaustivo em `VersaillesError` (sem `default:`), passando todos os casos com `String` por `preview(..., limit: 300, apiKey:)`.
4. **[importante] Query sensível da `baseURL` preservada** — **corrigido**: ambos os overloads de `GeneratorSupport.makeURL` descartam `queryItems` e `fragment` herdados da `baseURL`, mantendo apenas os `queryItems` explícitos do conector (`alt=sse` no Gemini).
5. **[menor] Corpo 200 não-SSE virando `.finished` vazio** — **corrigido**: `StreamState.sawDataEvent` rastreia se algum evento SSE com `data:` foi recebido; EOF sem nenhum evento lança `VersaillesError.decoding` nos três geradores.
6. **[menor] Modelo do Gemini sem validação de segmento único** — **corrigido**: após remover eventual prefixo `models/`, rejeita com `VersaillesError.invalidInput` se estiver vazio, for `.`, ou contiver `..`, `/`, `\`, `?`, `#` ou whitespace.
7. **[menor] `code` numérica em string no erro OpenAI** — **corrigido**: `GeneratorSupport.httpStatusValue` aceita `Int`, `NSNumber` ou `String` puramente numérica ASCII em `400..<600`; códigos simbólicos como `"rate_limit_exceeded"` permanecem em `.providerUnavailable`.
8. **[menor] `URL(string:)!` nos defaults dos presets** — **mitigado**: extraídos para constantes `public static let` únicas com comentário de invariante (evita quebrar a assinatura pública não-opcional dos presets e evita `preconditionFailure`/`fatalError`); `!` também removidos dos testes com `#require(URL(string: ...))`.
9. **[menor] `HTTPRequest: Codable` serializa `Authorization`** — **fora do escopo do Racine** (contrato em `Sources/VersaillesProviders/Contracts/HTTP.swift`, fica com o Le Vau).

Também foram endurecidos os três testes de cancelamento para verificar o término do consumidor (`caught == nil || caught == .cancelled`, refletindo a semântica de `AsyncThrowingStream` no cancelamento em voo) além do contador `cancelledStreamCount() == 1`.

### Resultado da validação pós-correções

- `./scripts/check-portable.sh` → passou (zero imports proibidos ou armadilhas não listadas).
- `swift build --scratch-path ~/.versailles-build/racine --jobs 2 --target VersaillesProviders -Xswiftc -warnings-as-errors` → passou sem avisos.
- `swift test --scratch-path ~/.versailles-build/racine --jobs 2 --filter 'Generator' -Xswiftc -warnings-as-errors` → 36 testes em 4 suítes passaram (33 executados, 3 ao vivo pulados em `LiveGenerators`; 32 testes dos geradores do Racine + `fakeGeneratorStreamsEventsAndRecordsRequest`).
- `swift test --scratch-path ~/.versailles-build/racine --jobs 2 --filter 'SSEParser' -Xswiftc -warnings-as-errors` → 6/6 passaram.

## Correções da revisão da Fase 2 — configuração BYOK e onboarding (Saint-Simon)

Todos os achados de `revisao-f2-racine.md` e as decisões de desenho de `racine-f2-correcoes.md` foram implementados e cobertos por testes de regressão:

### Configuração BYOK (`Sources/VersaillesRuntime/Configuration/`)

1. **[ALTA] Achado 1 — Esquema estrito + defesa em profundidade** — **corrigido**:
   - `StrictJSONParser` (RFC 8259 puro em `Foundation`, profundidade máxima 64, zero `!`/`precondition`/`fatalError`) rejeita chaves JSON duplicadas em qualquer nível.
   - `ConfigurationValidator.validateStrictJSON` rejeita chaves desconhecidas na raiz, em cada provedor, em `limits` e em `options` (lista fechada para as 9 opções usadas no projeto: `httpReferer`, `xTitle`, `localServer`, `apiVersion`, `includeStreamUsage`, `voice`, `responseFormat`, `sampleRate`, `locales`).
   - Formatos fechados:
     - `id`: `^[a-z0-9][a-z0-9._-]{0,63}$`.
     - `secretRef.name`: `^[a-z0-9][a-z0-9._-]{0,63}$` **ou** uma das 5 referências exatas do contrato congelado `EnvironmentSecretStore.environmentVariable(for:)` (`provider.{jev,gemini,openrouter,openai,anthropic}.apiKey`).
     - `model`: `^[A-Za-z0-9][A-Za-z0-9._:/@+\-]{0,127}$` (sem espaço, sem `..`, `//` ou `/` final; no Gemini, segmento único após eventual `models/`).
     - `displayName` e `xTitle`: rótulo curto fechado até 64 caracteres.
     - `baseURL`: `https`, ou `http` só para loopback (`localhost`, `localhost.`, `127.0.0.1`, `::1`) em `openAICompatible`, sem userinfo, sem query, sem fragmento, sem delimitadores percent-encoded (`%3F`, `%23`, `%26`, `%3D`) no caminho.
     - `limits`: números positivos/finitos.
   - `SecretHeuristics` roda sobre **todos** os valores e **todas** as chaves JSON (incluindo `baseURL.path`), cobrindo prefixos conhecidos, `Bearer` com ≥4 caracteres, query literal e percent-decoded, hex longo (≥32), base64 padded/decodificado e entropia de Shannon alta.
   - `ConfigurationStore.save` valida o objeto e revalida os bytes JSON exatos codificados antes de tocar no disco; se falhar, nada é criado ou escrito.
2. **[MÉDIA] Achado 2 — Erros sem eco de valores** — **corrigido**:
   - `ConfigurationValidator`, `StrictJSONParser`, `StrictDecoding` e `ProviderFactory` citam apenas caminhos seguros (ex.: `providers[2].model`, `$.providers[0].<entry[0]>`) e a regra/categoria violada, nunca valores crus nem chaves desconhecidas/dinâmicas.
   - Em `ProviderBuildIssue`, `providerID` e `secretRef` inválidos são substituídos por `providers-<índice>` e `nil`; erros de `SecretStore` e de inicialização usam apenas mensagem fixa + categoria de erro + `<redacted>` (evitando vazamento de segredos literais, opacos, base64 ou hex).
3. **[MÉDIA] Achado 3 — Diretório pré-existente `0755`** — **corrigido**:
   - `SecureFileStorage.writeAtomically` (compartilhado por `ConfigurationStore` e `OnboardingStateStore`) recusa diretório/arquivo symlink, verifica que pertence ao usuário atual (`ownerAccountName == ProcessInfo.processInfo.userName`, com fallback para `ownerAccountID` do diretório home), corrige permissões diferentes de `0700` (como `0755`) para `0700`, e grava atomicamente em `0600`.
4. **[MÉDIA] Achado 4 — `ProviderFactory.build` valida versão e duplicatas** — **corrigido**:
   - Antes de registrar qualquer provedor, `build` rejeita `version != 1` e pares `(effectiveKind, id)` duplicados, retornando registro vazio e `ProviderBuildIssue` de tipo `.invalidConfiguration`.
5. **[BAIXA] Achado 5 — Loopback em `baseURL`** — **corrigido**:
   - `isLoopbackHost` passa a aceitar `localhost`, `localhost.`, `127.0.0.1` e `::1` apenas para `http` em `openAICompatible`, mantendo bloqueados `localhost.evil.com`, `127.1`, `2130706433`, `0.0.0.0`, userinfo, query e fragmento.
6. **[BAIXA] Achado 6 — `DecodingError` cru e chaves duplicadas** — **corrigido**:
   - `DecodingError` é embrulhado em `VersaillesError.decoding` usando apenas o caminho seguro (`StrictDecoding.safeCodingPath`). Chaves duplicadas são rejeitadas por `StrictJSONParser`.

### Onboarding (`Sources/VersaillesRuntime/Onboarding/`)

7. **[MÉDIA] Achado 7 — Retomada revalidada e navegação bloqueada** — **corrigido**:
   - `restoreIfPresent()` agora é `async throws`: reconstrói `completedSteps` do zero, revalida todas as permissões via `PermissionsProvider.status(_:)` (nunca `request`), revalida disponibilidade real do motor de voz via `HardwareProfileProvider`, revalida presença da chave via `ConfigurationStore` + `SecretStore`, descarta passos não-opcionais de `skippedSteps`, e posiciona `currentStep` no primeiro passo não satisfeito (sem avançar além do passo salvo).
   - `goTo(step:)` recusa avanço para frente se algum passo anterior não estiver satisfeito agora (voltar continua permitido).
   - Mutadores (`selectSpeechEngine`, `setFastPathOnlyMode`, `saveAPIKey`, `setGlobalShortcut`, `markDemoCompleted`) exigem ter chegado ao passo correspondente com pré-requisitos satisfeitos.
   - `isStepSatisfied(.completed)` exige todos os passos anteriores satisfeitos (não retorna mais `true` incondicionalmente).
8. **[MÉDIA] Achado 8 — `OnboardingStateStore` estrito e sem strings livres** — **corrigido**:
   - Mesmo parser estrito com rejeição de chaves duplicadas e desconhecidas (na raiz, em `permissionStatuses` e em `lastConnectionTest`), varredura `SecretHeuristics` em chaves e valores, `globalShortcut` em formato fechado `modificador+tecla`, `lastConnectionTest` restrito a códigos de status fechados (`OnboardingStateValidator.allowedConnectionTestCodes`), gravação atômica `0600` em diretório `0700` do usuário atual via `SecureFileStorage`.
9. **[MÉDIA] Achado 9 — Nada aceito por declaração** — **corrigido**:
   - `selectSpeechEngine` consulta `HardwareProfileProvider` + `SpeechRecommendation.recommend` e rejeita motores indisponíveis naquele hardware/SO (ex.: `.appleSpeech` em macOS 15/Intel e `.parakeetLocal`).
   - `saveAPIKey` valida formato fechado de `SecretRef`, exige comprimento mínimo (8 caracteres), grava no `SecretStore` e confirma lendo de volta (`secret(for:)`); ignora a flag `isDecisionProvider` como prova e só marca decisão presente se `ref` pertencer a um provedor `.decision` habilitado na configuração real.
10. **[BAIXA] Achado 10 — `refreshDecisionKeyStatus` consistente** — **corrigido**:
    - Configuração corrompida não é mais engolida como `.defaults` (é tratada como indeterminada/`false`), e `syncCompletedSteps()` mantém `completedSteps` sincronizado com a satisfação real.
11. **[BAIXA] Achado 11 — `defaultConnectionTester` não mascara decisão ausente** — **corrigido**:
    - Se houver provedor `.decision` habilitado na configuração e nenhum ficar pronto, reporta falha mesmo que um gerador esteja pronto. Confirmado com `MockHTTPTransport` que zero requisições de rede são feitas.
    - Adicionado contador `connectionTestGeneration` para evitar sobrescrita fora de ordem em chamadas concorrentes a `testConnection`.
12. **[BAIXA] Achado 12 — Corte de RAM `>= 7.5 GiB`** — **documentado** explicitamente na docstring de `SpeechRecommendation.recommend` (alinhado ao arredondamento exibido como 8 GB).
13. **[BAIXA] Achado 13 — Rótulo 27.3+ para Gravação de Tela e Monitoramento** — **registrado**: extrapolação baseada no agrupamento `bypassServicesSection` das notas do Vauban/Le Nôtre; requer confirmação direta no macOS 27.3 quando disponível.

### Resultado da validação (pós-correções F2)

- `./scripts/check-portable.sh` → passou (zero imports proibidos ou armadilhas não listadas).
- `swift build --scratch-path ~/.versailles-build/racine --jobs 2 --target VersaillesRuntime -Xswiftc -warnings-as-errors` → passou sem avisos.
- `swift test --scratch-path ~/.versailles-build/racine --jobs 2 --filter 'Configuration|Onboarding' -Xswiftc -warnings-as-errors` → **29/29 testes em 2 suítes passaram** (16 originais + 13 novos de regressão cobrindo sondas do Saint-Simon e regras novas).

## Correções dos residuais R3-a/b/c (Saint-Simon, rodada 3)

Os três achados baixos da rodada 3 foram fechados e cobertos por testes de regressão:

1. **R3-a — Duplicatas por entrada em `ProviderFactory.build`** (`Sources/VersaillesRuntime/Configuration/ProviderFactory.swift`):
   - Removida a rejeição global antecipada para pares `(effectiveKind, id)` duplicados.
   - Dentro do laço de entradas, apenas ocorrências duplicadas posteriores são rejeitadas com um `ProviderBuildIssue` `.invalidConfiguration` (`"Duplicate provider at providers[i]"`), enquanto a primeira ocorrência e os demais provedores válidos continuam registrados.
   - Versão de esquema desconhecida (`configuration.version != ProvidersConfiguration.currentVersion`) continua abortando o `build` inteiro antes do registro.
   - A `baseURL` também é normalizada antes de instanciar cada provedor.
2. **R3-b — Recálculo de `fastPathOnlyMode` e coerência de flags de UI no restore** (`Sources/VersaillesRuntime/Onboarding/OnboardingFlow.swift`):
   - Separada a escolha explícita do usuário (`fastPathOnlyUserChoice: Bool`, persistida em `OnboardingState` e permitida em `OnboardingStateValidator.rootAllowedKeys`, padrão `false` para compatibilidade) da flag derivada `fastPathOnlyMode`.
   - `setFastPathOnlyMode(_:)`, `skipCurrentStep()` em `.providers` e `saveAPIKey(_:for:isDecisionProvider:)` (quando a chave pertence a um provedor `.decision` habilitado) atualizam `fastPathOnlyUserChoice` junto com `fastPathOnlyMode`.
   - `restoreIfPresent()` nunca confia em `loaded.fastPathOnlyMode`: recalcula `fastPathOnlyMode` a partir da verdade externa (`SecretStore`) e de `fastPathOnlyUserChoice` (chave válida presente → `false`, salvo escolha explícita do usuário; sem chave válida → `true` apenas se o usuário escolheu explicitamente).
   - `refreshDecisionKeyStatus` mantém `fastPathOnlyMode` consistente com `fastPathOnlyUserChoice`.
   - `welcomeAcknowledged` e `demoCompleted` (que não têm fonte externa por natureza) são preservadas somente quando coerentes com o passo restaurado: se o passo restaurado for `.welcome` (ou anterior), `welcomeAcknowledged` é zerado; se for anterior a `.shortcutAndDemo`, `demoCompleted` é zerado.
3. **R3-c — Normalização, validação e documentação do caminho de `baseURL`** (`Sources/VersaillesRuntime/Configuration/ConfigurationStore.swift`):
   - Adicionados `ConfigurationValidator.maxBaseURLPathLength` (`256` bytes UTF-8), `ConfigurationValidator.normalizeBaseURL(_:)`, `hasValidPercentEncoding(_:)` e `hasParentTraversalSegment(in:)`.
   - `validateBaseURL` agora valida (antes da normalização): ausência de whitespace/controle, ausência de query/fragmento (literais ou percent-encoded), ausência de userinfo (incluindo `percentEncodedUser`/`percentEncodedPassword`), limite máximo de 256 bytes no caminho, percent-encoding válido (cada `%` seguido de dois dígitos hexadecimais ASCII e UTF-8 válido), ausência de `%00`/`%5C`/`\`, ausência de segmentos `..` (crus ou percent-decoded, como `%2e%2e` e `.%2e`), e `SecretHeuristics` sobre caminho bruto, decodificado e normalizado.
   - `normalizeBaseURL` converte esquema e host para minúsculas, colapsa segmentos `.` e barras `//` redundantes e remove barra final em caminhos não-raiz; aplicada em `ConfigurationStore.decode`, `ConfigurationStore.save` e `ProviderFactory.build`.
   - **Exceção inerente ao esquema (documentada):** o caminho da `baseURL` permanece aberto (não enumerado) porque proxies corporativos e gateways auto-hospedados usam prefixos arbitrários. Essa é uma exceção conhecida e documentada à política de campos fechados, mitigada pela normalização, validações estruturais acima e `SecretHeuristics`.

### Resultado da validação (pós-residuais R3-a/b/c)

- `./scripts/check-portable.sh` → passou (zero imports proibidos ou armadilhas não listadas).
- `swift build --scratch-path ~/.versailles-build/racine --jobs 2 --target VersaillesRuntime -Xswiftc -warnings-as-errors` → passou sem avisos (16,16 s).
- `swift test --scratch-path ~/.versailles-build/racine --jobs 2 --filter 'Configuration|Onboarding|AppShellTests' -Xswiftc -warnings-as-errors` → **32/32 testes de `Configuration` (17) e `Onboarding` (15) passaram** (+ `ScreenObserver` 1/1 e `AppShellTests` 15/15 não-Aqua, 5 pulados por exigirem Aqua host).

## Acabamento dos R3 (conferência do Dangeau)

Três ajustes finais aplicados com base em `revisao-racine-r3.md`:

1. **Achado 1 (`fastPathOnlyUserChoice`) — mantido como está, por desenho** (`Sources/VersaillesRuntime/Onboarding/OnboardingFlow.swift`):
   - `fastPathOnlyUserChoice=true` com `demoCompleted=true` e sem chave representa o modo "só local" escolhido explicitamente pelo usuário. Como o arquivo `onboarding.json` pertence ao próprio usuário, não há escalada de privilégio.
   - A flag derivada `fastPathOnlyMode` gravada no arquivo continua sendo ignorada e recalculada no restore a partir de `fastPathOnlyUserChoice` e do `SecretStore`.
   - Decisão documentada nos doc-comments de `fastPathOnlyUserChoice` e `restoreIfPresent()`, e travada pelo teste `restoreAllowsExplicitLocalOnlyChoiceWithoutKeyByDesign`.
2. **Achado 2 — duplicatas só entre entradas válidas e habilitadas** (`Sources/VersaillesRuntime/Configuration/ProviderFactory.swift`):
   - A checagem de duplicata `(effectiveKind, id)` passou para depois da verificação de `entry.enabled` e de `ConfigurationValidator.validate(entry, path:)`.
   - A primeira ocorrência válida e habilitada vence; entradas inválidas ou desabilitadas nunca impedem uma ocorrência válida posterior (e entradas desabilitadas vão normalmente para `skippedDisabledIDs`).
   - Coberto pelo teste `factoryIgnoresInvalidAndDisabledEntriesForDuplicateDetection` e pela expectativa atualizada de `[jev, jev(disabled), openAI]` em `factoryRejectsOnlyDuplicateEntriesWhileKeepingValidProvidersAndVersionRejection`.
3. **Achado 3 — endurecimento adicional da `baseURL`** (`Sources/VersaillesRuntime/Configuration/ConfigurationStore.swift`):
   - **Dupla codificação:** `hasDoublePercentEncoding(_:)` rejeita qualquer `%25` seguido de dois dígitos hexadecimais ASCII no caminho (tanto em `validateBaseURL` quanto em `normalizeBaseURL`).
   - **Segmentos com prefixo `..`:** `hasParentTraversalSegment(in:)` agora rejeita qualquer segmento (cru ou percent-decoded) que **começa** com `..` (incluindo `..;`, `..%3b`, `%2e%2e%3b`, `..%09`, `..%20`, `...` e `..foo`). Segmentos como `.hidden` e `a..b` continuam aceitos.
   - **IPv6 com zona:** `hasIPv6ZoneIdentifier(in:host:percentEncodedHost:)` rejeita `%25` ou `%` dentro de colchetes em qualquer esquema (`https` e `http`), mantendo `::1` sem zona e `%6cocalhost` normalizando para `localhost`.
   - Coberto por `rejectsDoubleEncodingDotDotPrefixAndIPv6ZoneIdentifiers` (incluindo todas as sondas do Dangeau, verificadas via `validateBaseURL`, `normalizeBaseURL` e `ConfigurationStore.decode`).

### Resultado da validação (acabamento dos R3)

- `./scripts/check-portable.sh` → passou (zero imports proibidos ou armadilhas não listadas).
- `swift build --scratch-path ~/.versailles-build/racine --jobs 2 --target VersaillesRuntime -Xswiftc -warnings-as-errors` → passou sem avisos (2,87 s).
- `swift test --scratch-path ~/.versailles-build/racine --jobs 2 --filter 'Configuration|Onboarding' -Xswiftc -warnings-as-errors` → **36/36 testes em 3 suítes passaram** (`Configuration` 19, `Onboarding` 16, `ScreenObserver` 1).

## Smoke ao vivo dos geradores — o 404 do Gemini (19/12/2026)

### Diagnóstico

- `GET https://generativelanguage.googleapis.com/v1beta/models` com a chave **só no cabeçalho `x-goog-api-key`** (nunca na URL, nunca impressa nem gravada): HTTP 200, 75 modelos. Foram registrados apenas nomes de modelos.
- A armadilha: `models/gemini-2.5-flash` **consta na listagem** com `generateContent`, mas a chamada de geração (`POST .../models/gemini-2.5-flash:streamGenerateContent?alt=sse`, a mesma URL e o mesmo caminho que um `curl` manual reproduz) responde **HTTP 404, `status: NOT_FOUND`**, com a mensagem de que o modelo *"is no longer available to new users"* e recomenda `models/gemini-3.5-flash-lite`.
- Conclusão: **não é erro de URL nem de caminho do `GeminiGenerator`** — outros modelos no mesmo endpoint chegam à lógica do servidor (por exemplo, `gemini-3.5-flash` respondeu primeiro 503 `UNAVAILABLE` por alta demanda e depois 200). É **modelo aposentado para usuários novos**, invisível na listagem.
- Família flash verificada na listagem (todas com `generateContent`): `gemini-flash-latest`, `gemini-3.5-flash`, `gemini-3.5-flash-lite`, `gemini-3.6-flash`, `gemini-3.7-flash`, `gemini-3.8-flash` (além das variantes `-lite`/`-image`/`-preview`). O padrão adotado é **`gemini-3.5-flash-lite`**: é o modelo que a própria mensagem 404 do Google recomenda, é estável (sem sufixo `-preview`) e, no probe, respondeu `ok` dentro de 16 tokens de saída — enquanto `gemini-3.5-flash` gastou o orçamento em tokens de pensamento (`MAX_TOKENS`, texto vazio) nesse limite.

### Correção

1. **Teste ao vivo** (`LiveGeneratorTests.geminiLiveStreamSmokeTest`): padrão trocado para `gemini-3.5-flash-lite`; continua aceitando `VERSAILLES_LIVE_GEMINI_MODEL` (valor vazio volta ao padrão); continua pulando sem `VERSAILLES_GEMINI_API_KEY`; nunca imprime a chave. Reforçado para afirmar, além do texto em streaming, o evento `.finished` e a presença de `inputTokens`/`outputTokens` na contagem (`GenerationUsage`).
2. **404 de modelo tipado**: novo erro local `GeminiGeneratorError.modelNotFound(model:)` em `Sources/VersaillesProviders/Generators/GeminiGenerator.swift`, com descrição `"Gemini model not found: <modelo>"` — só o nome puro do modelo (sem prefixo `models/`), **sem URL completa, sem corpo do erro e sem chave**.
   - Caminhos mapeados: (a) HTTP 404 do transporte cujo preview (já redigido) traz `NOT_FOUND`, "not found", "no longer available" ou o nome do modelo; (b) erro no meio do stream com `code` 404 ou `status: "NOT_FOUND"`.
   - `GeneratorSupport.runStream` ganhou o gancho interno opcional `httpErrorMapper` (nunca consultado após cancelamento) e `normalizeError` preserva o erro tipado reaplicando a redação/limite de 300 caracteres ao nome do modelo. Os demais geradores não passam o gancho e seguem com a normalização atual.
   - Um 404 **sem** esses marcadores continua `VersaillesError.http` genérico (não se afirma "modelo não encontrado" sem evidência) — travado por teste.
   - O contrato congelado `VersaillesError` (`docs/arquitetura/contratos.md` §3) não tem caso para isto e alterá-lo quebraria `switch` exaustivos fora do meu escopo; por isso o tipo vive nos Generators. Fica o pedido de contrato abaixo.
3. **Padrões de modelo**: atualizado o padrão de `ConfiguredProvider.gemini()` em `Sources/VersaillesRuntime/Configuration/ProvidersConfiguration.swift` de `gemini-2.5-flash` para `gemini-3.5-flash-lite`, com comentário datado da verificação. No Onboarding (`Sources/VersaillesRuntime/Onboarding/`) não há padrão de modelo de gerador — nada a atualizar. Os demais padrões (`jev-1.16.0`, `gemini-decision-2`, `gpt-6-luna`, `anthropic/claude-haiku-5.5`, `claude-haiku-5-5`) não têm evidência de aposentadoria nesta tarefa e não foram alterados: as únicas chaves nesta máquina eram `GEMINI_API_KEY` e `TYPESAFE_API_KEY`, hoje migradas para `VERSAILLES_GEMINI_API_KEY` e `VERSAILLES_TYPESAFE_API_KEY`.
4. **Arquivos de outros donos (só anotados, não editados)**:
   - `Sources/VersaillesMac/AppShell/ProviderList.swift` (Le Brun): auditado — **não contém literal de modelo**; ele exibe `entry.model` vindo dos presets de `Configuration/`, então a correção do item 3 já o alcança. Nada a sugerir ali.
   - `docs/arquitetura/configuracao.md:51`: a tabela ainda diz `gemini-2.5-flash` para `ConfiguredProvider.gemini()` — sugestão: atualizar para `gemini-3.5-flash-lite`.
   - `Tests/VersaillesRuntimeTests/Configuration/ConfigurationTests.swift:279`: usa `gemini-2.5-flash` apenas como dado de fixture (teste de rejeição de chave embutida), não é padrão — sem mudança necessária.

### Smoke de ponta a ponta e validação

- **Ao vivo** (`VERSAILLES_LIVE=1`, chave só no ambiente do processo): `LiveStreamSmokeTest` → 3/3 passaram (OpenRouter e Anthropic sem chave, como previsto; Gemini com streaming de texto, `.finished` e contagem de tokens — `geminiLiveStreamSmokeTest` em 0,616 s na primeira corrida). Como contraste negativo, rodar o vivo com `VERSAILLES_LIVE_GEMINI_MODEL=gemini-2.5-flash` falha com `Gemini model not found: gemini-2.5-flash`, sem URL.
- `swift build --scratch-path ~/.versailles-build/racine --jobs 2 --target VersaillesProviders -Xswiftc -warnings-as-errors` → passou sem avisos.
- `swift test --scratch-path ~/.versailles-build/racine --jobs 2 --filter 'Generator' -Xswiftc -warnings-as-errors` (offline) → **39 testes** (36 anteriores + 3 novos: 404 do transporte → tipado, 404 `NOT_FOUND` no meio do stream → tipado, 404 sem marcadores → genérico).
- `--target VersaillesRuntime` e `--filter 'Configuration'` → passaram (20 testes).
- `./scripts/check-portable.sh` → passou.

## Portabilidade Linux (auditoria do lote 4, Mansart)

Os três riscos apontados na auditoria pré-GitHub foram tratados em `Configuration/` e `Onboarding/`, sem mudar o comportamento no macOS:

1. **Dono pelo UID efetivo** (`ConfigurationStore.swift`, `SecureFileStorage.verifyOwnedByCurrentUser`): a checagem primária compara `attrs[.ownerAccountID]` (NSNumber) com `geteuid()`, em vez de `ProcessInfo.userName` (disponibilidade/semântica diferentes no swift-corelibs-foundation). O nome do dono (`ownerAccountName` × `userName`) ficou apenas como fallback quando o atributo de UID está ausente, preservando o erro histórico (`permissionDenied`) desse caminho; divergência de UID lança `invalidInput` com o rótulo da operação, como antes.
2. **Escrita atômica portátil** (`SecureFileStorage.renameAtomically`): removidos `FileManager.replaceItemAt` (ausente/inconfiável no corelibs) e o `moveItem` da primeira gravação. O arquivo temporário irmão continua nascendo com `0600`, recebe `0600` explícito e é trocado sobre o destino com `rename(2)` no mesmo diretório; qualquer falha lança `VersaillesError.system(operation: "<etiqueta>.atomicWrite", code: errno)` — sem fallback não atômico e sem engolir erro (o temporário continua removido pelo `defer` existente).
3. **Diretório padrão por sistema operacional** (novo `PortableStorageDirectory` em `ConfigurationStore.swift`, usado por `ConfigurationStore.defaultURL` e `OnboardingStateStore.defaultURL`): no Linux, `$XDG_CONFIG_HOME/versailles/` quando a variável é caminho absoluto não vazio (valor relativo é ignorado, conforme a especificação XDG), senão `~/.config/versailles/`; no Darwin, `.applicationSupportDirectory` com o fallback histórico `~/Library/Application Support` e a pasta `Versailles` (capitalizada), idênticos aos atuais. A resolução recebe ambiente/home/OS injetáveis para ser testável em qualquer host. Um teste por sistema operacional: `linuxDefaultDirectoryUsesXDGConfigHome` (ConfigurationTests) e `darwinDefaultDirectoryUsesApplicationSupport` (OnboardingTests).

**Auditoria complementar nos meus diretórios:** além dos três pontos, só restam `attributesOfItem`/`setAttributes` com `.posixPermissions`, `.type` e `.ownerAccountID` — chaves declaradas no corelibs e alimentadas por `stat`/`chmod`, sem `URL.resourceValues` em lugar nenhum de `Configuration/`/`Onboarding/`. Nenhuma outra API divergente foi encontrada.

**Conflito com `scripts/check-portable.sh` (precisa do Mansart):** o script proíbe importar `Glibc`/`Darwin` nos alvos portáteis (o script é dele; não o editei). Por isso os símbolos POSIX (`geteuid`, `rename`, `errno`) são usados **sem import explícito**, apoiados no re-export da C library do próprio Foundation (Darwin no macOS, Glibc no Linux) — verificado por compilação no macOS (Swift 6.4.2) e o script passa. Não há Linux nem Docker nesta máquina, então essa última premissa não pôde ser verificada localmente: se o job Linux (`swift:6.4`) disser que algum símbolo não está em escopo, o conserto é do Mansart — excetuar `Glibc`/`Darwin` sob `#if canImport` no `FORBIDDEN` do script e adicionar os imports guardados em `ConfigurationStore.swift` (a lógica não muda).

### Validação

- `./scripts/check-portable.sh` → passou.
- `swift build --build-tests --scratch-path ~/.versailles-build/racine --jobs 2 -Xswiftc -warnings-as-errors` → passou sem avisos.
- `swift test --scratch-path ~/.versailles-build/racine --jobs 2 --filter 'Configuration|Onboarding' -Xswiftc -warnings-as-errors` → **38/38 testes em 3 suítes passaram** (36 anteriores + 2 novos, um por sistema operacional).

## Pedidos de contrato

1. **Tool calls em `Contracts/Generation.swift` (para v2, se desejado)**
   - O contrato congelado v1 declara que o planejador usa linhas canônicas sem tool calling e define apenas `.textDelta(String)` e `.finished(GenerationUsage)` em `GenerationEvent`.
   - O briefing da Fase 1b pediu suporte a tool calls em pedaços no `OpenAICompatibleGenerator`.
   - Proposta opcional para a v2 (se o time decidir adotar tool calling nativo): promover `ToolDefinition`, `ToolChoice`, `ToolCallDelta` e `ToolCall` de `Generators/GeneratorToolCalls.swift` para `Contracts/Generation.swift`, ou manter o adaptador local `generateRich(_:)` fora do protocolo `GeneratorProvider`.
2. **`EnvironmentSecretStore` em `Sources/VersaillesPlatform/SecretsAndHardware.swift`**
   - Atualmente o mapa contém as referências `provider.{jev,gemini,openrouter,quebragalho,quebragalho-anthropic,openai,anthropic}.apiKey` em camelCase. Por isso, o validador fechado de `SecretRef` aceita `^[a-z0-9][a-z0-9._-]{0,63}$` **ou** exatamente essas referências do contrato.
   - Proposta opcional para v2: migrar para nomes 100% minúsculos (`provider.jev.api-key`) e adicionar método leve `status(for:)` / `exists(for:)` ao protocolo `SecretStore` para confirmar gravações sem precisar ler o segredo inteiro de volta.
3. **`GeminiGeneratorError.modelNotFound(model:)` (a partir do smoke de 19/12/2026)**
   - O 404 de modelo aposentado do Gemini hoje vira o tipo local `GeminiGeneratorError` em `Generators/GeminiGenerator.swift`, porque o `VersaillesError` congelado não tem caso próprio e adicioná-lo é mudança de contrato (Le Vau) com impacto em `switch` exaustivos.
   - Proposta para v2, se o time quiser o erro no canal único: promover a `VersaillesError.modelNotFound(provider:model:)` (só identificadores, nunca URL/corpo) e aposentar o tipo local. Até lá, consumidores do stream do Gemini devem tratar `GeminiGeneratorError` além de `VersaillesError`.
4. **`HardwareInfo` em `Sources/VersaillesPlatform/SecretsAndHardware.swift`**
   - Proposta opcional para v2: substituir/complementar `osName: String` livre por um enum estruturado de plataforma (`osPlatform`).

## O que depende do Gabriel

- Nada bloqueia a entrega das correções da Fase 2 (tudo compila e passa offline com fakes).
- Validação visual/real opcional no macOS 27.3: confirmar se Gravação de Tela e Monitoramento de Entrada exibem de fato o rótulo "Ignorar Proteção do Sistema e dos Apps" (o mesmo documentado para Acessibilidade).
- Para rodar o teste ao vivo opcional dos geradores (`LiveGeneratorTests`), execute `VERSAILLES_LIVE=1 scripts/with-keys.sh swift test ...`; o carregador lê `~/.config/versailles/keys.env` somente no processo do teste.
