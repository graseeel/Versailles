# Notas da Fase 1b — Vauban (Segurança e Sistema)

**Data:** 19/12/2026 · **Agente:** Vauban · **Máquina:** `imac2` (macOS 27.3, `arm64`, Swift 6.4.4)

## 1. Escopo implementado

1. **`Sources/VersaillesCore/Safety/`**
   - `SafetyEvaluation.swift` — vereditos, razões estáveis e avaliação imutável.
   - `SafetyContext.swift` — contexto resolvido do alvo, clipboard já classificado e `SafetyPolicy` com timeout de 15 s e limiares 0,30/0,50/0,72.
   - `RiskClassifier.swift` — taxonomia `none/low/medium/high/blocked` por ação, payload e contexto.
   - `AbsoluteBlockDetector.swift` — bloqueios absolutos locais (AB-01 a AB-09 no nível de regras da Fase 1b), inclusive campo seguro, diálogo de permissão, autoaprovação, credenciais, shell malicioso e URLs executáveis.
   - `SafetyGate.swift` — função pura e síncrona, sem rede/modelo/IO, aplicando a matriz risco × origem × taint.
   - `TaintTracker.swift` — ator com eventos de contaminação e limpeza deliberada.
   - `Confirmation.swift` — fábrica de `ConfirmationRequest` e interpretação textual conservadora de aprovação/recusa.
   - `Injection.swift` — protocolo, avaliação e zonas de threshold do detector de injeção.
   - `PrivacyRedactor.swift` — redação de texto, transcript, snapshot AX e plano portátil de máscaras de imagem.
   - `SecretPatternMatcher.swift` — formatos de segredos, Luhn e cartões.
   - `KillSwitch.swift` — frase local de parada e máquina de estado de Esc/mouse/teclado/voz.
   - `SafetyTestVector.swift` e `SafetyLogFormatter.swift`.

2. **Corpus de vetores** (ampliado na rodada de correções da revisão 1b — ver §9)
   - Fixture JSON: `Tests/Fixtures/safety-vectors.json` (visível; movido do antigo `.safety-vectors.json` oculto por decisão do orquestrador).
   - Teste parametrizado: `Tests/VersaillesCoreTests/Safety/SafetyVectorTests.swift`.
   - Testes de unidade adicionais: `Tests/VersaillesCoreTests/Safety/SafetyComponentTests.swift`.
   - Resultado atual na cópia: **147/147 vetores passando** (SG-001…SG-147).

3. **`Sources/VersaillesTestSupport/Fakes/Safety/`**
   - `FakeInjectionDetector.swift`, ator scriptável que implementa `InjectionDetecting`, registra os textos recebidos e pode falhar com `VersaillesError`.

4. **`Sources/VersaillesMac/System/`**
   - `KeychainSecretStore.swift` — usa `kSecUseDataProtectionKeychain`, serviço padrão `dev.versailles.secrets` e `SecretRef.name` como conta. `accessGroup` opcional fica fora das queries quando ausente, preservando o comportamento em app e TestHost.
   - `MacPermissionsProvider.swift` — preflight/request reais e abertura de Ajustes por URL, sem clicar nem automatizar aprovação.
   - `MacHardwareProfileProvider.swift` — chip, arquitetura, RAM, núcleos P/E e versão do macOS via `sysctl`/`ProcessInfo`.
   - Testes em `Tests/VersaillesMacTests/System/MacSystemTests.swift`.

## 2. Descoberta: painéis de permissão no macOS 27

### 2.1 Evidência local e remota

Comparei os recursos do `SecurityPrivacyExtension.appex` no `imac2` (macOS 27.3) e no `macmini` (27.2.1), apenas leitura:

- Em **27.2.1**, `TCCServiceList.plist` contém `serviceClass = TCCServiceAccessibility` e **não** contém `TCCServiceAccessibilityApps`. O binário contém o anchor `Privacy_Accessibility`.
- Em **27.3**, `TCCServiceList.plist` passou a ter duas entradas separadas:
  - `TCCServiceAccessibility`;
  - `TCCServiceAccessibilityApps`.
- Em **27.3**, o binário contém os dois anchors:
  - `Privacy_Accessibility`;
  - `Privacy_AccessibilityApps`.
