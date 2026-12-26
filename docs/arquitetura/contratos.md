# Contratos: tipos compartilhados e protocolos

Versão 1, de 19/12/2026, com acréscimos datados. Este documento é a especificação dos tipos e protocolos.

Cada módulo implementa um protocolo daqui, no seu próprio diretório. Os contratos são estáveis: mudanças são aditivas e registradas aqui.

## 1. Princípios

- **Swift 6**, no modo de linguagem 6, com concorrência estrita.
- **Tipos públicos:**
  - Todos são `Sendable`.
  - Valores são `struct` ou `enum` com `Hashable`, e também `Codable` quando forem persistidos, trafegarem pelo MCP ou servirem de fixture.
- **Operações:**
  - Assíncronas: `async throws`.
  - Contínuas: `AsyncStream` ou `AsyncThrowingStream`.
  - Nada de callback, de `@MainActor` ou de singleton nos alvos portáteis.
- **Alvos portáteis** (`VersaillesCore`, `VersaillesProviders`, `VersaillesPlatform`, `PortableAccelerate`, `VersaillesRuntime`, `VersaillesTestSupport` e `versailles-mcp`):
  - Importam só `Foundation`, mais `FoundationNetworking` com `#if canImport`.
  - Proibido: AppKit, CoreGraphics, ScreenCaptureKit, AVFoundation, Speech, Security, ApplicationServices, Cocoa, os e Combine.
  - O `scripts/check-portable.sh` falha o CI se aparecer um desses imports.
- **Sem dependências externas.** Uma dependência nova precisa de justificativa explícita.
- **Idioma:** código, identificadores e comentários em inglês; os documentos em `docs/` ficam em português.
- **Testes:** com o swift-testing (`import Testing`).
- **Segredos:**
  - Nunca são `String` solta, e sim o tipo `Secret`, cuja `description` é `<redacted>`.
  - Nenhum log imprime segredo nem corpo HTTP inteiro: o corpo é truncado em 300 caracteres e redigido.
- **Coordenadas:**
  - Em pontos globais de tela, com a origem no canto superior esquerdo da tela principal (a mesma convenção do AX e do CGEvent no macOS).
  - Quem converte coordenadas de imagem (pixels, ou 0–1 normalizado) para pontos é dono dessa conversão e precisa documentá-la.

## 2. Mapa de diretórios

| Diretório | Conteúdo |
|---|---|
| `Sources/VersaillesCore/Model/` | tipos do modelo |
| `Sources/VersaillesCore/Events/` | eventos |
| `Sources/VersaillesCore/Logging/` | log e redação |
| `Sources/VersaillesCore/Safety/` | política de segurança |
| `Sources/VersaillesCore/Journal/` | diário e undo |
| `Sources/VersaillesRuntime/Execution/` | `ActionExecutor` |
| `Sources/VersaillesCore/FastPath/` | camada local sem modelo |
| `Sources/VersaillesRuntime/Loop/` | coordenador do ciclo em tempo real (`ciclo.md`) |
| `Sources/VersaillesRuntime/Planner/` | prompt e parser em streaming |
| `Sources/VersaillesRuntime/Routing/` | roteador e especulação |
| `Sources/VersaillesRuntime/Voice/` | pipeline de voz, barge-in, TTS |
| `Sources/VersaillesRuntime/Observation/` | snapshot, diff, pré-busca |
| `Sources/VersaillesProviders/Contracts/` | contratos dos provedores |
| `Sources/VersaillesProviders/Decision/` | provedores de decisão |
| `Sources/VersaillesProviders/Generators/` | geradores de texto |
| `Sources/VersaillesProviders/Speech/` | STT e TTS em nuvem |
| `Sources/VersaillesPlatform/` | protocolos e `EnvironmentSecretStore` |
| `Sources/PortableAccelerate/` | as funções do Accelerate que a escuta usa, para os sistemas sem ele |
| `Sources/VersaillesTestSupport/` | fakes dos protocolos, em `Fakes/<Area>/`; o que o Windows ainda não liga, em `Ports/` |
| `Sources/VersaillesTestServer/` | o servidor HTTP local dos testes do transporte e das atualizações |
| `Sources/VersaillesMac/Screen/` e `Sources/VersaillesMac/Accessibility/` | tela e acessibilidade |
| `Sources/VersaillesMac/Input/` e `Sources/VersaillesMac/Apps/` | entrada e apps |
| `Sources/VersaillesMac/Audio/` e `Sources/VersaillesMac/Speech/` | áudio e fala |
| `Sources/VersaillesMac/System/` | Keychain, permissões, perfil de hardware |
| `Sources/VersaillesMac/Overlay/` e `Sources/VersaillesApp/` | overlay e app |

Os testes de cada área ficam em `Tests/<Alvo>Tests/<Area>/`.

> Decisão de 19/12/2026: o Core não depende do Platform. Por isso, a composição que usa os protocolos de plataforma (executor e ciclo) fica no alvo portátil `VersaillesRuntime`, acima de Core, Platform e Providers. Nada de protocolos espelhados no Core.

## 3. VersaillesCore, tipos do modelo (`Model/`)

Geometria, sem CGRect:
- `Point`: `x` e `y`, ambos `Double`.
- `Size`: `width` e `height`.
- `Rect`: `origin` e `size`, mais as derivadas `center`, `minX`, `maxX`, `minY`, `maxY`, `contains(_:)` e `intersection(_:)`.

Telas e apps:
- `DisplayID(rawValue: UInt32)`.
- `DisplayInfo`: `id`, `frame: Rect`, `scale: Double`, `isMain`.
- `AppRef`: `bundleID: String?`, `name: String`, `pid: Int32`.

Elementos de interface:
- `ElementID(rawValue: String)`: estável dentro de um `AccessibilitySnapshot`. O leitor mantém o mapa do ID para o handle vivo.
- `ElementRole`, um enum normalizado com `rawRole` preservado à parte: `button`, `link`, `textField`, `textArea`, `checkbox`, `radio`, `menuItem`, `menu`, `menuBar`, `tab`, `list`, `row`, `cell`, `image`, `staticText`, `window`, `group`, `toolbar`, `scrollArea`, `popUpButton`, `comboBox`, `slider`, `other`.
- `ScreenElement`:
  - `id`, `role`, `rawRole`, `subrole?`;
  - `title?`, `label?` (descrição de acessibilidade), `value?`, `placeholder?`, `help?`;
  - `frame: Rect?`, `isEnabled`, `isFocused`, `isSelected`;
  - `actions: [String]` (ex.: `AXPress`);
  - `parent: ElementID?`, `depth: Int`, `app: AppRef?`.
- `AccessibilitySnapshot`: `app: AppRef`, `windowTitle: String?`, `elements: [ScreenElement]`, `capturedAt: Date`, `truncated: Bool`, `focusedElement: ElementID?`, `pageFingerprint: UInt64?` (código do endereço da página web, para saber se é outra; o endereço não é guardado), `windowIdentity: UInt64?` (número que só distingue uma janela da outra enquanto o app dela roda; `nil` quando o leitor não sabe).

Mídia:
- `ImagePayload`: `data: Data`, `mimeType: String`, `pixelWidth: Int`, `pixelHeight: Int`.
- `AudioFormat`: `sampleRate: Double`, `channelCount: Int`, `encoding: .pcmFloat32 | .pcmInt16`.
- `AudioChunk`: `format`, `data: Data`, `hostTimeNanos: UInt64`.
- `AudioPayload`: `data: Data` e `mimeType: String`, para áudio inteiro (wav, mp3) como evidência.
- `ScreenFrame`:
  - `id: UInt64`, `display: DisplayID`, `capturedAt: Date`;
  - `frameInPoints: Rect`, `scale: Double`, `image: ImagePayload`;
  - `changeRatio: Double?` (0–1 em relação ao quadro anterior, quando o produtor calcula).

Entrada e ações:
- `MouseButton`: `left`, `right`, `middle`.
- `Modifier`: `command`, `option`, `control`, `shift`, `function`.
- `KeyCombo`: `key: String` (nome canônico: `"return"`, `"escape"`, `"tab"`, `"space"`, `"a"`, `"f5"`, `"left"` etc., documentado num enum de nomes válidos) e `modifiers: Set<Modifier>`. `init(key:modifiers:) throws` normaliza um nome conhecido e lança `VersaillesError.invalidInput` para nome desconhecido.
- `ActionTarget`: `.element(ElementID)`, `.point(Point)` ou `.focused`.
- `Action`, um enum `Codable`. Cada caso tem uma linha canônica de texto, para o planejador e o diário (ver 3.1):
  - `click(target, button, count)`
  - `moveMouse(to)`
  - `drag(from, to)`
  - `scroll(target, dx, dy)`, em pontos
  - `typeText(text, into: ActionTarget?)`
  - `press(KeyCombo)`
  - `openApplication(name)`, que aceita nome ou bundle ID
  - `openURL(URL)`
  - `activate(AppRef)`
  - `performElementAction(ElementID, name)`
  - `setValue(ElementID, value)`
  - `wait(milliseconds)`
- `RiskLevel`, `Comparable`: `none < low < medium < high < blocked`.
- `ActionStep`: `id: UUID`, `action`, `rationale: String?`, `risk: RiskLevel?`, `origin: .user | .planner | .fastPath | .untrusted`, `provenance: StepProvenance?`.
- `StepProvenance` (decisão de 20/12/2026): `referencedElementIDs: [ElementID]` ordenados por valor bruto e sem duplicatas, `textFromScreen: Bool`, `snapshotGeneration: UInt64`. Vale para **toda** origem: quem produz um passo a partir de um snapshot (planejador; roteador local/decision quando usa o snapshot) preenche a proveniência; `snapshotGeneration == 0` significa produtor sem consciência de geração. Em `ActionStep`, o campo é opcional com padrão `nil` no `init` e o `Codable` sintetizado aceita JSON antigo sem a chave `provenance`. O coordenador do ciclo valida o par `(ElementID, snapshotGeneration)` a partir de `step.provenance` **antes** de chamar o gate, e deriva dele a proveniência entregue ao `StepGateContext` (inclusive `textFromScreen`, sinal de possível injeção pela tela).
- `ActionOutcome`: `.success`, `.failed(reason)`, `.skipped(reason)` ou `.cancelled`.

Conversa e estado:
- `Transcript`: `id: UUID` (do enunciado), `text`, `isFinal`, `locale: String`, `confidence: Double?`, `startedAt: Date`, `updatedAt: Date`, `providerID: String`.
- `AgentState`: `idle`, `listening`, `thinking`, `acting`, `awaitingConfirmation`, `interrupted`, `error`. São os mesmos estados da pílula da interface.
- `InterruptSource`: `voice`, `text`, `escapeKey`, `userMouse`, `userKeyboard`, `ui`, `safety`.
- `ConfirmationRequest`: `id`, `summary: String`, `shown: String?`, `risk`, `step: ActionStep`, `expiresAt: Date`. `shown` (24/12/2026) é a pergunta com o que foi lido da tela, só para desenhar (`onScreen`); nunca é codificado, falado nem registrado.
- `Permission`: `screenRecording`, `accessibility`, `microphone`, `speechRecognition`, `inputMonitoring`.
- `PermissionStatus`: `granted`, `denied`, `notDetermined`, `restricted`, `unknown`.
  - `granted`: a permissão está utilizável.
  - `denied`: a pessoa ou o sistema negou explicitamente, quando a API distingue essa recusa.
  - `notDetermined`: ainda não houve decisão/pergunta, quando a API distingue esse estado.
  - `restricted`: o acesso está bloqueado por política do sistema/perfil/gerenciamento.
  - `unknown`: a API não permite distinguir recusa de ausência de decisão, ou o estado futuro ainda não é mapeado. Nunca é tratado como concedido.
  - No macOS, `accessibility`, `screenRecording` e `inputMonitoring` usam APIs booleanas de preflight e, portanto, retornam apenas `granted` ou `unknown`; `microphone` e `speechRecognition` mapeiam `granted`, `denied`, `notDetermined` e `restricted` dos frameworks AVFoundation/Speech, reservando `unknown` para casos futuros desconhecidos. Os fakes usam esses mesmos padrões quando não há roteiro explícito.

Segredos:
- `Secret`: `init(_ value: String)` e `reveal() -> String`. A `description` e o `debugDescription` são `<redacted>`. Não é `Codable`.
- `SecretRef(name: String)`, por exemplo `"provider.jev.apiKey"`.

