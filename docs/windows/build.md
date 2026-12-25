# Building and running Versailles on Windows

For installing a release on Windows, see [install.md](install.md) (or
[instalar.md](instalar.md) in Portuguese). This page is for building from
source and using the Windows CLI.

## Prerequisites

- Windows 10 version 1709 or later, or Windows 11 (64-bit Intel or AMD, or ARM
  with Windows 11).
- Visual Studio 2022 (any edition) with the **C++ workload** and a Windows 11
  SDK.
- Swift 6.4 or later (`winget install --id Swift.Toolchain`).
- To package the installer (`scripts\package-windows.ps1`): Inno Setup 6
  (`winget install --id JRSoftware.InnoSetup --exact`).

The portable targets (`VersaillesCore`, `VersaillesProviders`,
`VersaillesPlatform`, `VersaillesRuntime`, `PortableAccelerate`,
`versailles-mcp`) build on Windows alongside the native Windows targets
(`CWinUIA`, `CWinNative`, `VersaillesWindows`, `VersaillesWinApp`,
`versailles-win`).

## Desktop app — `VersaillesWinApp`

A native Win32 shell (no SwiftUI): system-tray icon, global shortcut
(`Ctrl+Alt+Space` by default, with `Ctrl+Shift+Space` fallback, configurable in
Settings), floating invocation bar for text/voice input, seven-step Welcome
guide, and a Settings window with all nine sections in Portuguese or English
that stores API keys in Windows Credential Manager.

While the agent works, a GDI+ status pill shows state, audio level, live words,
answers and confirmations; a highlight frame and a travelling pointer guide
show where it is about to act. Own windows are excluded from screen capture
(`WDA_EXCLUDEFROMCAPTURE`, or masked on Windows 10 builds before 2004), so they
never appear in screenshots sent to providers.

To package the installer:

```powershell
pwsh -File scripts\package-windows.ps1
```

With `-ReportUrl <address>` (or the `VERSAILLES_REPORT_URL` environment
variable, as in `scripts/package-app.sh`), the package carries that
`https://` address in `report_url.txt` beside the program, and "Report a
problem" can send to it. An address with credentials, a query or a fragment
stops the packaging. Without one, no file is written and the report can only
be copied or saved.

## CLI — `versailles-win`

```bat
scripts\build-windows.cmd build --build-system native
scripts\build-windows.cmd run --build-system native versailles-win probe
scripts\build-windows.cmd run --build-system native versailles-win screenshot --output shot.jpg --format jpeg --quality 0.9
scripts\build-windows.cmd run --build-system native versailles-win run "set the text box content to hello" --model <vision-model> --app-pid <pid>
scripts\build-windows.cmd run --build-system native versailles-win run "open notepad and type hello" --runtime --overlay
scripts\build-windows.cmd run --build-system native versailles-win hardware
scripts\build-windows.cmd run --build-system native versailles-win permissions
scripts\build-windows.cmd run --build-system native versailles-win secrets set provider.openai.apiKey
scripts\build-windows.cmd run --build-system native versailles-win speak "olá, mundo"
scripts\build-windows.cmd run --build-system native versailles-win hear-output --seconds 3
scripts\build-windows.cmd run --build-system native versailles-win hear-filter
```

Run the exe through `scripts\build-windows.cmd` (it puts the Swift runtime DLLs
on `PATH`) or add `%LOCALAPPDATA%\Programs\Swift\Runtimes\*\usr\bin` to `PATH`
yourself — the bare exe fails with `STATUS_DLL_NOT_FOUND` otherwise. The `run`
examples need a configured provider (`providers.json` + a key via `secrets set`,
Credential Manager, or a mapped env var) or a local OpenAI-compatible server.

- `run` drives the classic vision loop (screenshot → model → canonical actions),
  with `--steps`, `--display`, `--app-pid`, `--dry-run`, `--actions-file`,
  `--response-file`, `--save-frames`, `--format jpeg|png`, `--quality`,
  `--start-delay`.