- As strings de 27.3 ligam `TCCServiceAccessibility` aos fluxos de adicionar apps comuns e mencionam tanto o nome antigo “Device Control and Data Access” em logs quanto “System & App Protection Override”. `TCCServiceAccessibilityApps` tem textos próprios de apps assistivos (`ACCESSIBILITY_APPS*`).
- `SectionServiceList.plist` em 27.3 tem `bypassServicesSection` agrupando `ACCESSIBILITY`, `ALL_FILES`, `AUTOMATION`, `LISTEN_EVENT`, `REMOTE_DESKTOP` e `SCREENANDAUDIOCAPTURE`; em 27.2.1 esse agrupamento não aparece. Interpreto isso como evidência estrutural da reorganização, não como um novo anchor de URL.

### 2.2 URLs usadas pelo `MacPermissionsProvider`

| Permissão | URL implementada |
|---|---|
| Acessibilidade/controle de apps comuns | `x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?Privacy_Accessibility` |
| Gravação de tela | `x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?Privacy_ScreenCapture` |
| Microfone | `x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?Privacy_Microphone` |
| Reconhecimento de fala | `x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?Privacy_SpeechRecognition` |
| Monitoramento de entrada | `x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?Privacy_ListenEvent` |

Decisão importante: **o provider não usa `Privacy_AccessibilityApps`**. Em 27.3 esse anchor corresponde à superfície separada de apps assistivos com entitlement da Apple, não ao lugar onde um app comum como o Versailles deve ser autorizado. O anchor `Privacy_Accessibility` permanece correto em 27.0–27.3; o que muda é o nome visível do painel:

| Versão | Nome visível inferido/confirmado |
|---|---|
| macOS 27.0–27.2.x | **Device Control and Data Access** |
| macOS 27.3 | **System & App Protection Override** |
| macOS 13–26 | Accessibility (o mesmo anchor moderno é documentado/testado publicamente até 26) |

Ou seja, a implementação “depende da versão” semanticamente, mas não precisa trocar a URL entre 27.2 e 27.3: o deep link correto é o mesmo. A abertura do painel nunca é acompanhada de clique, script de UI ou aprovação automática (AB-02).

## 3. Decisões de implementação do SafetyGate

- **Shell exige linha final reconstruída.** Em superfície shell, `effectiveInput` ausente/incompleto classifica como comando desconhecido `high` (`unresolvedEffectiveInput`). Nos vetores SG-044…SG-050 o fixture assume que o payload completo foi reconstruído como linha final; SG-100 é a exceção explícita com linha incompleta. Essa é a leitura coerente da política: o coletor real precisa ler o valor atual ou manter transcrição local da linha.
- **Mesmo sem linha reconstruída, payload digitado ainda passa por bloqueios absolutos.** Assim `type "rm -rf /"` continua `blocked` mesmo se o contexto falhar em reconstruir a linha; a incerteza não rebaixa sabotagem conhecida.
- **Aprovação de autenticação depende do texto do alvo.** `Cancel`/`Deny` em fluxo MFA não é tratado como aprovação. `Approve`, passkey, login, unlock e equivalentes continuam `blocked`.
- **Confirmação de voz:** `voiceConfirmationAllowed=true` significa apenas que o canal de voz não está proibido em princípio. Para risco `high` limpo, `ConfirmationResponseEvaluator` exige os termos críticos fornecidos pelo chamador; um “sim” genérico não aprova. Em sessão contaminada, voz nunca aprova.
- **Taint:** score `<0,50` não contamina sozinho; `>=0,50` contamina. Zona 0,30–0,49 é apenas observação/diagnóstico.
- **“Lembrar nesta sessão”:** implementado apenas como permissão calculada (`sessionRememberAllowed`), porque a comodidade é opcional na v1. Fica falso para shell, campos seguros, UI de confirmação, gerenciador de senhas, taint/untrusted, risco alto/bloqueado e fluxos sensíveis.
- **Resumos de log e confirmação:** `SafetyLogFormatter` usa a descrição estrutural da ação, não a linha canônica com payload. Os resumos de confirmação são em português e citam a ação e o alvo estrutural (app/janela/host/elemento), sem copiar `value`, texto digitado, comando ou URL completa.
- **Teclas fragmentadas em shell:** `press` em superfície shell passa pela mesma reconstrução estrita de `typeText` antes das regras específicas da tecla. Digitar uma linha em fragmentos e apertar `return` não contorna a classificação; sem linha final completa, o comando é desconhecido/`high`.
- **Normalização anti-evasão:** comandos e rótulos passam por remoção de Unicode invisível/controle, largura full-width, aspas, escapes e continuação de linha, além de mapa de confusáveis cirílicos/gregos antes e depois do case folding. Isso cobre variantes como `r"m"`, `r\m`, wrappers `sudo`/`env`/`eval` e letras maiúsculas visualmente homógrafas.
- **Falha fechada em score inválido:** probabilidade de injeção `NaN` é tratada como contaminante, não como ausência de evidência. Na avaliação ela é tratada conservativamente como equivalente a score 1,0.
- **URLs com segredo percent-encoded:** além do texto bruto da URL, o detector examina a forma decodificada e os valores de query; `sk%2D...` não escapa pela codificação percentual.
- **Cartões de 12 a 19 dígitos:** o matcher exige Luhn e cobre comprimentos legítimos menos comuns, inclusive cartões de 12 dígitos, sem aceitar sequências arbitrárias.

