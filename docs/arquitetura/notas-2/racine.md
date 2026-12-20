# Racine · Provedores v2 (configuração e Runtime)

Dono: `Sources/VersaillesRuntime/Configuration/` e `Sources/VersaillesRuntime/Onboarding/`.
Esta nota é o contrato de trabalho com o Le Brun (tela) e o orquestrador. A seção
"Provedores v2: interface para a UI" foi publicada antes da implementação terminar,
para a tela nova poder andar em paralelo; nomes e semântica abaixo são os que o
código entrega (qualquer ajuste fino fica registrado aqui).

## Provedores v2: interface para a UI

### Grupos por função (`ProviderGroups.swift`)

A tela não mostra mais "prioridade" como número. Os provedores aparecem em três
grupos, nesta ordem:

| Grupo (`ProviderFunctionGroup`) | Título (pt-BR) | Obrigatório? | Para que serve (texto para a pessoa) |
|---|---|---|---|
| `.decision` | "Decisão" | sim | "É o que torna o app funcional: entende o pedido, olha a tela e decide o próximo passo." |
| `.text` | "Texto" | não | "Gera texto em pedidos de vários passos, como escrever e responder." |
| `.voice` | "Voz" | não | "Transforma fala em texto e texto em fala." |

Tipos expostos:

```swift
public enum ProviderFunctionGroup: String, Hashable, Codable, Sendable {
    case decision   // Jev e Gemini Decision 2
    case text       // geradores (OpenAI-compatíveis, Anthropic, Gemini)
    case voice      // fala (STT) e voz falada (TTS)

    public var titlePtBR: String { get }
    public var explanationPtBR: String { get }
    public var isRequired: Bool { get }       // só .decision é true
}

public extension ConfiguredProvider {
    /// Grupo funcional derivado de `effectiveKind` (decisão → .decision;
    /// gerador → .text; speechToText/textToSpeech → .voice).
    var functionGroup: ProviderFunctionGroup { get }
}

/// Um provedor dentro do grupo, já na ordem "principal + reservas".
public struct ProviderOrderEntry: Hashable, Sendable {
    public var provider: ConfiguredProvider
    public var indexInGroup: Int              // 0 = principal
    public var role: ProviderOrderRole        // .primary | .reserve
    public var isPrimary: Bool { get }
}

public enum ProviderOrderRole: String, Hashable, Codable, Sendable {
    case primary   // o primeiro da lista: é usado primeiro
    case reserve   // usado se o principal falhar
}

/// Seção pronta para uma tela: grupo + textos + provedores ordenados.
public struct ProviderGroupSection: Hashable, Sendable {
    public var group: ProviderFunctionGroup
    public var title: String                  // pt-BR
    public var explanation: String            // pt-BR, linguagem simples
    public var isRequired: Bool
    public var entries: [ProviderOrderEntry]  // principal primeiro, reservas depois
}

public extension ProvidersConfiguration {
    /// As três seções, sempre nesta ordem: decisão, texto, voz.
    /// Dentro de cada grupo, maior `priority` interna vem primeiro;
    /// em empate, vale a ordem atual no arquivo.
    func groupedForUI() -> [ProviderGroupSection]
}
```

Ajustes sugeridos na tela (para o Le Brun): uma seção por grupo; no cabeçalho,
título + explicação + selo "obrigatório"/"opcional"; em cada linha, nome do
provedor, modelo editável, chave (campo seguro), interruptor de ativo e botões
subir/descer (ou arrastar) que chamam `move(providerID:toIndex:)`. O primeiro
da lista ganha o selo "principal"; os demais, "reserva".

### Ordem dentro do grupo ("principal + reservas")

```swift
public extension ProvidersConfiguration {
    /// Move um provedor para a posição `toIndex` dentro do próprio grupo
    /// (0 = principal). Reescreve os números internos de prioridade do grupo
    /// para refletir a nova ordem, sem tocar nos outros grupos.
    /// Índices fora do intervalo são presos ao limite válido.
    /// Provedor inexistente: não faz nada.
    mutating func move(providerID: ProviderID, toIndex: Int)

    /// Remove um provedor da configuração (a chave no Keychain/SecretStore
    /// não é apagada; quem chama decide se limpa o segredo à parte).
    @discardableResult
    mutating func remove(providerID: ProviderID) -> Bool
}
```

O campo `priority` continua existindo no `providers.json` e no roteador
interno (maior vence) — só não aparece mais como número na tela. Arquivos
do formato atual (versão 1) continuam válidos sem migração: o esquema não
mudou, e a ordem "principal/reservas" é derivada dos números já gravados.
Ou seja: a "migração" dos arquivos existentes é a leitura direta — nada é
reescrito, perdido ou renumerado só por abrir a tela nova.

### Adicionar provedor compatível

```swift
public extension ProvidersConfiguration {
    /// Adiciona um gerador "Compatível com OpenAI" (nome, endereço base,
    /// modelo e referência de chave). Pode haver vários; cada um ganha
    /// `id` único derivado do nome e entra como última reserva do grupo Texto.
    /// A chave em si nunca entra aqui: só a referência `provider.<id>.apiKey`.
    @discardableResult
    mutating func addOpenAICompatible(
        displayName: String,
        baseURL: URL,
        model: String,
        secretRef: SecretRef? = nil   // padrão: provider.<id>.apiKey
    ) throws -> ConfiguredProvider

    /// Idem para "Compatível com Anthropic" (reaproveita `AnthropicGenerator`).
    @discardableResult
    mutating func addAnthropicCompatible(
        displayName: String,
        baseURL: URL,
        model: String,
        secretRef: SecretRef? = nil
    ) throws -> ConfiguredProvider

    /// Opção pronta "QuebraGalho" (grupo Texto): endereço
    /// `https://api.quebragalho.dev/v1` já preenchido, chave `qg-sk-…`
    /// só no Keychain. Sem `model:`, usa `muse-ember-1.1` (id do catálogo
    /// público), sempre editável e substituível pela lista de `/models`.
    @discardableResult
    mutating func addQuebraGalho(model: String = "muse-ember-1.1") throws -> ConfiguredProvider

    /// Opção pronta "QuebraGalho (formato Anthropic)": mesmo serviço no
    /// endereço `https://api.quebragalho.dev` (rota `/v1/messages`).
    @discardableResult
    mutating func addQuebraGalhoAnthropic(model: String = "muse-ember-1.1") throws -> ConfiguredProvider

    /// Insere um provedor já montado (valida antes; id repetido no mesmo
    /// grupo é recusado).
    @discardableResult
    mutating func add(_ provider: ConfiguredProvider) throws -> ConfiguredProvider
}