- `--overlay` shows the native pill, highlight and pointer guide and asks
  confirmations on the pill instead of the terminal `y/N` prompt.
- `--runtime` runs the task through the full session pipeline
  (`WindowsSessionAssembly`: `SessionCoordinator` + `TurnRouterEngine` +
  `FastPathEngine` + `ScreenObserver` + `ActionExecutor` + `SafetyStepGate`),
  like the desktop app; it cannot be combined with `--dry-run`,
  `--actions-file` or `--response-file`, and uses the saved provider
  configuration rather than `--model`/`--base-url`/`--api-key-env`.
- `hardware`, `permissions`, `secrets`, `speak`, `hear-output` and `hear-filter`
  are diagnostics and utilities (`secrets status` reports present/missing only,
  never values).

## Implemented platform layer

- **Capture**: `Windows.Graphics.Capture` with GDI `BitBlt` fallback, WIC
  JPEG/PNG encoding (`--format`, `--quality`), per-monitor capture, and masking
  of UIA password fields (checked before and after capture) and known
  password-manager windows before frames reach a provider.
- **Accessibility**: UI Automation patterns with property caching (invoke,
  toggle, value, selection, grid, scroll), `SetWinEventHook` change events,
  element pinning, browser tab reading and Edge/Chrome tab search, and
  `WindowsTextInserter` (refuses secure fields and terminal value writes so
  keystrokes stay the fallback).
- **Input**: `SendInput` with an agent tag in `dwExtraInfo`, Mac-to-Windows
  shortcut translation (`Cmd+Q` → `Alt+F4`, full screen → `F11`, back →
  `Alt+Left`, others with `Ctrl`), and `WH_KEYBOARD_LL`/`WH_MOUSE_LL` hooks
  that report real user activity (clicks, keys and Esc×2 interrupt; mouse move
  alone does not).
- **Apps**: `WindowsApplicationController` + `InstalledAppsCatalog` (Store
  packages, `App Paths`, Start Menu shortcuts, system apps with localized
  aliases), URL scheme allow-listing (`http`, `https`, `mailto`), browser
  history reading (Chromium and Firefox families), and browser-targeted
  `open(url:with:)`.
- **Secrets & sign-in**: Windows Credential Manager (`WindowsCredentialStore`)
  chained over environment variables (`ChainedSecretStore`), loopback OAuth
  listener for ChatGPT sign-in, and Claude Code (`claude.exe`) discovery.
- **Audio & voice**: WASAPI capture/playback, WASAPI loopback feeding
  `MusicFilter` + `EchoCanceller`, `ListeningVolume` ducking, local
  `sherpa-onnx` speech recognition (`Parakeet v3` and `Fluid Speech Pro`) with
  optional second-hearing verification, `WakeController` + `SoundOfTheName`
  (`versailles.f16`), `StopOnlyListener`, and WinRT
  `Windows.Media.SpeechSynthesis` for local spoken replies.
- **Updates**: GitHub release checks over WinHTTP, ECDSA P-256 verification of
  the signed `.sha256` manifest (`BCryptVerifySignature`), silent Inno Setup
  handoff, and automatic rollback if the new version fails to start.

## Caveats

- `--build-system native` is required on Swift 6.4 Windows: `swiftbuild` does
  not propagate `INCLUDE` to the C++ targets.
- Screenshot masking covers UIA-reported password fields and visible windows of
  known password managers; there is no OCR-based masking.
- `activate` surfaces Windows' foreground denial as an error instead of
  bypassing it; with `--app-pid`, capture is cropped to that window only
  (otherwise the whole monitor).
- Windows does not let an unelevated process act on elevated (administrator)
  windows or UAC/password prompts; input driver refuses those up front.
- Config-file ownership is not verified on Windows (no POSIX mode/owner model);
  the agent-test keys file is only accepted inside the user profile directory.
- A wrong-port connection may be reported as a timeout instead of unreachable
  (corelibs `URLSession`).