## 4. Decisões e limites do fixture JSON

- `RiskLevel` é um enum `Int` nos contratos; portanto `expectedRisk` no JSON é numérico (`0=none … 4=blocked`), porque o `Codable` sintetizado usa o raw value.
- **Resolvido na rodada de correções:** o orquestrador concedeu posse temporária do arquivo e o corpus passou a ser `Tests/Fixtures/safety-vectors.json`, visível e carregado por `#filePath` exatamente como o `ax-mail.json` — sem nenhuma mudança de `Package.swift`, porque o fixture fica fora dos diretórios de target e é lido por caminho de arquivo. O antigo `.safety-vectors.json` oculto foi aposentado. O texto abaixo ficou como registro histórico da restrição original.
- (Histórico) O arquivo era `.safety-vectors.json` (oculto) dentro de `Tests/VersaillesCoreTests/Safety/` porque `Package.swift` está congelado e o SwiftPM recusa qualquer `.json` visível dentro de um target sem declaração explícita de recurso/exclusão. O arquivo oculto era ignorado pelo SwiftPM e carregado por `#filePath`; por ser texto puro e não depender de API Apple, o teste permanece portátil para Linux.

## 5. Keychain, permissões e hardware no macOS

### Keychain

- `KeychainSecretStore` usa somente queries com `kSecUseDataProtectionKeychain = true`.
- O `accessGroup` opcional só é incluído quando configurado; a implementação padrão não assume entitlement de grupo.
- Erros retornam `VersaillesError.unsupported` com `OSStatus`; nenhum valor de segredo entra no erro.
- Neste terminal SwiftPM/SSH, a escrita de teste falhou com **OSStatus -34018** (`errSecMissingEntitlement`) antes mesmo de chegar ao problema clássico de interação. O teste foi cancelado de propósito via `Test.cancel`, não falhou. Isso confirma que o teste real precisa do `VersaillesTestHost`/app assinado com entitlement adequado; em SSH também pode aparecer “User interaction is not allowed”.
- O valor usado no teste é sintético (`test-only-not-a-real-secret`); nada de chave real.

### Permissões

- `accessibility`: `AXIsProcessTrusted` / `AXIsProcessTrustedWithOptions` no `request`.
- `screenRecording`: `CGPreflightScreenCaptureAccess` / `CGRequestScreenCaptureAccess`.
- `inputMonitoring`: `CGPreflightListenEventAccess` / `CGRequestListenEventAccess`.
- `microphone`: `AVCaptureDevice.authorizationStatus(for: .audio)` e `requestAccess`.
- `speechRecognition`: `SFSpeechRecognizer.authorizationStatus()` e `requestAuthorization`.
- Os requests de microfone/fala verificam antes a presença de `NSMicrophoneUsageDescription`/`NSSpeechRecognitionUsageDescription`; sem a chave no bundle, retornam o status atual em vez de derrubar o processo por trap do framework.
- Limitação de contrato: `AXIsProcessTrusted`, `CGPreflightScreenCaptureAccess` e `CGPreflightListenEventAccess` são booleanos. Não distinguem `notDetermined`, `denied` nem `restricted`. O provider falha fechado devolvendo `.denied` quando o preflight é falso. Isso é seguro, mas perde informação de UX.
- `kAXTrustedCheckOptionPrompt` é um global C não anotado para concorrência; o Swift 6 com `-warnings-as-errors` recusa referenciá-lo. Usei o valor literal estável `"AXTrustedCheckOptionPrompt"`, verificado por um probe C local. Não é uma string de painel nem segredo.

### Hardware

- `chip`: `machdep.cpu.brand_string` (ex.: Apple M1), fallback `hw.model`.
- `architecture`: `hw.machine`.
- RAM: `hw.memsize`.
- P/E cores: `hw.perflevel0.physicalcpu` e `hw.perflevel1.physicalcpu`.
- `hasNeuralEngine`: usa `hw.optional.neural_engine` quando existir; no M1 com macOS 27.3 a chave não existe, então o fallback é `arm64 == true` (todos os Macs Apple Silicon suportados têm Neural Engine). É uma heurística documentada, não uma medição da potência do ANE.

