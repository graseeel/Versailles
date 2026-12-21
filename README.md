# Versailles

Versailles is an open-source, real-time computer-use agent for macOS. You
speak or type, it sees your screen, acts, and can be interrupted at any
moment.

It is bring-your-own-key (BYOK): you provide your own API keys and choose
the models for decision-making, text generation, and voice. Nothing is
locked to a built-in configuration.

## Build requirements

Xcode 27 / Swift 6.4 or newer. Swift 6.3 (Xcode 26) crashes the compiler while
building `Sources/VersaillesMac/AppShell/ShellWindow.swift`.

## Run locally

Build a signed `Versailles.app` bundle (stable local signing identity, so
macOS permissions stay attached to the app across rebuilds) and install it
to `~/Applications`:

```sh
scripts/package-app.sh --install
open ~/Applications/Versailles.app
```

Running the bare SwiftPM executable from a terminal would attach macOS
permissions to the terminal app instead of to Versailles. The bundle is
built outside the repository (`~/.versailles-build/app-local/`); without
`--install` the signed bundle is only left there, not installed.

On first use macOS asks, and only you can grant:

- **Microphone** and **Speech Recognition** — prompted by the app when voice
  is first used.
- **Screen &amp; System Audio Recording**, **Accessibility**, and **Input
  Monitoring** — under System Settings &gt; Privacy &amp; Security, when the app
  asks for them; the app can open the right pane for you.

## Windows

The portable targets (`VersaillesCore`, `VersaillesProviders`,
`VersaillesPlatform`, `VersaillesRuntime`, `versailles-mcp`) build on
Windows, along with a full Windows platform layer, a desktop app, and a
CLI agent.

Prerequisites: Visual Studio 2022 (any edition) with the **C++ workload**
and a Windows 11 SDK, plus Swift 6.4+ (`winget install --id Swift.Toolchain`).

### Desktop app — `VersaillesWinApp`

A native Win32 shell (no SwiftUI): system-tray icon, a `Ctrl+Alt+Space`
global hotkey, a floating invocation bar for text/voice input, and a
Settings/Onboarding window that stores API keys in Windows Credential
Manager. While the agent works, a GDI+ status pill shows state, audio
level, and confirmations; a highlight frame and a travelling pointer guide
show where it is about to act. All overlay windows are excluded from screen
capture (`WDA_EXCLUDEFROMCAPTURE`), so they never appear in screenshots sent
to providers.

### CLI — `versailles-win`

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
```

Run the exe through the script (it puts the Swift runtime DLLs on PATH) or
add `%LOCALAPPDATA%\Programs\Swift\Runtimes\*\usr\bin` to PATH yourself —
the bare exe fails with `STATUS_DLL_NOT_FOUND` otherwise. The `run` examples
need a configured provider (settings/`providers.json` + a key via
`secrets set`, Credential Manager, or a mapped env var) or a local
OpenAI-compatible server; they are unverified without one.

- `run` drives the classic vision loop: screenshot → model → canonical
  actions, with `--steps`, `--display`, `--app-pid` (scope observation and
  capture to one process), `--dry-run`, `--actions-file`, `--response-file`,
  `--save-frames`, `--format jpeg|png`, `--quality`, `--start-delay`.
- `--overlay` shows the same native pill/highlight/pointer and asks
  confirmations on it instead of the terminal `y/N` prompt.
- `--runtime` runs the task through the full session pipeline
  (`WindowsSessionAssembly`: `SessionCoordinator` + `TurnRouterEngine` +
  `FastPathEngine` + `ScreenObserver` + `ActionExecutor` + `SafetyStepGate`),
  like the desktop app; it cannot be combined with `--dry-run`,
  `--actions-file` or `--response-file`, and uses the saved provider
  configuration rather than `--model`/`--base-url`/`--api-key-env`.
- `hardware`, `permissions`, `secrets` and `speak` are diagnostics and
  utilities (`secrets status` reports present/missing only, never values).

### Implemented platform layer

- **Capture**: WIC JPEG/PNG encoding (`--format`, `--quality`), per-monitor
  GDI capture, and masking of UIA secure-text-field rectangles before
  frames reach a provider.
- **Accessibility**: UIA patterns with a property cache (invoke, toggle,
  value, selection, grid, scroll), `SetWinEventHook` change events, element
  pinning with descendant hit-testing, and `WindowsTextInserter` (refuses
  secure fields and terminal value writes so keystrokes stay the fallback).
- **Input**: `SendInput` with an agent tag in `dwExtraInfo`, plus
  `WH_KEYBOARD_LL`/`WH_MOUSE_LL` hooks that report real user activity —
  Esc×2 or the pill stop button interrupts a running task.
- **Apps**: `WindowsApplicationController` + `InstalledAppsCatalog` with
  localized aliases (Calculadora/Calculator, Bloco de Notas/Notepad), URL
  scheme allow-listing, and browser-targeted `open(url:with:)`.
- **Secrets**: Windows Credential Manager (`WindowsCredentialStore`),
  chained over environment variables (`ChainedSecretStore`).
- **Audio**: WASAPI capture/playback with live level broadcast, and SAPI
  text-to-speech as the local TTS fallback.

### Caveats

- `--build-system native` is currently required on Swift 6.4.4 Windows:
  `swiftbuild` does not propagate `INCLUDE` to the C++ targets.
- Screenshot masking covers UIA-reported password fields only; there is no
  OCR-based masking.
- `activate` surfaces Windows' foreground denial as an error instead of
  bypassing it; with `--app-pid` the capture is cropped to that window only
  (otherwise the whole monitor). Config-file ownership is not verified on
  Windows (no POSIX mode/owner model); the agent-test keys file is only
  accepted inside the user profile directory. A wrong-port connection may
  be reported as a timeout instead of unreachable (corelibs URLSession).

## Status

Pre-alpha. Under active development; APIs and behavior may change.

## License

Licensed under the Apache License, Version 2.0. See `LICENSE` and `NOTICE`.
