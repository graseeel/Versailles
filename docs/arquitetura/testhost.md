# VersaillesTestHost — app de testes na sessão gráfica (`Aqua`)

**Data:** 19/12/2026 · **Autor:** Bontemps · **Código:** `tools/VersaillesTestHost/` (pacote SwiftPM separado; o pacote raiz não foi tocado) · **Bundle ID:** `dev.versailles.testhost`

## Por que existe

Os spikes de olhos (`EyesSpike`) e mãos (`HandsSpike`) provaram que sessões remotas (SSH ou Elyra) rodam fora do bootstrap gráfico (`launchctl managername = Background`) e atribuem o TCC ao processo remoto (`sshd-keygen-wrapper` ou `node relay.js`). O macOS nega Acessibilidade, Gravação de Tela e Monitoramento de Entrada nesse contexto.

O `VersaillesTestHost.app` resolve isso de forma limpa e sem contornar o TCC:

1. É um `.app` real (`LSUIElement = true`, sem ícone no Dock) instalado em `~/Applications/VersaillesTestHost.app`.
2. Assinado com um **certificado autoassinado persistente** por máquina (sem Apple ID, sem login), garantindo o mesmo *designated requirement* a cada rebuild — as permissões do TCC não se perdem ao recompilar.
3. Carregado por um `LaunchAgent` travado em `LimitLoadToSessionType = Aqua` e `ProcessType = Interactive`.
4. Expõe um socket Unix só do próprio usuário (`~/Library/Application Support/Versailles/testhost.sock`, diretório `0700`, socket `0600`, verificação `getpeereid`).
5. O CLI `versailles-testhost` (linkado em `~/.local/bin/versailles-testhost`) enfileira comandos no app, que os executa como processos filhos (herdando a sessão `Aqua` e a responsabilidade do TCC) e devolve `stdout`, `stderr` e código de saída em streaming, com timeout e fila FIFO.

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
| Logs | `~/Library/Logs/VersaillesTestHost/testhost.log` | Execuções, recusas da allowlist e ciclo de vida (nunca grava env/segredos) |

### Política de allowlist

Antes de lançar qualquer processo filho, o `JobRunner` resolve o caminho canônico com `realpath` (impedindo escape via symlink ou colisão de prefixo) e só aceita:

1. Binários executáveis dentro da raiz sincronizada do repositório (spikes, testes, `.build`): `~/Developer/Versailles/` nas máquinas remotas e `~/Developer/Projetos/Versailles/` no Mac do Gabriel — `TestHostPaths.repoRootURL` detecta os dois layouts, preferindo o remoto quando ambos existem.
2. Caminhos exatos listados em `~/.config/versailles/testhost-allow.txt` (ou subdiretórios terminados em `/`). Regras que resolvem para `/` são ignoradas mesmo se inseridas no arquivo.

Qualquer outro caminho é recusado com código `126` e registrado em log (`[WARN] DENIED ...`).

> **Superfície de confiança (desenvolvimento):** o `install.sh` inclui `~/.versailles-build/` na allowlist (`chmod 600`) para permitir executar testes compilados fora do repositório sincronizado. Qualquer binário gravado nessa subárvore (por agentes ou scripts do próprio usuário) roda com as permissões TCC do `VersaillesTestHost`. Além disso, hardlinks criados pelo próprio usuário *dentro* de uma área permitida apontando para um binário externo passam pela checagem de `realpath`, pois têm o mesmo inode — faz parte do modelo de ameaça local (mesmo UID já controla o socket via `getpeereid`).

### Protocolo (NDJSON sobre socket Unix)

- Requisições do cliente:
  - `{"type":"status"}` — respondida imediatamente, mesmo com job em andamento.
  - `{"type":"request_permissions"}` — chama as APIs padrão do macOS (`AXIsProcessTrustedWithOptions`, `CGRequestScreenCaptureAccess`, `CGRequestListenEventAccess`, `CGRequestPostEventAccess`, `AVCaptureDevice.requestAccess(for: .audio)`) para registrar o app nas listas de Ajustes do Sistema (não aprova nada automaticamente).
  - `{"type":"request_microphone_permission"}` — chama só `AVCaptureDevice.requestAccess(for: .audio)`, disparando apenas o aviso de Microfone. É o caminho do CLI `versailles-testhost request-permissions --microphone-only`, para não abrir os outros avisos. Como a lista de Microfone dos Ajustes do Sistema não tem botão `+`, esse pedido é o que faz o app aparecer lá (e, com o `NSMicrophoneUsageDescription` no plist, o macOS não mata o processo que usa o microfone).
  - `{"type":"run","executable":"...","arguments":[...],"cwd":"...","timeoutSeconds":120}` — executa na fila FIFO com streaming de `stdout`/`stderr` em base64, timeout (`SIGTERM` → 2 s → `SIGKILL`, exit `124`) e encerramento do filho se o cliente desconectar.