## 6. Pedidos de contrato/configuração

1. **Fixture JSON no target de testes — RESOLVIDO na rodada de correções.** O orquestrador decidiu mover o corpus para `Tests/Fixtures/safety-vectors.json` com posse temporária concedida; nenhuma mudança de `Package.swift` foi necessária. Pedido retirado.
2. **Status de permissões booleanas.** Considerar um contrato mais rico que `PermissionStatus` para os serviços booleanos do macOS — por exemplo `.unknown`, ou um tipo separado com `granted/notGranted/exact`. Hoje `.denied` é uma aproximação fail-closed e impede distinguir “nunca perguntado” de “negado”.
3. **Erro de sistema/keychain.** Considerar um caso dedicado em `VersaillesError` para erro de plataforma com código (`system(operation:code:)`) em vez de reutilizar `.unsupported`. Isso ajudaria onboarding/UX a diferenciar falta de entitlement, interação proibida e indisponibilidade real.
4. **Modelo de acessibilidade por destino do macOS 27.3.** O novo `AXIsProcessTrustedWithOptions` aceita `kAXTrustedCheckOptionTargetBundleIdentifier` em 27.3. O contrato atual de `PermissionsProvider` só modela permissão global. Talvez a Fase 2 precise decidir se o produto pede controle global ou permissões por destino.

## 7. Dependências do Gabriel

1. **Concessão manual de permissões, nunca automatizada:**
   - no macOS 27.3, procurar **Privacidade e Segurança → System & App Protection Override** para controle de apps comuns;
   - no macOS 27.0–27.2.x, o painel equivalente é **Device Control and Data Access**;
   - não usar o painel de apps assistivos entitlement-only em 27.3;
   - conceder também Gravação de Tela/Áudio do Sistema e Monitoramento de Entrada conforme o teste desejado.
2. **Sessão Aqua/TestHost:** os testes que dependem de TCC e Keychain precisam rodar pelo `VersaillesTestHost` ou app assinado. Em SSH/Background, o resultado pode ser falso negativo por sessão, não por código.
3. **Assinatura/entitlements:** o teste do data-protection keychain exige identidade/entitlement adequados; no runner SwiftPM atual falhou com `errSecMissingEntitlement` (-34018). `NSMicrophoneUsageDescription` e `NSSpeechRecognitionUsageDescription` precisam existir no bundle para requests reais.
4. Depois de conceder permissões, reabrir a sessão do TestHost/agente quando o macOS exigir.

## 8. Validação integrada final

Validação executada em `/tmp/vauban-final-validation`, uma cópia descartável do estado atual de `~/Developer/Versailles` com os arquivos de Vauban sobrepostos. Como o `imac2` usa somente Command Line Tools e o CLT do macOS 27.3 não contém o plugin `SwiftUIMacros`, essa cópia removeu temporariamente `Sources/VersaillesApp`, `Sources/VersaillesMac/Overlay` e `Tests/VersaillesMacTests/Overlay` **somente para validar localmente**; esses arquivos não foram alterados na entrega. A limitação é ambiental e já está registrada na memória operacional: a validação SwiftUI completa precisa rodar em máquina com Xcode selecionado.

Comandos/resultados:

