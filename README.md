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

## Status

Pre-alpha. Under active development; APIs and behavior may change.

## License

Licensed under the Apache License, Version 2.0. See `LICENSE` and `NOTICE`.
