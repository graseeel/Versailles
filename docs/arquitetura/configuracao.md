# Configuração de provedores (BYOK)

**Alvo:** `VersaillesRuntime/Configuration/` · **Data:** 19/12/2026

Este documento descreve o modelo persistido, a validação e a fábrica que montam o `ProviderRegistry` (ver `docs/arquitetura/contratos.md` §5 e `docs/arquitetura/ciclo.md`) a partir das escolhas do usuário, sem gravar nenhuma chave em texto claro no disco.

## 1. Visão geral

```
providers.json (0600, sem chaves)
       │
       ▼
ConfigurationStore ──► ConfigurationValidator (esquema v1, URLs, modelos, varredura anti-chave)
       │
       ▼
ProvidersConfiguration
       │
       ├──► SecretStore (Keychain no app; EnvironmentSecretStore / InMemorySecretStore)
       ├──► HTTPTransport (URLSessionTransport; fakes em teste)
       └──► PlatformProviderFactories (Apple Speech, Jev, Gemini Decision)
       │
       ▼
ProviderFactory.build(...) ──► ProviderBuildResult { registry, registeredIDs, skippedDisabledIDs, issues }
```

## 2. Arquivo `providers.json` (`ProvidersConfiguration`)

- Caminho padrão do app: `~/Library/Application Support/Versailles/providers.json` no macOS; no Linux, `$XDG_CONFIG_HOME/versailles/providers.json` (se `XDG_CONFIG_HOME` for caminho absoluto não vazio) ou `~/.config/versailles/providers.json` (`ConfigurationStore.defaultURL`, via `PortableStorageDirectory`). Os testes injetam um diretório temporário.
- Esquema versionado com `"version": 1` (`ProvidersConfiguration.currentVersion`). Versões desconhecidas são rejeitadas na decodificação com `VersaillesError.unsupported`, sem crash.
- Cada entrada (`ConfiguredProvider`) contém:
  - `id`: `ProviderID` estável;
  - `type`: `jev`, `geminiDecision`, `openAICompatible`, `gemini`, `anthropic`, `openAISpeech`, `apple`, `chatGPTSubscription` ou `claudeCodeSubscription`;
  - `displayName` opcional;
  - `capabilities`: conjunto de `Capability`;
  - `priority`: inteiro (maior prioridade vence no roteamento do `ProviderRegistry`);
  - `enabled`: booleano (assume `true` se omitido em JSON manual);
  - `baseURL`: `URL` opcional;
  - `model`: nome do modelo (nunca vazio);
  - `secretRef`: `SecretRef` opcional — **apenas o nome da referência no `SecretStore`, nunca a chave**;
  - `limits`: `ProviderLimits` opcional (`maxQuestions`, `contextTokens`, `maxOutputTokens`, `timeoutSeconds`);
  - `options`: dicionário `[String: String]` não-secreto (ex.: `httpReferer`, `xTitle`, `apiVersion`, `voice`, `responseFormat`, `sampleRate`, `locales`).

### Presets prontos