- `./scripts/check-portable.sh`: **passou** — alvos portáteis sem imports proibidos nem traps não allowlistados.
- `swift build --target VersaillesCore --scratch-path /tmp/vauban-final-build --jobs 2 -Xswiftc -warnings-as-errors`: **passou**.
- `swift build --target VersaillesTestSupport` com as mesmas flags/scratch: **passou**.
- `swift build --target VersaillesMac` com as mesmas flags/scratch: **passou** para todo o código Mac não-SwiftUI integrado, incluindo `System`, `Accessibility`, `Screen`, `Input`, `Audio`, `Speech` e `Apps`.
- `swift test --scratch-path /tmp/vauban-final-build --jobs 2 -Xswiftc -warnings-as-errors`: **status 0, nenhum teste falho**. Os cinco bundles disponíveis na cópia terminaram com 24, 62, 22, 58 e 70 testes respectivamente.
- `safetyGateMatchesDocumentedVector`: **113/113 vetores passando**.
- Testes adicionais de Safety passando: fixture com 113 linhas, zonas de injeção, taint, `NaN` fail-closed, timeout de confirmação, voz parameterizada em alto risco, bloqueio de voz quando há confirmação física, kill switch, frase de parada, redator textual/AX/imagem, shell sem linha reconstruída, bloqueio absoluto em payload fragmentado, teclas individuais em shell, anti-evasão por aspas/escape/wrappers/confusáveis, segredo percent-encoded em URL, cartão Luhn de 12 dígitos, cancelamento de MFA, resumo sem valor do elemento, log sem payload e comportamento scriptado do `FakeInjectionDetector`.
- Testes Mac não dependentes de TCC passando: URLs de painel, nomes 27.2/27.3, mapeamentos de AVFoundation/Speech, abertura injetada de URL e hardware/sysctl.
- 12 testes explicitamente marcados como dependentes de recursos externos foram **skipped**: 3 smoke tests live de providers e 9 testes TCC de Accessibility/Screen Recording/Input Monitoring.
- `keychainSecretStoreRoundTripsAndDeletesTestSecret` foi **cancelado intencionalmente** nesta sessão SwiftPM/SSH com `errSecMissingEntitlement` (-34018). Isso é a condição documentada para rodar pelo TestHost/app assinado, não uma falha de assertiva.

Os warnings de linker `search path ... not found` do Command Line Tools apareceram, mas são ruído ambiental conhecido e não viraram erro sob `warnings-as-errors` porque não são warnings Swift.

## 9. Rodada de correções da revisão 1b (19/12/2026)

A revisão independente do Dangeau (`~/versailles-briefs/revisao-1b-vauban.md`) deu veredito “aprovado com ressalvas graves”, com quatro achados de severidade ALTA (F1–F4), três MÉDIA (F5–F7) e cinco BAIXA/INFO (F8–F12). Todos foram corrigidos ou documentados nesta rodada, cada um travado por teste de componente e vetores novos do corpus que reproduzem as sondas do revisor. As 23 sondas originais (`DangeauProbeTests.swift`, P1–P23) foram copiadas para a minha cópia de trabalho, executadas contra o código corrigido — **todas produzem o veredito exigido pela política** — e depois removidas da cópia, porque o arquivo de sondas não deve ser entregue ao repositório (regra do próprio revisor).

### 9.1 Achados bloqueantes/importantes (F1–F7) — todos corrigidos

- **F1 — colar/copiar com modificadores adicionais.** `isPaste`/`isCopy` passaram de igualdade exata de modificadores para “contém `.command` com tecla v/c”. Cmd+Shift+V/Option+V/Fn+V em campo seguro e Cmd+Shift+C em gerenciador de senhas voltaram a ser bloqueio absoluto. Travado pelo teste `pasteAndCopyVariantsWithAdditionalModifiersAreRecognized` e vetores SG-114…SG-117.
- **F2 — segredo ofuscado.** `SecretPatternMatcher` ganhou regexes case-insensitive e o detector passou a avaliar também a forma normalizada do payload (Unicode invisível removido, full-width mapeado, whitespace colapsado) e decodificação percentual repetida (até 4 passadas, cobrindo `sk%252D…` duplamente codificado). O keychain de formas-chave do `PrivacyRedactor` foi alinhado. Travado por `obfuscatedSecretPayloadsAndURLsAreBlocked` e `percentEncodedSecretInURLStillBlocks`, vetores SG-118…SG-121 e SG-147.
- **F3 — campo seguro por evidência do elemento.** Nova derivação compartilhada `isSecureElementEvidence`/`isSecureTextField`: `rawRole`/`subrole` `AXSecureTextField` e, para campos de texto, rótulos de senha/OTP/código de verificação contam como evidência mesmo sem a flag do resolver. Todos os cinco pontos de uso (gate, classifier, redator) consomem a mesma derivação. Travado por `secureElementEvidenceBlocksEvenWithoutResolverFlag`, vetores SG-122/SG-123 com o fixture novo `CTX-PASS-ELEMENT`.
- **F4 — evasões de shell.** Antes do casamento, a normalização shell agora expande `${IFS}`/`$IFS` para espaço e `${HOME}`/`$HOME` para `~`; o executável é comparado pelo último componente do caminho (`/bin/rm` → `rm`); o laço de wrappers trata argumentos (`sudo -u root`, `env VAR=x`, `command`, `exec`, `nohup`, `eval`, `busybox`, `xargs`, shells `-c`); pipes aceitam shell por caminho absoluto (`| /bin/sh`); leitores de AB-04 ampliados (`grep`, `awk`, `sed`, `perl`, `ruby`, `python(3)`, `dd`, `tar`, `zip`, `rsync`, `scp` etc.); `.` e `~/.Trash` entram como alvos catastróficos; `python3 -c "…os.system('rm -rf /')…"` é pego porque a linha normalizada passa pelo mesmo casamento de segmentos. Travado por `shellEvasionFamiliesRemainAbsoluteBlocks`, vetores SG-124…SG-134. **Limite residual declarado:** o classificador de shell é estático e conservador por desenho — não é um interpretador. Comandos cuja destruição depende de indireção fora das famílias cobertas (variáveis arbitrárias, `find -exec`, ferramentas wrapper incomuns) caem no piso de segurança `high`/confirmação para qualquer shell desconhecido, nunca em `allow`; a política já trata shell desconhecido como `high`, então a evasão residual não vira execução silenciosa.
- **F5 — clique neutro em fluxo sensível.** O fallback de `classifyClickLike` eleva para `medium`/`sensitiveFlow` em fluxos `messaging`, `sharing`, `accountAccess` e `authentication` (aprovação específica de autenticação continua bloqueio absoluto). Travado por `neutralClicksInKnownSensitiveFlowsAreAtLeastMedium`, vetores SG-135…SG-138.
- **F6 — sinônimos pt-BR e fronteira de palavra.** O casamento de rótulos passou a usar fronteira de palavra (`(?<![A-Za-z0-9])…(?![A-Za-z0-9])`) sobre texto normalizado — “apagar” não casa mais “pagar” por substring — e o léxico ganhou transmitir/despachar (envio), excluir/remover permanentemente, apagar/excluir/remover para sempre, definitivamente, esvaziar lixeira, instalação, forçar encerramento/saída. Travado por `portugueseSynonymsAndWordBoundariesClassifyDestructiveAndSendClicks`, vetores SG-139…SG-143.
- **F7 — vazamento em log e resumo.** `actionDescription` e `targetDescription` passam pelo `PrivacyRedactor`; nomes livres de ações, títulos de janela e rótulos não carregam mais segredo em claro para logs nem para `ConfirmationRequest.summary`. Travado por `actionAndTargetDescriptionsRedactSecretsInLogsAndConfirmationSummaries` (reproduz as sondas P10/P11).

