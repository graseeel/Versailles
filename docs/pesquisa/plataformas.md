# Plataformas — equivalentes Windows/Linux ao `VersaillesPlatform` (19/12/2026)

Contratos do Plano (`docs/PLANO.md:26`): `ScreenSource`, `AccessibilityReader`, `InputDriver`,
`AudioInput`/`AudioOutput`, `SecretStore`, `Overlay`, `HardwareProfile`.
Convenções: **[FATO]** = fonte citada; **[INFERÊNCIA]** = minha avaliação de viabilidade/risco.
Escala de nota: **A** = viável direto · **B** = viável com ressalvas · **C** = difícil/risco alto · **D** = inviável hoje.

## 1. Matriz por contrato

### 1.1 Captura de tela (`ScreenSource`)

| Item | macOS (hoje) **[FATO]** | Windows **[FATO]** | Linux **[FATO]** |
|---|---|---|---|
| API | ScreenCaptureKit `SCStream` (`benson.md §4.1`) | **Windows.Graphics.Capture** (WinRT): captura para texturas D3D11, seletor próprio `GraphicsCapturePicker`, borda amarela do SO; fallback DXGI Desktop Duplication (Tailscreen porting plan) | **Portal ScreenCast → PipeWire**: `CreateSession → SelectSources → Start → OpenPipeWireRemote` entrega fd de stream PipeWire (doc oficial do portal, v6) |
| Consentimento | Permissão de sistema | Picker do SO (equivalente a consentimento) | Diálogo do portal; `persist_mode`/`restore_token` permite lembrar a fonte |
| Multi-monitor/Retina | Sim | Sim (D3D11) | Sim via streams por monitor; **cursor é modo explícito**: ausente/embutido/metadados (`AvailableCursorModes` do portal) |
| Exclusão de apps do frame | `excludedApplicationNames` + filtro (Benson) | `SetWindowExclusionList` (Windows SDK 2026, `IGraphicsCaptureSession7`) | **Não identificada equivalente** — problema aberto (ver Blurt abaixo) |

- **Nota Windows: A− [INFERÊNCIA]** — API única, documentada, sem "portal/compositor zoo" (Tailscreen);
  risco concentra-se no substrato Swift (ver §2), não na captura.
- **Nota Linux: B [INFERÊNCIA]** — fluxo portal→PipeWire funciona com token persistente (medido: `Start`
  com token ~17 ms, primeiro frame ~0,9 s depois — Blurt, Ubuntu 26.04 GNOME); risco = variação entre
  compositores e backends (GNOME/KDE/wlroots nem todos oferecem ScreenCast; hyprland/wlr oferecem
  ScreenCast+Screenshot mas não RemoteDesktop — tabela Arch Wiki de backends).

### 1.2 Árvore de acessibilidade (`AccessibilityReader`)

| Item | macOS **[FATO]** | Windows **[FATO]** | Linux **[FATO]** |
|---|---|---|---|
| API | AXUIElement BFS (Benson) | **UI Automation (UIA)** — árvore de elementos, padrões (Value, Invoke…); via WinRT/COM | **AT-SPI2** (D-Bus): qualquer toolkit que implemente acessibilidade expõe árvore; eventos de foco (`object:state-changed:focused`) |
| Ressalva | — | Apps Electron/Chromium precisam de acessibilidade ligada | Firefox/Chromium/Electron **só entram após `org.a11y.Status.IsEnabled = true`** + reinício; medir custo (Blurt 26.04) |
| Campos de senha | `captureSecureFieldRects` (Benson) | UIA não expõe valor de campo de senha | AT-SPI papel `password text` detectável (Blurt mediu `zenity --password`) |

- **Nota Windows: A−; Linux: B [INFERÊNCIA]** — UIA é o equivalente direto; AT-SPI funciona mas exige
  ligar acessibilidade globalmente e reiniciar apps pidrelhosos. **Evidência viva**: o client Linux do
  Freefall já implementa AT-SPI sobre D-Bus (`clients/linux/src/atspi.rs`, `atspi_dbus.rs`, `ax.rs`).

### 1.3 Injeção de mouse/teclado (`InputDriver`)

| Item | macOS **[FATO]** | Windows **[FATO]** | Linux **[FATO]** |
|---|---|---|---|
| Via oficial | CGEvent + AX press | **SendInput** global e simples (Tailscreen: "one of the easiest items") | **Portal RemoteDesktop** (diálogo de consentimento ≈ TCC) → transporte **libei/EIS** (`ConnectToEIS`, v2) ou métodos `Notify*` legados |
| Alternativas | — | — | Protocolos wlroots (`zwp_virtual_keyboard_manager_v1`, `zwlr_virtual_pointer_manager_v1`) em Sway etc. **sem diálogo**; `/dev/uinput` (precisa root/grupo/ACL) |
| Quem define keymap | — | Layout do SO | Portal/libei: keymap do **compositor**; wlroots: keymap do cliente |
| Cobertura real 2026 | — | — | RemoteDesktop oferecido em GNOME 48/51, KDE 6.5/6.8, COSMIC 1.0; **ausente** em Hyprland 0.56, labwc, Cinnamon Wayland (capturas Lamco, nov/2026) |
| XWayland | — | — | Clientes X via XTEST são traduzidos para libei pelo XWayland ≥23.2, com diálogo do portal (libei docs) |

