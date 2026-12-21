# Notas de implementação dos contratos (Fase 1a)

Data: 19/12/2026. Estas notas registram decisões conservadoras tomadas onde a especificação tinha lacunas, sem alterar o desenho principal.

## Decisões registradas

1. **`DecisionQuestion`**: implementado como `struct` com `instructions`, `criteria` e um enum aninhado `Kind` (`noul`, `choice`, `score`, `box`). Assim os três campos pedidos ficam explícitos e o tipo continua `Hashable`, `Codable` e `Sendable`.
2. **Versão do sistema operacional**: `HardwareInfo.osVersion` usa o tipo portátil `OSVersion` (`major`, `minor`, `patch`), em vez de `OperatingSystemVersion`, para manter `Codable`, `Hashable` e `Sendable` garantidos no núcleo portátil. Adaptadores de plataforma podem converter da estrutura nativa.
3. **`AccessibilityChange`**: a especificação citava o tipo sem definir seus campos. Foi implementado como `kind`, `app`, `element` e `at`, com os tipos de mudança `treeChanged`, `focusChanged`, `valueChanged`, `windowCreated`, `windowClosed`, `applicationActivated` e `applicationDeactivated`.
4. **`HighlightStyle`**: também não estava definido. Foi implementado como enum portátil `outline`, `fill` e `pulse`, sem cor específica de plataforma.
5. **Linhas canônicas fora dos exemplos**: para os casos sem exemplo no §3.1, foram escolhidas as formas `move x,y`, `drag x1,y1 x2,y2`, `activate "Nome" bundle-id pid` (ou `-` sem bundle ID), `element-action @id "AXPress"` e `set-value @id "valor"`. O alvo focado é `focused`; elementos são `@id`. Modificadores saem na ordem estável `ctrl+opt+shift+cmd+fn`.
6. **Estado habilitado e `ProviderDescriptor`**: a política de roteamento fala em provedor “habilitado”, mas a assinatura mínima de registro não tinha esse parâmetro. `register(_:priority:)` continua existindo e registra como habilitado; há também `register(_:priority:enabled:)` e `setEnabled(_:id:kind:)`. Como o descritor não estava detalhado, ele carrega `id`, `kind`, `displayName`, `capabilities`, `priority` e `enabled`. Empates de prioridade são resolvidos pela ordem de registro, para comportamento determinístico.
7. **`EnvironmentSecretStore`**: referências fora do mapa documentado retornam `nil`. Escrever ou remover lança `VersaillesError.unsupported`, porque variáveis de ambiente são somente leitura para o processo.
8. **Transporte HTTP portátil**: `URLSessionTransport` usa uma única `URLSession` e um delegado interno multiplexado. Isso evita depender de `URLSession.bytes(for:)`, que não existe no `FoundationNetworking` do Linux; a API pública continua sendo `AsyncThrowingStream<Data, Error>`. O uso de delegado é detalhe interno do adaptador, não um callback exposto no contrato. `send` devolve o status e o corpo mesmo fora de 2xx; em `stream`, como não há metadados de resposta no elemento, status fora de 2xx termina com `VersaillesError.http` usando preview redigido.
9. **Fixture de áudio**: foi incluída `Tests/Fixtures/silence-16k-pcm16.wav`, um WAV PCM16 mono de 20 ms de silêncio digital (684 bytes), sintético e sem conteúdo gravado. Ele existe porque o contrato do `FakeAudioInput` exige leitura de um WAV de fixture; não é captura nem dado experimental. Áudios e capturas reais continuam fora do repositório, em `~/versailles-data/`.
10. **Codificação de identificadores**: `DisplayID`, `ElementID`, `ProviderID` e `SecretRef` codificam como um único valor JSON (`string` ou número), não como objeto com campo `rawValue`, para fixtures e MCP ficarem legíveis.
11. **`FakeScreenSource`**: quadros com `changeRatio == nil` são emitidos no stream, porque `nil` significa que o produtor não calculou mudança; quando há razão calculada, o limiar do `CaptureConfiguration` é aplicado.