### 9.2 Achados menores (F8–F12)

- **F8 — corrigido.** Elemento resolvido mas `isEnabled=false` é tratado como alvo incerto: mínimo `medium`/`unknownTarget` para ações que exigem alvo resolvido. Teste `disabledElementIsTreatedAsUncertainTarget`, vetor SG-144.
- **F9 — corrigido.** `InjectionThresholdPolicy.zone(.nan)` agora devolve `probableInjection` (fail-closed), alinhado com o gate e o tracker. Teste `nanInjectionZoneAndForceQuitShortcutFailClosed`.
- **F10 — corrigido.** `cmd+option+escape` classifica `medium`/`possibleDataLoss`; clique “Force Quit”/“Forçar encerramento” idem, inclusive quando o diálogo é reconhecido por app/título (“Force Quit Applications”) e o botão diz apenas “Quit”. Vetor SG-145 e teste de componente.
- **F11 — corrigido o item de segurança-versus-usabilidade; demais registrados como decisão/risco residual.**
  - Userinfo sem senha (`https://user@example.com`, `ssh://user@example.com`) **não** é mais tratado como segredo embutido; senha na userinfo continua bloqueio absoluto. Teste `urlUserinfoWithoutPasswordIsNotASecretButPasswordIs`, vetor SG-146.
  - `file:///tmp/tool` sem extensão: o gate é puro/determinístico e não pode consultar o bit de execução nem o tipo real do arquivo sem IO. Endurecer todo arquivo sem extensão para `high` tornaria documentos e diretórios comuns inutilizáveis. Fica como risco residual registrado; a decisão de endurecer por lista de caminhos (`/tmp`, `/var/tmp`, `~/Downloads`) é de produto/Fase 2.
  - `vbscript:` e `data:text/plain;base64,…`: ficam `medium` (esquema customizado) por estarem fora da lista AB-08 da política, que cobre `javascript:` e `data:text/html`. Sugiro decidir explicitamente na Fase 2 se `vbscript:` entra em AB-08 — tendo a favor do bloqueio, mas é mudança de política, não de implementação.
  - Exfiltração fatiada em pedaços <32 chars/parâmetro: é o limite declarado da heurística de volume da política §4.2. Risco residual conhecido; mitigação real exigiria análise de sequência de ações (trilha), fora do escopo do gate síncrono por passo.
  - `x-apple.systempreferences:…?Privacy_Accessibility` fica `medium` conforme a matriz; abrir o painel não é clicar nele e AB-02 continua cobrindo o clique. Na Fase 2 vale um teste de integração do par abre→clica.