- **Nota Windows: A [INFERÊNCIA]** — `SendInput` é global, sem confinamento de ponteiro.
- **Nota Linux: C [INFERÊNCIA]** — é o item mais duro das três plataformas: depende de compositor,
  de diálogo, de keymap alheio e de o portal existir. Mitigação: três rotas (portal/libei → wlroots →
  uinput) atrás da mesma `InputDriver`, com detecção em tempo de execução e degradação graciosa
  (ex.: modo "só observar" quando nenhuma rota responde). Texto Unicode via keysyms cai para Latin-1
  (medido no Blurt) — digitar texto arbitrário exige clipboard+Ctrl+V pela mesma rota.

### 1.4 Áudio (`AudioInput`/`AudioOutput`)

| Item | macOS **[FATO]** | Windows **[FATO]** | Linux **[FATO]** |
|---|---|---|---|
| Entrada | AVAudioEngine/CoreAudio tap (Benson: ring buffer 16 kHz) | **WASAPI** (loopback de sistema é first-class; loopback por processo desde Win10 21H1 resolve auto-exclusão) | **PipeWire** (captura e playback); ALSA `default` já roteia para PipeWire (`pipewire-alsa`) |
| Codec | — | — | Opus portável (ambos) |

- **Nota Windows: A; Linux: B+ [INFERÊNCIA]** (Tailscreen: três dos seis problemas de port são
  *mais fáceis* no Windows que no macOS). Risco residual no Linux = WirePlumber/policy de sessão, não a API.

### 1.5 Cofre de segredos (`SecretStore`)

| Item | macOS **[FATO]** | Windows **[INFERÊNCIA — API padrão conhecida]** | Linux **[FATO]** |
|---|---|---|---|
| Mecanismo | Keychain (`com.kenveroworks.benson.byok`) | **Credential Manager** (WinCred/`CredWrite`); alternativa DPAPI por usuário | **Secret Service** (D-Bus, `org.freedesktop.secrets`) via libsecret; **Secret Portal** nova no xdg-desktop-portal 1.21 (init assíncrona) |
| Evidência | `benson.md §5` | Plano do Versailles lista "Credential Manager" (`PLANO.md:32`) | Blurt: "the key goes in the Secret Service instead of Credential Manager" |

- **Nota Win: A; Linux: B [INFERÊNCIA]** — os dois são APIs estáveis e maduras; no Linux depende de um
  daemon de segredos presente (GNOME Keyring/KWallet), senão degrada para arquivo 0600 com aviso.

### 1.6 Overlay (HUD)

| Item | macOS **[FATO]** | Windows **[INFERÊNCIA]** | Linux **[FATO]** |
|---|---|---|---|
| Mecanismo | Painéis AppKit flutuantes (Benson HUD/pill) | Janela topmost transparente (Win32/WinUI) ou shell C# WinUI 3 (caso Tapelark: 27k linhas) clipado pelo host Swift | **Overlays não podem ser escondidos da captura** (sem equivalente a `WDA_EXCLUDEFROMCAPTURE`); Wayland nativo ignora "keep-above" e não centra quando pedido (medido no Blurt) → solução prática deles: rodar sob **XWayland** (`GDK_BACKEND=x11`) |
| Camada de shell Wayland | — | — | `wlr-layer-shell` (wlroots) existe mas é específico de compositor |

- **Nota Windows: B; Linux: C [INFERÊNCIA]** — no Linux o overlay que não aparece na própria captura é
  um problema de design (manter geometria fora da região capturada, como faz o Blurt), não um detalhe.

### 1.7 Perfil de hardware (`HardwareProfile`)

- **[INFERÊNCIA]** Trivial de portar: `sysctl`/SystemProfiler (mac), `GetSystemInfo`+query de memória
  (Win), `/proc/meminfo`+`uname` (Linux). Alimenta o onboarding de voz (ver `voz.md`).

## 2. Estado do Swift no Windows e no Linux

### Windows **[FATOS]**

- **Tier 1 oficial**: "Windows is a Tier 1 platform… the Swift compiler, Swift Package Manager, and
  SourceKit-LSP all run natively on Windows 10.0 and later" (docs.swift.org `swiftwindows`).