## Proposta de CI

Substituir o workflow atual por dois jobs neste formato (a imagem `swift:6.4` é a preferida; se não existir no Docker Hub, usar a tag estável mais nova da série 6):

```yaml
name: CI

on:
  push:
  pull_request:

jobs:
  macos:
    name: macOS build and tests
    runs-on: macos-latest
    steps:
      - uses: actions/checkout@v4
      - name: Check portable imports
        run: ./scripts/check-portable.sh
      - name: Build
        run: swift build
      - name: Test
        run: swift test

  linux-portable:
    name: Linux portable build and tests
    runs-on: ubuntu-latest
    container: swift:6.4
    steps:
      - uses: actions/checkout@v4
      - name: Check portable imports
        run: ./scripts/check-portable.sh
      - name: Build portable targets
        run: |
          swift build --target VersaillesCore
          swift build --target VersaillesProviders
          swift build --target VersaillesPlatform
          swift build --target VersaillesRuntime
          swift build --target VersaillesTestSupport
          swift build --target versailles-mcp
      - name: Test portable targets
        run: swift test
```

Comandos exatos fora do YAML:

```sh
./scripts/check-portable.sh
swift build
swift test
swift build --target VersaillesCore
swift build --target VersaillesProviders
swift build --target VersaillesPlatform
swift build --target VersaillesRuntime
swift build --target VersaillesTestSupport
swift build --target versailles-mcp
```

No Linux, o `#if os(macOS)` do `Package.swift` já exclui `VersaillesMac`, `VersaillesApp` e `VersaillesMacTests`; por isso o `swift test` daquele job exercita somente os alvos portáteis.

## Atualização pós-revisão (correções da Fase 1a)

Esta seção registra o destino de cada achado de `revisao-contratos.md`.