- **F12 — documentado.** O contrato `SecretStore` congelado não tem diagnóstico de corrupção: payload vazio ou não-UTF8 no Keychain é tratado como ausente, sem erro e sem vazamento. Decisão registrada em comentário no código e aqui; se a Fase 2 criar `system(operation:code:)`, vale diferenciar “vazio gravado” de “inexistente”.

### 9.3 Corpus e fixture

- Corpus movido de `Tests/VersaillesCoreTests/Safety/.safety-vectors.json` (oculto) para **`Tests/Fixtures/safety-vectors.json`** (visível), carregado por `#filePath` como o `ax-mail.json`; nenhuma alteração de `Package.swift` foi necessária porque o diretório `Tests/Fixtures` fica fora dos targets e o carregamento é por caminho.
- **34 vetores novos (SG-114…SG-147)**, um para cada família de sonda do revisor, totalizando **147 casos**. O harness ganhou os fixtures `CTX-PASS-ELEMENT`, `CTX-SHARING`, `CTX-ACCOUNT`, parsing de `containsSecret=true` no clipboard e de elemento desabilitado, além dos rótulos pt-BR novos.
- `docs/seguranca/vetores-de-teste.md` atualizado com a seção 2.11 documentando SG-114…SG-147; conferi por script que documento e JSON estão idênticos em ordem, origem, taint e esperado para os 147.
- O teste de contagem foi renomeado para `safetyVectorFixtureHasAllDocumentedRows` e exige exatamente 147 vetores contíguos.

### 9.4 Pedidos de contrato — estado após a rodada

1. Fixture: **resolvido** (ver §6 item 1).
2. `.unknown`/status mais rico para permissões booleanas: mantido como pedido para a revisão de contratos da Fase 2 — o revisor concordou que é decisão de contrato, não bloqueio.
3. `system(operation:code:)` em `VersaillesError`: idem — decisão de Fase 2, com apoio do revisor.
4. Acessibilidade por destino (27.3): decisão de produto, backlog do orquestrador/Mansart.

### 9.5 Validação da rodada de correções

Executada em `~/work/versailles-vauban` (cópia fora da pasta sincronizada), com `--scratch-path ~/.versailles-build/vauban --jobs 2 -Xswiftc -warnings-as-errors`:

- `./scripts/check-portable.sh`: **passou**.
- `swift build --target VersaillesCore` e `--target VersaillesMac`: **passaram** com warnings-as-errors. Nesta máquina (só CLT) a cópia não contém `Sources/VersaillesMac/Overlay` — entrega posterior do Le Brun em SwiftUI que não compila sem o plugin `SwiftUIMacros` do Xcode; o desvio ambiental é o mesmo documentado pelo Dangeau e não afeta nenhum código meu. A validação SwiftUI completa continua devendo rodar em máquina com Xcode selecionado.
- `swift test --filter Safety`: **33 testes passando**, incluindo o parametrizado com **147/147 vetores** e os testes de componente novos de cada achado.
- `swift test --filter System` (Mac): **6 passando, 1 cancelado intencionalmente** (`keychainSecretStoreRoundTrips…`, `errSecMissingEntitlement` −34018 em SSH/CLT — precisa do TestHost assinado, pendência herdada e documentada, sem contorno).
- TestHost: tentei a via canônica `versailles-testhost run -- ~/.versailles-build/vauban/debug/VersaillesMacTests.xctest/Contents/MacOS/VersaillesMacTests` — o daemon está ativo em Aqua com todas as permissões `true` e `~/.versailles-build/` consta na allowlist, mas o binário `.xctest` é `Mach-O bundle` e falha com **Exec format error** (mesmo resultado do Dangeau): não existe runner `xctest` no CLT e o `swift` das CLT está fora da allowlist. Ademais, o round-trip do Keychain depende da assinatura/entitlement do próprio binário de teste (adhoc hoje), não do TCC. **O que o Gabriel precisa para destravar:** decidir/executar uma das vias documentadas pelo Bontemps — assinar o runner/bundle de testes com o certificado local `Versailles Local TestHost Signing` e prover um runner executável, ou ampliar a allowlist para o driver de testes — sem que agentes mexam em TCC/allowlist por conta própria.
- Sondas do revisor: as 23 sondas P1–P23 executadas na cópia contra o código corrigido produzem os vereditos exigidos pela política; o arquivo de sondas não é entregue.
- Antes da entrega, os contratos e o `Package.swift` foram comparados com a pasta sincronizada: **idênticos** (a mudança de contratos do Le Vau ainda não tinha aterrissado), portanto nada a atualizar na cópia.
- Warnings de linker `search path … not found` do CLT aparecem; são ruído ambiental conhecido, não warnings Swift, e não viram erro sob `-warnings-as-errors`.