Erro:
- `VersaillesError: Error, Sendable`, com os casos:
  - `permissionDenied(Permission)`
  - `missingCapability(String)`
  - `providerUnavailable(String)`
  - `network(String)`
  - `http(status: Int, bodyPreview: String)`, com o preview já redigido
  - `decoding(String)`
  - `timeout`
  - `cancelled`
  - `unsupported(String)`
  - `invalidInput(String)`
  - `system(operation: String, code: Int32)`, para falhas de serviços do sistema operacional com `OSStatus`/código inteiro, como Keychain. `operation` é um rótulo estável e não sensível (por exemplo `keychain.write`); nunca inclui segredo, conteúdo de item, caminho de arquivo ou entrada da pessoa.
  - `elementNotFound(ElementID)`

### 3.1 Linha canônica de ação

Formato texto, uma ação por linha, à moda do Freefall:
- `click @e12`
- `click 640,380 right x2`
- `type "voos para Lisboa" @e7`
- `press cmd+t`
- `scroll @e3 0,-400` (`dy` negativo desce). Na leitura também vale a palavra, que é a que o modelo aprende quando o pedido é de rolar: `scroll @e3 down`, `up`, `top` ou `bottom`
- `open "Safari"`
- `open-url https://…`
- `wait 300`

`Action` precisa ter `init?(line:)`, `func validate() throws` e `var line: String { get throws }`, com ida e volta testada. O `Decodable` valida o mesmo domínio e falha com `DecodingError.dataCorrupted`; uma linha inválida devolve `nil` e uma serialização inválida lança `VersaillesError.invalidInput`, nunca derruba o processo. É o idioma em que o planejador escreve e em que o diário registra.

## 4. VersaillesCore, eventos e log (`Events/` e `Logging/`)

- `AgentEvent`:
  - `stateChanged(AgentState)`
  - `transcript(Transcript)`
  - `stepProposed(ActionStep)`
  - `stepFinished(ActionStep, ActionOutcome)`
  - `confirmationRequested(ConfirmationRequest)`
  - `interrupted(InterruptSource)`
  - `assistantSpeech(String)`
  - `failure(VersaillesError)`
- `EventBus`: um actor com `publish(_:)` e `subscribe() -> AsyncStream<AgentEvent>`. Vários assinantes; nenhum assinante lento bloqueia os outros (buffer com descarte das mais antigas).
- Log:
  - `LogLevel`: `debug`, `info`, `notice`, `warning`, `error`.
  - `protocol LogSink: Sendable { func log(_ level: LogLevel, category: String, _ message: String) }`.
  - Um `StderrLogSink` portátil.
  - O utilitário `Redactor.httpBodyPreview(_:limit:)`, que corta em 300 caracteres e mascara `Bearer …`, `key=…` e o padrão de chaves conhecidas.

## 5. VersaillesProviders, contratos (`Contracts/`)

Identificação:
- `ProviderID(rawValue: String)`, por exemplo `"jev"`, `"gemini-decision"`, `"openai-decisions"`, `"openrouter-decisions"`.
- `ProviderKind`: `decision`, `generator`, `speechToText`, `textToSpeech`.
- `Capability`, um enum `String`:
  - decisão: `decisionNoul`, `decisionChoice`, `decisionScore`, `decisionBox`;
  - entrada: `textInput`, `imageInput`, `audioInput`, `videoInput`, `pdfInput`;
  - geração: `textGeneration`, `streamingOutput`;
  - voz: `speechToText`, `streamingSpeechToText`, `textToSpeech`, `realtimeVoice`.
- `protocol Provider: Sendable`, com `id: ProviderID`, `kind: ProviderKind`, `displayName: String` e `capabilities: Set<Capability>`.

Decisão:
- `DecisionEvidence`: `.text(String)`, `.json(String)`, `.image(ImagePayload)`, `.audio(AudioPayload)`, `.video(data: Data, mimeType: String)`.
- `NamedEvidence`: `key: String` e `value: DecisionEvidence`. A ordem importa.
- `DecisionQuestion`: `instructions: String`, `criteria: String?` e `kind`, que pode ser:
  - `.noul`;
  - `.choice(options: [ChoiceOption], allowNone: Bool)`, onde `ChoiceOption` tem `key` e `label`, nessa ordem;
  - `.score`;
  - `.box(imageEvidenceKey: String)`.
- `DecisionRequest`: `evidence: [NamedEvidence]`, `questions: [String: DecisionQuestion]`, `modelOverride: String?`, `timeout: Duration?`.
- `DecisionAnswer`:
  - `.noul(Double)` com P(sim) entre 0 e 1;
  - `.choice(key: String?, scores: [String: Double])`, onde nil significa "nenhuma";
  - `.score(Double)`;
  - `.box(Rect, confidence: Double?)`, com o retângulo em coordenadas normalizadas 0–1 da imagem.
- `DecisionUsage`: `model: String`, `inputTokens: Int?`, `latency: Duration`, `estimatedCostUSD: Double?`.
- `DecisionResponse`: `answers: [String: DecisionAnswer]` e `usage: DecisionUsage`.
- `DecisionLimits`: `maxQuestions: Int`, `contextTokens: Int`.
- O protocolo `DecisionProvider: Provider` tem:
  - `var limits: DecisionLimits`;
  - `func decide(_ request: DecisionRequest) async throws -> DecisionResponse`;
  - `func warmUp() async`, que abre e mantém a conexão HTTP/2 quente.
- Regra de desenho, tirada das medições:
  - Uma chamada por turno, com as perguntas agrupadas.
  - O `state` define a semântica de todas as perguntas do grupo, então perguntas sobre assuntos diferentes vão em requisições separadas.

Geração de texto (o planejador escreve linhas canônicas e não usa tool calling na v1):
- `ContentPart`: `.text(String)` ou `.image(ImagePayload)`.
- `ChatMessage`: `role: .system | .user | .assistant` e `content: [ContentPart]`.
- `GenerationRequest`: `messages`, `modelOverride: String?`, `maxOutputTokens: Int?`, `temperature: Double?`, `reasoningEffort: String?`, `stopSequences: [String]`.
- `GenerationEvent`:
  - `.textDelta(String)`;
  - `.finished(GenerationUsage)`, onde `GenerationUsage` tem `model`, `inputTokens?`, `outputTokens?`, `timeToFirstToken: Duration?`, `total: Duration` e `wasCut?` (§10).
- O protocolo `GeneratorProvider: Provider` tem `func generate(_ request: GenerationRequest) -> AsyncThrowingStream<GenerationEvent, Error>`. Cancelar a task que consome o stream cancela a requisição HTTP.

Voz:
- O protocolo `SpeechToTextSession: Sendable` tem:
  - `var transcripts: AsyncThrowingStream<Transcript, Error> { get }`, com parciais (`isFinal == false`) e finais;
  - `func append(_ chunk: AudioChunk) async throws`;
  - `func finishInput() async throws`;
  - `func cancel() async`.
- O protocolo `SpeechToTextProvider: Provider` tem:
  - `func supportedLocales() async -> [String]`;
  - `func makeSession(locale: String, format: AudioFormat) async throws -> any SpeechToTextSession`.
- `BackedSpeechToText` (`VersaillesRuntime`) é um `SpeechToTextProvider` feito de dois: o escolhido pela pessoa e um segundo, que ouve o mesmo som. As parciais são só do primeiro. O final do primeiro sai na hora quando `Rules.standsAlone` aceita; senão, espera o do segundo por até 300 ms, e `Rules.rescues` diz se ele toma o lugar. `cancel()` fecha os dois.
- `NameSoundScoring` (`VersaillesRuntime`) diz quanto o começo de uma frase soa como o nome, de 0 a 1: `load()`, `unload()` e `score(_:)`, com 24.000 amostras a 16 kHz e a fala começando na amostra 2.400. É o `SoundOfTheName`, no Mac e no Windows. As regras estão em `NameInTheSound`: a nota só diz que o nome foi dito, e quem decide que é chamada é o pedido. Uma chamada assim vem com `WakeActivation.isByTheSound`, sem `phrase`, e vale como fala de qualquer pessoa perto do microfone (`RequestSpeaker.anyone`).
- O filtro da música e a medida de quem falou (`EchoCanceller`, `CleanSpeech`, `MicrophoneLane`, `MusicFilter`, `VoiceEvidence`, `PlayedSilence`, `PlayedSpeech`, `VoiceInTheRoom`) são os mesmos arquivos no Mac e no Windows. Sem memória para a transformada, o `EchoCanceller` deixa o microfone passar como veio, em vez de parar o app.
- No Windows, o que o computador toca vem do laço WASAPI da saída padrão, na mesma hora do microfone. Fone, mudo e saída a zero não contam como som tocando. Enquanto o filtro puder ouvir essa saída, o volume não precisa baixar sozinho.
- `SessionCoordinator.isAsking` (`VersaillesRuntime`) diz se o que for dito agora responde a algo: uma confirmação na tela ou a pergunta do modelo que encerrou o turno anterior, enquanto ela vale. `InvocationTurnCoordinating.isAsking` (`VersaillesMac`) repassa isso; o padrão é `false`.
- O protocolo `TextToSpeechProvider: Provider` tem `func synthesize(_ text: String, voice: String?, locale: String) -> AsyncThrowingStream<AudioChunk, Error>`.

Configuração e registro:
- `ProviderConfig`, `Codable`, com:
  - `id: ProviderID`, `kind`, `vendor: String`;
  - `baseURL: URL?`, `model: String`;
  - `secret: SecretRef?`;
  - `priority: Int`, `enabled: Bool`, `options: [String: String]`.
- `ProviderRegistry` (actor):
  - `register(_ provider: any Provider, priority: Int)`;
  - `func decisionProvider(requiring: Set<Capability>) -> (any DecisionProvider)?`;
  - e o equivalente para `generator`, `speechToText` e `textToSpeech`;
  - `func all() -> [ProviderDescriptor]`.
- Política de roteamento do registro:
  - Escolhe o provedor habilitado de maior prioridade que tenha todas as capacidades pedidas.
  - Se nenhum tiver, devolve nil. Quem chama degrada com elegância: a decisão acelera, nunca bloqueia.
- `HTTPTransport`, para testar sem rede:
  - O protocolo `protocol HTTPTransport: Sendable { func send(_ request: HTTPRequest) async throws -> HTTPResponse }` e os tipos `HTTPRequest` e `HTTPResponse` portáteis.
  - `HTTPRequest` é `Codable` para fixtures e diagnóstico estruturado, mas a codificação é intencionalmente com perda de sigilo: cabeçalhos sensíveis (`Authorization`, `x-api-key`, `x-goog-api-key`, `Cookie`, `Proxy-Authorization` e nomes que contenham os mesmos fragmentos de credencial já usados pela redação) são escritos como `<redacted>`; valores de outros cabeçalhos ainda passam pelo `Redactor`. O corpo é preservado para permitir fixtures, então a forma codificada não é automaticamente segura para log quando o corpo contém dados da pessoa. O transporte real usa o valor em memória, não uma cópia decodificada; portanto uma requisição decodificada com `<redacted>` não deve ser reenviada.
  - `URLSessionTransport` reaproveita a sessão e oferece HTTP/2. Usa [WinHTTP no Windows](notas/cancelamento-http-windows.md) e `URLSession` nos demais sistemas.
  - Um método de streaming, `func stream(_:) -> AsyncThrowingStream<Data, Error>`, para SSE.

## 6. VersaillesPlatform, protocolos

- `PermissionsProvider`:
  - `status(_ p: Permission) async -> PermissionStatus`;
  - `request(_:) async -> PermissionStatus`;
  - `openSystemSettings(for:) async`.
- `ScreenSource`:
  - `displays() async throws -> [DisplayInfo]`;
  - `capture(_ config: CaptureConfiguration) async throws -> ScreenFrame`;
  - `frames(_ config: CaptureConfiguration) -> AsyncThrowingStream<ScreenFrame, Error>`, com o portão de mudança: só emite quando `changeRatio` passa do limiar;
  - `setActivity(_ level: CaptureActivity) async`, com `.idle` (fps mínimo: o stream continua vivo a cerca de 0,2 fps e não pausa; quem quer zero trabalho chama `stop()`) e `.active` (fps alto, por exemplo 12).
  - `CaptureConfiguration`: `display: DisplayID?`, `maxDimension: Int`, `format: .jpeg(quality) | .png`, `idleFPS`, `activeFPS`, `changeThreshold`, `excludeOwnWindows: Bool`, `showsCursor: Bool`.
