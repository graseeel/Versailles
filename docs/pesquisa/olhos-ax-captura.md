# Olhos do Versailles — permissões, AX e captura (19/12/2026)

Spike executado no macmini remoto (`laboratorios-mac-mini.local`) a partir do terminal remoto do Elyra/Devin.
Convenções: **[FATO]** = observado localmente neste spike; **[EXTERNO]** = corroboração documentada fora do Versailles; **[INFERÊNCIA]** = conclusão ou recomendação minha. O spike é somente leitura: não clica, não digita, não modifica TCC.db, não usa `tccutil`, não desativa SIP e não persiste capturas de tela.

## 1. Veredito curto

- **[FATO]** Neste contexto remoto, as duas permissões necessárias estão negadas: `AXIsProcessTrusted() == false` e `CGPreflightScreenCaptureAccess() == false`. `SCShareableContent.current` falha com `com.apple.ScreenCaptureKit.SCStreamErrorDomain` código **-3801** ("O usuário recusou os TCCs para aplicativo, janela, captura de tela").
- **[FATO]** O processo responsável para o TCC **não é** `eyes-spike`, `devin`, `node` nem o app Elyra da máquina local. A evidência local do `tccd` e a linha do TCC apontam para **`/usr/libexec/sshd-keygen-wrapper`**, o wrapper da sessão SSH.
- **[FATO]** O macOS não abre um prompt aproveitável para esse responsável neste contexto: o log do TCC registra `Platform binary prompting is 'Deny' because: is Platform Binary` e, para captura de tela, `Service kTCCServiceScreenCapture does not allow prompting; returning denied.`
- **[FATO]** Por causa disso, os benchmarks reais de AX e de ScreenCaptureKit foram corretamente pulados. Não há números reais de árvore AX, hit-test, `SCScreenshotManager`, `SCStream`, CPU ou memória ainda.
- **[FATO]** O pacote `spikes/EyesSpike` compila e o comando pedido está pronto:

  ```bash
  swift run --package-path spikes/EyesSpike eyes-spike all
  ```

- **[FATO]** Para não deixar JPEG/diff completamente sem validação, o spike também mede um **baseline sintético em memória**, sem ler a tela. Em um Mac mini M1/8 GB, resize+JPEG q0.8 custou mediana **4,10 ms** em `maxDimension=1280` e **6,05 ms** em `1568`; o diff reduzido custou entre **0,77 ms** (CGImage) e **1,42 ms** (pixel buffer BGRA) por quadro. Esses números não incluem captura real.
- **[INFERÊNCIA]** Para destravar a medição de amanhã neste mesmo terminal remoto, o caminho curto é Gabriel liberar manualmente `/usr/libexec/sshd-keygen-wrapper` em Acessibilidade e em Gravação de Tela no macmini. É uma concessão ampla e deve ser tratada como temporária. Para o produto, a arquitetura certa é um app/helper assinado, estável e executado na sessão gráfica do usuário, com grants próprios.

## 2. Ambiente e método

| Item | Valor observado |
|---|---|
| Máquina | Mac mini (`Macmini9,1`) |
| CPU/memória | Apple M1, arm64, 8 GB |
| macOS | 27.2.1 (build 26B131) |
| Swift | 6.4.2, Xcode 27.2 |
| Contexto do processo | terminal remoto Elyra/Devin sobre SSH |
| `TERM_PROGRAM` | `Elyra` |
| `SSH_CONNECTION` | presente no ambiente herdado |
| `launchctl managername` | `Background` |
| Sessão gráfica do console | existe (`laboratorio1` no console); `kCGSSessionOnConsoleKey=true`, `kCGSessionLoginDoneKey=true` |
| Binário do spike | `spikes/EyesSpike/.build/out/Products/Debug/eyes-spike` |
| Assinatura do spike | identidade ad-hoc SwiftPM, `TeamIdentifier=not set` |

Saídas brutas preservadas fora do repositório, em `~/versailles-data/lenotre/`:

- `eyes-spike-latest.json` e JSONs timestamped — métricas estruturadas;
- `eyes-spike-run.stdout.json` / `eyes-spike-run.stderr.txt` — execução final de referência;
- `tcc-log-excerpt.txt` — trecho de `log show` com a atribuição do TCC;
- `tcc-readonly-evidence.txt` — consultas SQLite **read-only** e contexto de sessão.

Nenhuma captura de tela, pixel da tela ou conteúdo textual de elementos AX foi salvo.

## 3. Sondagem de permissões

### 3.1 Resultados diretos