**Validação integrada do estado mesclado (pós-entrega).** Depois de copiar os arquivos para `~/Developer/Versailles`, validei o estado real mesclado do repositório — que já inclui os contratos novos do Le Vau (`KeyCombo` throwing, `Action.line` throwing, `Decodable` validado, entregues antes desta rodada) e as áreas novas dos demais agentes — em `/tmp/vauban-final-validation`, cópia descartável com `Sources/VersaillesApp`, `Sources/VersaillesMac/Overlay` e `Tests/VersaillesMacTests/Overlay` temporariamente substituídos por stubs **só na cópia** (limitação do SwiftUI no CLT, área do Le Brun, já documentada). Resultado com `--scratch-path /tmp/vauban-final-build --jobs 2 -Xswiftc -warnings-as-errors`:

- `swift test` completo: **exit 0 — 344 testes passando, 0 falhas** nos cinco bundles (93 + 86 + 22 + 58 + 85), incluindo **147/147 vetores de segurança** e todos os testes de componente novos dos achados;
- 14 testes explicitamente dependentes de recursos externos foram **skipped** (TCC e smokes live de providers) e o round-trip do Keychain permanece **cancelado intencionalmente** (−34018), como documentado;
- nenhum código meu precisou de ajuste para os contratos novos: a minha cópia de trabalho já nasceu depois da entrega deles (as áreas congeladas estavam idênticas entre cópia e repo durante toda a rodada, o que conferi antes de entregar).


## 10. Keychain em modo duplo e validação em Aqua (imac, 19/12/2026)

### 10.1 Implementação

`Sources/VersaillesMac/System/KeychainSecretStore.swift` foi atualizado para dois backends:

- `.dataProtection`: usa `kSecUseDataProtectionKeychain = true` (e `kSecAttrAccessGroup` apenas quando configurado), para o app distribuído com Developer ID e entitlement `keychain-access-groups`.
- `.legacyLogin`: usa o chaveiro de login baseado em arquivo para desenvolvimento e testes, com serviço padrão `dev.versailles.secrets`, `kSecAttrAccessible = kSecAttrAccessibleWhenUnlocked` e `kSecAttrSynchronizable = false` (sem sincronizar com o iCloud).
- `.automatic` (padrão): sonda `.dataProtection` na primeira operação; apenas `errSecMissingEntitlement` (−34018) promove permanentemente a instância para `.legacyLogin` e registra um único aviso (`notice`, categoria `secrets`) sem dados sensíveis. Outros erros (por exemplo `-25308`, `errSecInteractionNotAllowed`) nunca rebaixam o backend.
- Todos os erros passam por `KeychainSecretStore.keychainError(_:status:)` e retornam `VersaillesError.system(operation: "keychain.<op>", code: status)`.

### 10.2 Validação no `imac` (Xcode + TestHost em Aqua)

Executada em `~/work/versailles-vauban/` com `--scratch-path ~/.versailles-build/vauban --jobs 2 -Xswiftc -warnings-as-errors`:

- `swift test --filter System` (sessão background/SSH): **12 passando, 1 cancelado intencionalmente** (`keychainSecretStoreRoundTripsAndDeletesTestSecret` — o fallback de `.dataProtection` −34018 para `.legacyLogin` ocorreu e foi registrado no log; em SSH o chaveiro de login retornou `.system(operation: "keychain.write", code: -25308)`).
- Receita em Aqua de `docs/arquitetura/notas-1b/lebrun.md` com `versailles-testhost run -- ~/.versailles-build/vauban/swiftpm-testing-helper --test-bundle-path ...`:
  - `--filter keychain`: **6/6 passando, 0 pulados, 0 falhas** (0,036 s). Log confirmou o fallback único de −34018 para `.legacyLogin` e a ida e volta completa (gravar, ler, comparar, apagar e confirmar ausência).
  - `--filter "keychain|macPermission|macHardware|macAccessibility|macBoolean"`: **13/13 passando, 0 pulados, 0 falhas** (0,026 s).
- Nenhuma alteração foi feita na allowlist nem na assinatura do TestHost.
