# VersaillesTestHost — app de testes na sessão gráfica (`Aqua`)

**Data:** 19/12/2026 · **Código:** `tools/VersaillesTestHost/` (pacote SwiftPM separado) · **Bundle ID:** `dev.versailles.testhost`

## Por que existe

Sessões remotas (por SSH, por exemplo) rodam fora do bootstrap gráfico (`launchctl managername = Background`) e atribuem o TCC ao processo remoto (como o `sshd-keygen-wrapper`). O macOS nega Acessibilidade, Gravação de Tela e Monitoramento de Entrada nesse contexto. Os spikes `EyesSpike` e `HandsSpike` mostraram isso na prática.

O `VersaillesTestHost.app` resolve sem contornar o TCC:

1. É um `.app` real (`LSUIElement = true`, sem ícone no Dock) instalado em `~/Applications/VersaillesTestHost.app`.
2. É assinado com um **certificado autoassinado persistente** por máquina (sem Apple ID), o que mantém o mesmo *designated requirement* a cada recompilação: as permissões do TCC não se perdem.
3. É carregado por um `LaunchAgent` travado em `LimitLoadToSessionType = Aqua` e `ProcessType = Interactive`.
4. Expõe um socket Unix só do próprio usuário (`~/Library/Application Support/Versailles/testhost.sock`, diretório `0700`, socket `0600`, verificação `getpeereid`).
5. A CLI `versailles-testhost` (linkada em `~/.local/bin/versailles-testhost`) enfileira comandos no app, que os executa como processos filhos (herdando a sessão `Aqua` e a responsabilidade do TCC) e devolve `stdout`, `stderr` e código de saída em streaming, com timeout e fila FIFO.

---

## 1. Arquitetura e segurança

| Componente | Caminho | Função |
|---|---|---|
| Pacote SwiftPM | `tools/VersaillesTestHost/Package.swift` | Alvos `TestHostProtocol`, `VersaillesTestHost` (app) e `versailles-testhost` (CLI) |
| Bundle instalado | `~/Applications/VersaillesTestHost.app` | `Info.plist` com `LSUIElement = true` e `NS*UsageDescription` (Screen Capture, Accessibility, Input Monitoring, Microphone) |
| CLI | `~/.local/bin/versailles-testhost` | Symlink para `VersaillesTestHost.app/Contents/Helpers/versailles-testhost` |
| Socket Unix | `~/Library/Application Support/Versailles/testhost.sock` | Diretório `0700`, socket `0600`, checagem de UID via `getpeereid` |
| Keychain de assinatura | `~/Library/Keychains/versailles-signing.keychain-db` | Certificado `Versailles Local TestHost Signing` (RSA 2048, `codeSigning`, 10 anos) |
| Senha do keychain | `~/.config/versailles/testhost-keychain.password` | Gerada via `openssl rand -base64 32`, `chmod 600`, fora do repositório |
| Allowlist extra | `~/.config/versailles/testhost-allow.txt` | Caminhos extras permitidos (criada com `/usr/bin/true` se não existir) |
| LaunchAgent | `~/Library/LaunchAgents/dev.versailles.testhost.plist` | `LimitLoadToSessionType = Aqua`, `ProcessType = Interactive`, `RunAtLoad = true`, `KeepAlive = true` |
| Logs | `~/Library/Logs/VersaillesTestHost/testhost.log` | Execuções, recusas da allowlist e ciclo de vida (nunca grava env ou segredos) |

### Política de allowlist

Antes de lançar qualquer processo filho, o `JobRunner` resolve o caminho canônico com `realpath` (o que impede escape por symlink ou colisão de prefixo) e só aceita:

1. Binários dentro da raiz do repositório (`TestHostPaths.repoRootURL`). O `install.sh` grava em `VERSAILLES_REPO_ROOT`, no LaunchAgent, a pasta do clone em que ele está (ou a que você puser nessa variável); sem ela, valem `~/Developer/Versailles` e `~/Developer/Projetos/Versailles`.
2. Caminhos exatos listados em `~/.config/versailles/testhost-allow.txt` (ou subdiretórios terminados em `/`). Regras que resolvem para `/` são ignoradas mesmo se estiverem no arquivo.

Qualquer outro caminho é recusado com código `126` e registrado em log (`[WARN] DENIED ...`).

> **Superfície de confiança (desenvolvimento):** o `install.sh` inclui `~/.versailles-build/` na allowlist, para executar testes compilados fora do repositório. Qualquer binário gravado nessa subárvore roda com as permissões TCC do `VersaillesTestHost`. Além disso, um hardlink criado pelo próprio usuário *dentro* de uma área permitida, apontando para um binário externo, passa pela checagem de `realpath`, pois tem o mesmo inode. Isso faz parte do modelo de ameaça local: o mesmo UID já controla o socket.

### Protocolo (NDJSON sobre socket Unix)

- Requisições do cliente:
  - `{"type":"status"}` — respondida imediatamente, mesmo com job em andamento.
  - `{"type":"request_permissions"}` — chama as APIs padrão do macOS (`AXIsProcessTrustedWithOptions`, `CGRequestScreenCaptureAccess`, `CGRequestListenEventAccess`, `CGRequestPostEventAccess`, `AVCaptureDevice.requestAccess(for: .audio)`) para registrar o app nas listas de Ajustes do Sistema. Não aprova nada automaticamente.
  - `{"type":"request_microphone_permission"}` — chama só `AVCaptureDevice.requestAccess(for: .audio)`. É o caminho de `versailles-testhost request-permissions --microphone-only`. A lista de Microfone dos Ajustes do Sistema não tem botão `+`, então esse pedido é o que faz o app aparecer lá. Sem o `NSMicrophoneUsageDescription` no plist, o macOS encerra o processo que usa o microfone.
  - `{"type":"run","executable":"...","arguments":[...],"cwd":"...","timeoutSeconds":120}` — executa na fila FIFO com streaming de `stdout`/`stderr` em base64, timeout (`SIGTERM` → 2 s → `SIGKILL`, exit `124`) e encerramento do filho se o cliente desconectar.