---

## 2. Instalação (1 comando por máquina)

```bash
./tools/VersaillesTestHost/install.sh
```

O script é idempotente:
1. Cria o keychain e o certificado autoassinado se ainda não existirem (reutiliza nas próximas execuções).
2. Cria `~/.config/versailles/testhost-allow.txt` com `/usr/bin/true` somente se faltar (preserva edições).
3. Compila em release (`swift build -c release`).
4. Monta o `.app` em staging, assina helper e bundle com requisito designado fixo (`identifier "dev.versailles.testhost" and certificate leaf = H"<sha1>"`) e valida com `codesign --verify --deep --strict`.
5. Instala em `~/Applications/VersaillesTestHost.app` e cria o symlink em `~/.local/bin/versailles-testhost`.
6. Grava e (re)carrega o LaunchAgent em `gui/$(id -u)/dev.versailles.testhost` (aguarda o `bootout` terminar antes do `bootstrap` para evitar erro `5: Input/output error`).
7. Roda `versailles-testhost status` para confirmar que o app subiu em `Aqua`.

---

## 3. Validação executada no `imac` (antes da concessão do Gabriel)

Ambiente: `imac` · macOS `27.3.0` (`arm64`) · UID `501` (`cpcom`) · Swift `6.4` release (0 erros, 0 avisos).

| Verificação | Resultado | Detalhe |
|---|---|---|
| `install.sh` (1ª execução) | **PASS** | Criou keychain, certificado, `.app`, LaunchAgent e subiu em `Aqua` |
| `install.sh` (2ª e 3ª execuções / idempotência) | **PASS** | Reutilizou o certificado existente e recarregou o LaunchAgent sem erros |
| `codesign -d -r-` antes × depois do rebuild | **PASS** | Idêntico: `designated => identifier "dev.versailles.testhost" and certificate leaf = H"00d7d5c53c125ccd4b4c3ec7ec43fa60e386907c"` |
| `launchctl print gui/501/dev.versailles.testhost` | **PASS** | `state = running`, `domain = gui/501`, `spawn type = interactive (4)` |
| `versailles-testhost status` | **PASS** | `Bundle ID: dev.versailles.testhost`, `launchctl manager: Aqua`, `onConsole/loginDone: true / true`, todas as 4 permissões `false` (esperado antes da concessão) |
| Permissões de arquivos | **PASS** | senha `-rw-------`, dir do socket `drwx------`, socket `srw-------` |
| `versailles-testhost run -- /usr/bin/true` | **PASS** | Exit `0`, duração `5,8 ms` |
| Comando fora da allowlist (`/usr/bin/id`) | **PASS** | Recusado com exit `126` e registrado em `testhost.log` |
| Escape via symlink (`escape-link -> /usr/bin/id`) | **PASS** | Recusado com exit `126` após `realpath` |
| Herança de sessão `Aqua` no filho (`hands-spike probe`) | **PASS** | `PID 57867 -> PPID 57678 (VersaillesTestHost)` reportou `launchctl manager: Aqua` mesmo chamado do terminal remoto `Background` |

Snapshot salvo em `~/versailles-data/bontemps/testhost-status.json`.

### Status das máquinas remotas

A partir do `imac`, o SSH não interativo (`BatchMode=yes`) não tem chave autorizada para as outras duas máquinas:

| Máquina | Alvo SSH | Status | Ação |
|---|---|---|---|
| `imac` | local | **Instalado e validado** | Falta apenas o Gabriel liberar as 3 permissões |
| `macmini` | `laboratorio1@laboratorios-mac-mini` | `Permission denied (publickey,password,keyboard-interactive)` | Rodar `./tools/VersaillesTestHost/install.sh` na própria máquina (quando o sync/repo estiver lá) |
| `imac2` | `cpcom@cpcom-2` | `Permission denied (publickey,password,keyboard-interactive)` | Rodar `./tools/VersaillesTestHost/install.sh` na própria máquina (quando o sync/repo estiver lá) |

---

## 4. Passo a passo para o Gabriel (via Compartilhamento de Tela)

Repita uma única vez em cada máquina (**`imac`**, **`macmini`** e **`imac2`**).

> **Observação:** no `macmini` e no `imac2`, rode antes `./tools/VersaillesTestHost/install.sh` no terminal local (ou por SSH com senha) dentro de `~/Developer/Versailles`.

### Passo 0 — Fazer o app aparecer nas listas

No terminal (pode ser por SSH):

```bash
versailles-testhost request-permissions
```