/// Presets unitários equivalentes (para montar sem inserir):
public extension ConfiguredProvider {
    static func quebraGalho(model: String = "muse-ember-1.1", priority: Int = …, enabled: Bool = true) -> ConfiguredProvider
    static func quebraGalhoAnthropic(model: String = "muse-ember-1.1", priority: Int = …, enabled: Bool = true) -> ConfiguredProvider
    static func openAICompatible(id: ProviderID, displayName: String, baseURL: URL, model: String,
                                 secretRef: SecretRef?, priority: Int, enabled: Bool) -> ConfiguredProvider
    static func anthropicCompatible(id: ProviderID, displayName: String, baseURL: URL, model: String,
                                    secretRef: SecretRef?, priority: Int, enabled: Bool) -> ConfiguredProvider
    /// Cópia com outro modelo (o modelo é editável na tela e validado ao salvar).
    func withModel(_ model: String) -> ConfiguredProvider
}
```

Regras que a tela pode confiar: o `add*` valida com o mesmo `ConfigurationValidator`
de sempre e lança `VersaillesError.invalidInput` sem ecoar valores; nenhum
`add*` aceita a chave em texto — a tela salva a chave com
`OnboardingFlow.saveAPIKey(_:for:)` (ou direto no `SecretStore`) usando o
`secretRef` devolvido. Vários compatíveis coexistem: o `id` é desambiguado
sozinho (`quebragalho`, `quebragalho-b`, `quebragalho-c`… — sufixos em letras, ver nota de entrega).

### Modelo editável e lista de modelos da API

```swift
/// Um modelo da lista da API, com a ficha que o endpoint devolver.
public struct ProviderModelInfo: Hashable, Codable, Sendable {
    public var id: String               // ex.: "gpt-6-luna" (sem prefixo "models/")
    public var displayName: String?
    public var supportsImageInput: Bool
    public var supportsTools: Bool
    public var contextWindowTokens: Int?
    public var kind: String?            // campo `type` da ficha, quando houver
    public var capabilityHints: [String] // fragmentos crus normalizados da ficha
}

public enum ModelListResult: Hashable, Sendable {
    case loaded([ProviderModelInfo])
    /// Endpoint no ar, mas sem lista utilizável (ex.: 404 em /models) ou
    /// provedor sem lista gratuita: a tela deve oferecer o campo livre de modelo.
    case unavailable(ProviderConnectionReport)
}
```

Todo provedor que tinha modelo fixo continua editável: os presets já aceitam
`model:` (Jev, Gemini Decision, Anthropic, OpenAI, Gemini, OpenRouter, Ollama,
LM Studio, fala OpenAI) e `appleSpeech(model:)` aceita também. A tela mostra a
lista quando `listModels` carregar e mantém o campo livre como reserva quando
ele devolver `.unavailable`. A ficha do QuebraGalho (confirmada nos docs em
19/12/2026) traz preço, contexto, saída máxima, ferramentas, visão e
raciocínio; o parser lê os aliases em inglês e português desses campos
(`tools`/`ferramentas`, `vision`/`visão`, `context_window`/`context`, `type`,
`supported_endpoints`…) e nunca exige a ficha completa: id é o único campo
obrigatório, o resto vira `nil`/`false`/hint.

### Testar conexão de verdade (`ProviderConnectionTester`)

Chamada leve, com prazo curto (padrão 10 s), sem nunca registrar a chave:

| Tipo | Consulta |
|---|---|
| Compatível com OpenAI / QuebraGalho / OpenAI / OpenRouter / Ollama / LM Studio | `GET {base}/models` com `Authorization: Bearer` |
| Compatível com Anthropic / Anthropic / QuebraGalho-Anthropic | `GET {base}/v1/models` com `x-api-key` + `anthropic-version` |
| Gemini (gerador) | `GET {base}/v1beta/models` com `x-goog-api-key` (a chave nunca vai na URL) |
| Fala OpenAI (STT/TTS) | `GET {base}/v1/models` com `Authorization: Bearer` |
| Gemini Decision | `GET {base}/v1beta/models` com `x-goog-api-key` (valida a mesma chave do Google; não é chamada de decisão) |
| Jev (padrão) | **não chama nada** — ver abaixo |
| Jev (ação real, opcional) | uma única `POST /v1/systemone` mínima, só sob clique explícito |
| Apple Speech | nada de rede: é local |

```swift
public enum ProviderConnectionFailure: String, Hashable, Codable, Sendable {
    case invalidConfiguration   // endereço inválido (nem chega à rede)
    case missingSecret          // falta adicionar a chave
    case secretStoreError
    case rejectedKey            // 401/403
    case insufficientBalance    // 402 (ex.: insufficient_balance do QuebraGalho)
    case endpointNotFound       // 404/405: endereço errado ou rota inexistente
    case serverError            // demais 4xx/5xx (status vai no relatório)
    case unreachable            // endereço errado/fora do ar/DNS
    case timeout                // prazo esgotado
    case noFreeEndpoint         // só existe chamada paga (Jev): nada foi chamado
    case decoding               // resposta inesperada
    case cancelled
}

public struct ProviderConnectionReport: Hashable, Codable, Sendable {
    public var providerID: ProviderID
    public var isSuccess: Bool
    public var failure: ProviderConnectionFailure?
    public var httpStatus: Int?
    /// Mensagem pronta para mostrar à pessoa, em pt-BR, sem segredos.
    public var messagePtBR: String
    /// Caminho consultado (sem chave), para diagnóstico na tela se a UI quiser.
    public var checkedEndpoint: String?
    /// true quando testar custa dinheiro (Jev): no teste padrão nada foi
    /// chamado; na ação real, uma chamada mínima foi feita.
    public var mayCostMoney: Bool
    /// true apenas quando a ação real do Jev foi executada de fato.
    public var performedPaidCall: Bool
}

