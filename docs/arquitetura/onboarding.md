# Lógica do onboarding (portátil)

**Autor:** Racine · **Alvo:** `VersaillesRuntime/Onboarding/` · **Data:** 19/12/2026

Este documento descreve a máquina de estados portátil (`OnboardingFlow`), a recomendação de voz no estilo Soto (`SpeechRecommendation`), o catálogo de textos (`OnboardingStrings`, em `pt-BR` e `en`) e a persistência do progresso (`OnboardingStateStore`). A tela do Le Brun apenas lê os descritores e dispara as ações.

## 1. Fluxo de passos (`OnboardingStep`)

| Ordem | Passo | Opcional? | Critério de conclusão |
|---|---|---|---|
| 1 | `welcome` | Não | Usuário confirma a explicação do app e do modelo de segurança (Esc×2, voz, mouse e confirmação para risco). |
| 2 | `permissions` | Não | Permissões mínimas concedidas: `accessibility`, `screenRecording` e `inputMonitoring`. `microphone` e `speechRecognition` são recomendadas, mas não bloqueiam o uso só por texto. |
| 3 | `voice` | Sim | Usuário escolhe um motor de STT disponível (`appleSpeech` ou `cloudBYOK`) ou pula por enquanto. |
| 4 | `providers` | Sim* | Chave de decisão presente (Jev 1.16 como padrão) **ou** ativação explícita do modo local (`fastPathOnlyMode`). Geradores de texto são opcionais. |
| 5 | `shortcutAndDemo` | Não | Atalho global não vazio e teste seguro concluído (ex.: `"abre a Calculadora"` / `"open Calculator"`). |
| 6 | `completed` | — | Estado final. |

\* Obrigatório ter uma chave de decisão **ou** escolher o modo FastPath somente local (pular o passo `providers` liga `fastPathOnlyMode = true` automaticamente).

## 2. Permissões e nomes de painel por versão do macOS

Regras alinhadas com as notas do Vauban e do Le Nôtre (`docs/arquitetura/notas-1b/vauban.md` e `lenotre.md`):

- **Nunca aprova sozinho:** `refreshPermissions()` consulta apenas `PermissionsProvider.status(_:)`. `openSystemSettings(for:)` é acionado somente por clique explícito do usuário em `"Abrir Ajustes"` / `"Open Settings"`.
- **Revalidação ao voltar ao primeiro plano:** o app deve chamar `refreshPermissions()` sempre que retornar ao foco (`didBecomeActive`).
- **Texto conforme versão do sistema (`OnboardingStrings.permissionPanelName`):**

| Versão do macOS | Nome em `pt-BR` | Nome em `en` | Serviços afetados |
|---|---|---|---|
| **27.3+** | **Ignorar Proteção do Sistema e dos Apps** | **System & App Protection Override** | Acessibilidade, Gravação de Tela e Monitoramento de Entrada |
| **27.0 – 27.2.x** | **Controle de Dispositivo e Acesso a Dados** | **Device Control and Data Access** | Acessibilidade |
| **≤ 26** | **Acessibilidade** | **Accessibility** | Acessibilidade |

Para Microfone e Reconhecimento de Fala o nome do painel permanece o próprio nome da permissão em todas as versões.

## 3. Recomendação de voz estilo Soto (`SpeechRecommendation`)

`SpeechRecommendation.recommend(for:locale:)` recebe `HardwareInfo` (via `HardwareProfileProvider`) e aplica uma regra determinística e sem rede:

| Condição | Recomendação | Detalhe |
|---|---|---|
| **macOS 26+** (`osName` contém `mac`/`darwin` e `osVersion.major >= 26`) | **`appleSpeech`** | Integrado via `SpeechAnalyzer`: sem chave de API, sem servidor e sem download. |
| **macOS < 26** (ou outra plataforma) | **`cloudBYOK`** | Alternativa disponível hoje usando chave OpenAI-compatible do usuário. |
| **`parakeetLocal`** | Sempre listado como **`em breve` / `coming soon`** (`isAvailableNow = false`) | Não selecionável ainda (`selectSpeechEngine` lança `VersaillesError.unsupported`). Exibe nota de adequação ao hardware. |

### Regra de nota de hardware para o Parakeet local

- **Apple Silicon (`arm64` + `hasNeuralEngine`) com ≥ 16 GB de RAM:** indicado como ótimo encaixe para o chip atual.
- **Apple Silicon (`arm64` + `hasNeuralEngine`) com 8–15 GB de RAM:** compatível, preferindo modo compacto.
- **Sem Neural Engine ou < 8 GB de RAM:** sinaliza que exige Apple Silicon com Neural Engine e pelo menos 8 GB.

## 4. Provedores, chaves e "Testar conexão"

- O passo `providers` usa `Jev 1.16` como decisão padrão (`provider.jev.apiKey`) e permite geradores opcionais.
- `saveAPIKey(_:for:isDecisionProvider:)` grava a chave **diretamente no `SecretStore`** — nunca em `providers.json` nem em `onboarding.json`.
- `saveProvidersConfiguration(_:)` delega ao `ConfigurationStore` (validação + gravação atômica `0600`).
- `testConnection(configuration:)` monta o `ProviderRegistry` via `ProviderFactory` e chama `OnboardingConnectionTester` injetável. O tester padrão é 100% offline: verifica se há provedor de decisão ou gerador pronto no registro e, se não houver, reporta o primeiro problema (`missingSecret`, `missingFactory`, etc.). Nenhuma chamada de rede acontece nos testes.

## 5. Persistência e retomada (`OnboardingStateStore`)

- Arquivo padrão: `~/Library/Application Support/Versailles/onboarding.json` no macOS; no Linux, `$XDG_CONFIG_HOME/versailles/onboarding.json` ou `~/.config/versailles/onboarding.json` (injetável em testes; resolução em `PortableStorageDirectory`, compartilhada com a configuração).
- Versionado (`"version": 1`; versão desconhecida lança `VersaillesError.unsupported`).
- Gravação atômica com permissão `0600` (diretório pai criado com `0700`).
- Nenhum segredo é gravado no estado — apenas passo atual, passos concluídos/pulados, idioma, status das permissões, motor de voz escolhido, `fastPathOnlyMode`, `configuredDecisionKeyPresent`, atalho global e último resultado do teste de conexão.
- Para retomar no lançamento do app, basta chamar `try await flow.restoreIfPresent()`.

## 6. Textos (`OnboardingStrings`)

Catálogo simples e curto em `pt-BR` e `en`, sem jargão técnico desnecessário, cobrindo títulos, descrições, rótulos de botão, motivos de permissão em uma frase, nomes de painel por versão do macOS, badges de voz e comando de demonstração (`"abre a Calculadora"` / `"open Calculator"`).
