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

## Windows (port, first slice)

The portable targets (`VersaillesCore`, `VersaillesProviders`,
`VersaillesPlatform`, `VersaillesRuntime`, `versailles-mcp`) build on
Windows, plus a CLI agent (`versailles-win`) with a Windows platform layer:
GDI screenshot, UI Automation tree/actions via a small C++ COM bridge
(`CWinUIA`), and `SendInput` input. The SwiftUI/AppKit shell, speech, and
the overlay are not ported yet.

Prerequisites: Visual Studio 2022 Build Tools with the C++ workload and a
Windows 11 SDK, and Swift 6.4+ (`winget install --id Swift.Toolchain`).

```bat
scripts\build-windows.cmd build --build-system native --product versailles-win
scripts\build-windows.cmd run --build-system native versailles-win probe
scripts\build-windows.cmd run --build-system native versailles-win screenshot --output shot.png
start "" powershell -STA -File scripts\windows-test-target.ps1
rem ^ open the disposable test target and note the PID shown in its title, press Enter on the line below,
rem ^ then click the test window during the start delay (the gate blocks typing while this terminal is in front)
scripts\build-windows.cmd run --build-system native versailles-win run "set the text box content to hello from versailles" --model <vision-model> --app-pid <pid> --start-delay 8
```

Run the exe through the script (it puts the Swift runtime DLLs on PATH) or
add `%LOCALAPPDATA%\Programs\Swift\Runtimes\*\usr\bin` to PATH yourself —
the bare exe fails with `STATUS_DLL_NOT_FOUND` otherwise. The `run` example
needs a configured key (`OPENAI_API_KEY` or `--api-key-env`) or a local
OpenAI-compatible server; it is unverified without one.

Every step passes the same `SafetyGate` as macOS before executing (Windows
shells and system tools are recognised by executable name; the catalog is
narrower than the macOS bundle-id lists), and steps the gate marks for
confirmation ask `y/N` on the terminal. Input is refused while the agent's
own console is in front. Screenshots are PNG (no JPEG encoder yet).
`activate` surfaces Windows' foreground denial as an error instead of
bypassing it; observation can be scoped per process with `--app-pid` so no focus change is needed. UIA change events
and real-user input interruption are not wired yet (those streams stay
silent): Esc/mouse do not stop the agent, only Ctrl+C between steps does.
The screenshot is sent to the provider **unmasked** — only the UIA text
tree is redacted, there is no OCR masking on Windows yet; with `--app-pid`
the capture is cropped to that window only (otherwise the whole monitor). Config-file ownership is not verified
on Windows (no POSIX mode/owner model); the agent-test keys file is only
accepted inside the user profile directory instead. The test target runs
inside PowerShell, so the gate treats its window as a shell surface and
asks high-risk confirmation for edits to it. Known difference: a
wrong-port connection may be reported as a timeout instead of unreachable
on Windows (corelibs URLSession surfaces refusal very slowly).

## Status

Pre-alpha. Under active development; APIs and behavior may change.

## License

Licensed under the Apache License, Version 2.0. See `LICENSE` and `NOTICE`.