public struct ProviderConnectionTester: Sendable {
    public init(secretStore: any SecretStore, transport: any HTTPTransport,
                timeout: Duration = .seconds(10))

    /// Teste padrão, barato e sem custo. Nunca lança e nunca inclui a
    /// chave no relatório nem em log. Para o Jev, não chama a rede.
    public func test(_ entry: ConfiguredProvider) async -> ProviderConnectionReport

    /// Ação separada e opcional: "Testar com chamada real (pode custar
    /// centavos)". Só para o Jev; faz UMA chamada mínima a
    /// `POST /v1/systemone` (uma pergunta `noul` sobre um "ping"), com o
    /// mesmo prazo curto, tratando 401/402/prazo. Nunca é chamada
    /// automaticamente — quem decide é o clique explícito da pessoa.
    /// Para qualquer outro tipo, devolve `.invalidConfiguration` sem rede.
    public func testJevWithRealCall(_ entry: ConfiguredProvider) async -> ProviderConnectionReport

    /// Rótulo da ação real, para a tela usar no botão (pt-BR).
    public static func realCallActionTitlePtBR() -> String
    // → "Testar com chamada real (pode custar centavos)"

    /// Lista de modelos do provedor (ver `ModelListResult`).
    public func listModels(for entry: ConfiguredProvider) async -> ModelListResult
}
```

Mensagens (pt-BR) por falha: chave recusada → "A chave foi recusada (401).
Confira se ela está certa e ativa."; sem saldo → "Sem saldo para esta chave
(402). Adicione crédito no provedor e tente de novo."; endereço → "Não
conseguiu falar com o servidor. Confira o endereço do provedor."; prazo →
"O servidor demorou demais para responder. Tente de novo em instantes.";
Jev padrão → "Este provedor não tem teste gratuito: testar a chave exige uma
chamada de decisão (paga). Nada foi enviado. Se quiser, use 'Testar com
chamada real (pode custar centavos)'."; Jev real OK → "Conexão funcionando
(foi feita uma chamada real mínima ao Jev)."

No `OnboardingFlow`, os atalhos para a tela:

```swift
public func testProviderConnection(providerID: ProviderID,
                                   in configuration: ProvidersConfiguration? = nil) async -> ProviderConnectionReport?
/// Ação paga do Jev: só roda quando a tela chama (clique explícito).
public func testProviderWithRealCall(providerID: ProviderID,
                                     in configuration: ProvidersConfiguration? = nil) async -> ProviderConnectionReport?
public func listProviderModels(providerID: ProviderID,
                               in configuration: ProvidersConfiguration? = nil) async -> ModelListResult?
