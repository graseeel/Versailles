# Notas de implementação dos contratos

Data: 19/12/2026. Decisões tomadas onde [`contratos.md`](contratos.md) tinha lacunas, sem alterar o desenho principal.

## Tipos do modelo

- **`DecisionQuestion`** é uma `struct` com `instructions`, `criteria` e o enum aninhado `Kind` (`noul`, `choice`, `score`, `box`). Os campos ficam explícitos e o tipo continua `Hashable`, `Codable` e `Sendable`.
- **Versão do sistema:** `HardwareInfo.osVersion` usa o tipo portátil `OSVersion` (`major`, `minor`, `patch`), em vez de `OperatingSystemVersion`, para manter `Codable`, `Hashable` e `Sendable` no núcleo portátil.
- **`AccessibilityChange`** tem `kind`, `app`, `element` e `at`, com os tipos `treeChanged`, `focusChanged`, `valueChanged`, `windowCreated`, `windowClosed`, `applicationActivated` e `applicationDeactivated`.
- **`HighlightStyle`** é um enum portátil (`outline`, `fill`, `pulse`), sem cor específica de plataforma.
- **Identificadores:** `DisplayID`, `ElementID`, `ProviderID` e `SecretRef` codificam como um único valor JSON (`string` ou número), para fixtures e MCP ficarem legíveis.
- **`Rect.contains`** inclui as bordas máximas, ao contrário da convenção do `CGRect`. Testes e fixtures AX dependem disso.

## Linhas canônicas

- Para os casos sem exemplo em `contratos.md` §3.1, as formas são `move x,y`, `drag x1,y1 x2,y2`, `activate "Nome" bundle-id pid` (ou `-` sem bundle ID), `element-action @id "AXPress"` e `set-value @id "valor"`. O alvo focado é `focused`; elementos são `@id`. Modificadores saem na ordem estável `ctrl+opt+shift+cmd+fn`.
- **Entrada inválida não derruba o processo,** porque ações também vêm do planejador, de JSON e do MCP. `KeyCombo.init` lança `VersaillesError.invalidInput` para tecla desconhecida; `Action` tem `validate() throws`; `line` é um getter que lança; `init?(line:)` devolve `nil`; o `Decodable` falha com `DecodingError.dataCorrupted` (espera negativa, `click` com `count == 0`, URL relativa, chave desconhecida, coordenada não finita).
- O tokenizer preserva se um token estava entre aspas, o que distingue bundle `nil` (`-`) do bundle literal `"-"` e permite `ElementID` vazio ou com espaços.

## Registro de provedores e configuração

- O roteamento do `ProviderRegistry` usa a conformidade de protocolo como critério de tipo; `kind` é só descritivo. Um candidato de maior prioridade que não conforma o protocolo não bloqueia o fallback.
- `register(_:priority:)` registra como habilitado; há também `register(_:priority:enabled:)` e `setEnabled(_:id:kind:)`. Empates de prioridade são resolvidos pela ordem de registro.
- `EnvironmentSecretStore` devolve `nil` para referências fora do mapa documentado; escrever ou remover lança `VersaillesError.unsupported`. `status(for:)` distingue `unmapped`, `missing(variable:)` e `present(variable:)` sem expor o segredo.

## Segredos e HTTP

- `Secret` implementa `CustomReflectable` sem filhos, então `Mirror` e `dump` não expõem o valor.
- `HTTPRequest` e `HTTPResponse` têm `description`, `debugDescription` e `customMirror` redigidos e resumem o corpo como contagem de bytes.
- O `Encodable` de `HTTPRequest` redige os cabeçalhos sensíveis. A codificação perde informação de propósito: uma requisição decodificada não deve ser reenviada. O corpo é preservado para fixtures, então o JSON codificado não é seguro para log quando o corpo tem dados da pessoa.
- O `Redactor` cobre cabeçalhos com `key`, `token`, `secret`, `password`, `auth` e `cookie`, esquemas `Bearer`, `Basic` e `Token`, pares `nome=valor` e campos JSON. A redação de atribuições roda antes da redação de esquemas.
- `URLSessionTransport` usa uma única `URLSession` e um delegado interno, porque `URLSession.bytes(for:)` não existe no `FoundationNetworking` do Linux. `send` devolve status e corpo mesmo fora de 2xx; `stream` termina com `VersaillesError.http`, com preview redigido.
- `StderrLogSink` redige categoria e mensagem e escapa quebras de linha, para uma linha por entrada e sem injeção de entrada falsa.

## Streams, permissões e erros

- `SpeechToTextSession.transcripts` é o único stream da sessão; `finishInput()` encerra só o enunciado atual, e `cancel()` encerra o stream. `AudioInput.level` e `InputDriver.userActivity` são broadcast: cada acesso cria um stream independente.
- `FakeScreenSource` emite quadros com `changeRatio == nil`, porque `nil` significa que a mudança não foi calculada.
- `PermissionStatus.unknown` é fail-closed: quem chama exige `granted` explícito.
- `VersaillesError.system(operation:code:)` leva um rótulo estável e o código do sistema (por exemplo, `keychain.write` e o `OSStatus`), sem segredo nem conteúdo do keychain.

## Guardrail de portabilidade

`scripts/check-portable.sh` procura imports proibidos no texto bruto e numa cópia sem comentários, inclusive depois de `;` ou com o módulo na linha seguinte. Ele também falha com `precondition(`, `preconditionFailure(` ou `fatalError(` nos alvos portáteis; a exceção exige `// portable-allow-trap: <motivo>` na mesma linha ou na de cima. Um falso positivo é preferível a um bypass.

## Compatibilidade

- O alvo mínimo é o macOS 14. O STT da Apple fica atrás de `@available(macOS 26, *)`; antes disso, o registro omite esse provedor.
- Tool calling não faz parte do contrato de `GeneratorProvider` usado pelo planejador, que trabalha só com linhas canônicas.