- **SwiftPM/Foundation**: Foundation moderna (swift-foundation) substituiu o corelibs antigo;
  `URLSession` funciona, mas havia arestas — "less-complete FoundationNetworking" (Tailscreen) e
  runtime descoberto por ordem do `PATH` até o Experimental Swift SDK (Dia Browser, jul/2026):
  novo SDK com empacotamento único (static/side-by-side/bundled), **linkagem estática** suportada,
  SxS com manifest embutido, e **sem library-evolution** (não há ABI estável no Windows hoje).
- **WinRT (WGC/UIA via projeção)**: dois projetos de projeção Swift para WinRT chamam atenção —
  `thebrowsercompany/swift-winrt` (geração de bindings C ABI + Swift, CI com Swift 6.2-RELEASE) e
  `tristanlabelle/swift-winrt` (gerador a partir de `.winmd`, requer Swift 5.10+; "not ready for
  external usage" segundo o próprio aviso). O esforço upstream de interop COM em Swift está aberto
  (swiftlang/swift#84056, set/2025) — **sem ergonomia oficial ainda**.
- **Custo real medido** (Tapelark for Windows, nov/2026): 30/30 módulos do núcleo Swift 6.4.1
  compilaram em 2 dias atrás de `#if os(Windows)`, 1.102 testes verdes; **mas** a UI precisou de um
  shell C# WinUI 3 Native-AOT de ~27k linhas porque o main-actor Swift no Windows "wakes on dispatch
  work and timers, never on window messages". Para o Versailles: núcleo Swift portável é viável;
  UI Windows provavelmente **não** será SwiftUI.
- **WinSDK**: `Windows.Graphics.Capture` graduou de experimental para estável no SDK 2026
  (`IGraphicsCaptureSession7`, exclusão de janelas); bindings gerados para todo o SDK tendem a estourar
  o limite de 65.536 símbolos do linker MSVC (relato do fork SwiftWinRT) — risco prático de build.

### Linux **[FATOS]**

- Swift no Linux é "mature" (Tailscreen) e compila o núcleo desde o primeiro dia no CI (requisito do Plano).
- Não há framework de UI Swift portátil maduro: o alvo natural para `VersaillesLinux` é **core Swift +
  backends finos via C interop** (PipeWire, AT-SPI D-Bus, libei) — exatamente o formato do client Rust
  do Freefall, mas em Swift. Risco = disponibilidade de bindings/protocólos por compositor, não o compilador.

## 3. Restrições do Wayland (resumo operacional)

1. **[FATO]** Sem captura global silenciosa: ScreenCast exige diálogo/persistência com token
   (sessões persistentes de Remote Desktop só via portal RemoteDesktop). (portal ScreenCast v6)
2. **[FATO]** Sem injeção global estilo X11/XTEST: só portal RemoteDesktop+libei (com consentimento),
   protocolos wlroots (onde existirem) ou `/dev/uinput` (com permissão de kernel). (Lamco, libei docs)
3. **[FATO]** Keymap pertence ao compositor no caminho libei; texto não-Latin-1 por keysyms se perde.
4. **[FATO]** Coordenadas globais não são visíveis ao cliente (propriedade de segurança do pointer-
   confinement) — clicar "no pixel que o modelo viu" exige mapear região do stream PipeWire para o
   espaço do dispositivo libei (`mapping_id` do portal).
5. **[FATO]** Overlay "sempre no topo" e invisível à própria captura não existem como primitivas no
   Wayland puro hoje (Blurt mediu e contornou com XWayland).
6. **[INFERÊNCIA]** Consequência para o Versailles: `VersaillesLinux` é Fase 2+ mesmo; o contrato
   `InputDriver` deve prever **capacidade ausente** (modo observação/pedir ao usuário) como estado normal,
   não como erro.

## 4. Notas de viabilidade consolidadas

| Contrato | Windows | Linux | Risco dominante |
|---|---|---|---|
| `ScreenSource` | A− | B | Win: substrato Swift · Linux: backends de portal por compositor |
| `AccessibilityReader` | A− | B | Liga de acessibilidade global + restart de apps (Linux) |
| `InputDriver` | A | **C** | Linux: portal/libei/wlroots/uinput fragmentados |
| `AudioInput/Output` | A | B+ | Política de sessão PipeWire (baixa) |
| `SecretStore` | A | B | Presença do daemon Secret Service (Linux) |
| `Overlay` | B | **C** | Linux: sem hide-from-capture nem keep-above nativos |
| `HardwareProfile` | A | A | — |

**[INFERÊNCIA]** Ordem de ataque sugerida para depois do macOS: Windows primeiro (mais fácil que o Linux
em captura/áudio/input, mais duro só no Swift+UI), Linux em seguida com o core já provado — que é
também a ordem que o Freefall adotou (Windows/Linux em preview, Mac estável).