*(Opcional: se preferir não rodar o comando, basta clicar no botão **`+`** em cada tela abaixo e escolher `~/Applications/VersaillesTestHost.app`. Exceção: a tela de **Microfone** não tem botão `+` — lá é preciso rodar `versailles-testhost request-permissions --microphone-only` (ou o `request-permissions` completo) para o app aparecer na lista. Se o aviso de permissão aparecer, clique em **Permitir**; nenhum agente clica em avisos de permissão, Chaves ou Touch ID (política AB-02.)*

### Tela 1 — Acessibilidade

1. Abra o menu **Apple () → Ajustes do Sistema…**.
   *(Print mental: janela lateral esquerda com ícones coloridos; procure o ícone azul de cadeado/mão **Privacidade e Segurança**.)*
2. Clique em **Privacidade e Segurança** → **Acessibilidade**.
   *(Print mental: lista branca com toggles à direita de cada app; no canto inferior esquerdo da lista ficam os botões **`+`** e **`–`**.)*
3. Se `VersaillesTestHost` já estiver na lista (após `request-permissions`), ligue o **toggle** para azul/ativado.
4. Se não estiver, clique em **`+`**, pressione **`⌘⇧G`** na janela do Finder, digite `~/Applications`, selecione **`VersaillesTestHost.app`** e clique em **Abrir**. Confirme com Touch ID ou senha.

*(Cobre `AXIsProcessTrusted()` e `CGPreflightPostEventAccess()`.)*

### Tela 2 — Gravação de Tela e Áudio do Sistema

1. Volte em **Privacidade e Segurança** → **Gravação de Tela e Áudio do Sistema** (em versões mais antigas: **Gravação de Tela**).
   *(Print mental: duas seções ou lista única de apps com toggles à direita e botões **`+`** / **`–`** embaixo.)*
2. Ligue o toggle de **`VersaillesTestHost`** (ou adicione via **`+`** → `⌘⇧G` → `~/Applications/VersaillesTestHost.app`).
3. Se o macOS mostrar o botão **"Sair e Reabrir"**, clique nele (o LaunchAgent tem `KeepAlive = true` e volta sozinho na sessão `Aqua`).

*(Cobre `CGPreflightScreenCaptureAccess()`.)*

### Tela 3 — Monitoramento de Entrada

1. Volte em **Privacidade e Segurança** → **Monitoramento de Entrada**.
   *(Print mental: lista de apps com toggles à direita e botões **`+`** / **`–`** embaixo.)*
2. Ligue o toggle de **`VersaillesTestHost`** (ou adicione via **`+`** → `~/Applications/VersaillesTestHost.app`).
3. Se o macOS pedir **"Sair e Reabrir"**, confirme.

*(Cobre `CGPreflightListenEventAccess()` e o `CGEvent.tapCreate` do kill switch.)*

### Tela 4 — Microfone

1. Volte em **Privacidade e Segurança** → **Microfone**.
   *(Print mental: lista de apps com toggles à direita; **não há botão `+`** nesta tela — o app só aparece depois de um pedido de permissão ter sido disparado a ele.)*
2. Se `VersaillesTestHost` ainda não estiver na lista, rode antes, de qualquer terminal:

   ```bash
   versailles-testhost request-permissions --microphone-only
   ```

   O macOS mostra o aviso padrão ("`VersaillesTestHost` gostaria de acessar o microfone"); clique em **Permitir** — ou ligue o toggle na lista, se ela já trouxer o app. Sem o `NSMicrophoneUsageDescription` no `Info.plist` (já incluído), o macOS encerraria o processo ao tentar usar o microfone.
3. Confira o estado final com `versailles-testhost status`: a linha do microfone deve mostrar `authorized` (o JSON traz o mesmo valor em `microphoneAuthorizationStatus`: `authorized`, `denied`, `restricted`, `notDetermined` ou `unknown`).

*(Cobre `AVCaptureDevice.authorizationStatus(for: .audio) == .authorized` dentro do processo TestHost — é o que habilita os testes de captura de microfone real, como o `liveCapture`.)*

### Passo 5 — Confirmar

De qualquer terminal (inclusive SSH):

```bash
versailles-testhost status
```

Os campos abaixo devem aparecer como **`true`** — e o Microfone como **`authorized`**:

```text
  AXIsProcessTrusted():           true
  CGPreflightScreenCaptureAccess: true
  CGPreflightListenEventAccess:   true
  CGPreflightPostEventAccess:     true
  Microphone (AVCaptureDevice):   authorized
  CGEventTap (.cgSession,listen): true
```

---

## 5. Comandos prontos depois da concessão

Estes comandos podem ser disparados **diretamente por SSH**, sem ninguém na frente do Mac:

```bash
# Confirmar permissões e sessão Aqua
versailles-testhost status

# Pedir só a permissão de Microfone (sem abrir os outros avisos)
versailles-testhost request-permissions --microphone-only

# Spike das mãos (clique, Unicode, Cmd+A, tag, kill switch Esc×2, Calculadora)
swift build --package-path spikes/HandsSpike
versailles-testhost run -- "$(swift build --package-path spikes/HandsSpike --show-bin-path)/hands-spike" all --json ~/versailles-data/bontemps/hands-spike-results.json

# Spike dos olhos (captura ScreenCaptureKit + árvore AX)
swift build --package-path spikes/EyesSpike
versailles-testhost run -- "$(swift build --package-path spikes/EyesSpike --show-bin-path)/eyes-spike" all
```

*(Nota: se o `hands-spike` ou o `eyes-spike` precisarem rodar com timeout maior, use `versailles-testhost run --timeout 300 -- ...`.)*

---

## 6. Diagnóstico rápido

```bash
# Estado do LaunchAgent
launchctl print "gui/$(id -u)/dev.versailles.testhost"

# Requisito designado atual (deve ser igual entre rebuilds)
codesign -d -r- ~/Applications/VersaillesTestHost.app

# Últimos logs (execuções e recusas da allowlist)
tail -n 30 ~/Library/Logs/VersaillesTestHost/testhost.log

# Reiniciar o app
launchctl kickstart -k "gui/$(id -u)/dev.versailles.testhost"
```

---

## 7. Atualização — Rodada 2 (Couperin, 19/12/2026): Microfone no TestHost

O teste de microfone real (`RequiresTCCTests.liveCapture`) só executa com Microfone concedido ao processo do TestHost, e ninguém pedia essa permissão. Nesta rodada:

- `NSMicrophoneUsageDescription` (em inglês, como os demais) no `Info.plist` do bundle — sem essa chave, o macOS mata o processo que usa o microfone;
- status do Microfone via `AVCaptureDevice.authorizationStatus(for: .audio)` no `TestHostStatus` (campo `microphoneAuthorizationStatus` no JSON; linha `Microphone (AVCaptureDevice):` na saída do CLI) e no `PermissionChecker.currentStatus`;
- pedido de Microfone (`AVCaptureDevice.requestAccess(for: .audio)`) dentro de `requestAllPermissions()` e, isolado, em `requestMicrophonePermission()`, exposto pelo novo tipo `request_microphone_permission` do protocolo e pela opção de CLI `versailles-testhost request-permissions --microphone-only`. O pedido só dispara o aviso padrão do macOS — nunca aprova nada;
- `TestHostPaths.repoRootURL` passa a detectar a raiz sincronizada: `~/Developer/Versailles/` (remotas) ou `~/Developer/Projetos/Versailles/` (Mac do Gabriel), preferindo o layout remoto quando ambos existem;
- `setup-signing.sh`: se o PKCS12 exportado pelo OpenSSL da máquina for rejeitado pelo `security import` ("MAC verification failed"), a exportação é refeita com `-legacy` e importada em seguida. Nas remotas, que reusam a identidade existente, esse caminho não executa;
- o requisito designado de assinatura **não mudou de forma**: continua `identifier "dev.versailles.testhost" and certificate leaf = H"<sha1 do certificado persistente da máquina>"`, para as permissões não se perderem ao recompilar.

Testes do pacote (`Tests/TestHostProtocolTests/MicrophonePermissionTests.swift`, 5 novos): nomes dos status de microfone, presença do `NSMicrophoneUsageDescription` no plist, ida e volta do novo tipo de requisição, campo `microphoneAuthorizationStatus` no JSON do status e detecção da raiz do repositório nos dois layouts.

### Validação no Mac do Gabriel (19/12/2026)

Ambiente: Mac local do Gabriel (sessão `Aqua` dele mesmo) · macOS `27.2.1` · instalação a partir da cópia de trabalho do Couperin, com `--jobs 4` no máximo.

| Verificação | Resultado | Detalhe |
|---|---|---|
| `install.sh` | **PASS** | Criou keychain/certificado autoassinado local (via fallback `-legacy`, ver acima), instalou o `.app` e subiu o LaunchAgent |
| `versailles-testhost status` após instalar | **PASS** | `launchctl manager: Aqua`, `Microphone (AVCaptureDevice): notDetermined`, raiz `~/Developer/Projetos/Versailles` detectada |
| `request-permissions --microphone-only` | **PASS** | Disparado apenas o pedido de Microfone; o **Gabriel clicou em Permitir** (agente não age em avisos — AB-02) |
| `versailles-testhost status` após a concessão | **PASS** | `Microphone (AVCaptureDevice): authorized` |
| `liveCapture` via TestHost em Aqua | **PASS (executou, não pulou)** | 1 teste aprovado em 0,482 s com chunks PCM16 16 kHz mono reais; log em `~/versailles-data/couperin/live-capture.log` (fora do repositório) |

O passo a passo da seção 4 ganhou a **Tela 4 — Microfone**, com o caminho manual para quando o aviso não aparecer.