| Preset | `id` | `type` | Modelo padrão | `secretRef` | Prioridade |
|---|---|---|---|---|---|
| `ConfiguredProvider.jev()` | `jev` | `jev` | `jev-1.16.0` | `provider.jev.apiKey` | 100 |
| `ConfiguredProvider.geminiDecision()` | `gemini-decision` | `geminiDecision` | `gemini-decision-2` | `provider.gemini.apiKey` | 80 |
| `ConfiguredProvider.anthropic()` | `anthropic` | `anthropic` | `claude-haiku-5-5` | `provider.anthropic.apiKey` | 95 |
| `ConfiguredProvider.openAI()` | `openai` | `openAICompatible` | `gpt-6-luna` | `provider.openai.apiKey` | 90 |
| `ConfiguredProvider.gemini()` | `gemini` | `gemini` | `gemini-3.5-flash-lite` (verificado em 19/12/2026 — `gemini-2.5-flash` aposentado para novos usuários, 404 `NOT_FOUND`) | `provider.gemini.apiKey` | 85 |
| `ConfiguredProvider.openRouter()` | `openrouter` | `openAICompatible` | `anthropic/claude-haiku-5.5` | `provider.openrouter.apiKey` | 80 |
| `ConfiguredProvider.ollama()` | `ollama` | `openAICompatible` | `qwen2.5:7b` | `nil` (local) | 40 (desabilitado) |
| `ConfiguredProvider.lmStudio()` | `lmstudio` | `openAICompatible` | `local-model` | `nil` (local) | 30 (desabilitado) |
| `ConfiguredProvider.appleSpeech()` | `apple-speech` | `apple` | `apple-speech` | `nil` (no dispositivo) | 100 |
| `ConfiguredProvider.openAISpeechToText()` | `openai-stt` | `openAISpeech` | `whisper-1` | `provider.openai.apiKey` | 50 (desabilitado) |
| `ConfiguredProvider.openAITextToSpeech()` | `openai-tts` | `openAISpeech` | `tts-1` | `provider.openai.apiKey` | 50 (desabilitado) |

Fora dos padrões, a tela de adicionar provedor também oferece:

| Preset | `id` | `type` | Modelo padrão | `secretRef` | Prioridade |
|---|---|---|---|---|---|
| `ConfiguredProvider.quebraGalho()` | `quebragalho` | `openAICompatible` | `muse-ember-1.1` | `provider.quebragalho.apiKey` | 85 |
| `ConfiguredProvider.quebraGalhoDecision()` | `quebragalho-decision` | `jev` | `jev-1.14` | `provider.quebragalho.apiKey` | última reserva |
| `ConfiguredProvider.openCodeDecision()` | `opencode-decision` | `jev` | `jev-1.16` | `provider.opencode.apiKey` | última reserva |
| `ConfiguredProvider.openCode()` | `opencode` | `anthropic` ou `openAICompatible`, conforme o modelo | `claude-haiku-5-5` | `provider.opencode.apiKey` | última reserva |
| `ConfiguredProvider.quebraGalhoAnthropic()` | `quebragalho-anthropic` | `anthropic` | `muse-ember-1.1` | `provider.quebragalho-anthropic.apiKey` | 84 |

OpenCode e QuebraGalho usam uma chave só para decidir e escrever (`SharedKeyService`): duas entradas, uma por grupo, com a mesma `secretRef`. Uma entrada só reaproveita uma chave guardada quando o host é o mesmo. A lista de modelos mostra só o que serve ao grupo, pelo que a API declara de cada modelo (`ProviderModelInfo.serves`), e num modelo de texto do OpenCode ela também escolhe o formato (`messages` ou `chat-completions`).

A mesma chave do OpenCode pode ser paga pelo saldo da API ou pela assinatura Go (`OpenCodePlan`). Quem diz qual é usado é o endereço da entrada: o do Go tem `/inference/go/`. O app pergunta o uso do Go com a chave; um 200 é Go, qualquer outra resposta é saldo. A lista é pedida com a chave, porque no Go ela traz só os modelos ligados na conta. O teste da chave é uma decisão no modelo grátis `jev-1.13-free`. Pedidos de texto levam `x-opencode-session`, um UUID novo a cada abertura do app. "Usar outra chave" dá às entradas novas uma `secretRef` própria e não mexe na que já existe.

`ProvidersConfiguration.defaults` reúne Jev 1.16 (decisão padrão), Gemini Decision 2, Anthropic, OpenAI, Gemini, OpenRouter, Ollama, LM Studio e Apple Speech.

## 3. Regras de validação e segurança (`ConfigurationValidator`)

Na leitura (`load` / `decode`) e antes de gravar (`save`):

