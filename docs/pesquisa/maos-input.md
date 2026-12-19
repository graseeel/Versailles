# Mãos e input no macOS — sondagem de permissões, `CGEvent` e kill switch

**Data:** 19/12/2026 · **Agente:** Bontemps · **Máquina:** `imac` (macOS 27.3 build `26C62`, `arm64`) · **Swift:** 6.4 (`swiftlang-6.4.0.34.1`, modo Swift 6) · **Código:** `spikes/HandsSpike/` (pacote SwiftPM separado; o pacote raiz não foi tocado) · **Dados brutos:** `~/versailles-data/bontemps/hands-spike-results.json`

## Resumo executivo e veredito

**Veredito: `BLOCKED_BY_TCC_OR_SESSION` (bloqueado neste terminal remoto; spike pronto e compilando sem avisos).**

A sondagem passiva rodou sem contornar o TCC e confirmou **duas barreiras independentes** nesta sessão remota do `imac`:

1. **Sessão desanexada do Aqua (`launchctl managername` = `Background`).** Embora `cpcom` esteja logado no console físico (`CGSessionCopyCurrentDictionary()` devolveu `kCGSessionOnConsoleKey = true` e `kCGSessionLoginDoneKey = true`), o processo do agente nasceu sob o gerenciador `Background` via `relay.js` do Elyra Remote, fora do bootstrap gráfico Aqua.
2. **Nenhuma permissão TCC concedida** ao processo responsável da cadeia atual: Acessibilidade (`AXIsProcessTrusted() = false`), PostEvent (`CGPreflightPostEventAccess() = false`) e Monitoramento de Entrada (`CGPreflightListenEventAccess() = false`). A criação real de um `CGEvent.tapCreate` em modo `.listenOnly` retornou `nil` tanto em `.cgSessionEventTap` quanto em `.cghidEventTap`.

O pacote `spikes/HandsSpike/` compila limpo em Swift 6 estrito (**0 erros, 0 avisos**) e implementa toda a suíte de medição restrita exclusivamente à própria janela AppKit (`Versailles HandsSpike`), pronta para o Gabriel rodar localmente no console Aqua assim que conceder as permissões.

---

## 1. Resultados da sondagem de permissões

Execução realizada em `2026-12-19T04:45:57.783Z` via `swift run --package-path spikes/HandsSpike hands-spike all --json ~/versailles-data/bontemps/hands-spike-results.json`:

| Verificação | API / comando | Resultado | Significado prático |
|---|---|---|---|
| Versão do SO | `sw_vers` / `ProcessInfo` | macOS `27.3.0` (`26C62`, `arm64`) | Apple Silicon |
| Gerenciador `launchctl` | `launchctl managername` | `Background` | Fora da sessão gráfica Aqua |
| Sessão no console | `CGSessionCopyCurrentDictionary()` → `kCGSessionOnConsoleKey` | `true` | Existe sessão gráfica logada (`cpcom`) |
| Login concluído | `CGSessionCopyCurrentDictionary()` → `kCGSessionLoginDoneKey` | `true` | Usuário já concluiu login no console |
| Acessibilidade | `AXIsProcessTrusted()` | `false` | Sem permissão de Acessibilidade / controle de UI |
| Postar `CGEvent` | `CGPreflightPostEventAccess()` | `false` | Sem permissão para injetar mouse/teclado |
| Escutar eventos | `CGPreflightListenEventAccess()` | `false` | Sem permissão de Monitoramento de Entrada |
| Tap real (`.cgSessionEventTap`) | `CGEvent.tapCreate(..., options: .listenOnly, ...)` | `false` (`nil`) | Não foi possível criar o event tap só de escuta |
| Tap real (`.cghidEventTap`) | `CGEvent.tapCreate(..., options: .listenOnly, ...)` | `false` (`nil`) | Não foi possível criar o event tap HID só de escuta |

> **Conformidade:** nenhum comando tocou em `TCC.db`, `tccutil reset`, SIP ou perfis de configuração. A sondagem usou apenas APIs de leitura (`AXIsProcessTrusted`, `CGPreflightPostEventAccess`, `CGPreflightListenEventAccess` e `CGEvent.tapCreate` em modo `.listenOnly`, sem chamar `CGRequest*` nem abrir diálogos do sistema).

---

## 2. Cadeia de processos e processo responsável para o TCC

Cadeia coletada com `ps -ww -o pid=,ppid=,uid=,user=,args=` durante a execução do `hands-spike`:

| PID | PPID | Usuário | Assinatura (`codesign`) | Processo / comando (resumido) |
|---:|---:|---|---|---|
| `1` | `0` | `root` | binário do sistema | `/sbin/launchd` |
| `52462` | `1` | `cpcom` | binário do sistema | `/bin/sh -c cd '~/.elyra-remote/relay-0.1.0+f27aa2668332' && ... nohup '/opt/homebrew/bin/node' relay.js --detached ... &` |
| `52464` | `52462` | `cpcom` | **ad-hoc**, `Info.plist=not bound`, sem `TeamIdentifier` | `/opt/homebrew/bin/node relay.js --detached ...` → `/opt/homebrew/Cellar/node/26.15.0/bin/node` |
| `7704` | `52464` | `cpcom` | binário do sistema | `/bin/zsh -l` |
| `7707` | `7704` | `cpcom` | Developer ID: `Google LLC (EQHXZ8M8AV)`, hardened runtime | `~/.local/bin/agy --gemini_dir=... --model gemini-helium-high ...` |
| `16191` | `7707` | `cpcom` | ad-hoc (build local Debug) | `spikes/HandsSpike/.build/out/Products/Debug/hands-spike all --json ...` |

### Leitura para o TCC

- Na execução **remota atual**, a raiz não-sistema da árvore é o `node` do Homebrew (`/opt/homebrew/Cellar/node/26.15.0/bin/node`), lançado em `Background` pelo `launchd` via `/bin/sh` (`relay.js`). Esse binário é **ad-hoc** e reside em um caminho versionado do Cellar (`26.15.0`): qualquer `brew upgrade node` invalida a identidade/assinatura para o TCC.
- Na execução **local pelo console** (Terminal, iTerm2, Ghostty etc.), o processo responsável para o TCC passa a ser o **app de terminal** que lançar o `swift run`, já dentro da sessão gráfica `Aqua`.
- Na execução **em produção** (`VersaillesApp.app`), o processo responsável será o próprio bundle `.app` assinado (Developer ID ou certificado estável), sem depender de permissão no terminal nem no `node`.

---

## 3. O que o Gabriel precisa liberar no `imac` (prós e contras)

Existem três caminhos possíveis para rodar o spike (e preparar a Fase 1b):

| Opção | Onde liberar | Prós | Contras |
|---|---|---|---|
| **A. Rodar localmente no Terminal.app (recomendada para o spike)** | *Ajustes do Sistema → Privacidade e Segurança →* **Acessibilidade** e **Monitoramento de Entrada**: habilitar `Terminal.app` (ou o terminal usado pelo Gabriel) | Roda dentro da sessão `Aqua` real; binário assinado pela Apple (estável entre updates); não dá poder de input ao `relay.js`/agentes remotos; fácil revogar depois do spike | Qualquer comando digitado naquele terminal herda as mesmas permissões enquanto estiver habilitado; não habilita automação remota pelos agentes |
| **B. Liberar `/opt/homebrew/Cellar/node/26.15.0/bin/node` (ou o terminal remoto)** | Mesmos dois painéis de Privacidade e Segurança | Permitiria testar a partir de uma sessão ligada ao relay se estivesse no bootstrap Aqua | **Não recomendado:** `node` é ad-hoc, muda de hash/caminho a cada `brew upgrade`, concede controle global de teclado/mouse a qualquer script Node lançado pelo relay e **ainda assim** não resolve `launchctl managername = Background` |
| **C. Empacotar `hands-spike` / `VersaillesApp` como `.app` assinado (solução da Fase 1b/2)** | Liberar apenas o app `Versailles.app` em **Acessibilidade** e **Monitoramento de Entrada** | Menor privilégio possível (só o Versailles recebe acesso); identidade estável com assinatura Developer ID / certificado local; funciona igual para o usuário final | Requer assinatura estável (trabalho do Mansart) e ainda precisa rodar na sessão Aqua do usuário |

**Nota sobre `PostEvent` × `Acessibilidade`:** no macOS, habilitar **Acessibilidade** cobre `AXIsProcessTrusted()` e também permite postar `CGEvent` (`CGPreflightPostEventAccess()`), enquanto **Monitoramento de Entrada** é necessário para o `CGEvent.tapCreate` só de escuta (`CGPreflightListenEventAccess()`), usado para distinguir eventos marcados vs. não marcados e detectar o kill switch (`Esc × 2` em `1 s`).

---

## 4. O que o spike implementa e mede quando houver permissão

O pacote `spikes/HandsSpike/` foi desenhado com travas rígidas de segurança para o `imac` real:

- **Janela própria isolada:** abre apenas uma janela AppKit (`Versailles HandsSpike`, 460×220) com um rótulo de status, um `NSButton` (`Test Click Target`) e um `NSTextField` customizado (`SpikeTextField`, que ignora `cancelOperation` para que os testes de `Esc` não encerrem o foco nem fechem a janela).
- **Guarda de foco antes de cada evento:** `assertFrontmostAndKey` verifica `NSWorkspace.shared.frontmostApplication?.processIdentifier == getpid()`, `NSApp.keyWindow === window` e `window.isVisible`. Se qualquer condição falhar, aborta imediatamente (`SpikeAbort.focusLost`).
- **Teto de tempo:** interrompe se a injeção passar de `60 s`.
- **Sem atalhos globais:** nunca envia `Cmd+Q`, `Cmd+Tab`, `Cmd+Espaço` etc. O único atalho enviado é `Cmd+A`, com o campo próprio como *first responder* dentro da própria *key window*.
- **Coordenadas:** converte explicitamente AppKit (origem no canto inferior esquerdo da tela principal) para coordenadas globais do `CGEvent` (origem no canto superior esquerdo da tela principal: `cgY = primaryScreen.frame.maxY - appKitY`) e valida que o ponto está dentro do retângulo da própria janela.
- **Tag fixa de origem (inspirada no Freefall `EVENT_TAG = 0x05C7_D1FE`):** usa `eventSourceUserData = 0x5645_5253_0000_0001` (ASCII `"VERS"` + versão, evitando colisão se o Freefall estiver rodando no mesmo Mac) em `CGEventSource(stateID: .privateState)`.
- **Fechamento garantido:** encerra o tap e fecha a janela em bloco `defer` ao fim da execução.

### Bateria de medições (pendente de permissão/sessão Aqua)

| Experimento | Parâmetros | Métricas coletadas | Status nesta execução |
|---|---|---|---|
| Mover e clicar no botão | 5 repetições dentro da janela própria | `move→action`, `down→action`, `up→action` (min, mediana, p95, máx.) + carimbo do tap | Aguardando permissão/Aqua |
| Digitação Unicode (`CGEvent`) | 3 repetições de `"Olá, Versailles — ação 123"` | duração, chars/s, igualdade exata e byte-a-byte UTF-8 (acentos e travessão `—`) | Aguardando permissão/Aqua |
| `Cmd+A` no campo de texto | 3 repetições | taxa de sucesso, tamanho selecionado, latência post → seleção completa | Aguardando permissão/Aqua |
| Distinção por `eventSourceUserData` | tap `.listenOnly` em `.cgSessionEventTap` | eventos do agente vistos como marcados vs. `Esc` sintéticos sem tag vistos como usuário | Aguardando permissão/Aqua |
| Kill switch (`Esc × 2` em `1 s`) | 2 negativos (`Esc` marcado; `Esc` sem tag com intervalo `1,15 s`) + 1 positivo (`Esc` sem tag com intervalo `~200 ms`) | rejeição dos negativos, disparo do positivo, latência `post(2º Esc)→callback` e `tapReceive→callback` | Aguardando permissão/Aqua |
| `NSWorkspace` abrir Calculadora (opcional) | mede abertura até `frontmostApplication == com.apple.calculator`; só fecha se o próprio teste a abriu | `launch→frontmost` (ms), encerramento limpo | Não executado em `Background` (pronto via subcomando `calculator` ou dentro de `all`) |

---

## 5. Arquitetura de `spikes/HandsSpike/`

| Arquivo | Responsabilidade |
|---|---|
| `Package.swift` | Pacote SwiftPM independente (`swift-tools-version: 6.0`, macOS 14+), executável `hands-spike` |
| `Sources/HandsSpike/PermissionProbe.swift` | Sondagem passiva TCC, `CGSession`, `launchctl managername`, teste real de tap `.listenOnly` e cadeia de pais via `ps` |
| `Sources/HandsSpike/KillSwitchDetector.swift` | Classificação de origem por `eventSourceUserData` e detector thread-safe de `Esc × 2` em `1 s` (só usuário, sem auto-repeat) |
| `Sources/HandsSpike/EventTapMonitor.swift` | Tap `.listenOnly` em thread dedicada com `CFRunLoop`, reativação automática em timeout e contadores com `OSAllocatedUnfairLock` |
| `Sources/HandsSpike/TestWindowController.swift` | Janela AppKit própria, conversão AppKit → CG, guarda de foco/tempo e `pumpRunLoop` |
| `Sources/HandsSpike/InputBenchmark.swift` | Execução das medições de clique, digitação Unicode, `Cmd+A`, tag e kill switch |
| `Sources/HandsSpike/CalculatorBenchmark.swift` | Teste opcional e inofensivo de abertura e fechamento da Calculadora via `NSWorkspace` |
| `Sources/HandsSpike/Report.swift` | Estruturas `Codable` / `Sendable`, estatísticas (min/mediana/p95/máx.) e constantes compartilhadas |
| `Sources/HandsSpike/main.swift` | CLI com subcomandos `probe`, `input`, `calculator`, `window`, `all` e flags `--json`, `--skip-calculator`, `--prompt` |