| Sonda | Resultado | Consequência no spike |
|---|---:|---|
| `AXIsProcessTrusted()` | `false` | benchmark AX pulado |
| `CGPreflightScreenCaptureAccess()` | `false` | benchmark de captura pulado |
| `SCShareableContent.current` | erro `-3801`, ~13–19 ms | sem displays/janelas/apps utilizáveis |
| Linha TCC de Acessibilidade | `/usr/libexec/sshd-keygen-wrapper`, `client_type=1`, `auth_value=0` | negação explícita/ainda não concedido |
| Linha TCC de Gravação de Tela | nenhuma para `sshd`, `devin`, `node`, `elyra`, `eyes-spike` ou `versailles` | captura não concedida |
| Prompt interativo neste contexto | não aproveitável | checklist manual do Gabriel é o caminho |

`auth_value=0` significa negado nesta base; as linhas já permitidas de outros apps usam `auth_value=2`. A linha de Acessibilidade para `/usr/libexec/sshd-keygen-wrapper` foi criada pelo sistema após a primeira sondagem AX, com `last_modified` em 2026-12-19 04:55:30 UTC. Ela é útil porque faz o item já poder aparecer em Ajustes do Sistema; ela **não** representa permissão concedida.

### 3.2 Cadeia de processos viva

A cadeia observada por `ps` foi, em ordem resumida:

| Nível | Processo |
|---|---|
| folha | `eyes-spike all` |
| shell/comando | `bash` executando `swift run ...` |
| agente | `devin acp` ← `devin` CLI |
| terminal remoto | `zsh -l` |
| relay Elyra remoto | `/opt/homebrew/bin/node relay.js --detached ...` |
| lançador destacado | `sh -c ... nohup node relay.js ... &` |
| raiz | `/sbin/launchd` |

Dois fatos importam aqui:

1. **[FATO]** Não há um `.app` na cadeia viva; em particular, não há o bundle do Elyra.
2. **[FATO]** Como o relay foi destacado com `nohup`, o `sshd` não aparece mais na cadeia de pais viva. Mesmo assim, o TCC preserva a atribuição pelo audit token da sessão SSH.

### 3.3 Evidência decisiva nos logs do TCC

O trecho salvo em `~/versailles-data/lenotre/tcc-log-excerpt.txt` mostra, para a mesma execução do spike:

```text
AUTHREQ_ATTRIBUTION: ... responsible={TCCDProcess: identifier=com.apple.sshd-keygen-wrapper,
... responsible_path=/usr/libexec/sshd-keygen-wrapper, binary_path=/usr/libexec/sshd-session},
accessing={TCCDProcess: identifier=eyes-spike-..., binary_path=.../eyes-spike}
AUTHREQ_SUBJECT: ... subject=/usr/libexec/sshd-keygen-wrapper
Platform binary prompting is 'Deny' because: is Platform Binary
Service kTCCServiceAccessibility does not allow prompting; returning Unknown
...
Service kTCCServiceScreenCapture does not allow prompting; returning denied.
AUTHREQ_RESULT: ... authValue=0
```

Leitura:

- **[FATO]** `eyes-spike` é o processo acessante (`accessing`), mas **não** o sujeito de consentimento (`subject`/`responsible`).
- **[FATO]** O sujeito é representado no log como `com.apple.sshd-keygen-wrapper` e na base TCC como o caminho `/usr/libexec/sshd-keygen-wrapper`; são duas representações do mesmo wrapper de sessão SSH.
- **[FATO]** O sistema não permite prompting normal para esse binário de plataforma neste fluxo.

### 3.4 Corroboração externa