1. **Nenhuma chave em texto no arquivo:** uma varredura sobre o JSON bruto rejeita campos com nomes proibidos (`apiKey`, `api_key`, `secret`, `token`, `access_token`, `password`, `authorization`, `bearer`, `privateKey` etc.) e valores que pareçam credenciais (`sk-…`, `AIza…`, `ghp_…`, `Bearer …`, JWT, bloco `PRIVATE KEY`, query `api_key=…`). A mensagem de erro indica apenas o caminho JSON e nunca ecoa o valor suspeito.
2. **Política de URL:** apenas `https`, exceto `http` em `localhost` ou `127.0.0.1` para `openAICompatible` (Ollama e LM Studio). Credenciais embutidas (`user:pass@`), `query` e `fragment` em `baseURL` são rejeitados.
3. **Modelo:** não pode ser vazio nem conter apenas espaços. Para `gemini`, após remover eventual prefixo `models/`, precisa ser um segmento único válido de caminho URL (sem `..`, `/`, `\`, `?`, `#` ou whitespace).
4. **Limites e duplicatas:** valores de `limits` precisam ser positivos/finitos quando informados; pares `(effectiveKind, id)` duplicados são rejeitados.

## 4. Persistência atômica (`ConfigurationStore`)

- Cria o diretório pai ausente com permissão `0700`.
- Grava o JSON em um arquivo temporário irmão já criado com `0600`, reaplica `0600` explicitamente (contra `umask`), e troca no destino de forma atômica via `rename(2)` no mesmo diretório (`SecureFileStorage.renameAtomically`; falha lança `VersaillesError.system(operation:code:)` com o `errno`, sem fallback não atômico), reaplicando `0600` no final. A posse do diretório/arquivo é conferida contra o UID efetivo (`geteuid()`), não contra o nome do usuário.
- `loadIfPresent()` devolve `nil` quando o arquivo ainda não existe (útil no onboarding).

## 5. Montagem do registro (`ProviderFactory`)

`ProviderFactory` recebe `SecretStore`, `HTTPTransport` e `PlatformProviderFactories`: `PlatformProviderFactories.decisions` faz `jev` e `geminiDecision`, iguais em todos os sistemas, e o app do Mac acrescenta `appleSpeech` e `appleTextToSpeech`.

- `openAICompatible`, `gemini`, `anthropic` e `openAISpeech` (STT e TTS) são instanciados diretamente usando os conectores de `VersaillesProviders`.
- `chatGPTSubscription` usa a sessão do “Sign in with ChatGPT”, e `claudeCodeSubscription` usa o Claude Code instalado pela pessoa, só depois de ela aceitar o aviso de risco. Nenhum dos dois guarda chave no arquivo.
- `jev`, `geminiDecision` e `apple` usam os closures de `PlatformProviderFactories` (mantendo o `VersaillesRuntime` portátil e desacoplado de frameworks macOS específicas). Sem eles, a entrada fica fora do registro como `missingFactory`: ninguém decide, e a pessoa não vê aviso. Por isso todo app passa `.decisions`.
- **Degradação graciosa:** entradas desabilitadas vão para `skippedDisabledIDs`; entradas sem chave (`missingSecret`), sem fábrica (`missingFactory`), inválidas (`invalidConfiguration`), com erro de `SecretStore` (`secretStoreError`) ou falha na inicialização (`initializationFailed`) ficam fora do registro e aparecem em `issues` sem abortar os demais provedores.
- Mensagens de erro em `ProviderBuildIssue` passam pelo `Redactor` (truncadas em 300 caracteres) e removem o valor literal da chave caso conhecido.

## 6. Como o app usa

1. Carregar `try ConfigurationStore().loadIfPresent() ?? .defaults`.
2. Instanciar `ProviderFactory(secretStore: keychain, transport: transport, platformFactories: .decisions)`, com o que for só daquele sistema.
3. Chamar `let result = await factory.build(configuration: config)`.
4. Entregar `result.registry` ao ciclo do agente e exibir `result.issues` na tela de ajustes (ex.: botão para preencher a chave faltante de `jev` ou `anthropic`).

## 7. Evolução do esquema

Para migrar de `version: 1` para `version: 2`, adicionar o conversor explícito em `ProvidersConfiguration.init(from:)` antes de validar.