---

## 6. Lista de verificação para o Gabriel (no `imac`)

1. No `imac`, abra o **Terminal.app** (sessão gráfica normal).
2. Abra **Ajustes do Sistema → Privacidade e Segurança → Acessibilidade** e habilite **Terminal** (ou o app de terminal que usar).
3. Abra **Ajustes do Sistema → Privacidade e Segurança → Monitoramento de Entrada** e habilite o mesmo app de terminal.
4. Se o macOS pedir para encerrar e reabrir o Terminal, reabra-o para a nova concessão valer.
5. Rode no Terminal:

   ```bash
   cd ~/Developer/Versailles
   swift run --package-path spikes/HandsSpike hands-spike all --json ~/versailles-data/bontemps/hands-spike-results.json
   ```

6. Observe que a janela `Versailles HandsSpike` abre sozinha, executa clique, digitação, `Cmd+A`, validação de tag e kill switch (tudo em poucos segundos), fecha a janela e mede a Calculadora (`--skip-calculator` se preferir pular). **Não mexa no mouse nem no teclado durante esses ~5 segundos** para não disparar a guarda de foco.
7. Confirme no relatório final que:
   - `Verdict: PASS`
   - `allExactMatch=true` para `"Olá, Versailles — ação 123"`
   - `distinguishedCleanly=true`
   - `taggedDoubleEscIgnored=true`, `slowUntaggedDoubleEscIgnored=true` e `fastUntaggedDoubleEscTriggered=true`
8. *(Opcional)* Se não quiser manter a permissão no Terminal depois da medição, desabilite **Terminal** em **Acessibilidade** e **Monitoramento de Entrada**.

## 7. Como reproduzir (e subcomandos úteis)

```bash
# Somente compilação (funciona mesmo sem permissão)
swift build --package-path spikes/HandsSpike

# Somente sondagem passiva (funciona via terminal remoto)
swift run --package-path spikes/HandsSpike hands-spike probe --json ~/versailles-data/bontemps/probe.json

# Execução completa (requer sessão Aqua + Acessibilidade + Monitoramento de Entrada)
swift run --package-path spikes/HandsSpike hands-spike all

# Somente abrir a janela de teste manualmente
swift run --package-path spikes/HandsSpike hands-spike window

# Somente medir abertura e fechamento da Calculadora
swift run --package-path spikes/HandsSpike hands-spike calculator

# Pular a Calculadora dentro do `all`
swift run --package-path spikes/HandsSpike hands-spike all --skip-calculator
```

## 8. Lições para a Fase 1b (`InputDriver` e `ApplicationController`)

1. **Separar permissão de execução de permissão de escuta:** `InputDriver.execute(_:)` exige Acessibilidade/PostEvent, enquanto `userActivity` (kill switch por `Esc × 2` e detecção de mouse/teclado da pessoa) exige Monitoramento de Entrada (`CGEventTap`). Se faltar apenas Monitoramento de Entrada, o driver deve degradar informando claramente a permissão ausente (`VersaillesError.permissionDenied(.inputMonitoring)`).
2. **Detectar sessão `Background`:** em execução headless/remota, `CGSessionCopyCurrentDictionary()` pode retornar `onConsole = true` mesmo com `launchctl managername = Background`. Vale verificar a criação real do `CGEventTap` em vez de confiar só nos preflights.
3. **Identidade estável para TCC:** na Fase 1b/2, evitar que o app dependa de `node` ou terminal com permissão — `Versailles.app` deve ter assinatura estável própria.
4. **Reaproveitar o padrão `agentEventTag`:** usar `eventSourceUserData` com tag fixa de 64 bits (`0x5645_5253_0000_0001` no spike) em `CGEventSource(stateID: .privateState)` e filtrar `isAutoRepeat` no detector de `Esc × 2`.
5. **Reativação automática do tap:** o macOS pode desativar um `CGEventTap` com `.tapDisabledByTimeout` ou `.tapDisabledByUserInput`; o callback deve sempre reabilitá-lo imediatamente e ser livre de bloqueios.