- `AccessibilityReader` (ler e agir via AX, com um único dono na plataforma porque compartilha o cache de handles):
  - `frontmostApplication() async throws -> AppRef?`;
  - `frontmostResolution() async throws -> FrontmostResolution` (aditivo, 19/12/2026), com `.external(AppRef)`, `.ownProcess(AppRef)` e `.unknown`. Há uma implementação padrão no protocolo, que traduz `nil` de `frontmostApplication()` como `.unknown`;
  - `snapshot(_ query: AccessibilityQuery) async throws -> AccessibilitySnapshot`;
  - `element(at: Point) async throws -> ScreenElement?`;
  - `element(at: Point, in app: AppRef) async throws -> ScreenElement?` (aditivo, 19/12/2026): hit test endereçado só a `app`. Quem conhece o app alvo deve preferir esta forma. A implementação padrão filtra o resultado de `element(at:)` pelo dono;
  - `surroundings(of approved: ScreenElement) async -> AccessibilitySnapshot?` (aditivo, 24/12/2026): o que está em volta de um elemento da última leitura, lido agora: o diálogo dele, o formulário ou o que está ao lado, com quem os segura até a janela. O elemento mantém o id. `nil` se ele não é mais o aprovado, se esse pedaço não veio inteiro em 100 ms ou se o leitor não sabe ler (o padrão).
  - `pin(_ approved: ScreenElement) async throws -> ScreenElement` (20/12/2026): prende um elemento já aprovado ao seu handle vivo, sem reler a árvore. Aceita também o elemento devolvido por um `pin` anterior: confere o mesmo handle e mantém o id;
  - `pin(_ approved: ScreenElement, at point: Point) async throws -> ScreenElement` (aditivo, 20/12/2026): o mesmo, e confere que um clique em `point` ainda chega nesse elemento. Se outro estiver na frente, lança `ApprovedElementError.covered`. A implementação padrão combina `pin` com `element(at:)`. No leitor do Mac, “outro na frente” inclui a janela de outro app que a lista de janelas põe primeiro no ponto, fora as nossas, a barra de menus e a camada transparente do Dock (20/12/2026);
  - `perform(_ actionName: String, on: ElementID) async throws`. Depois de enviada a ação, só “ação não suportada” é recusa do app (`VersaillesError.invalidInput`). Sem resposta a tempo é `VersaillesError.timeout`. Qualquer outro erro, como “elemento inválido” ou a falha genérica, lança `AccessibilityActionError.unconfirmed(id, action:)`: a ação pode ter acontecido. Erros antes do envio seguem como antes. No leitor do Mac, a ação espera até 400 ms, e as leituras continuam com 80 ms (20/12/2026);
  - `setValue(_ value: String, on: ElementID) async throws`;
  - `focus(_ element: ElementID) async throws`;
  - `changes(for app: AppRef?) -> AsyncStream<AccessibilityChange>`.
  - `address(of approved: ScreenElement) async -> URL?` (aditivo, 23/12/2026): o endereço de um link da última leitura, pedido agora e só a ele. `nil` se ele não é mais o aprovado, se não tem endereço ou se o leitor não sabe ler (o padrão).
  - `selection(in approved: ScreenElement) async -> ElementSelection?` (aditivo, 24/12/2026): o que está selecionado num texto (`.text`) ou numa lista (`.items`, com quantos são, também os fora da vista, e o nome do primeiro), pedido agora e só a ele. `nil` em campo de senha ou mascarado, se ele não é mais o aprovado, se não diz ou se o leitor não sabe ler (o padrão).
  - `textFields(around approved: ScreenElement) async -> [ScreenElement]?` (aditivo, 24/12/2026): todos os campos de texto da página em volta do elemento, ou da janela, à vista ou não. `nil` se alguma parte não respondeu a tempo ou se o leitor não sabe ler (o padrão).
  - `AccessibilityQuery`: `app: AppRef?` (nil = frente), `maxElements`, `maxDepth`, `interactiveOnly: Bool`, `includeOffscreen: Bool`, `roles: Set<ElementRole>?`. O elemento com o foco do teclado vem sempre no snapshot, mesmo fora dos filtros e limites, menos com `maxElements` 0 (20/12/2026).
  - **Agir só sobre o elemento aprovado.** Um `ElementID` é só a ordem de leitura de um snapshot e pode nomear outro controle na leitura seguinte. Por isso:
    - `pin` relê só aquele elemento e o compara com o aprovado (`ElementIdentity`: papel, subpapel, título, rótulo, aplicativo, posição e tamanho aproximados; `placeholder` e `help` quando não há título nem rótulo; e o valor, em textos sem nome). `ElementIdentity.mismatch(approved:live:approvedValueIsRedacted:)` aceita um valor aprovado que o observador ocultou. Se o elemento sumiu ou mudou, lança `ApprovedElementError.vanished` ou `.changed`, e nada é enviado à tela;
    - Um visor que tem o foco e diz no nome o que mostra ("A exibição é 8", na Calculadora do Windows) muda de nome a cada tecla. Entre uma tecla e outra do mesmo texto, `ElementIdentity.isDisplay` aceita só essa mudança: mesmo id, papel, aplicativo e lugar, e as mesmas palavras em volta do número. Para a primeira tecla, um clique, um atalho ou uma exclusão, o nome continua contando inteiro.
    - o elemento devolvido traz os atributos atuais e um id que vale para aquele handle em `perform`, `setValue` e `focus`, mesmo que um snapshot posterior reaproveite o id aprovado;
    - a implementação padrão do protocolo recusa com `VersaillesError.unsupported`;
    - no `VersaillesRuntime`, `StepExecutor.executeStep(_ step: ActionStep, approvedTarget: ScreenElement?) async -> ActionExecutionResult` recebe o mesmo elemento que o gate avaliou: o referenciado ou, para entrada de teclado, o focado. Um passo que referencia um elemento sem trazê-lo é recusado. Com `targetChanged == true` no resultado, o coordenador observa e decide de novo, no máximo uma vez;
    - `StepExecutor.executeStep(_:approvedTarget:approvedDropTarget:approvedApplication:)` (aditivo, 20/12/2026) traz também o elemento no destino de um arraste e o app que estava na frente quando o gate avaliou o passo. A implementação padrão chama a forma curta;
    - `StepExecutor.isSelected(_:) async -> Bool?` (aditivo, 24/12/2026): se o item está selecionado agora ou, num campo de texto, se há texto selecionado nele. `nil` quando o app não diz (o padrão). Só é perguntado antes de uma tecla de apagar num pedido que não escolheu item nenhum;
    - **teclado:** digitar, colar (Cmd+V) e apertar teclas sem Cmd nem Ctrl exigem um elemento aprovado com foco. Os demais atalhos com Cmd ou Ctrl exigem só que o app da frente seja o aprovado; com foco desconhecido, continuam com risco alto e pedem confirmação. A última conferência antes de cada tecla, ou grupo de teclas, é que o app do elemento aprovado continua na frente; se outro app veio para a frente, o passo para ali, sem trazê-lo de volta e sem repetir o que já foi enviado (20/12/2026). Quebra de linha e Tab saem como teclas próprias (Return e Tab), e o foco é conferido antes do trecho seguinte. Num texto multilinha, como uma nota, o Tab vira texto e o foco fica. Os outros caracteres de controle (U+0000 a U+001F e U+007F) são recusados em `typeText`, pelo gate (`SafetyReason.controlCharacter`, bloqueio absoluto) e pelo executor, e nada é digitado (20/12/2026);
    - **clique por acessibilidade:** um `AXPress` que expira, ou que recebe `AccessibilityActionError.unconfirmed`, não vira clique físico. O passo falha com `effectApplied == true` e a nova leitura da tela decide. O clique físico só substitui um `AXPress` que o app recusou (“ação não suportada”) ou que falhou antes do envio (decisão de 20/12/2026). O mesmo vale para `performElementAction`, que nunca repete a ação (20/12/2026);
    - **recusa antes da pergunta:** o que já se sabe que será recusado é recusado antes de pedir confirmação, com mensagem em português.
  - **O próprio processo (issue #5).** Nenhuma implementação envia pedido AX ao processo do Versailles. Um pedido ao próprio pid é atendido dentro do processo, na thread de quem chama, e levou o AppKit e o SwiftUI para fora da main no travamento do “Teste final”. Para o próprio processo, o contrato é:
    - `frontmostApplication()` devolve `nil`, e `frontmostResolution()` devolve `.ownProcess`. Assim, `nil` continua compatível, mas quem precisa distinguir “sou eu” de “desconhecido” usa `frontmostResolution()`. É o caso do `ScreenObserver`, que alimenta o `focusedApp` do gate;
    - `snapshot` com o próprio app, explícito ou resolvido pela frente, devolve um snapshot **vazio** do próprio app (`elements == []`, `focusedElement == nil`), sem exigir permissão, e descarta os handles anteriores;
    - `element(at:)`, sem alvo, é *fail-closed*: se **qualquer** janela própria visível contém o ponto, devolve uma superfície própria sintética, sem AX. A ordem z e a camada não importam. Essa superfície tem `rawRole == "AXWindow"`, `app` igual ao próprio app, `isEnabled == false` e nenhum handle, então ações nela dão `elementNotFound`. O hit test global só roda quando nenhuma janela própria contém o ponto;
    - `element(at:in:)` com o próprio app devolve a mesma superfície sintética, sem AX. Com um app externo, o pedido vai só para aquele pid;
    - `element(at:in:)` responde qual é o elemento **daquele app** no ponto, e não o que um clique ali atingiria. Uma janela nossa por cima do ponto não aparece nessa resposta. Quem valida um clique por coordenada precisa, além disso, do fato “há UI própria no ponto”, que o leitor não informa;
    - `perform`, `setValue` e `focus` num handle do próprio processo dão `VersaillesError.unsupported`;
    - `changes(for: próprio)` termina na hora, e o stream de todos os apps nunca observa o próprio pid.
- `InputDriver`:
  - `execute(_ primitive: InputPrimitive) async throws`, onde `InputPrimitive` é um de: `moveMouse(to)`, `mouseDown(button, at)`, `mouseUp(button, at)`, `click(button, at, count)`, `scroll(at, dx, dy)`, `press(KeyCombo)`, `typeText(String)`.
  - `var userActivity: AsyncStream<UserInputEvent> { get }`, só com o input real da pessoa; os eventos injetados pelo agente são marcados e filtrados. `UserInputEvent`: `escapePressed(Date)`, `mouseMoved`, `mouseClicked`, `keyPressed`.
  - Requisito: Esc duas vezes em 1 s é visto por quem consome o stream, e o executor para tudo.
- `ApplicationController`:
  - `open(application: String) async throws -> AppRef`;
  - `open(url: URL) async throws`;
  - `activate(_ app: AppRef) async throws`;
  - `runningApplications() async throws -> [AppRef]`.
- `AudioInput`:
  - `start(_ config: AudioInputConfiguration) async throws -> AsyncThrowingStream<AudioChunk, Error>`;
  - `stop() async`;
  - `var level: AsyncStream<Float> { get }`, em RMS de 0 a 1, para a animação "ouvindo".
  - `AudioInputConfiguration`: `format: AudioFormat?` e `voiceProcessing: Bool`, que liga o AEC.
- `AudioOutput`:
  - `play(_ chunks: AsyncThrowingStream<AudioChunk, Error>) async throws`;
  - `stop() async`;
  - `var isPlaying: Bool { get async }`.
- `Overlay`:
  - `show(state: AgentState, detail: String?) async`;
  - `highlight(_ rect: Rect, style: HighlightStyle) async`;
  - `showPointerIntent(at: Point) async`;
  - `requestConfirmation(_ request: ConfirmationRequest) async -> Bool`, que devolve false quando expira;
  - `hide() async`.
- `SecretStore`:
  - `secret(for ref: SecretRef) async throws -> Secret?`;
  - `setSecret(_ secret: Secret, for ref: SecretRef) async throws`;
  - `removeSecret(for ref: SecretRef) async throws`.
  - Implementação portável incluída: `EnvironmentSecretStore`, com o mapa de `SecretRef` para variável de ambiente (`provider.jev.apiKey` → `VERSAILLES_TYPESAFE_API_KEY`, `provider.gemini.apiKey` → `VERSAILLES_GEMINI_API_KEY`, `provider.openrouter.apiKey` → `VERSAILLES_OPENROUTER_API_KEY`, `provider.quebragalho.apiKey` e `provider.quebragalho-anthropic.apiKey` → `VERSAILLES_QUEBRAGALHO_API_KEY`, `provider.opencode.apiKey` → `VERSAILLES_OPENCODE_API_KEY`, `provider.openai.apiKey` → `OPENAI_API_KEY`, `provider.anthropic.apiKey` → `ANTHROPIC_API_KEY`). Os quatro nomes antigos de TypeSafe, Gemini, OpenRouter e QuebraGalho sem prefixo não são lidos. Escrever nele lança `unsupported`.
- `HardwareProfileProvider`:
  - `current() async -> HardwareInfo`.
  - `HardwareInfo`: `chip: String`, `architecture: String`, `physicalMemoryBytes: UInt64`, `performanceCores: Int?`, `efficiencyCores: Int?`, `hasNeuralEngine: Bool`, `osName: String`, `osVersion: OperatingSystemVersion` ou equivalente portátil.

### 6.1 Memória curta da conversa (23/12/2026)

- `RecentConversation` (Runtime): as 3 últimas trocas, só na memória, por até 2 minutos depois da última. Acaba quando o app fecha, a tela é bloqueada ou o chamado por voz é desligado. Vai junto do `RecentRequest`, que continua com a regra dele (repetir uma ação, 10 segundos).
- `RoutingContext.earlier` e `RouterSessionContext.earlier`: essas trocas, para o planejador. O pedido ao modelo ganha um bloco `<earlier>` próprio, antes de `<user>` e depois do texto fixo. Sem troca recente, ou quando o pedido diz tudo por si ("abre a pasta de downloads"), ele é o mesmo de antes, byte a byte. A exceção é a fala sem o nome dita até 25 s depois da última troca: essa leva o bloco sempre, mesmo dizendo tudo por si.
- Uma pergunta que se apoia na anterior ("e qual é a moeda de lá?") nunca vira busca só com as palavras soltas (`UncertainAnswer.searchPage(for:after:)`). A busca junta as palavras da pessoa nas duas perguntas, nunca as da resposta nem as da tela, com as mesmas recusas de antes. Sem uma pergunta anterior que diga o assunto, não há busca de reserva.
- O que é da própria pessoa ("chegou e-mail novo?", "que horas a Ana combinou comigo?") nunca vai a um buscador: nem na busca de reserva, nem numa que o modelo escreva (`UncertainAnswer.isOfThePerson`, 24/12/2026). No lugar dela vem "Não achei isso na tela.". Quem pede a web pelo nome ("na internet", "no Google") tem a busca.
- `RecentConversation.Text`: o texto que a troca deixou, inteiro, digitado ou só mostrado, com o app em que foi digitado e como foi pedido (poema, lista). Vale 2 minutos a partir dele, mesmo que a conversa continue; sem o nome e sem o atalho, o que não diz o texto nem o lugar ("continua", "menor") só é dele nos primeiros 20 s (`exchanges(for:now:with:)`), e depois termina em silêncio se a tela não tem outra coisa a que sirva (`isForSomebodyThere`). Com o valor de uma senha, de um cartão ou de um documento no texto, nada da conversa fica; a palavra sozinha não conta. O modelo só recebe o texto inteiro quando o pedido é sobre ele; nos outros, vai o começo.
- `ChangedText` (Runtime, 24/12/2026): uma troca que um pedido fez num texto que já existia, com o texto inteiro de antes e de depois. Apagar tudo é uma troca; mandar a mensagem com Return, não. `RecentConversation.changes(now:)` guarda as 8 últimas, junto das trocas da conversa: só na memória, por até 2 minutos, e somem com tudo o que apaga a conversa. Nunca vão ao modelo nem ao registro. Não é guardada a troca num texto com o valor de uma senha, de um cartão ou de um documento, nem a de um texto com mais de 60.000 caracteres. Um pedido parado no meio de uma troca apaga as que havia (`forgetChanges()`), porque ninguém sabe mais o que está no campo. `goingBack(_:now:with:)` diz se a fala pede uma delas de volta. Com outra coisa feita desde então, só se a fala nomeia um texto; no microfone aberto e sem o nome, só nos primeiros 20 s, e só se ela fala do texto ou de como ele era ("volta como estava", "desfaz a mudança"): "põe isso de volta" se diz de qualquer coisa da casa.
- `ChangedText.Place` (Runtime, 24/12/2026): onde a troca foi feita, para ela não voltar em outra nota, conversa ou aba do mesmo app. Com texto no campo, valem a mesma janela, a mesma página, o mesmo tipo de campo e quase todo o texto que a troca deixou (`TextChange.isStill`). Com o campo vazio, que não diz de quem é, tudo em volta também tem de estar como estava: o título, os nomes e o lugar do campo, a linha escolhida na lista ao lado e quase tudo o que há acima dele. Do que está em volta ficam só números, que ninguém lê de volta. As trocas de outros textos ficam guardadas, para quando a pessoa voltar a eles.
- `Transcript.goesOn` (Core) e `WakeActivation.goesOn` (Runtime), do tipo `GoingOn` (24/12/2026): a fala não tem o nome e veio logo depois de uma troca. `surely`: é para o app. `perhaps`: o filtro da janela aberta recusou, e só o modelo diz se é com ele. Nunca é gravado. Para a trava, `Transcript.speaker(soundPlaying:)` de uma fala em dúvida é no máximo `overheard`, com qualquer escolha dos Ajustes: enviar, publicar e o resto que não se desfaz perguntam sempre, mesmo depois de o modelo aceitar.
- `RecentConversation.mayGoOn(_:locale:now:)` e `WakeController.mayGoOn` (Mac): se uma fala recusada pode ir ao modelo. Regras em [`fastpath.md`](fastpath.md) §1.
- `LongerSentence` (Core, 24/12/2026): uma frase com comentário e pedido, lida oração por oração. `asks(_:after:)` e `asksPastARemark(_:after:)`: se uma delas pede ou pergunta algo ao app. `hasAQuestion(_:)`: se há uma pergunta, mesmo sem palavra de pergunta. `asksForWords(_:)` e `verbsForWords(in:)`: se uma delas é uma ordem que se cumpre com palavras, e o verbo dela; `telling` é a lista desses verbos, uma só para o Core e o Runtime. `listsThings(_:)`: se são só coisas, uma depois da outra. `asksAfterARemark(_:)`: se há uma ordem depois de um comentário dito logo após o nome; só vale com o nome escrito certo e uma vírgula (`WakePhraseDetector`), e nunca com `overSound`: som saindo do Mac e nenhuma medida de quem falou. A sessão confere outra vez (`Transcript.mayBeTheLoudspeaker`) e deixa a fala de lado.
- `PlannerControl.notForIt`: a linha `not-for-me`. Só vale na resposta a um pedido que a ofereceu e antes do primeiro passo. A oferta vai num bloco depois do pedido; o texto fixo não muda. A sessão termina sem mostrar, falar nem guardar nada (`noteNotForIt()` só conta).
- Página de banco ou de pagamento: o que foi pedido, feito ou respondido ali não é guardado, e leva as trocas anteriores junto. Conta e hora continuam, porque não vêm de página nenhuma. Vale o que a trava já olhou em cada passo; a página só é olhada outra vez para uma resposta que veio de uma leitura mais nova. Num pedido que não fez nada, ela é olhada depois do fim do turno, que não espera por isso. Se outra troca foi guardada antes de a olhada acabar, esta fica de fora: a última continua a última. A pergunta "Qual: …?" feita ali não é da conversa e continua esperando a resposta (`forgetWhatWasSaid()`). Só o fim da conversa (`forget()`) a leva junto. Uma troca que ainda esperava essa olhada quando um lugar privado apagou as anteriores (`forgetExchanges()`) não volta (`timesCleared`).
- A dúvida corre ao lado do app, e nunca no lugar dele (24/12/2026):
  - `WordsInDoubt` (Mac): o lugar da fala em dúvida, uma por vez, com sessão e modelo de pílula só dela. Quem chama pelo nome, aperta o atalho ou digita encontra o app livre: `leave()` larga a dúvida, e `gone()` espera ela soltar a tela.
  - `WakeController.open` devolve `true` para uma fala em dúvida quando o modelo vai ser perguntado, e nada abre: a escuta do nome segue com o mesmo microfone e o prazo que a janela já tinha. Se o modelo aceita, `wordsInDoubtTaken()` começa o pedido, como depois de qualquer chamada.
  - `SessionCoordinator.Dependencies.mayTakeWordsInDoubt` é perguntado uma vez, quando o modelo aceita e antes de algo aparecer ou rodar. No app, é `WakeController.nobodyCalls()`: em silêncio responde na hora; com uma voz sendo ouvida, ou uma frase sendo lida outra vez pelo segundo reconhecedor, espera até 1 s para saber se é uma chamada, que vai primeiro. Se nesse tempo nada foi escrito da voz, ou o que foi escrito é uma desistência, a resposta é não.
  - Antes dessa pergunta a sessão confere se a janela da frente ainda é a que o modelo viu: `Observer.glance()` traz `windowIdentity`, e `Observer.isStillSelected(_:)` pergunta só à aba que estava na frente se ela ainda é a escolhida (`nil`: não dá para saber, e vale o título). É a única leitura a mais, e só existe para uma fala em dúvida que o modelo aceitou.
  - `WakeController.takenBack` larga a dúvida quando alguém só desiste ("deixa pra lá"), por `WordsInDoubt.takeBack()`. Devolve `false` sem nada sendo julgado.
  - Só então a pílula abre, já com as palavras (`thinking`), e abre o microfone que ouve "pare".
  - `SessionCoordinator.stop(quietly: true)` encerra uma sessão que só julgou: não mexe na pílula, na voz nem no microfone, que já podem ser de outro, e só volta depois de soltar a tela.
- Nada disso autoriza nada: a trava de segurança e a confirmação só leem o pedido de agora.

### 6.2 Som que ninguém ouve (24/12/2026)

Saída de som aberta não é som: uma aba esquecida pode abrir a saída a cada minuto e não tocar nada.

- `MediaPlaybackProbing.isAnySoundPlaying()` diz se há algo que se possa ouvir. É `false` com a saída em uso muda ou no volume zero, quando o aparelho diz isso com certeza, e enquanto a captura do som do Mac ouve só silêncio. Sem captura e sem essa certeza, vale a saída aberta.
- `MeasuredVoice.silence`: a captura cobriu a fala inteira e os 3 s antes dela, e tudo o que ouviu ficou abaixo de −80 dBFS. Antes de a captura começar, vale ter visto todas as saídas fechadas. Na caixa interna do Mac basta olhar desde esse instante: o que tocou antes já acabou. Um som de até 1 s, que já acabou e pega no máximo um terço da voz das palavras, não muda isso. O começo da captura, que ninguém ouviu, pode pegar até metade, se durou no máximo 0,6 s e depois dele só veio silêncio. Cada palavra conta com no máximo 0,5 s de voz, porque o tempo dela pode trazer a pausa de antes e o silêncio de depois. Na dúvida não há medida, e vale como som tocando.
- Também é dúvida o que a captura pode não ouvir: quem toca usa o microfone ao mesmo tempo (uma ligação), quem toca é um serviço do sistema e não um app, ou a saída está aberta há mais de 10 s e nunca deu som. Com a tela sendo mantida acesa (um filme), é dúvida desde o começo se a saída ainda não deu som, e depois de 10 s se já deu.
- `Transcript.wasSaidInSilence` (Core): nada tocava enquanto as palavras foram ditas, ou foi medido que só tocava silêncio. É o que a gramática local lê em "próxima", em "nova janela" e nos pedidos ouvidos errado. Não é o contrário de `soundWhileSaid == true`: `nil` é ninguém ter olhado.
- `MeasuredVoice.mixed`: até metade das palavras é das que o Mac estava tocando, e alguém pode ter falado junto. Antes era `partly`, que agora é só a dúvida sem palavra tocada: poucas palavras para comparar, ou uma voz que subia e descia com o som. `isInDoubt` vale para as duas: não há prova de quem falou, nem da pessoa nem da caixa de som.

### 6.3 Ordem em dúvida, com o alvo aqui (24/12/2026)

Com som saindo do Mac, uma ordem sem o nome cuja voz ficou em dúvida (`MeasuredVoice.isInDoubt`) passa se o que ela pede existe agora neste Mac.

- `TargetHere` (Runtime): `isHere(for:measured:fastPath:locale:)`. A gramática local lê as palavras primeiro, e conversa ou ordem que não nomeia nada ("fecha a janela") não leem nada. Depois vale um destes: uma aba aberta com aquele nome, um app aberto, um item pelo lugar na lista ("abre o segundo") ou um botão à vista. O alvo só vale para a ordem inteira: o nome de uma aba serve para ir a ela ou fechá-la, não para o que se faz na página ("compra na página do clube", "abre o site do clube e escreve oi"), e um app aberto não serve para um endereço dito junto ("abre o Safari e entra no YouTube"). A tela é lida uma vez, neste Mac, por até 500 ms, só para comparar nomes. Nada dela é guardado, escrito no registro ou enviado.
- Com `mixed`, só o nome de uma aba aberta basta. Onde um vídeo toca, os botões e os itens da página não contam, porque o vídeo fala deles o tempo todo ("clica no primeiro link").
- Um app não vem para a frente de quem está escrevendo em outro: as teclas iriam para ele. Uma senha e um campo de uma linha já preenchido seguram a ordem sempre (busca não conta). Num texto longo (nota, editor, Terminal), que tem algo escrito o dia todo, só a segura uma tecla apertada nos últimos 3 s. O foco é lido no mesmo prazo de 500 ms.
  - `TargetHere(secondsSinceLastKey:)` diz há quantos segundos foi a última tecla. No Mac é `CGEventSource.secondsSinceLastEventType`, do teclado: as teclas que o próprio app escreve não contam, nada fica escutando e não há permissão nova. A pergunta só é feita quando um app viria para a frente de um texto longo. `nil` é não saber, e aí o texto longo segura a ordem como os outros campos.
  - Com a voz em dúvida, isso vale só para trazer o app. Fechar, esconder ou criar algo nele ("fecha o Notas") não passa na frente de texto nenhum, mesmo sem tecla recente.
- Uma ordem que ninguém mediu (`measured` é `nil`) passa pelo nome do que abre ou fecha (`FastPathEngine.opensOrClosesByName`). O que ela abre, app ou endereço, segue a mesma regra: não vem para a frente de quem está escrevendo. O que não abre nada passa como antes, sem ler a tela.
- Uma frase lida duas vezes (`SecondReader`) tem duas medidas. Se uma delas ouviu o próprio Mac (`mixed`, `loudspeaker`), ela vale para os dois textos (`MeasuredVoice?.counting(_:with:)`). `partly` não tira nada de `room`: é só falta de prova.
- `OpenTabsReading` (Runtime) e `AXOpenTabs` (Mac): os títulos que o navegador lista no próprio menu, depois do comando de pesquisar abas, para os que não mostram a fila de abas à Acessibilidade. Nada é aberto nem apertado.
- `WakeController.isItsTargetHere`, `InvocationPanelController.configureConversation(isItsTargetHere:)` e `CalledVoice(isItsTargetHere:)` (Mac): quem pergunta. São a janela aberta depois do nome, a conversa da pílula e a pílula aberta pelo som do nome.
- `Transcript.isJudgedRequest` com `measured` em dúvida é essa ordem. Para a trava ela é `loudspeaker`: pergunta também antes de um botão que não se sabe inofensivo, e "pode mandar" dito em silêncio não a aprova. Aprovam o atalho, o clique ou uma voz medida como de alguém na sala. As palavras são lidas como foram ditas (`mayBeTheLoudspeaker`), sem conserto. Uma resposta a uma pergunta nunca ganha essa marca.
- `loudspeaker` continua de fora, menos "pare".

## 7. VersaillesTestSupport

Um alvo portátil, só usado pelos testes, com um fake de cada protocolo:
- `FakeScreenSource`, que emite quadros roteirizados.
- `FakeAccessibilityReader`, que carrega snapshots de fixture JSON e registra as ações recebidas.
- `FakeInputDriver`, que registra os primitivos e simula eventos do usuário.
- `FakeApplicationController`.
- `FakeAudioInput`, que lê um wav da fixture.
- `FakeAudioOutput`.
- `FakeOverlay`, que registra estados e responde às confirmações de forma roteirizada.
- `InMemorySecretStore`.
- `FakeHardwareProfile`.
- `FakeDecisionProvider` e `FakeGeneratorProvider`, roteirizados por regras, com latência simulada configurável.
- `FakeSpeechToText`, que emite parciais e finais roteirizados.
- `MockHTTPTransport`, que responde por URL e corpo e registra as requisições.

`PortSurvey` lê o código dos dois sistemas e diz quais portas do código comum o Mac liga e o Windows não: respostas padrão de protocolo, parâmetros e campos opcionais, pedidos que o sistema ignora, funções que ninguém chama, arquivos comuns sem uso. Porta assim não dá erro ao compilar; a função some em silêncio. Só conta o que o app do Windows alcança a partir do `main.swift`: peça pronta que ninguém cria nem chama ainda falta. `WindowsPortsTests` (Core, então roda em qualquer sistema) exige que cada uma esteja ligada ou em `Tests/Fixtures/windows-ports.txt`, com o número do levantamento e a parte que a deve, ou com por que não se aplica. A lista só encolhe: porta ligada que continua nela também falha. `WindowsSessionPortsTests` confere o mesmo numa sessão montada no Windows.

As fixtures ficam em `Tests/Fixtures/`. Inclua pelo menos um snapshot AX realista: uma janela do Mail com cerca de 40 elementos.

## 8. Package.swift e CI

- `VersaillesTestSupport` (portátil) depende de Core, Providers e Platform.
- `VersaillesRuntime` (portátil), exportado como library, depende de Core, Platform e Providers e recebe a composição de alto nível.
- Alvos de teste portáteis: `VersaillesCoreTests`, `VersaillesProvidersTests`, `VersaillesPlatformTests` e `VersaillesRuntimeTests`; `VersaillesMacTests` só no macOS.
- `scripts/check-portable.sh` procura os imports proibidos nos alvos portáteis e sai com erro.
- CI: build e testes no macOS; no Linux, só os alvos portáteis; o `check-portable.sh` roda nos dois.

## 9. Critérios de qualidade dos contratos

1. `swift build` e `swift test` passam, e o CI fica verde no macOS e no Linux.
2. Nenhum import proibido nos portáteis.
3. Zero avisos de concorrência no modo Swift 6.
4. Cada protocolo tem um fake no TestSupport e pelo menos um teste que o exercita.
5. Testes de ida e volta: `Action` ↔ linha canônica (pelo menos 25 casos, inclusive aspas e unicode em pt-BR); `Codable` dos tipos do modelo; política de roteamento do `ProviderRegistry`; redação do `Secret` e do `Redactor`.
6. Comentário de documentação curto em cada tipo e protocolo público.

## 10. Acréscimos

- `ItemRequest` e `ScreenIntent.item(ItemRequest)` (Core): uma ação sobre um item da tela, resolvida por quem tem a tela. Ver [`fastpath.md`](fastpath.md) §3.8.
- `RoutingContext.pointer` e `RouterSessionContext.pointer` (Runtime): onde está o mouse, em pontos globais. Só é lido num pedido sobre um item; nos outros é `nil`.
- `ConfirmationQuestion.text(for:named:isPerson:opens:)` (Core): a pergunta sobre um item, com o autor e o texto. Muda só as palavras; quem decide se pergunta é o SafetyGate.
- `PaidFollow` (Core): se um botão que segue também cobra (`charges`), o preço escrito nele (`price(on:)`) e se um diálogo vende o que o botão dele assina (`isSold(_:by:)`). Ver [`fastpath.md`](fastpath.md) §3.8.
- `ItemRequest.rationale` (Core): o `rationale` do passo que aperta o botão de um item, por onde a trava o reconhece.
- `ConfirmationQuestion.shownName(of:)` (Core): o nome de um botão como a pergunta o mostra. O preço fica, mesmo que o nome seja cortado ou que só a ajuda o diga.
- `ScreenIntentReport.Outcome.charges` (Runtime): o único botão para o pedido é pago, ou pode ser, e não foi apertado.
- `ItemRequest.subscribes` (Core): o pedido de seguir foi feito com o verbo de assinar ("se inscreve", "subscribe"). Numa página que também tem "Seguir", só ele procura "Inscrever-se". Ver [`fastpath.md`](fastpath.md) §3.8.
- A pergunta de um item (`ConfirmationQuestion.text(for:…)`) não toma o lugar da pergunta da trava quando esta vê pagamento ou compra.
- `ActionStep.opensAReply` (Core): o clique só abre onde se escreve o comentário. O roteador marca, e a trava desmarca se a tela mostra um diálogo ou um texto escrito num campo, ou se foi lida pela metade (`truncated`). Nesse último caso o ciclo relê a tela uma vez antes de perguntar. Se ela vem cortada de novo e nada à vista segura o clique, a pergunta já é a do comentário inteiro, com o autor e o texto (`ItemFlow.question(ofAll:)`). Nunca é decodificado.
- `ActionStep.finishesWhatWasApproved` (Core): o passo termina o mesmo ato a que a pessoa acabou de dizer sim: o "Repostar" do menu, ou o envio do comentário, quando a pergunta respondida já era a dele inteiro. O ciclo marca. Nunca é decodificado.
- `ItemRequest.lacksText` e `ItemRequest.isGuess` (Core): comentário sem texto, e verbo que só vale se a tela confirmar.
- `FastPathEngine.stopsFollowing(_:isTyped:)` e `ItemRequest.isFollow(takenBackBy:)` (Core): o pedido de deixar de seguir que começa com a palavra da parada ("para de seguir a Ana Luz"), e se ele desfaz o "seguir" que está em andamento. Aí a frase é uma parada. O nome se reconhece pela maiúscula; digitado, e sem nada para parar (`isTyped`), pode vir sem ela.
- `ActionStep.mayBeAnotherItem` (Core): o que outras pessoas vão ver pode ser sobre um item que não é o pedido. A página foi lida pela metade, ou o modelo escolheu o item de alguém que não é quem foi dito. O roteador ou o ciclo marca, e a trava pergunta. Só acrescenta pergunta. Nunca é decodificado.
- `ItemRequest.mention(of:in:isTyped:)` e `ItemRequest.Which.name` (Core): de quem uma frase diz que é o item, quando ela pede mais de uma coisa ou usa palavras que só o modelo lê. Serve só para comparar com o item que o modelo escolheu. Ver [`fastpath.md`](fastpath.md) §3.8.
- `ItemRequest.saidBack(in:)` e `ItemRequest.SaidBack` (Core): como uma resposta repete o ato da pergunta. `act` é o ato ("pode repostar"), `verb` é só o verbo, que também é conversa ("segue"), e `item` diz de qual item. Ver [`fastpath.md`](fastpath.md) §3.8.
- `SessionCoordinator.isAnswer(_:)` (Runtime): se uma fala só pode ser resposta à pergunta que está na tela, contando o ato dela.
- `SpokenName.written(in:)` (Core): o nome do app como se escreve, num texto ditado para outras pessoas.
- `ItemAnswer` (Core): o que foi dito em resposta a "Qual: …?". Diz qual item, nunca o que fazer. `loosely` é um nome sem marca de dono ou "esse" sozinho.
- `InvocationTurnCoordinating.dropWhichOne()` (Mac): "para" numa conversa sem nada rodando. A pergunta deixa de esperar.
- `ItemQuestion` (Runtime): a pergunta em aberto e o pedido dela. `RecentRequest.question(now:)` devolve a que ainda vale, e `isAnswered(by:)` diz se uma fala do microfone aberto a responde.
- `RecentRequest.isAnswered(byName:now:)` (Runtime): se o que veio depois do nome do app responde à pergunta em aberto. Uma vírgula na frente diz que houve pausa depois do nome.
- `RecentRequest.forgetLine()` (Runtime): a janela aberta acabou sozinha. Esquece só a última ação. `forget()`, quando a pessoa encerra a conversa, esquece também a pergunta.
- `HeardVoice.isForTheAssistant(…question:)` e `isForTheConversation(…question:)` (Mac): a pergunta em aberto, se houver.
- `RequestSpeaker.lessTrusted(_:)` (Core): quem conta quando um pede e outro responde, a "Qual: …?" ou a uma pergunta do modelo (`SessionCoordinator.OpenQuestion.speaker`), na ordem `person`, `caller`, `anyone`, `overheard`, `loudspeaker`.
- `RequestSpeaker.overheard` (Core): microfone aberto sem ninguém saber se havia som, ou resposta solta. Pergunta tudo o que `anyone` pergunta, também com o ajuste desligado.
- `ConfirmationPreferences.asksWithoutShortcut` (Runtime) e `SafetyGate.evaluate(…asksWithoutShortcut:)` (Core), os dois `true` por padrão: publicar e enviar perguntam quando a fala veio sem o atalho. No JSON, o campo só é gravado quando `false`. O que vale, para a trava e na tela, é `asksWhenSaidWithoutShortcut`: com “Enviar ou publicar” ligado, é sempre `true`.
- `SendingPlace` (Core) e `TargetContext.mayDoMoreThanSend` (Core, `true` quando ninguém olhou): o que está em volta do botão pode cobrar, excluir ou aceitar termos. O `SafetyStepGate` só calcula com o ajuste desligado e para um passo que envia.
- `PageLink` (Core), `TargetContext.opensAnotherPage` (Core), `StepGateContextEnrichment.linkAddress` e `StepGateContext.linkAddress` (Runtime): o link que diz publicar e só abre outra página.
- `StepSurroundings` e `TargetContext.surroundings` (Core): o que a tela mostra em volta do alvo. Quatro fatos soltam um passo sem mal, e só numa tela sem suspeita: `onlyOpens` e `isInADocument`, para quem está perto do Mac; `isOrdinarySlider`, também para uma fala em dúvida; e `movesAPlayer` (o volume e a posição de um tocador), para qualquer voz e com som saindo do Mac. Os outros escolhem as palavras da pergunta, ou só deixam a trava mais severa: `hasSomethingToSend` (há texto, anexo, opção marcada ou alguém escolhido junto do botão), `OutgoingMessage.hasAttachment` e `hasMoreFields`. Tem texto da tela, então nunca é codificado.
- `StepSurroundings.itemActedOn` (Core): em que um botão que apaga, encerra, aceita ou cancela vai mexer (`ConfirmationQuestion.actsOnAnItem(_:thatIsSelected:)`). `nil` quando pode ser outra coisa. Só é desenhado: a pergunta falada e a guardada nunca o citam.
- `OutgoingMessage.subject` e `isToSomebody` (Core): o assunto de um e-mail (vazio quando não tem, `nil` quando ninguém leu ou não é e-mail), e se o texto vai para alguém. Quando vai e ninguém sabe para quem, a pílula diz isso. Um formulário numa página não vai para alguém.
- `ConversationName` (Runtime): com quem é a conversa de um campo, só quando o campo diz ou quando a lista concorda com o cabeçalho ou com o título. Um cabeçalho com um nome que a lista não tem é dúvida, e uma leitura cortada não diz ninguém. `source` é o que disse o nome, para ser relido depois do “sim”.
- `OpeningButton.mayOpen(_:)` (Core): o nome começa por um verbo que abre onde se escreve. O `RequestLedger` conta esse clique como abrir, ou como envio quando há algo para enviar.
- `AttachmentButton` (Core): o botão de tirar ou trocar uma foto, um GIF, um arquivo, uma gravação ou uma enquete, que mostra que algo vai junto.
- `PlainPassword` (Core, antes no Runtime): a senha e o código que só as palavras contam. Serve à conversa curta e à pergunta da pílula.
- `Observer.watchFields(_:title:)` (Runtime): um jeito de perguntar depois se aqueles campos, e o título da janela, ainda têm o que tinham. Só eles são lidos. `nil` quando o observador não sabe, e o passo segue como antes.
- `OpeningButton`, `ScreenTree` e `DocumentPage` (Core): o botão que pode só abrir alguma coisa, quem está dentro de quem numa leitura, e o texto que é um documento e não uma caixa de mensagem.
- `ConfirmationQuestion.shown(for:context:reasons:)` e `SafetyEvaluation.shown` (Core): a pergunta com o que foi lido da tela, só para a pílula. `nil` quando é igual à outra.
- `ClipboardAssessment.hasLineBreak` (Core): o texto a colar tem quebra de linha, que algumas conversas tomam pela tecla que envia. `true` quando ninguém olhou.
- `OrdinarySlider.isOne(_:beside:)` (Core): o controle deslizante que só muda o que se vê ou se ouve, pelo nome e pelo que está escrito ao lado. Dá valor a `StepSurroundings.isOrdinarySlider`; o volume e a posição de um tocador têm o fato deles, `movesAPlayer`.
- `WrittenOver` (Core): o que um passo faz com o texto que já está num campo: mantém tudo, troca como a pessoa pediu, ou esvazia porque ela disse. `isToBeEmptied(_:sayingTheField:)` serve também ao `ExistingTextProtection` (Runtime).
- `ActionStep.isOfAnotherText` (Core): as palavras dão o nome de outro texto, e não o do que o app escreveu ali. Quem marca é o ciclo, nunca o modelo, e só acrescenta uma pergunta.
- `SpokenData.isSaid(_:for:in:)` (Core): o e-mail ou o telefone que o passo escreve é o que foi falado, no campo dele.
- `RefusedStep.isRefused(_:on:reasons:requestText:)` (Core): o passo só faz o que a pessoa disse para não fazer. O ciclo não pergunta: pula o passo e termina o pedido em silêncio.
- `DocumentPage.stylingKeys` (Core): as teclas, com ⇧⌘, que os editores de página dividem para listas e alinhamento.
- `StepReread` (Runtime), `StepGateContextEnrichment.again` e `StepGateContext.again`: o que foi perguntado ao app só para este passo, porque a leitura da tela não diz.
- `StepGateContextEnrichment.hintedFlows` (Runtime): os `sensitiveFlows` que só uma palavra no nome da página sugere. A trava pergunta por eles como pelos outros, e nada do que foi dito antes é esquecido por causa deles.
- `StepGateContextEnrichment.headlineFlows` (Runtime): os `sensitiveFlows` cuja palavra é com certeza só de uma manchete: a página mostra que é um post, uma notícia ou um produto, e nada nela paga. Das páginas sobre dinheiro, só nessas uma frase que talvez não seja para o app vai a um modelo. A trava e a memória não mudam por causa dele.
- `ComposerNeighborhood.isPayButton(_:offers:)` e `SubscriptionButton.namesACard(_:)` (Core): o botão que paga, mesmo desligado, e o cartão dito no meio de uma frase. Com `offers: false`, o "Comprar" ao lado de um produto não conta. `hasPayButton` usa a primeira e responde o mesmo de antes.
- `StandaloneQuestion.goesOnWithThePlaceOrTheDay(_:after:)` (Core): se uma frase sem o nome, logo depois de uma resposta ou de uma busca, só diz de que lugar ou de que dia se fala agora ("lá venta amanhã", "e no sábado"). `after` é o que se perguntou antes: sem o "?", só o tempo de um lugar que estava lá, ou outro dia do que tem dia, é certo.
- `MoneyOnScreen` (Core) e `StepGateContextEnrichment.showsMoney` (Runtime): a janela, página ou não, mostra um botão de pagar, um cartão, um saldo, um extrato, uma conta, um lance ou uma aposta. Uma frase que talvez não seja para o app não vai a um modelo. A trava e a memória não mudam por causa dele. `mayBeShown` conta também o que só é dúvida, para uma página que já tem uma palavra de pagar no nome.
- `ElementRole.isPressed` e `ScreenElement.isPressable` (Core): o que um clique aciona, mesmo que o app não ofereça `AXPress`.
- `WakeController.callBegan` (Mac): uma vez por chamada mostrada, antes do primeiro `callHeard`. Serve para adiantar o que o pedido vai precisar.
- `WakeController.callHeld` (Mac): logo depois de `callEnded`, quando a outra voz ainda lê a frase e talvez só falte entender o pedido. A pílula espera, e em seguida vem `open` ou outro `callEnded`.
- `WakeActivation.isNotUnderstood` (Runtime): a pessoa chamou, e nenhuma das duas vozes escreveu o que ela pediu. Vem sem pedido e com `isByTheSound`: o que for dito depois não vale mais do que isso. `InvocationPanelModel.askAgain()` (Mac) troca "Pode falar" pela linha que pede de novo.
- `RequestAtAPause` (Core, 26/12/2026): o que se pode fazer numa pausa curta demais para ser o fim da frase. `mayRun(_:)` só aceita um pedido inteiro, sem nome maior possível, que rola a tela, pausa o que toca ou traz um app que já está aberto. `rest(of:in:)` diz o que ainda falta da frase inteira quando a pessoa continua, para nada ser feito duas vezes. É o `LiveSpeechCoordinator.atThePause(_:)` quem lê a frase, com as regras do atalho segurado.
- `WakeGateEvent.voicePaused` e `.voiceWentOn`, `WakeVoiceGateConfiguration.settle` e `WakeEvent` com os mesmos dois (Runtime, 26/12/2026): a pessoa se calou, e a voz ainda não acabou; e um som depois disso, mesmo baixo. O `WakeListener` só lê a frase na pausa se recebeu `mayRunAtAPause`, e nunca com som deste computador, nem quando não dá para saber.
- `WakeActivation.goesOnWith` e `continuesLastAction` (Runtime, 26/12/2026): o pedido que já rodou na pausa, e se o resto da frase muda essa ação. `request` é a frase inteira, lida de novo desde a primeira palavra; o `WakeController` a troca pelo que falta (`Environment.requestAtAPause`), ou não abre nada.
- `SessionCoordinator.lastTurnDid` e `goesOn(with:)` (Runtime, 26/12/2026): no Mac cada chamada tem a sua sessão, e a que recebe o resto da frase precisa saber o que a anterior já fez. No Windows a sessão é uma só.
- `WakeEvent.requestIsTyped` e `WakeListener.requestIsTyped()` (Runtime): o campo de digitar do app está aberto. A escuta volta só para o nome, sem janela. A janela que o campo interrompeu espera ele fechar.
- `WakeController.requestIsTyped()` e `callGivenUp()` (Mac): o mesmo aviso, vindo do app; e a chamada aceita no lugar do campo que acabou não abrindo nada.
- `InvocationPanelModel.givesWay(to:isAnswer:)` (Mac): se o campo de digitar dá lugar a uma chamada pelo nome. Com texto escrito, nunca.
- `NextOpening.replaceTyping(…gaveUp:)` (Mac): avisa que nada vai abrir no lugar do campo.
- `AXAccessibilityReader.prepareApplicationInFront()` (Mac): liga a árvore do app da frente antes da primeira leitura. Não lê nada.
- `WritingRequest` e `FastPathEngine.writing(in:afterText:)` (Core): o que se pede de um texto. Ver [`fastpath.md`](fastpath.md) §3.4.
- `GoingBack` e `FastPathEngine.goingBack(in:)` (Core, 24/12/2026): se a fala pede um texto como ele era, uma troca atrás (`last`) ou no começo (`first`). `saysOfWhat`: só com palavras que falam do texto ou de como ele era. Ver [`fastpath.md`](fastpath.md) §3.4.
- `OpenMicrophoneFilter.isSaidToSomebody(_:)` (Core): as palavras são sobre um texto e para alguém da sala.
- `TextPlacement`, `TextSelection` e `ActionStep.textPlacement` (Core): onde o texto digitado entra no campo em foco, em relação ao que já está lá. Só o que o próprio app digitou, ou o que a pessoa pediu para mudar (`instead`), pode dar lugar a outro texto. O ciclo marca. Nunca é decodificado.
- `AccessibilityReader.place(_:in:)` (Platform): põe o cursor ou a seleção no lugar e confere de volta. `nil` quando não há certeza do que ficou selecionado: aí o executor vai para o fim do texto e escreve abaixo. O número da posição não basta: o leitor confere as palavras ao lado do cursor. Quando nada vai ser digitado, a seleção que havia volta.
- `RoutingContext.isInDoubt` (Runtime, 24/12/2026): a rodada pergunta de novo sobre uma fala sem o nome que o modelo ainda não aceitou. Vai sem a imagem da tela, e a primeira linha tem os mesmos 3 s da primeira vez.
- `RoutingContext.plannerHint` (Runtime): o que o ciclo sabe do pedido e a lista da tela não diz. Vai no mesmo bloco do `plannerNote`, sem ligar o raciocínio nem a imagem, porque nada deu errado.
- `ActionExecutionResult.foundItsText` (Runtime): se o texto que servia de referência ainda estava no campo. `typedFrom`: onde o texto começa no campo, quando dá para saber.
- `DirectTextWriting.directTextStream(instruction:rewriting:goingOn:locale:)` (Runtime): o texto refeito, ou só o que vem depois dele. `nil` em quem não sabe fazer isso.
- `KeyOnAButton` (Core), `TargetContext.returnButton` e `TargetContext.dialogOnlyTells` (Core): o botão que uma tecla aperta. `SafetyGate.evaluate` julga a tecla e o clique nele e devolve a resposta mais severa. `KeyOnAButton.clickBeforeTyping` é o clique que vem antes de um texto mandado para um ponto ou um elemento, julgado do mesmo jeito; `nil` num campo de texto. `ComposerNeighborhood.mayHaveAButton(_:)` diz se vale procurar um botão para o Return num campo.
- `SendingPlace.letsSomebodyIn(_:)` (Core) e `UnreadParts` (Runtime): dizem ao `TargetContext.mayDoMoreThanSend` que o diálogo dá acesso a alguém e que uma parte junto do botão não foi lida. Se a leitura da tela foi cortada, ou se algo fora da vista ficou sem ler, o `SafetyStepGate` relê o que está em volta do botão com `SafetyStepGate.init(…readAround:)` (`nil` por padrão, que pergunta quando faltou algo à vista). Para o botão de um campo, relê com qualquer voz.
- `TypedText` (Core): procura num campo um texto que o app digitou, como ele ficou depois das correções do sistema (maiúscula, aspas curvas, travessão, reticências, ponto no lugar de dois espaços, uma palavra corrigida). Uma linha mudada por alguém já é outro texto. `whole(of:with:in:)` junta o pedaço novo ao texto de antes quando não há nada de outra pessoa entre os dois.
- `TextPlacement.instead(of:only:)` (Core): o lugar do texto **da pessoa**, que ela pediu para mudar: o que ela selecionou, ou tudo o que o campo tem. Só o trecho que muda é selecionado. Com outro texto lá, nada é digitado.
- `TextPlacement.atTop`, `.afterSelected`, `.apart` e `.cursor(_:)` (Core): na primeira linha; logo depois do que está selecionado; onde está o cursor, sem colar nas palavras ao lado nem cortar uma delas; e só o cursor, de volta ao lugar. `TextSelection.after`: o que separa o texto novo do que vem depois.
- `TextPlacement.isOfAnother(_:from:in:cursor:)` (Core): se poucas palavras que o app digitou, achadas num campo, são de outra nota: estão em outro lugar, e o cursor não está logo depois delas. Três linhas ou mais, na mesma ordem, já são o texto do app.
- `TextIntent` e `TextChange` (Core): o que o pedido manda fazer com um texto, lido pelo verbo (apagar, encurtar, encurtar só uma parte, traduzir, mudar o jeito, corrigir, acrescentar, dar título), o que uma versão nova deixa de fora, linha a linha ou frase a frase, e o único trecho que muda entre as duas (`difference(from:to:)`, que mantém as aspas, os travessões e as reticências do texto). `fit(_:over:for:said:)`: se o texto novo é a nova versão do velho, outro texto ou uma perda. `isMostly(_:in:)`: se quase todo um texto ainda está em outro, em qualquer ordem. Arrumar as mesmas palavras de outro jeito ("um por linha", "em ordem alfabética") é mudar o jeito. Quando o que saiu é o que a pessoa citou, e o que entrou são palavras dela, nada se perdeu ("já comprei o leite", 24/12/2026). Isso é visto linha por linha e, numa lista dita em linha, item por item: se com o leite sumiu também o café, que ninguém citou, é uma perda, e "tira o leite" segue a mesma regra. `undoing(_:from:in:)` desfaz só o trecho que mudou, onde ele estiver agora; `isStill(_:in:)` diz se um texto ainda é aquele, pela maior parte das palavras e das vizinhas de cada uma. `tellsTheSame(_:as:said:)`: se um texto novo diz o mesmo que o velho, com um terço das palavras e nada de fora.
- `WritingRequest.layout` e `TextLayout` (Core, 24/12/2026): o pedido arruma as mesmas palavras de outro jeito (uma por linha, com marcas, com números, numa linha só, em ordem alfabética, em maiúsculas). `of(_:near:isOwn:)` faz isso sem modelo, ou devolve nil quando as palavras que estão lá não bastam. `near` é onde está o cursor; `isOwn` diz que o texto é do assistente. `fits(_:)` diz se há o que arrumar.
- `ListInText` (Core, 24/12/2026): uma lista de um texto, escrita numa frase ("Compras: arroz, feijão e leite.") ou em linhas. `init(_:near:)` escolhe qual: a do cursor ou, com ele fora de todas, a única que há, se tem marcas, um nome com ":" ou é o texto inteiro. Nil para qualquer outro texto e na dúvida (duas listas e o cursor em nenhuma, itens dentro de itens, uma linha solta no meio das marcas, uma assinatura); `isIn(_:near:)` diz se há uma, certa ou duvidosa. `init(in:at:near:)` é para um trecho que já se sabe que é uma lista: a que o app escreveu. `isHere` diz se o cursor está nela, `place` onde ela está, e `linesOfTheirs(in:around:)` as linhas soltas em que ele está. `adding(_:atTheTop:of:)` põe mais uma coisa nela, no jeito dela, e devolve o texto inteiro, ou nil se ela já está lá (`has(_:)`) ou se o que se diz no começo ou no fim pode valer para todos ("suco de uva, limão e manga"). Numa lista que só vai ser arrumada, `TextChange.loses` e `fit` recusam um texto novo que diga algo a mais, a menos ou diferente, ou que ponha um item embaixo de outro. Quando entra mais uma coisa, o que havia continua lá, no mesmo nível.
- `WritingRequest.added` e `FastPathEngine.addition(in:after:)` (Core, 24/12/2026): o que pôr na lista, como foi dito, se vai no começo, e de que é esse fim ou começo (`Added.whole`: `.text`, `.list` ou nil). `isTalk(_:after:)` diz se a fala sem nome que vem depois só conta alguma coisa. `after` é o pedido anterior: logo depois de pôr algo na lista, ou de arrumar, "e café também" vale sem verbo.
- `TextPlacement.givesWay` (Core, 24/12/2026): o texto que cede o lugar ao novo, ou nil quando o novo só entra ao lado.
- `CalledByName.saysOnlyHow(_:paused:)` (Core, 24/12/2026): o que veio depois do nome só diz como um texto deve ficar. O chamado vale; sem texto para mudar, nem um rascunho à vista, o pedido termina em silêncio.
- `WritingRequest.isOfAPart`, `part` e `addsATitle` (Core): o pedido muda só uma parte do texto, como ele a chama, e se é um título que ainda não está lá.
- `WordsToWrite` (Core): as palavras a escrever, tiradas das que foram ditas. `withoutTheOrder(_:asked:)`: o mesmo para o que um modelo digita.
- `ExistingTextProtection.place(for:over:asked:)` (Runtime): onde entra o que o planejador escreve num campo que já tem texto. `lossReason`, `returnReason` e `refusalReason` chegam ao planejador na nota da rodada seguinte. Quando o próprio modelo selecionou o texto ou mandou um valor para o campo, os dois textos não ficam juntos se o pedido é de refazer, se o novo é um dos textos de antes (`Asked.before`) ou se diz o mesmo que o velho. Num pedido de "volta como estava" (`Asked.goesBack`), um texto que ninguém conhece de antes é recusado (24/12/2026).
- `ActionExecutor` (Runtime, 24/12/2026): num campo de texto, ⌘ ou ⌃ com Home e End viram ⌘↑ e ⌘↓, com ⇧ junto se vier, porque no Mac Home e End só rolam a página. Planilha, lista, página, terminal, Finder e caixa com lista de opções recebem a tecla como veio. Também recebem a caixa vazia (num bate-papo, ⌘↑ ali edita a última mensagem), a célula de uma planilha no navegador e qualquer campo quando o app não responde onde está o foco. O Word e os editores da JetBrains também, porque lá ⌘End move o cursor.
- `WritingPlan.hint(toChange:in:)` (Runtime): a dica do momento para mudar um texto. O texto do campo só vai num pedido sobre ele, e nunca com senha, cartão ou documento.
- `AccessibilityReader.selectedRange(in:holding:)` (Platform): o que está selecionado num campo, sem mexer nele. `nil` quando o app não diz, ou diz outras palavras.
- `StepExecutor.textLeft(of:with:in:allowing:)` e `text(in:)` (Runtime): o que ficou no campo do texto que o app digitou, e tudo o que o campo tem com a seleção (`TextLeft`, `FieldText`). Só na memória, para um pedido sobre aquele texto. `nil` para senha e para campo que não dá para ler.
- `StepExecutor.selectAgain(_:in:)` (Runtime): seleciona de novo, num campo, o que estava selecionado quando ele foi lido (`FieldText`), para o que foi perguntado e não foi feito. Não faz nada se o campo já tem outro texto. Sem implementação, nada muda.
- `DirectTextWriting.directTextStream(instruction:revising:isAgain:locale:)` (Runtime): o texto da pessoa inteiro, só com a mudança pedida. `isAgain`: a resposta anterior deixou parte de fora.
- `RequestHints.datesAsSaid(in:now:calendar:)`, `DirectTextWriter.now` e `calendar` (Runtime): num pedido de texto que cita dia, mês ou hora, vai a data de hoje depois do pedido, com a regra de escrever o dia como a pessoa disse. As instruções fixas não mudam.
- `RecentConversation.Text.start`, `isMoreOfTheLast`, `isOfThePerson` e `isAdded` (Runtime): onde o texto começa no campo, se continua o de antes, se é da pessoa, só com a mudança que ela pediu, e se o modelo o pôs dentro de um texto que já estava lá.
- `RecentConversation.Text.hasTitle` e `belowItsTitle` (Runtime): a primeira linha é o título com que a nota foi pedida, e o que está abaixo dele. Refazer o texto troca só o que está abaixo; quem pede pelo título muda o título.
- `GenerationUsage.wasCut` (Providers): se o texto parou antes do fim, pelo motivo que o provedor informa (`length`, `MAX_TOKENS`, `max_tokens`…). No Gemini, só `STOP` é o fim. `nil` quando ele não informa: só aí a conta de tokens decide, e só para o texto que toma o lugar de outro. `ChatGPTSubscriptionError.cutResponse` diz o mesmo de um provedor que informa o corte como falha.
- `DirectTextCut` (Runtime): o erro que termina um texto incompleto, depois de tudo o que veio dele.
- `StepGate.lineBreaks(typedBy:context:)` e `LineBreakRule` (Runtime): o que é uma quebra de linha num campo, antes de haver um texto para julgar. `isPlain`: Return ali só quebra a linha. `isAsked`: um texto com quebra não é simplesmente digitado, então a pergunta espera o texto inteiro. Não libera nem registra nada. Sem implementação, nenhuma quebra é simples.
- `RiskClassifier.returnOnlyBreaksTheLine(in:policy:)` (Core): a mesma conta da tecla Return apertada ali, sem lista própria.
- `ActionStep.mayBreakTheLine` (Core): o texto pode começar em linha nova. O ciclo marca com `isPlain`; sem a marca, o executor põe um espaço. No texto da pessoa (`instead`), diz se as quebras do trecho que muda podem ser a tecla Return; sem a marca, são Shift+Return, e só num texto que já tem linhas. Nunca é decodificado.
- `ActionStep.typed` (Core): a ação como ela sai. No texto da pessoa, só o trecho que muda, com cada quebra de linha como um espaço, porque nenhuma delas é um Return que possa enviar. É o que a trava conta, pergunta e registra; o texto novo inteiro continua julgado pelo que diz.
- `TextPlacement.back(to:in:)` (Core): seleciona de novo o que estava selecionado, quando uma mudança não chega a ser digitada.
- `ActionExecutionResult.stoppedHalfway` (Runtime): um texto deu lugar a outro, e o novo não pôde ser digitado até o fim, porque o foco ou o app da frente mudou.
- `ExistingTextProtection.lineBreakReason` (Runtime): o motivo de uma mudança recusada porque a quebra de linha dela só entraria por uma tecla que pode enviar. Nada foi tocado.
- `ActionStep.replacement` e `ActionStep.replacedText` (Core): o que o passo tira do campo e o que põe no lugar. É o texto inteiro, ou só o trecho que muda no texto da pessoa. Para a trava, é trocar o que o campo guarda. A pílula mostra os dois (`ConfirmationQuestion.shown`); a voz e o que fica guardado só citam o que entra (`text`), porque o que sai foi lido da tela.
- `ActionStep.takesOnlyItsOwnText` (Core): tudo o que o passo tira do campo é texto que o próprio app escreveu, e o campo ainda o tem. O ciclo marca pelas marcas do texto lembrado (`isOfThePerson`, `isDictated`); nunca é decodificado. No passo que o modelo planeja, a fala também precisa alcançar esse texto (`RecentConversation.mayChange`). Sem a marca, a trava trata o que sai como da pessoa. Vale para `RequestSpeaker.anyone` e, sem suspeita na tela, para `.overheard`.
- `TargetContext.wasCopiedFromByThisRequest` (Core) e `StepGateContext.frontApplicationWasCopiedFromByThisRequest` (Runtime): o último ⌘C deste mesmo pedido foi no app da frente. Quem marca é o ciclo, nunca o modelo, e não é codificado. No Finder, solta o ⌘V que completa a cópia pedida.
- `SensitiveFlow.plainReturn` junto de `.messaging` (Core): o corpo de um e-mail, num app do sistema que se declara de trabalho. O que se escreve vai para pessoas, mas Return só quebra a linha.
- `Transcript.isJudgedRequest` numa conversa em silêncio: `true` nas falas depois da primeira, que a janela aberta julgou. A primeira é da pessoa que apertou o atalho.
- `ItemApplication` e `ItemApplications` (Core): a tabela dos apps que fazem nota, documento, arquivo, planilha e apresentação. No Windows ela é por nome de executável (`windowsStandard`, `makers(of:on:)`, `kinds(madeBy:on:)`, `isMade(_:by:menuItem:isMail:on:)`, `says(_:by:menuItem:isMail:on:)`), na ordem: nota no app de notas aberto ou Bloco de Notas, documento no Word ou LibreOffice e senão Bloco de Notas, planilha no Excel ou LibreOffice, apresentação no PowerPoint ou LibreOffice. Ver [`fastpath.md`](fastpath.md) §3.9.
- `FastPathConfig.windowsAppAliases` e `windowsSystemFolders` (Core): os nomes de costume e as pastas do Windows ("finder" é o Explorador, lembretes são o Microsoft To Do, "abre a lixeira" é `shell:RecycleBinFolder`), lidos só com `system == .windows`. O controlador do Windows delega a tabela de pastas a este dado e soma os nomes aos seus aliases.
- `KnownApplications.isPlayer(_:on:)` (Core): o tocador da pessoa — Spotify, VLC, Media Player/Microsoft.Media.Player, wmplayer, Apple Music, iTunes, Deezer, TIDAL no Windows (`playerExecutableNames`), os bundleIDs no Mac. "Toca X" com um deles na frente fica nele; sem nenhum, abre a busca no navegador, como no Mac.
- `KnownApplications.isSystemApp(_:)` (Core) e `ApplicationDeclaration.isSystemProgram` (AppShell, Runtime): programa do próprio sistema — `com.apple.*` no Mac; no Windows, na pasta do Windows **e** com assinatura da Microsoft (`versailles_win_is_microsoft_signed`, CWinNative), nunca pelo nome: uma cópia de `calc.exe` em Downloads não é, e um programa sem assinatura na pasta também não. A trava não conta conversa nele; sem a declaração, continua perguntando.
- `SafetyContext.locale` (Core), `StepGateContext.locale` (Runtime): o idioma do pedido (`Transcript.locale`). A pergunta de confirmação é feita nele, não no idioma da máquina.
- `NewItemButton.makes(_:label:isMail:)` (Core): se o rótulo de um botão é de criar aquele tipo de item. Lê a frase inteira, e nunca o site.
- `TextPlace` e `FastPathEngine.textPlace(in:)` (Core): um texto que tem o lugar dito ("nas notas", "no Word", "num documento"), com o título, se houver.
- `WritingRequest.pointsAtTheScreen(_:)` (Core): se o texto pedido depende do que está na tela ou guardado em outro lugar.
- `FastPathApplicationResolving.defaultMailApplication()` (Core): o app que a pessoa escolheu para e-mail. `nil` quando o sistema não diz. Nada das mensagens é lido.
- `OpenApplicationsListing` (Runtime) e `SessionCoordinator.Dependencies.openApplications`: os apps abertos, o usado por último primeiro. Sem ele, só contam os instalados.
- `SessionCoordinatorConfiguration.launchedApplicationFrontTimeout` (Runtime): a espera por um app que estava fechado.
- `RouterSessionContext.plannerHint` (Runtime): o `RoutingContext.plannerHint` também na primeira rodada. Um rascunho feito sem ele não serve.
- `RecentConversation.Text.start`, `isMoreOfTheLast` e `isOfThePerson` (Runtime): onde o texto começa no campo, se continua o de antes e se é da pessoa, só com a mudança que ela pediu.
- `ScrollWay` (Core): para onde vai uma rolagem dita em palavra (`down`, `up`, `top`, `bottom`) e quantos pontos ela anda. A linha canônica continua em números.
- `StepScene.targetFrame` (Core): onde estava o elemento do passo, para reconhecer o mesmo controle quando o nome dele muda com o estado (uma caixa marcada).
- `SessionCoordinator.Dependencies.clipboardChanges` (Runtime): quantas vezes algo foi copiado, nunca o quê. Serve para saber se um `cmd+c` copiou mesmo. Sem ele, ninguém duvida da cópia.
- `MenuCommandPressing.pressMenuItem(titledAnyOf:inSubmenuTitledAnyOf:in:timeout:)` (Runtime): o mesmo para um item de um submenu ("Mover e Redimensionar" → "Esquerda"). Quem não implementa responde `notPressed`.
- `ActionExecutor(menuCommand:)` (Runtime): põe a janela na metade da tela pelo item do menu Janela quando o passo é a tecla do macOS para isso (`WindowHalf`). Sem ele, a tecla é enviada.
- `RoutingMetrics.pressedMenuItem` (Runtime): um item de menu já fez o pedido, ou o começo dele. Sem passos a dar, não há o que explicar.
- `TextPlacement.atEnd` (Core): numa linha só dele, depois de tudo o que o campo tem, onde quer que esteja o cursor.
- `FastPathDecision.textPlacement` (Core): onde entra o ditado que disse um lugar antes dos dois-pontos ("embaixo: ligar pro João"). `nil` é onde está o cursor. O roteador copia para o `ActionStep.textPlacement`.
- `AskedDeletion.thing(in:)`, `Kind` e `Thing` (Core): a única coisa que a fala pede para apagar, pelo tipo e pelo nome. `nil` quando é mais de uma, um pedaço de texto ou outro pedido junto. Ver [`fastpath.md`](fastpath.md) §3.10.
- `AskedDeletion.isCommand(_:)` e `isWhereDeletedThingsStay(_:)` (Core): se um comando apaga só o item dele ("lixo", "Mover para o Lixo"), e se um lugar é o das coisas apagadas. Leem palavras, nunca o app.
- `AskedDeletion.isListed(_:by:where:)` e `isKept(by:)` (Core): se uma linha da lista do app pode ser o que a fala pediu, e se o app guarda o que apaga. Saem da mesma tabela pequena, por identificador do app. Num app fora dela, o tipo dito tem de estar no nome da janela, do lugar escolhido ou do comando da linha.
- `AskedDeletion.mayBe(_:_:)` (Core): se um arquivo com esse nome pode ser o que a fala diz que ele é, pela terminação.
- `StepSurroundings.isAmongDeletedItems` (Core): o passo apaga algo que já está no Lixo ou em Apagadas, ou uma linha que diz isso dela mesma, como a de uma busca. Dali nada volta.
- `StepSurroundings.showsWhereDeletedThingsStay` (Core): a janela mostra um lugar desses, e o passo apaga algo fora dele. Só o ciclo marca, e uma tela suspeita desmarca.
- `StepSurroundings.isACellOfATable` (Core): a tecla cai numa célula de uma linha que tem várias, e não na linha inteira. Só vale num app de planilha (`ItemApplications`), e uma tela suspeita desmarca.
- `StepSurroundings.messages` (Core): quantas mensagens vão com a linha de uma conversa do Mail; zero quando ninguém sabe quantas. Só muda o texto da pergunta.
- `AskedDeletion.lineIsTold(in:)`, `saysOnlyWhen(_:)` e `Item.mayChange` (Core): o que diz que uma linha ainda é a mesma em cada app, se um texto é só uma data, e quantos textos da linha podem ter mudado até a hora de apagar.
- `ActionStep.deletedItem` (Core): o item que o passo apaga, para quem executa olhar de novo logo antes. Quem marca é o ciclo, nunca o modelo. Não vai para o JSON, porque tem texto da tela, e só recusa.
- `ItemDeletion` (Runtime): qual item da janela é, o que o app oferece para apagá-lo e se ele saiu da lista. O passo do menu leva o nome `Menu:Delete …` (`AskedDeletion.menuCommand`), e o `ActionExecutor` só aperta o menu se o item julgado ainda for o escolhido. Se não for, o passo volta com `targetChanged`, e nenhum outro caminho é tentado.
- `ItemsToDelete` (Runtime): o que um passo vai apagar, seja quem for que o planejou, e onde isso está em outra leitura da tela.
- `StepExecutor.selection(in:)` (Runtime): o que a própria lista diz que está escolhido nela. Quem não implementa responde `nil`.
- `RoutingContext.chosenName` (Runtime): como a lista chama o arquivo escolhido, quando a leitura da tela esconde esse nome. Serve à gramática e à pergunta na tela. Não vai a modelo, voz, diário nem log.
- `MenuCommandPressing.offersMenuItem(beginningWithAnyOf:in:timeout:)` e `StepExecutor.offersToUndoADeletion(in:)` (Runtime): se o menu do app oferece desfazer o que acabou de apagar. Não apertam nada. Quem não implementa responde `false`.
- `SearchSite.isTold` (Core): se o modelo fica sabendo da página de busca do site. Com `false`, só os comandos locais a usam, e o texto fixo do pedido não cresce.
- `SystemNames` (Core, só dentro do pacote): como a pessoa chama, em cada sistema, o computador, o navegador, os Ajustes, a lixeira e a tecla de confirmar. `SystemNames.on(_:)` dá a tabela de um `HostSystem`. Toda função de texto que muda de um sistema para o outro recebe `on system: HostSystem = .current`, e a frase inteira só é escrita duas vezes quando o sentido muda, não só um nome.
- `KeyCombo.written(on:english:)` e `KeyCombo.typedOnWindows` (Core, só dentro do pacote): o atalho como a pessoa o vê no teclado. A tabela do que o Windows digita é uma só, usada pela pergunta e pelo `WindowsInputDriver`.
- `HostSystem` (Core): de qual sistema uma regra fala, `.mac` ou `.windows`; `.current` é o desta compilação (o Linux, onde só os testes rodam, segue o Mac). O que muda de um para o outro é dado: a regra recebe `on system: HostSystem = .current` e consulta a tabela, e o teste confere os dois em qualquer máquina. `#if os(Windows)` só onde o código não compila no outro.
- `PlatformProviderFactories.decisions` (Runtime): as fábricas dos modelos que decidem (Jev e Gemini), uma cópia para todos os sistemas. Cada app acrescenta as do seu. Ver [`configuracao.md`](configuracao.md) §5.
- `KeyCombo.fromWindows` e `meaning(at:)` (Core): o nome do Mac para um atalho escrito ou dito como no Windows, e o que a tecla faz no lugar em que cai. O passo guarda a tecla pelo nome do Mac (`⌘` é o Ctrl), quem digita usa `typedOnWindows`, e a trava julga pelo `meaning`: `Ctrl+D` no Explorador é apagar, `Alt+←` sai da página. Traduz-se uma vez só por passo: o nome do que uma tecla faz pode ser outra tecla.
- `KeyCombo.mayDelete(on:)` (Core): a tecla que pode apagar, antes de saber onde ela cai: as duas de apagar e, no Windows, o `Ctrl+D`. É ela que faz o Runtime ler a tela por inteiro, conferir de novo o item na hora da tecla e não repetir o passo.
- `FastPathEngine(system:)` e `CommandGrammar(system:)` (Core): de que sistema são as teclas ditas (“aperta delete”, “aperta alt f4”).
- `TargetContext.system` (Core): de que sistema são as teclas, os apps e as janelas do passo; `SafetyStepGate(system:)` diz qual. `ActionStep.read(at:)` dá o passo como as regras o leem ali, para quem olha a tela antes da trava; nunca se passa esse passo ao `SafetyGate`, que lê sozinho.
- `SurfaceClassifier.runs(_:in:of:window:on:)` (Runtime): se o passo roda o que está escrito, como num terminal: a barra de endereço do Explorador e a janela Executar.