1. **Roteamento do `ProviderRegistry` — corrigido.** O roteamento agora usa conformidade de protocolo (`DecisionProvider`, `GeneratorProvider`, `SpeechToTextProvider`, `TextToSpeechProvider`) como critério de tipo; `kind` continua apenas descritivo/registrado no `ProviderDescriptor`. Um candidato de maior prioridade que não conforma o protocolo não bloqueia o fallback, e um provedor conforme com `kind` divergente ainda é encontrado.
2. **`Redactor` — corrigido.** Além dos formatos originais, passaram a ser redigidos headers `*key*|*token*|*secret*|*password*|authorization|cookie`, esquemas `Bearer`, `Basic` e `Token`, pares `nome=valor` com espaços/aspas, JSON com aspas simples ou duplas e valores numéricos/booleanos, `client_secret` e formatos com sublinhado. `Redactor.redact` ficou público para redação sem truncamento; `httpBodyPreview` continua truncando após redigir.
3. **`Secret`/HTTP — corrigido além do mínimo.** `Secret` implementa `CustomReflectable` com espelho sem filhos; portanto `Mirror`/`dump` não expõem o stored value. `HTTPRequest`/`HTTPResponse` agora têm `description`, `debugDescription` e `customMirror` redigidos, resumem o corpo como contagem de bytes e nunca refletem os bytes crus. A disciplina continua necessária para não imprimir diretamente dicionários de headers ou `Data` de corpo.
4. **Domínio de `Action.line` — corrigido com uma fronteira explícita.** Como casos de enum com valores associados não podem ter inicializadores customizados em Swift, a fronteira foi implementada como `canonicalValidationIssue`/`isCanonicallySerializable`: `line` faz `preconditionFailure` para `count < 1`, `wait < 0`, coordenadas/deltas não finitos, URL sem scheme, chave fora de `KeyName` ou chave não normalizada em minúsculas. Assim valores inválidos não são descartados silenciosamente nem serializados com significado divergente. `KeyCombo` valida por `precondition` no init e seu `Codable` normaliza/rejeita sem capturar processo. Elementos e bundle IDs são citados como token completo quando necessário; o tokenizer preserva se um token era citado, distinguindo bundle `nil` (`-`) de bundle literal `"-"` e permitindo até `ElementID` vazio/IDs com espaços. `\r` agora é escapado e aceito.
5. **CI — permanece com o Mansart.** Nenhum arquivo de `.github` foi tocado por Le Vau. A proposta acima continua sendo a referência, agora incluindo indiretamente os testes novos do guardrail e do transporte.
6. **Semântica de streams — corrigida/documentada.** `SpeechToTextSession.transcripts` é o único stream da sessão, retornado em todos os acessos; `finishInput()` encerra apenas o enunciado atual e não o stream, enquanto `cancel()` o encerra. O fake foi alinhado e aceita `append` do próximo enunciado. `AudioInput.level` e `InputDriver.userActivity` foram documentados como broadcast: cada acesso cria um stream independente, como os fakes já faziam.
7. **`StderrLogSink` — corrigido.** Categoria e mensagem passam por `Redactor.redact` e têm `\`, `\n` e `\r` escapados, preservando uma entrada por linha e evitando injeção de entrada falsa. A formatação é testada sem redirecionar stderr global.
8. **Infidelidades dos fakes — corrigidas.** `FakeAudioOutput.stop` cancela a task de leitura mesmo quando o upstream nunca emite; `stop` em repouso não contamina a próxima reprodução. `FakeScreenSource.capture` honra `display` e `frames` é contínuo/dinâmico, observando frames enfileirados após a assinatura até o consumidor terminar. `FakeAccessibilityReader.perform` valida o nome contra `element.actions` antes de registrar.
9. **`check-portable.sh` — corrigido e testado.** O script normaliza cada arquivo em `awk`, detecta imports após `;` ou com módulo na linha seguinte e imprime o arquivo infrator. O teste cria um pacote sintético temporário e exige falha para os dois bypasses da sonda. O script pode ser conservador em comentários de bloco que comecem uma linha com texto sintaticamente igual a import; preferimos esse falso positivo a um bypass.
10. **Fixture/Codable — corrigido.** `FakeAccessibilityReader.loadSnapshot` aceita `Date` ISO8601 (com ou sem fração) e o número `deferredToDate` produzido pelo `JSONEncoder` padrão. `HTTPRequest`/`HTTPResponse` agora são `Codable` e têm teste de ida-e-volta.
11. **Cobertura fraca — corrigida.** O teste do `EventBus` foi substituído por asserções de descarte dos antigos no assinante lento e entrega contínua ao rápido. `URLSessionTransport` ganhou testes contra um servidor HTTP loopback mínimo dos próprios testes: 200 em `send`, chunks em `stream`, 418 com preview redigido e cancelamento observado pelo fechamento da conexão. `Mirror`/`dump` de `Secret` também têm teste. O helper usa POSIX sockets apenas em `Tests/`; não entra nos alvos portáteis nem no produto.
12. **`EnvironmentSecretStore` — corrigido.** O comportamento conservador foi mantido, mas foi acrescentado `status(for:)`, que distingue `unmapped`, `missing(variable:)` e `present(variable:)` sem expor segredo; `environmentVariable(for:)` permanece disponível. Novos provedores precisam de entrada explícita no mapa.
13. **`Rect.contains` — documentado.** A semântica inclusiva das bordas máximas foi preservada e agora está explícita no tipo, pois os testes e fixtures AX já dependiam dela. Le Nôtre deve usar essa documentação no hit-testing em vez de assumir a convenção max-exclusiva de `CGRect`.

## Atualização da re-revisão (N1–N3 e VersaillesRuntime)

Esta seção registra as decisões aplicadas depois do veredito de re-revisão. Ela substitui a parte de fronteira do item 4 anterior: a validação continua explícita, mas deixou de usar traps porque ações também são entrada externa do planejador, de JSON e do MCP.

1. **N1 — entrada inválida sem queda de processo: corrigido.** `KeyCombo.init(key:modifiers:)` normaliza o nome conhecido e lança `VersaillesError.invalidInput` para chave desconhecida. `Action` agora tem `validate() throws`, `line` é um getter que lança o mesmo erro recuperável, `init?(line:)` revalida centralmente e devolve `nil`, e o `Decodable` rejeita valores fora do domínio com `DecodingError.dataCorrupted` (inclusive `{"wait":{"milliseconds":-5}}`, `click` com `count == 0`, URL relativa e chave desconhecida). A validação de coordenadas finitas cobre também um alvo `.point` de `typeText`. A representação JSON continua no formato do enum sintetizado por meio de um tipo de transporte privado. `canonicalValidationIssue`/`isCanonicallySerializable` permanecem como introspecção pública. Não há `precondition`, `preconditionFailure` ou `fatalError` nos alvos portáteis; os testes provam que linhas inválidas viram `nil`, JSON inválido falha na decodificação e o getter lança sem derrubar o runner.
2. **N2 — redação residual: corrigido.** A redação de atribuições agora ocorre antes da redação de esquemas, e o padrão de `Bearer|Basic|Token` não aceita uma atribuição (`nome = valor`) como credencial. Os campos sensíveis incluem também `bearer`, `basic`, `passwd`, `pwd` e `auth` (inclusive nomes compostos terminados em `auth`, como `x-auth`); `authorization`/`auth` seguem com tratamento que preserva `Authorization: Bearer <redacted>` quando o esquema já foi redigido. A suíte cobre `token` e `Bearer` sem espaço, com espaço, com aspas e com `:`, além dos formatos anteriores.
3. **N3 — comentários no guardrail: corrigido.** `scripts/check-portable.sh` agora procura imports proibidos no texto bruto e em uma cópia normalizada sem comentários de linha/bloco (inclusive blocos multilinha e aninhados), mantendo a preferência por falso positivo a bypass. O teste sintético cobre `import /*c*/ AppKit`, além dos bypasses por `;` e quebra de linha.
4. **Guardrail de traps: incluído.** O mesmo script falha ao encontrar `precondition(`, `preconditionFailure(` ou `fatalError(` nos alvos portáteis, inclusive quando um comentário de bloco inline é usado como espaço antes do parêntese. Uma exceção só é aceita com `// portable-allow-trap: <motivo>` não vazio na mesma linha ou imediatamente acima; os testes cobrem as três formas, o bypass por comentário, a exceção documentada e a exceção sem motivo.
5. **`VersaillesRuntime`: incluído.** O pacote agora tem o alvo portátil `VersaillesRuntime`, dependente de `VersaillesCore`, `VersaillesPlatform` e `VersaillesProviders`, exportado como library, mais `VersaillesRuntimeTests` dependente de `VersaillesRuntime` e `VersaillesTestSupport`. O placeholder inicial foi criado apenas para compilar; o alvo é a casa da composição de alto nível (o `ActionExecutor` do Bontemps agora e o ciclo da Fase 2). O alvo entrou no `check-portable.sh`, nos alvos portáteis de `contratos.md` e na proposta de CI Linux acima, agora com um `swift build --target` por alvo porque o SwiftPM usa apenas o último `--target` repetido. A alteração do `Package.swift` foi feita por exigência expressa do adendo do orquestrador; `.github/` continua intocado e a aplicação do workflow permanece com o Mansart.

## Decisões aditivas dos pedidos da Fase 1b

1. **Tool calling no `GeneratorProvider` — permanece fora da v1.** O protocolo da v1 continua expondo somente geração textual para linhas canônicas do planejador. O `generateRich(_:)` do Racine, com ferramentas e eventos ricos, fica como API local dos geradores e não vira parte do contrato portátil. A decisão sobre tool calling nativo volta no desenho do planejador da Fase 2.
2. **Deployment target — permanece macOS 14.** O pacote continua com `macOS 14` como alvo mínimo. O STT da Apple fica atrás de `@available(macOS 26, *)`; em sistemas anteriores ao macOS 26, o registro omite esse provedor e usa as alternativas configuradas.

## Atualização da rodada R4 de contratos

1. **`HTTPRequest: Codable` com redação — implementado.** O `Encodable` manual usa o mesmo `redactedHeaders` já aplicado a `description`, `debugDescription` e `dump`: `Authorization`, `x-api-key`, `x-goog-api-key`, `Cookie`, `Proxy-Authorization` e nomes com os fragmentos de credencial existentes viram `<redacted>`; valores de cabeçalhos não sensíveis ainda passam pelo `Redactor`. O objeto em memória e o transporte real continuam com os valores crus. A decodificação é intencionalmente com perda: uma requisição decodificada pode conter `<redacted>` e não deve ser reenviada. Cabeçalhos não sensíveis preservam a ida e volta quando não parecem credencial. O corpo continua serializado para viabilizar fixtures; logo o JSON codificado não é automaticamente um formato seguro de log quando o corpo carrega dados da pessoa.
2. **`PermissionStatus.unknown` — implementado.** Ele representa “não concedido, mas impossível distinguir recusa de ausência de decisão” em APIs booleanas, além de estados futuros não mapeados. `MacPermissionsProvider` retorna apenas `granted`/`unknown` para acessibilidade, gravação de tela e monitoramento de entrada; microfone e fala continuam mapeando os quatro estados dos frameworks e usam `unknown` em `@unknown default`. O resultado continua fail-closed porque os chamadores exigem `granted` explícito. `FakePermissionsProvider` sem roteiro usa `unknown` nas permissões booleanas e `notDetermined` em microfone/fala. Nenhuma alteração estrutural foi necessária no onboarding: `hasMinimumPermissions()` já compara com `.granted`.
3. **`VersaillesError.system(operation:code:)` — implementado.** O caso carrega um rótulo de operação estável e um código inteiro de sistema. `KeychainSecretStore` agora usa `keychain.read`, `keychain.write` e `keychain.delete` com o `OSStatus`; nem a operação nem o código contêm segredo, nome de item ou conteúdo do keychain. Os consumidores com switches exaustivos (`GeneratorSupport`, `ActionExecutor` e `ConfigurationStore`) foram ajustados apenas para preservar/normalizar o novo caso.
4. **Corpus de segurança em `Tests/Fixtures` — nenhuma alteração de `Package.swift` necessária.** Todos os test targets declaram `path` explícito (`Tests/Versailles*Tests`); portanto `Tests/Fixtures/safety-vectors.json` fica fora de qualquer target e não precisa de `resources` nem `exclude`. O diretório já continha arquivos visíveis (`ax-mail.json` e `silence-16k-pcm16.wav`) aceitos pelo SwiftPM na mesma posição.
5. **Arquivos fora da base própria tocados por necessidade de contrato:** `MacPermissionsProvider`, `KeychainSecretStore`, `MacSystemTests`, `GeneratorSupport`, `ActionExecutor` e `ConfigurationStore`. Eles estão listados aqui para o acompanhamento de Vauban/Racine/Bontemps; as mudanças foram o mínimo exigido pela compilação exaustiva e pela aplicação pedida dos novos casos.
6. **Dependências da composição do app — implementadas por acréscimo do orquestrador.** `VersaillesMac` passa a depender de `VersaillesRuntime`; `VersaillesApp` passa a depender de `VersaillesRuntime` e `VersaillesPlatform`; `VersaillesMacTests` passa a depender de `VersaillesRuntime`. `VersaillesRuntime` não depende de `VersaillesMac`, portanto o grafo continua acíclico. A edição única do `Package.swift` foi feita nesta entrega para evitar dois editores simultâneos.