- **[EXTERNO]** O issue [`zzjcool/krd#219`](https://github.com/zzjcool/krd/issues/219) mede o mesmo comportamento no macOS 26: CLI sem app bundle tem o grant atribuído ao terminal GUI; sobre SSH a solução confirmada é conceder Screen Recording a `/usr/libexec/sshd-keygen-wrapper` via `+` → `Cmd-Shift-G`.
- **[EXTERNO]** O documento [`DEPLOY.md` do krd](https://github.com/zzjcool/krd/blob/main/docs/DEPLOY.md) resume a regra do processo responsável: app/terminal GUI recebe o grant; sobre SSH o responsável é `/usr/libexec/sshd-keygen-wrapper`; um binário solto em launchd é caso separado e quebradiço.
- **[EXTERNO]** O artigo [“Taking Mac App Screenshots In A VM”](https://deallocatedobjects.com/posts/taking-mac-app-screenshots-in-a-vm), escrito contra macOS 27, confirma que comandos rodados por SSH contam como `/usr/libexec/sshd-keygen-wrapper` e que os grants precisam ser feitos manualmente na GUI. Ele também observa que, no macOS 27, os nomes em inglês dos painéis são “Device Control and Data Access” e “Screen & System Audio Recording”.

A evidência local do Versailles coincide com essas fontes.

## 4. Checklist exato para Gabriel

Objetivo: permitir **uma execução de medição** neste mesmo macmini, sem contornar TCC. O caminho curto é temporário e amplo; ver os prós e contras na seção 5 antes de aceitar.

### 4.1 Liberar o responsável SSH usado pelo Elyra remoto

1. No próprio macmini, entre na sessão gráfica de `laboratorio1` — fisicamente ou por Screen Sharing/AnyDesk já existentes.
2. Abra **Ajustes do Sistema** → **Privacidade e Segurança**.
3. Abra o painel de **Acessibilidade**. Dependendo da localização/versão do macOS 27, ele pode aparecer com um nome equivalente a **Controle de Dispositivo e Acesso a Dados**; se a busca estiver em inglês, procure “Accessibility” ou “Device Control and Data Access”.
4. Procure **`sshd-keygen-wrapper`** na lista. Ele pode já aparecer porque a sondagem criou uma linha negada. Ative o toggle.
5. Se ele não aparecer:
   - clique em **`+`**;
   - pressione **`Cmd-Shift-G`** no seletor de arquivos;
   - cole exatamente:

     ```text
     /usr/libexec/sshd-keygen-wrapper
     ```

   - selecione o binário, confirme e deixe o toggle ligado.
6. Volte a **Privacidade e Segurança** e abra **Gravação de Tela**. No macOS 27 esse painel pode aparecer como **Gravação de Tela e Áudio do Sistema** ou, em inglês, **Screen & System Audio Recording**.
7. Como não há linha existente para esse serviço, provavelmente será preciso adicionar manualmente pelo mesmo caminho: **`+` → `Cmd-Shift-G` → `/usr/libexec/sshd-keygen-wrapper`**. Deixe o toggle ligado.
8. Se aparecer o aviso/diálogo de captura dizendo que o processo pode contornar o seletor privado de janelas ou gravar a tela, leia e aprove somente se concordar com o risco. Não clique nesse aviso por automação.
9. Não é necessário editar TCC.db nem rodar `tccutil` — e isso está proibido nas regras do Versailles. Se o preflight continuar falso, feche e reabra a sessão remota Elyra/SSH antes de testar de novo.

### 4.2 Validar depois da liberação

No terminal remoto original:

```bash
cd ~/Developer/Versailles
swift run --package-path spikes/EyesSpike eyes-spike probe --no-write
swift run --package-path spikes/EyesSpike eyes-spike all
jq '{
  ax: .probe.axIsProcessTrusted,
  screen: .probe.cgPreflightScreenCaptureAccess,
  shareable: .probe.shareableContent.success,
  skipped
}' ~/versailles-data/lenotre/eyes-spike-latest.json
```

Esperado após a liberação: `ax=true`, `screen=true`, `shareable=true`, sem os dois skips atuais. O comando `all` deve então preencher `accessibility` e `capture` no JSON.

## 5. Opções de permissão, com segurança

| Opção | Prós | Contras/riscos | Recomendação |
|---|---|---|---|
| **A. Liberar `/usr/libexec/sshd-keygen-wrapper`** | Destrava o terminal remoto atual sem mudar código; corresponde exatamente ao sujeito medido no TCC; validação rápida amanhã | Muito ampla: **qualquer comando** executado por SSH como esse usuário herda capacidade de ler AX/ver a tela; não diferencia Versailles, Devin, Elyra ou outro processo; comprometimento de SSH vira observação/controle da sessão gráfica; revogação precisa ser manual | Aceitável só como medida temporária num macmini de teste. Desligar os toggles quando as medições terminarem |
| **B. Rodar o spike num terminal GUI do macmini e liberar Terminal/Elyra local** | O prompt/consentimento segue o app GUI; mais próximo do fluxo normal de desenvolvimento; menos abrangente que “todo SSH” | Ainda é amplo: qualquer CLI filho do terminal/app herda; exige interação na GUI; não mede o mesmo contexto de execução do relay Elyra remoto | Boa alternativa se Gabriel não quiser liberar SSH; documentar que o sujeito muda para o app terminal |
| **C. App/helper `.app` assinado, identidade estável, executado na sessão Aqua do usuário** | Grant estreito e compreensível; identidade de código sobrevive a rebuilds; revoke significativo; modelo correto para produto; pode ter disclosure próprio | Exige empacotamento/assinatura e decisão de arquitetura; não resolve o spike remoto imediato | **Recomendado para Fase 1b/produção** |
| **D. Tentar liberar `eyes-spike`, `devin` ou `node` neste fluxo SSH** | Nenhum benefício prático | A evidência mostra que não são o responsável TCC; `eyes-spike` é ad-hoc e muda a cada rebuild; tende a criar falsa sensação de configuração | Não usar neste fluxo |
| **E. Editar TCC.db, `tccutil reset`, SIP ou perfis ocultos** | — | Proibido pelo briefing; frágil, inseguro e indesejado num Mac real | **Proibido** |

## 6. Medição executada

### 6.1 Medições dependentes de permissão

| Medição | Status | Motivo |
|---|---|---|
| Árvore AX completa do app da frente | não medida | `AXIsProcessTrusted=false` |
| Árvore AX interativa podada em ≤50 elementos | não medida | `AXIsProcessTrusted=false` |
| Hit-test `AXUIElementCopyElementAtPosition` | não medido | `AXIsProcessTrusted=false` |
| `SCScreenshotManager.captureImage` | não medido | `CGPreflightScreenCaptureAccess=false`, `SCShareableContent` -3801 |
| `SCStream` 2 fps e 12 fps | não medido | mesma causa |
| CPU/memória reais de captura | não medidos | mesma causa |
| JPEG/changeRatio sobre frames reais | não medidos | mesma causa |

### 6.2 Baseline sintético em memória — não é captura de tela

O spike gera uma imagem determinística de **2880×1800 px** em memória (gradiente, grade, retângulos e detalhe de alta frequência), sem ler a tela. JPEG usa qualidade **0,8**. Foram 15 iterações para JPEG e 30 para diff. Métricas da execução final em `~/versailles-data/lenotre/eyes-spike-latest.json`.

| Pipeline | Saída | p50 resize | p95 resize | p50 encode | p95 encode | p50 resize+encode | p95 resize+encode | bytes mediano |
|---|---:|---:|---:|---:|---:|---:|---:|---:|
| JPEG `maxDimension=1280` | 1280×800 | 0,451 ms | 0,546 ms | 3,505 ms | 4,666 ms | **4,099 ms** | **4,778 ms** | 241.549 B (~236 KiB) |
| JPEG `maxDimension=1568` | 1568×980 | 0,643 ms | 0,686 ms | 5,123 ms | 5,260 ms | **6,048 ms** | **6,133 ms** | 372.446 B (~364 KiB) |

| Diff reduzido | Entrada | Redução | p50 por quadro | p95 por quadro | unchanged | modified |
|---|---:|---:|---:|---:|---:|---:|
| CGImage → grayscale reduzido + comparação | 2880×1800 | 96×60, limiar 12/255 | **0,773 ms** | 0,817 ms | 0,000 | 0,010416 |
| BGRA `CVPixelBuffer` → amostragem direta + comparação | 1280×800 | 96×60, limiar 12/255 | **1,417 ms** | 1,442 ms | 0,000 | 0,010416 |

Notas de interpretação:

- **[FATO]** `modified` usou um marcador vermelho central de 10%×10% da imagem. Como a grade reduzida é 96×60 = 5.760 amostras, a razão observada de **1,04%** é coerente e valida que o diff detecta uma mudança localizada.
- **[FATO]** 1568×980 tem 50% mais pixels que 1280×800; no baseline, o custo combinado cresceu **~47,5%** e o tamanho JPEG cresceu **~54,2%**.
- **[INFERÊNCIA]** Somando JPEG 1280 e diff direto, o custo sintético é ~5,52 ms/quadro. Isso equivale a ~1,1% de um núcleo a 2 fps e ~6,6% de um núcleo a 12 fps. Em 1568, seria ~1,5% a 2 fps e ~9,0% a 12 fps. É uma estimativa de pipeline local, **sem** custo real de `SCStream`, compositor, cópias/IOSurfaces, redação OCR ou codificação assíncrona.
- **[INFERÊNCIA]** Os bytes do JPEG sintético não devem ser tratados como previsão de custo de tokens/rede: telas reais têm texto, grandes áreas planas e conteúdo diferente. A parte mais reutilizável é a ordem de grandeza do custo de CPU por resolução.
- **[INFERÊNCIA]** O valor `changeThreshold` de produção precisa ser calibrado com frames reais. Uma mudança visual central de 10%×10% produziu só ~1% de amostras alteradas; um limiar alto demais pode ignorar mudanças pequenas mas semanticamente importantes.

## 7. Implicações para a Fase 1b

Nada de `Sources/VersaillesMac/Screen/` ou `Sources/VersaillesMac/Accessibility/` foi implementado — isso espera o sinal do orquestrador. As decisões que este spike já informa:

1. **Permissões como parte do produto, não detalhe de setup.** `PermissionsProvider` precisa explicar o processo responsável real e abrir o painel correto. Em SSH/relay, o sujeito pode ser diferente do binário acessante.
2. **Produção deve ser app/helper assinado na sessão gráfica.** O caminho `sshd-keygen-wrapper` é útil para laboratório, mas é amplo demais como modelo permanente.
3. **`ScreenSource` deve medir e registrar `SCFrameStatus`.** O spike já contabiliza `.complete`, `.idle`, `.blank`, `.suspended`, `.started`, `.stopped` e desconhecidos. Isso é necessário para confirmar a hipótese Benson de `.idle` como “zero trabalho”.
4. **Começar com `maxDimension=1280`, JPEG q0.8.** O salto para 1568 custa aproximadamente metade a mais de CPU e bytes no baseline; só vale se a qualidade de decisão/OCR melhorar mensuravelmente.
5. **Manter o portão de mudança no produtor.** Benson usa `.idle` para não trabalhar quando nada mudou; Freefall usa change-gating no envio. O Versailles deve combinar os dois: não gastar CPU em frame idle e não mandar frame repetido ao modelo.
6. **AX deve continuar podado para ≤50 elementos interativos.** `latencia-jev.md` §2 mostra que 200→50 economiza ~60 ms p50 e 4× tokens; o custo local de coleta ainda será medido depois da permissão.
7. **Calibrar `changeThreshold` com a tela real.** O baseline mostra que mudanças localizadas e visualmente nítidas podem gerar razões pequenas na grade reduzida.

## 8. Como reproduzir

### 8.1 Compilar e rodar

```bash
cd ~/Developer/Versailles
swift build --package-path spikes/EyesSpike
swift run --package-path spikes/EyesSpike eyes-spike all
```

Subcomandos úteis:

```bash
swift run --package-path spikes/EyesSpike eyes-spike probe      # só permissões/contexto
swift run --package-path spikes/EyesSpike eyes-spike ax         # AX, se permitido
swift run --package-path spikes/EyesSpike eyes-spike capture    # captura real, se permitida
swift run --package-path spikes/EyesSpike eyes-spike synthetic  # baseline sintético, sem TCC
```

Parâmetros opcionais:

```bash
swift run --package-path spikes/EyesSpike eyes-spike all \
  --jpeg-quality 0.8 \
  --stream-duration 4 \
  --output-dir ~/versailles-data/lenotre
```

`--no-write` evita gravar o JSON. Sem ele, o spike grava um arquivo timestamped e atualiza `eyes-spike-latest.json`.

### 8.2 Inspecionar o JSON final

```bash
jq '{
  ax: .probe.axIsProcessTrusted,
  screen: .probe.cgPreflightScreenCaptureAccess,
  shareable: .probe.shareableContent,
  skipped,
  syntheticJPEG: [.synthetic.jpeg[] | {
    maxDimension,
    combinedMedian: .resizeAndEncodeMs.medianMs,
    bytesMedian
  }]
}' ~/versailles-data/lenotre/eyes-spike-latest.json
```

### 8.3 Repetir a evidência de atribuição TCC

Rodar o spike e, em seguida, observar os eventos recentes:

```bash
log show --last 20m --info --debug \
  --predicate 'subsystem == "com.apple.TCC"' \
  | grep -E 'eyes-spike|sshd-keygen-wrapper|kTCCService(ScreenCapture|Accessibility)|AUTHREQ_(ATTRIBUTION|SUBJECT|RESULT)'
```

Consulta read-only usada para as linhas relevantes (nunca escrever nessa base):

```bash
sqlite3 'file:/Library/Application Support/com.apple.TCC/TCC.db?mode=ro' \
  "select service,client,client_type,auth_value,auth_reason,datetime(last_modified,'unixepoch')
   from access
   where service in ('kTCCServiceAccessibility','kTCCServiceScreenCapture')
   order by service,client;"
```

## 9. Estado final do spike

- `spikes/EyesSpike` compila sem dependências externas.
- Como a captura real foi pulada por falta de permissão, `capture` permanece `null` no JSON final; quando a permissão existir, o relatório de captura deve registrar `captureArtifactsPersisted=false`. Nenhuma imagem de tela foi gravada neste spike.
- Arquivos temporários de exploração de sintaxe/build em `~/versailles-data/lenotre/` foram removidos; permanecem apenas métricas e evidências textuais.
- Próximo passo operacional: Gabriel executar o checklist da seção 4 ou escolher a alternativa B/C; depois rodar `eyes-spike all` e devolver o novo JSON para análise.