```

`testConnection(configuration:)` antigo **não muda** (quem chama com a
configuração inteira continua com a verificação local do registro). O botão
"Testar conexão" por provedor da tela nova deve chamar
`testProviderConnection` (ou o `ProviderConnectionTester` direto); o botão
"Testar com chamada real (pode custar centavos)" — que só aparece para o Jev,
com aviso claro de custo — chama `testProviderWithRealCall`. Persistência: o
resultado real grava em `lastConnectionTest` apenas códigos fechados
(`connection_ok`, `rejected_key`, `insufficient_balance`, `unreachable`,
`timeout`, `endpoint_not_found`, `server_error`, `no_free_endpoint`,
`local_only`, `paid_call_ok`; `missing_secret` já existia), nunca texto
livre — o texto pt-BR aparece só no retorno imediato para a tela.

#### Jev: decisão do orquestrador (19/12/2026)

Não há endpoint gratuito do Jev para testar a chave: o conector só tem
`POST /v1/systemone` (decisão, paga por uso). Decisão: o teste padrão continua
**sem rede** (`noFreeEndpoint`, `mayCostMoney = true`, `performedPaidCall =
false`), e a chamada real vira ação separada e opcional, disparada só pelo
clique explícito em "Testar com chamada real (pode custar centavos)" — uma
única chamada mínima, prazo curto (o mesmo do tester), 401/402/prazo tratados
com as mensagens acima. Nenhum caminho automático (abertura da tela, salvar
chave, montar o registro) chama essa ação. Os dois únicos pontos de entrada
são `ProviderConnectionTester.testJevWithRealCall` e
`OnboardingFlow.testProviderWithRealCall`.

### Adaptador necessário no ShellModel (não toquei em `AppShell/`)

- `ShellModel.test(_:)` hoje chama `flow.testConnection(configuration:)` (local)
  e mostra "A API não foi consultada". Para o botão novo: chamar
  `flow.testProviderConnection(providerID: entry.id, in: currentConfiguration)`
  e mostrar `report.messagePtBR`. Para o Jev, mostrar ainda o botão separado
  "Testar com chamada real (pode custar centavos)" (com confirmação clara de
  custo) ligado a `flow.testProviderWithRealCall(providerID:in:)`.
- `ProviderList.swift` (stepper "Prioridade N"): trocar por seções de
  `groupedForUI()` com subir/descer chamando `move(providerID:toIndex:)` e
  salvando via `ConfigurationStore.save`. "Adicionar provedor" passa a somar
  as opções prontas (incl. QuebraGalho nos dois formatos) e os dois
  compatíveis; a lista de modelos vem de `listProviderModels`, com campo
  livre quando `.unavailable`.
- A chave do compatível novo segue o fluxo atual: campo seguro → `saveAPIKey`
  com o `secretRef` devolvido pelo `add*` → `ConfigurationStore.save`.

### Erros

Todas as operações de escrita lançam `VersaillesError` (`invalidInput` para
nome/endereço/modelo inválidos, `unsupported` para versão de esquema
desconhecida), sempre sem ecoar o valor recebido. `test`/`testJevWithRealCall`/
`listModels` do tester não lançam: devolvem relatório resultado com `.failure`
e mensagem pt-BR. Cancelamento do consumidor vira `.failure(.cancelled)`.

## Notas de entrega

Entrega de 19/12/2026, na cópia `~/work/versailles-racine`, copiada de volta
arquivo por arquivo (sem `--delete`). Nada fora de `Configuration/`,
`Onboarding/`, dos testes dessas áreas e desta nota.

### Arquivos

Novos:

- `Sources/VersaillesRuntime/Configuration/ProviderGroups.swift` — grupos
  (Decisão/Texto/Voz com título, explicação pt-BR e `isRequired`),
  `groupedForUI()`, `move(providerID:toIndex:)`, `remove(providerID:)`,
  `add(_:)`, `addOpenAICompatible`, `addAnthropicCompatible`,
  `addQuebraGalho`, `addQuebraGalhoAnthropic`, `withModel(_:)`.
- `Sources/VersaillesRuntime/Configuration/ProviderConnectionTester.swift` —
  `ProviderConnectionTester` (teste real barato, ação paga do Jev separada,
  `listModels` com parser de ficha), `ProviderConnectionReport`,
  `ProviderConnectionFailure`, `ProviderModelInfo`, `ModelListResult`.
- `Sources/VersaillesRuntime/Onboarding/ParakeetModelPort.swift` — porta do
  estado do modelo Parakeet (abaixo).
- `Tests/VersaillesRuntimeTests/Configuration/ProviderGroupsTests.swift`,
  `ProviderConnectionTesterTests.swift`,
  `Tests/VersaillesRuntimeTests/Configuration/LocalHTTPServer.swift`
  (servidor loopback com `status/body/delay` roteáveis por caminho),
  `Tests/VersaillesRuntimeTests/Onboarding/ParakeetOnboardingTests.swift`.

Alterados:

- `ProvidersConfiguration.swift` — presets `quebraGalho()` /
  `quebraGalhoAnthropic()`, construtores
  `openAICompatible(...)`/`anthropicCompatible(...)` e `appleSpeech(model:)`.
- `ConfigurationStore.swift` — só `isValidSecretRef`: refs geradas
  `provider.<id>.apiKey` de provedores novos passaram a valer (o segmento do
  id segue o formato fechado minúsculo; a varredura anti-segredo roda antes).
- `OnboardingFlow.swift` — `testProviderConnection`,
  `testProviderWithRealCall`, `listProviderModels`; códigos fechados novos em
  `lastConnectionTest`; porta do Parakeet no `init`, em `selectSpeechEngine`
  e na revalidação do `restoreIfPresent`. O `testConnection(configuration:)`
  antigo não mudou.
- `OnboardingStrings.swift` — texto da etapa de provedores (grupos +
  compatíveis/QuebraGalho), rótulo "Testar com chamada real (pode custar
  centavos)", resumo do Parakeet sem "Ainda não disponível".
- `SpeechRecommendation.swift` — Parakeet disponível em Apple Silicon com
  Neural Engine (Parakeet, abaixo).
- `Tests/VersaillesRuntimeTests/Onboarding/OnboardingTests.swift` — só as
  quatro expectativas do Parakeet que a nova disponibilidade inverteu.

### Decisões e armadilhas encontradas

- **Sem bump de versão do `providers.json`.** O esquema v1 não mudou (o
  `priority` continua interno), então arquivo antigo carrega direto; a
  "migração" é a leitura, testada com JSON literal no formato antigo.
- **`secretRef` de provedor novo precisou de duas correções.** (1) O regex de
  refs só aceitava minúsculas ou refs do contrato congeladas — `provider.
  <id>.apiKey` de provedor novo era recusado; alarguei só para esse formato
  gerado. (2) Sufixo numérico (`quebragalho-2`) fazia a heurística de alta
  entropia existente reprovar a ref inteira no `save`. Por isso ids gerados
  não têm dígitos (o slug remove dígitos do nome) e duplicatas ganham sufixo
  em letras (`-b`, `-c`…): o token `provider.<id>.apiKey` nunca dispara as
  regras (sem dígito, sem símbolo base64, duas classes de caracteres e pontos
  que excluem a regra solta). A heurística em si **não** foi enfraquecida.
- **QuebraGalho**: ficha pública conferida em
  `https://www.quebragalho.dev/docs/api/modelos.md` — ids reais de catálogo
  (`muse-ember-1.1` é o padrão editável do preset), ficha com preço/contexto/
  ferramentas/visão/raciocínio. O parser aceita aliases EN/PT
  (`tools`/`ferramentas`, `vision`/`visão`, `context_length`/`contexto`,
  `type`, `capabilities`, `supported_endpoints`…), id é o único campo
  obrigatório. Os presets de compatível declaram só
  `[textInput, textGeneration, streamingOutput]` — imagem/ferramentas variam
  por modelo, então a tela não deve prometer o que a ficha do modelo não disser.
- **Jev**: segui a decisão do orquestrador registrada acima (padrão sem rede +
  ação real explícita, uma chamada, `POST /v1/systemone` com `state:"ping"` e
  uma pergunta `noul`). Nenhum caminho automático chama `testJevWithRealCall`.
- **`OpenAICompatibleGenerator` com endereço/chave novos**: nada a mudar no
  conector — ele já monta `{base}/chat/completions` com `Bearer` a partir da
  configuração; o tester usa o mesmo `baseURL` normalizado pelo validator e a
  chave resolvida do `SecretStore`. O formato Anthropic idem
  (`AnthropicGenerator` deduplica o `/v1` final do base).

### Parakeet local (item extra do orquestrador, mesma entrega)

API do Lully conferida em `docs/arquitetura/notas-2/lully-parakeet.md`
(`ParakeetModelManager.state` = `.notDownloaded | .downloading(progress:) |
.ready | .error(_)`; Ultra, pt-BR, CC-BY-4.0, sem download automático).

- `SpeechRecommendation.recommend`: `.parakeetLocal` com `isAvailableNow=true`
  somente em Apple Silicon + Neural Engine (`arm64` + `hasNeuralEngine`),
  badge "em breve" só quando não disponível; nota de hardware intacta
  (16 GB ótimo, 8 GB compacto, <8 GB exige). `recommended` continua
  Apple Speech (macOS 26+) — nenhum número de pt-BR do Parakeet foi inventado.