---

## 2. Instalação (um comando por máquina)

```bash
./tools/VersaillesTestHost/install.sh
```

O script é idempotente:

1. Cria o keychain e o certificado autoassinado se ainda não existirem.
2. Cria `~/.config/versailles/testhost-allow.txt` com `/usr/bin/true` somente se faltar (preserva edições).
3. Compila em release (`swift build -c release`).
4. Monta o `.app` em staging, assina o helper e o bundle com requisito designado fixo (`identifier "dev.versailles.testhost" and certificate leaf = H"<sha1>"`) e valida com `codesign --verify --deep --strict`.
5. Instala em `~/Applications/VersaillesTestHost.app` e cria o symlink em `~/.local/bin/versailles-testhost`.
6. Grava e recarrega o LaunchAgent em `gui/$(id -u)/dev.versailles.testhost` (aguarda o `bootout` terminar antes do `bootstrap`, para evitar o erro `5: Input/output error`).
7. Roda `versailles-testhost status` para confirmar que o app subiu em `Aqua`.

Se o `security import` rejeitar o PKCS12 exportado pelo OpenSSL da máquina ("MAC verification failed"), o `setup-signing.sh` refaz a exportação com `-legacy`.

---

## 3. O que foi validado (19/12/2026, macOS 27.3, `arm64`)

- Instalação repetida reutiliza o certificado, e o *designated requirement* fica idêntico antes e depois de recompilar.
- O app sobe em `Aqua` (`spawn type = interactive`), e um filho chamado de um terminal `Background` também roda em `Aqua`.
- `versailles-testhost run -- /usr/bin/true` termina com `0`; um comando fora da allowlist e um escape por symlink são recusados com `126`.
- Com o Microfone concedido, o teste de captura real (`liveCapture`) executa e entrega blocos PCM16 16 kHz mono.

---

## 4. Conceder as permissões

É um passo manual, feito uma vez por máquina, por quem usa o Mac. Agentes não clicam em avisos de permissão, Chaves ou Touch ID (política AB-02).

Primeiro, faça o app aparecer nas listas:

```bash
versailles-testhost request-permissions
```

Depois, em **Ajustes do Sistema → Privacidade e Segurança**, ligue `VersaillesTestHost` em:

| Tela | Cobre | Observação |
|---|---|---|
| **Acessibilidade** | `AXIsProcessTrusted()` e `CGPreflightPostEventAccess()` | Se o app não estiver na lista, use **`+`**, `⌘⇧G`, `~/Applications` |
| **Gravação de Tela e Áudio do Sistema** | `CGPreflightScreenCaptureAccess()` | Se aparecer "Sair e Reabrir", aceite: o LaunchAgent sobe o app de novo |
| **Monitoramento de Entrada** | `CGPreflightListenEventAccess()` e o `CGEvent.tapCreate` do kill switch | Idem |
| **Microfone** | `AVCaptureDevice.authorizationStatus(for: .audio)` | Não há botão `+`; rode `versailles-testhost request-permissions --microphone-only` |

Para confirmar, de qualquer terminal:

```bash
versailles-testhost status
```

```text
  AXIsProcessTrusted():           true
  CGPreflightScreenCaptureAccess: true
  CGPreflightListenEventAccess:   true
  CGPreflightPostEventAccess:     true
  Microphone (AVCaptureDevice):   authorized
  CGEventTap (.cgSession,listen): true
```

O JSON do status traz o microfone em `microphoneAuthorizationStatus` (`authorized`, `denied`, `restricted`, `notDetermined` ou `unknown`).

---

## 5. Uso depois da concessão

Estes comandos podem ser disparados por SSH, sem ninguém na frente do Mac:

```bash
# Confirmar permissões e sessão Aqua
versailles-testhost status

# Spike das mãos (clique, Unicode, Cmd+A, tag, kill switch Esc×2, Calculadora)
swift build --package-path spikes/HandsSpike
versailles-testhost run -- "$(swift build --package-path spikes/HandsSpike --show-bin-path)/hands-spike" all

# Spike dos olhos (captura ScreenCaptureKit + árvore AX)
swift build --package-path spikes/EyesSpike
versailles-testhost run -- "$(swift build --package-path spikes/EyesSpike --show-bin-path)/eyes-spike" all
```

Para um timeout maior, use `versailles-testhost run --timeout 300 -- ...`.

---

## 6. Diagnóstico rápido

```bash
# Estado do LaunchAgent
launchctl print "gui/$(id -u)/dev.versailles.testhost"

# Requisito designado atual (deve ser igual entre recompilações)
codesign -d -r- ~/Applications/VersaillesTestHost.app

# Últimos logs (execuções e recusas da allowlist)
tail -n 30 ~/Library/Logs/VersaillesTestHost/testhost.log

# Reiniciar o app
launchctl kickstart -k "gui/$(id -u)/dev.versailles.testhost"
```