- Porta injetável mínima no Runtime (`ParakeetModelPort.swift`):
  `ParakeetModelAvailabilityProvider.parakeetModelState()` com estados
  `notDownloaded/downloading/ready/error` casados 1:1 com os do manager
  (o adaptador no app descarta `progress`; o Runtime não importa CoreML).
  `StaticParakeetModelAvailabilityProvider` para testes e montagem inicial.
- `OnboardingFlow` aceita o parâmetro opcional `parakeetModelProvider`
  (nil = nunca pronto). `selectSpeechEngine(.parakeetLocal)` sem modelo
  `.ready` lança `providerUnavailable` com "modelo não baixado" no texto;
  o `restoreIfPresent` descarta seleção persistida sem modelo pronto.
- Para o Le Brun: na tela de voz, quando a opção Parakeet estiver ativa,
  mostrar a atribuição pública do Lully —
  `ParakeetModelAttribution.displayText` ("Parakeet Ultra · FluidInference /
  Moondream / NVIDIA · CC BY 4.0") — e o download explícito via
  `manager.download()` (tamanho em `manager.expectedDownloadSize`), nunca
  automático. O adaptador manager→porta é de uma linha no app:
  `ParakeetModelState(manager.state)` por switch.

### Testes e mutações cobertas

Suítes novas (`ProviderGroupsTests`, `ProviderConnectionTesterTests`
(incl. `LocalHTTPServer` real por socket e `URLSessionTransport`),
`ParakeetOnboardingTests`) mais as existentes de Configuration/Onboarding.
Cada regra importante tem um teste que falha se a regra for removida/mutada:

- ordem principal/reserva derivada de `priority`; `move` reescreve o grupo e
  não toca nos outros; clamp de índice; id desconhecido é no-op;
- JSON v1 antigo carrega sem perda/renumeração; round-trip idêntico;
- adicionar dois compatíveis de mesmo nome coexiste com ids/refs distintos;
  HTTP fora de loopback e modelo vazio recusados sem ecoar valores;
- preset QuebraGalho (base, grupo Texto, ref) nos dois formatos;
- tester: 200 (Bearer só no header, URL limpa), 401/403→`rejectedKey`,
  402→`insufficientBalance`, 404→`endpointNotFound`, 500→`serverError`,
  prazo (stub que dorme e servidor loopback lento)→`timeout`, porta fechada
  →`unreachable`, base inválida/sem chave → zero rede;
- Jev padrão faz **zero** requisições; ação real faz exatamente uma
  `POST /v1/systemone`, mapeia 401/402 e recusa não-Jev sem rede;
- parse de `/models` OpenAI (com ficha), Gemini (`models/` sem prefixo,
  chave só no header) e Anthropic; 404→`.unavailable` para campo livre;
- segredo fora de tudo: JSON gravado, JSON codificado, `String(describing:)`
  do relatório, JSON do relatório, `debugDescription` do request e erro de
  transporte com a chave no preview — nenhum contém a chave falsa `qg-sk-…`;
- Parakeet: disponível só com AS+ANE, nunca recomendado por padrão, seleção
  só com `.ready` (recusa `notDownloaded`/`downloading`/`error`/porta nil),
  Apple Speech intacto sem porta, restore descarta/mantém conforme o estado.

### Validação no macmini (cópia de trabalho)

```sh
cd ~/work/versailles-racine
swift build --scratch-path ~/.versailles-build/racine --jobs 2 \
  --build-tests -Xswiftc -warnings-as-errors        # Build complete!
swift test --scratch-path ~/.versailles-build/racine --jobs 2 \
  --test-product VersaillesRuntimeTests ...          # 408 testes, 24 suítes, OK
swift test ... --test-product VersaillesCoreTests    # 106 OK
swift test ... --test-product VersaillesProvidersTests # 118 OK
swift test ... --test-product VersaillesPlatformTests  # 22 OK
swift build ... --target VersaillesMac --target VersaillesApp  # OK (API aditiva)
sh scripts/check-portable.sh                         # OK
```

Nenhuma chamada real paga ao Jev foi feita nesta entrega (só fakes e servidor
loopback). Nenhum arquivo fora da minha área foi tocado; `AppShell/` e
`Overlay/` intactos — o adaptador do `ShellModel` está descrito na seção de
interface acima.

## Correções dos provedores v2 (revisão da La Bruyère) — 19/12/2026

Correções A1, A3 e M2 da revisão `revisao-racine-provedores-v2.md`, mais os
dois baixos do Racine. A2 e M1 ficaram com o Le Vau:
`Sources/VersaillesProviders/Contracts/HTTP.swift` **não foi tocado** (a cópia
sincronizada já tinha a versão nova dele durante esta sessão; entreguei só os
arquivos abaixo, arquivo por arquivo, sem `--delete`).

### A1 (alta) — tester valida o endereço antes de enviar a chave

`ProviderConnectionTester` agora reaproveita o **mesmo validador da
persistência** (`ConfigurationValidator.validate(entry)` +
`validateBaseURL`) na entrada dos três pontos públicos: `test(_:)`,
`listModels(for:)` e `testJevWithRealCall(_:)`. Endereço inválido devolve
`invalidConfiguration` com a mensagem fixa em pt-BR "Endereço do provedor
inválido. Confira o endereço digitado. Nenhuma chamada foi enviada." — sem
ecoar o endereço, sem resolver o segredo e **sem nenhuma requisição**.
Como o `OnboardingFlow` delega ao tester (`testProviderConnection`,
`testProviderWithRealCall`, `listProviderModels`), os caminhos do fluxo
ficam cobertos sem mudar `OnboardingFlow.swift`.

De quebra, o `ConfigurationValidator.validateBaseURL` passou a recusar porta
fora de 1–65535 (achado "Info" da revisão) — vale para persistência e tester,
porque é o mesmo validador.

Teste: matriz com `StubTransport` contando requisições — userinfo com e sem
senha em `evil.example`, `http://192.168…:9999`, `http://` fora de loopback,
`file:///…`, `ftp://…`, porta 99999, porta 0, query com `api_key` e fragmento —
rodada contra `test`, `listModels` e `testJevWithRealCall`, sempre com **zero**
requisições, além de um teste pelo `OnboardingFlow` com configuração do
chamador.

### A3 (média) — endpoint do OpenAI Speech com `/v1`

`modelsEndpoint`: `.openAISpeech` agora usa `["v1", "models"]` com dedup do
prefixo (como Anthropic), então o preset com base `https://api.openai.com`
sai como `https://api.openai.com/v1/models` em vez de `/models` (404 eterno).
Base já terminada em `/v1` não duplica o segmento. Teste: URL final de
**cada** preset (Jev, Gemini Decision, Gemini, Anthropic, OpenAI, OpenRouter,
Ollama, LM Studio, QuebraGalho nos dois formatos, STT e TTS da fala OpenAI e
Apple=`nil`) mais teste de ponta a ponta do preset de fala pelo transporte
falso conferindo a URL gravada.

### M2 — nome longo de provedor não falha mais no `secretRef`

`slug(from:)` trunca em 64, mas o `secretRef` gerado (`provider.<id>.apiKey`)
só aceita id de até 47 caracteres. Agora, slug maior que 47 vira
**prefixo (até 39) + `-` + hash curto de 7 letras** (FNV-1a estável do slug
completo, codificado só com letras: dígitos no ref disparariam a heurística
anti-segredo). Nomes longos com o mesmo prefixo e caudas diferentes geram ids
distintos; o mesmo nome reproduz o mesmo id. O `uniqueID` também passou a
respeitar o teto de 47 ao acrescentar o sufixo de duplicata (`-b`, `-c`…),
porque a unicidade dentro da configuração continua garantida pelo laço dele.
Teste: nomes >47 caracteres adicionam, validam (`ConfigurationValidator`),
têm `secretRef` válido, ids distintos por cauda, id estável e duplicata do
nome longo também cabendo no limite.

### Baixos corrigidos

- Mensagem de 405 em `mapStatus` dizia "(404)" fixo; agora usa o status real
  (`(405)`), com teste.
- Cancelamento durante `resolveSecret` virava `.secretStoreError`; agora
  `CancellationError`/`Task.isCancelled` vira `.cancelled`, com teste usando
  um `SecretStore` que lança cancelamento. (`performedPaidCall=true` quando a
  chamada real falha por prazo/DNS continua: é o registro da tentativa, como
  a própria revisão aceitou.)

### Mutações (feitas na cópia e revertidas; todas mortas)

| Mutação | Ponto | Resultado |
|---|---|---|
| A1: validação do tester desligada (`isInvalid = false`) | 1 | **Morta** — as três matrizes falharam com requisições gravadas |
| Porta: faixa 1–65535 removida do `validateBaseURL` | 1 | **Morta** — casos 99999/0 da matriz fizeram requisição |
| A3: `.openAISpeech` volta a `["models"]` | 1 | **Morta** — URL final dos presets e o e2e de fala falharam |
| M2: truncamento volta a 64 sem hash | 1 | **Morta** — nome longo lançou `invalidInput` no `secretRef` |
| Baixo 405: mensagem volta a "(404)" fixo | 1 | **Morta** — `status405MessageNames405Not404` falhou |
| Baixo cancelamento: guarda de cancelamento removida | 1 | **Morta** — relatório voltou `.secretStoreError` |

### Commit (para o Mansart)

`Sources/VersaillesRuntime/Configuration/ProviderGroups.swift` **está
presente** na pasta sincronizada (`~/Developer/Versailles`, conferido nesta
sessão) — mas estava `??` não rastreado no `git status`; precisa entrar no
commit. **Todos os arquivos novos** desta entrega do Racine (provedores v2 +
esta correção, que não criou arquivo novo):

- `Sources/VersaillesRuntime/Configuration/ProviderGroups.swift`
- `Sources/VersaillesRuntime/Configuration/ProviderConnectionTester.swift`
- `Sources/VersaillesRuntime/Onboarding/ParakeetModelPort.swift`
- `Tests/VersaillesRuntimeTests/Configuration/ProviderGroupsTests.swift`
- `Tests/VersaillesRuntimeTests/Configuration/ProviderConnectionTesterTests.swift`
- `Tests/VersaillesRuntimeTests/Configuration/LocalHTTPServer.swift`
- `Tests/VersaillesRuntimeTests/Onboarding/ParakeetOnboardingTests.swift`
- `docs/arquitetura/notas-2/racine.md` (este arquivo)

Arquivos alterados nesta correção (entregues arquivo por arquivo, sem
`--delete`): `ProviderConnectionTester.swift`, `ConfigurationStore.swift`
(só a faixa de porta), `ProviderGroups.swift`,
`ProviderConnectionTesterTests.swift`, `ProviderGroupsTests.swift` e este
`racine.md`.

### Validação no macmini (cópia de trabalho)

```sh
cd ~/work/versailles-racine
swift build --scratch-path ~/.versailles-build/racine --jobs 2 \
  -Xswiftc -warnings-as-errors --build-tests   # Build complete!
swift test ... --test-product VersaillesRuntimeTests    # 417 testes, 24 suítes, OK
swift test ... --test-product VersaillesProvidersTests  # 118 OK
swift test ... --test-product VersaillesCoreTests       # 106 OK
swift test ... --test-product VersaillesPlatformTests   # 22 OK
sh scripts/check-portable.sh                            # OK
```

417 = 408 anteriores + 9 testes novos (3 matrizes A1 + fluxo, endpoints A3,
e2e de fala, 405, cancelamento e nome longo). Observação fora do escopo: na
rodada completa, `VersaillesMacTests` caiu com crash (`Index out of range` em
`settingsReopenWithoutRetainingDraftsAndRestore`, área do Le Brun) — nenhum
arquivo dessa área foi tocado aqui e todas as suítes portáteis passaram.
Nenhuma chamada real (nem paga ao Jev) foi feita: só fakes e loopback.

## Teste real do Jev devolvia 422 (JEV-422)

### Causa

O teste "Testar com chamada real" mandava, na pergunta `noul`, `"criteria": "<texto>"` (uma string).
O Jev exige que `criteria` de `noul` seja um **objeto**. Resposta real (corpo sem a chave):

```json
{"detail":[{"type":"model_attributes_type","loc":["body","questions","ping","noul","criteria"],
 "msg":"Input should be a valid dictionary or object to extract fields from","input":"…"}]}
```

Não era `state` curto nem o modelo `jev-1.16.0`: o mesmo `state: "ping"` e o mesmo modelo dão 200.

### Corpo mínimo que dá 200 (confirmado ao vivo)

```json
{"model":"jev-1.16.0","state":"ping",
 "questions":{"ping":{"type":"noul","instructions":"Is the state a connection test ping?"}}}
```

Resposta: `{"answers":{"ping":{"type":"noul","noul":0.71}},"usage":{"input_tokens":275,…}}`, ~0,22 s.

### Correção

- `testJevWithRealCall` agora usa o próprio `JevDecisionProvider.decide` (por um transporte que
  grava a resposta). O corpo do teste é o mesmo do uso real e valida também a resposta (`answers`).
  Uma resposta 200 ilegível vira `.decoding`.
- **Achado fora do meu escopo (Providers):** `DecisionSupport.encodeQuestion` manda
  `criteria` de `noul` como string quando a pergunta tem critério. Isso dá o mesmo 422 no uso real.
  Os benchmarks nunca mandaram `criteria` em `noul`. Quem cuida de `Sources/VersaillesProviders` deve
  converter para objeto (ou omitir) antes de alguma pergunta `noul` usar `criteria`.

### Mensagens de erro

| Status | `failure` | Mensagem |
|---|---|---|
| 400, 422 e demais 4xx não transitórios | `.requestRejected` | "O provedor recusou o pedido de teste (422): <motivo>" |
| 429 | `.rateLimited` | "O provedor pediu para esperar (429). Tente de novo em instantes." |
| 408, 5xx | `.serverError` | "O servidor do provedor falhou (503). Tente de novo em instantes." |
| timeout | `.timeout` | "… Tente de novo em instantes." |

O motivo vem do corpo (`detail[].loc` + `msg`, `error.message`, `message`), nunca do `input`;
corta em 140 caracteres, troca a chave e qualquer coisa parecida com chave por `<redacted>`, e some
se o corpo for vazio ou HTML. Códigos persistidos novos: `request_rejected`, `rate_limited`.

### Estado por provedor (substitui o "Configurado" do selo)

O selo de `ProviderList.swift` só indicava que a chave estava salva. Agora há três estados, guardados
por provedor (`OnboardingState.providerConnectionRecords`, só id + código fechado):

```swift
public struct ProviderConnectionStatus: Hashable, Sendable {
    public enum State { case keySaved, verified, failed }
    public var providerID: ProviderID
    public var state: State
    public var code: String?          // código fechado do último teste (nil em .keySaved)
    public var labelPtBR: String      // "Chave salva" | "Testado e funcionando" | "Falhou no último teste"
    public var detailPtBR: String?    // uma linha, para tooltip/subtítulo
}

// OnboardingFlow (actor) — todos síncronos dentro do actor, logo `await` na UI:
func connectionStatus(for: ProviderID) -> ProviderConnectionStatus
func connectionStatuses(in: ProvidersConfiguration? = nil) -> [ProviderID: ProviderConnectionStatus]
func invalidateConnectionStatus(for: ProviderID)   // opcional: chave ou ajuste mudou fora do flow
```

Para o Le Brun, no lugar do `Label("Configurado", …)` de `ProviderList.swift:153` (depois dos
casos "Desativado" e `issues`):

```swift
let status = model.connectionStatuses[entry.id] ?? ProviderConnectionStatus(providerID: entry.id, state: .keySaved)
switch status.state {
case .verified: Label(status.labelPtBR, systemImage: "checkmark.circle.fill")
case .failed:   Label(status.labelPtBR, systemImage: "exclamationmark.triangle.fill")
case .keySaved: Label(status.labelPtBR, systemImage: "key.fill")
}
// .help(status.detailPtBR ?? "")
```

`ShellModel` precisa ter `connectionStatuses` (preencher com `await flow.connectionStatuses(in: configuration)`
ao carregar e depois de `checkProvider` / `checkJevWithRealCall`).

Regras do Runtime:
- Gravado por provedor ao fim de `testProviderConnection` / `testProviderWithRealCall`. Não grava
  quando o teste foi cancelado nem no "Jev não tem teste grátis" (`noFreeEndpoint`), porque isso não
  diz nada sobre o provedor.
- Esquecido ao salvar uma chave nova (`saveAPIKey`) e ao salvar uma configuração que remove o provedor
  ou muda tipo, modelo, endereço ou `secretRef` dele.
- Arquivos antigos sem o campo continuam carregando (vazio = todos em "chave salva"). Valores livres
  e chaves desconhecidas são recusados na leitura.

### Verificação

`swift test --filter VersaillesRuntimeTests -Xswiftc -warnings-as-errors`: 426 testes verdes, incluindo
`JevRealCallTests` (corpo igual ao do provider de produção, 400, 422 com corpo JSON de erro, 429, 503,
timeout, corpo 200 ilegível, motivo cortado e sem chave, estado por provedor e persistência).
`scripts/check-portable.sh` verde. Chamadas reais ao Jev: 3 (422 reproduzido, 200 com o corpo mínimo,
200 pelo tester corrigido).

## Seguimento: `criteria` de `noul` no encoder compartilhado

`DecisionSupport.encodeQuestion` mandava `criteria` de `noul` como string, o que o Jev recusa com 422.
Não era só o teste: a pergunta "addressed" de `DecisionBatchBuilder.swift:95` (a única `noul` real que passa
`criteria`) teria o mesmo erro na rota principal.

- Correção: em `noul` o texto do critério vai para o fim de `instructions` ("<instruções>\n\nCriteria: <critério>")
  e o campo `criteria` não é enviado (o corpo mínimo `{type, instructions}` é o que deu 200). Critério vazio ou só
  espaços equivale a ausente. `score`, `choice` e `box` não mudaram.
- Gemini Decision usa o mesmo encoder e recebe o mesmo formato. Os docs (`provedores.md` §3.1) só dizem que as
  perguntas têm as mesmas chaves; não há fato medido sobre `criteria` de `noul` no Gemini, e o corpo mínimo é o
  único formato aceito sem objeto, então não há regressão para ele.
- Teste: `Tests/VersaillesProvidersTests/Decision/NoulWireTests.swift` (sem critério, com critério, em branco,
  `score`/`choice` intactos, Jev e Gemini enviam a mesma pergunta).
- Confirmação real (1 chamada): a pergunta "addressed" com critério, via `JevDecisionProvider`, deu 200 (`noul` 0,86).

## "Listar modelos" validado em todos os provedores

Pedido do Le Brun depois que o QuebraGalho abriu o popover vazio. A parte de `ProviderConnectionTester.listModels`
foi conferida contra a documentação oficial de cada provedor (Anthropic: `platform.claude.com/docs/en/api/models/list`;
Gemini: `ai.google.dev/api/models`; QuebraGalho: `quebragalho.dev/docs/api/modelos`) e contra chamadas reais.

### O que estava errado e foi corrigido

- **Gemini e Anthropic paginam e o código lia só a primeira página.** Gemini devolvia 50 modelos e um `nextPageToken`.
  Agora: Gemini usa `pageSize=1000` e segue `pageToken`; Anthropic usa `limit=1000` e segue `after_id=<last_id>` enquanto
  `has_more` for verdadeiro. Teto de 25 páginas, e um cursor repetido encerra o laço. Se uma página posterior falhar, a lista
  já carregada é mantida.
- **Gemini:** tira o prefixo `models/` e fica só com quem declara `generateContent`. Na lista real, `gemini-live-*` e
  `genie-4` não trazem `supportedGenerationMethods`, então o filtro é estrito quando a página declara métodos em algum
  modelo; um proxy que nunca declara fica sem filtro.
- **Anthropic:** `capabilities` vem como `{"image_input":{"supported":true}}` (o código só entendia booleanos);
  `max_input_tokens` vira o contexto; `type: "model"` deixa de aparecer como `kind`.
- **OpenRouter:** visão vem de `architecture.input_modalities` e ferramentas de `supported_parameters`. A lista é pública,
  então listar funciona sem chave (antes parava em "Falta adicionar a chave").
- **Ollama:** se `/v1/models` der 404 (build antigo), cai em `/api/tags` (`models[].name`).
- **Resultado nunca mudo:** lista ordenada por id (sem diferenciar maiúsculas), sem ids repetidos; lista vazia,
  página HTML e corpo `{"error":...}` viram `.unavailable` com mensagens próprias em pt-BR (`failure: .decoding`).
  `displayName` igual ao id deixa de ser preenchido.

### Situação por provedor

| Provedor | Endpoint | Autenticação | Situação |
|---|---|---|---|
| OpenAI | `GET https://api.openai.com/v1/models` | `Authorization: Bearer` | ok (sem paginação; só documentação e testes) |
| OpenAI Speech (STT/TTS) | `GET https://api.openai.com/v1/models` | Bearer | ok (só documentação e testes) |
| Anthropic | `GET https://api.anthropic.com/v1/models?limit=1000[&after_id=]` | `x-api-key` + `anthropic-version` | corrigido (paginação, capabilities) |
| QuebraGalho OpenAI | `GET https://api.quebragalho.dev/v1/models` | Bearer | ok (a doc não cita paginação; só doc e testes) |
| QuebraGalho Anthropic | `GET https://api.quebragalho.dev/v1/models` | `x-api-key` + `anthropic-version` (a doc aceita também Bearer) | ok; tolera resposta sem `has_more` |
| OpenRouter | `GET https://openrouter.ai/api/v1/models` | nenhuma | corrigido (sem chave, modalidades) e confirmado em chamada real |
| Gemini | `GET https://generativelanguage.googleapis.com/v1beta/models?pageSize=1000[&pageToken=]` | `x-goog-api-key` | corrigido (paginação, prefixo, filtro) e confirmado em chamada real |
| Gemini Decision | sem lista (digitar o modelo) | n/a | ok |
| Ollama | `GET http://localhost:11434/v1/models`, plano B `/api/tags` | nenhuma | corrigido (plano B) |
| LM Studio | `GET http://localhost:1234/v1/models` | nenhuma | ok |
| Jev | sem lista gratuita | n/a | ok |
| Apple Speech | lista local de um item | n/a | ok |

### Chamadas reais (sem imprimir chave)

- OpenRouter `/api/v1/models` sem chave: 200, 479 modelos, ~960 KB; pelo tester: 479 carregados (350 com visão, 422 com ferramentas).
- Gemini `models.list` com a `VERSAILLES_GEMINI_API_KEY` de `keys.env` (registro histórico da medição de 19/12/2026, quando o nome ainda era `GEMINI_API_KEY`): 75 modelos no total, 54 com `generateContent`; pelo tester: 54,
  sem `models/` e sem embedding/live.
- QuebraGalho `/v1/models` sem chave: 401 `{"error":{"message":"missing api key","type":"authentication_error","code":"invalid_api_key"}}`.
  A rota não é pública, então o app não tenta sem chave (`missingSecret`). A forma exata do corpo autenticado não está na
  doc; o parser aceita `data[]` com `id` e os campos da ficha, e o Gabriel confirma no app.

### Sobre o popover vazio do QuebraGalho

Do lado do Runtime, a lista de um corpo `data[]` válido volta como `.loaded` com itens (testado com corpo de ficha
técnica, ids de mídia com `type: image` e campos `null`). Se o popover continuar vazio, o defeito está na tela (Le Brun).
Nenhuma mudança de API é necessária: `ModelListResult` e `ProviderModelInfo` ficaram iguais.

Testes: `ModelListingTests.swift` (23 testes: Anthropic e Gemini paginados, corpo de 500 modelos por socket real,
Ollama com e sem plano B, LM Studio, QuebraGalho nos dois formatos, falhas HTTP, vazio, HTML). O teste antigo
`listModelsParsesOpenAIStyleWithSpecSheet` passou a esperar a ordem por id.
