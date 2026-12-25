# Versailles

Versailles is an open-source voice assistant that uses your Mac for you. You
speak or type, it looks at the screen, clicks, types and scrolls, and you can
stop it at any moment.

It is bring-your-own-key (BYOK): you choose the models and use your own API
keys or subscriptions. It is written in Swift 6.

**Pre-alpha.** Things change quickly and some of them will break.

## What it does today

- **Voice or text.** Hold ⌥Space to talk, or tap it to type. Optionally, call it
  by name ("Versailles, open YouTube"). It can hear you over music your Mac is
  playing through speakers: allowed to hear that sound, it takes it out of the
  microphone. When it is not, it turns the sound down instead while you hold the
  shortcut, or speak after calling its name (not with headphones). Settings ›
  Voice has a switch for turning it down, and your choice there always wins.
  Names it keeps mishearing go in Settings › Voice › Words you use.
- **Acts on the screen.** Opens and closes apps, clicks, types, scrolls and
  works through requests with several steps. Say "click" and what a button or a
  link says.
- **Posts.** Likes, saves, reposts, comments, follows and unfollows for you, on
  X and other sites: "like Debora's post", "comment on this post: nice day",
  "stop following Ana Luz". When more than one post fits, it asks which one, and
  you answer "Caio's" or "the second one".
- **Writes and corrects.** With a note or a document open, "write a poem" goes
  straight into it. With another app in front, "create a note" (or document, or
  spreadsheet) opens Notes, Pages or Numbers and makes it there. Then say "go
  on", "make it shorter", "change the title to Tide" or "delete the last line".
  It works on your own text too, and changes only what you asked for.
- **Conversation.** With "Listen when I call Versailles" on, you can go on right
  after a request without the name: "a bit more", "now in English", "open the
  second one". It remembers the last few exchanges for up to two minutes.
- **Browser.** Opens sites by name, switches tabs, and searches YouTube, Google,
  Wikipedia, GitHub, Amazon and Mercado Livre.
- **Music and video.** Play, pause, skip, seek, volume and full screen.
- **Questions and sums.** Answers appear in the pill, the small panel where you
  talk to it, and can be read aloud. The Mac itself answers simple sums, the
  time and date (here or in another city), "good morning" and "who are you?".
- **Confirmations.** By default it asks before deleting something for good and
  before using password managers or installers. When you speak without the
  shortcut, it also asks before sending, publishing, paying or buying. To post
  and send without being asked, turn off "Send or publish, when I speak without
  the shortcut". In Settings you can have it ask every time before sending,
  paying, quitting apps and more. Some things, such as password and card fields,
  are always blocked. When you asked by voice, answer with a click, or just say
  "confirm" or "cancel". Paying, sharing and the like also need its name
  ("Versailles, confirm"). Deleting, installers, password managers, the terminal
  and system settings need the shortcut held down to confirm, or a click.
- **Stops when told.** Say "stop" (or "pare"), press Escape, or take the mouse.

Simple commands run on the Mac without calling a model. Everything else needs a
decision model.

The app follows your Mac's language: Portuguese if that is the first one, English
otherwise. Commands work in both.

## Model providers

You add them in Settings. Keys are stored in the macOS Keychain.

| Used for | Options |
|---|---|
| Decisions (what to do next) | TypeSafe Jev, Google Gemini Decisions, OpenCode, QuebraGalho, or none (local commands only) |
| Text (multi-step requests, writing, answers) | OpenAI, Anthropic, Google Gemini, OpenRouter, Ollama, LM Studio, OpenCode, QuebraGalho, any OpenAI- or Anthropic-compatible endpoint, your ChatGPT plan, or your Claude subscription through an installed Claude Code (after a risk notice) |
| Speech to text | Apple (on the Mac, macOS 26+), Apple + Parakeet (both on the Mac, checking each other; Apple Silicon; Parakeet Ultra, with 25 languages including English and Portuguese, is downloaded on request and works alone before macOS 26), or OpenAI (cloud) |
| Spoken replies | Off until you turn them on in Settings; the macOS voices or OpenAI |

## Download

You need a Mac with Apple Silicon and macOS 14 or later.

1. Get `Versailles-<version>.dmg` and its `.sha256` file from
   [Releases](https://github.com/graseeel/Versailles/releases).
2. To check the download, run this in the folder with both files:
   `shasum -a 256 -c Versailles-<version>.dmg.sha256`
3. Open the `.dmg`, drag Versailles to Applications, and open it from there. It
   lives in the menu bar and walks you through the setup.

From 0.2.1 on, Versailles updates itself: it brings new versions in the
background and puts them in when you restart it from the menu or quit it. You
can turn this off in Settings › General. To update an older version, quit it and
replace the copy in Applications.

## Build from source

You need macOS 14 or later and Xcode 27 / Swift 6.4 or newer. Swift 6.3
(Xcode 26) crashes while compiling
`Sources/VersaillesMac/AppShell/ShellWindow.swift`.

```sh
git clone https://github.com/graseeel/Versailles
cd Versailles
scripts/package-app.sh --install
open ~/Applications/Versailles.app
```

The script signs the app with a stable local identity, so macOS permissions
survive rebuilds. The build stays outside the repository, in
`~/.versailles-build/`. Do not run the bare SwiftPM executable: macOS would give
the permissions to your terminal instead.

## Permissions

Only you can grant them. The app shows what is missing and opens the right pane
in System Settings.

| Permission | Why | Required |
|---|---|---|
| Accessibility | Read what is on screen and act on it | Yes |
| Screen & System Audio Recording | See images on the screen, and take the sound your Mac plays out of the microphone | No. Without it, the app only knows the text and buttons that apps report, and music on the speakers can cover your voice, so the app turns it down while you speak. For the music alone, macOS 14.2 or later can allow just the sound: click **Allow** on this line |
| Input Monitoring | Notice when you take over | Yes |
| Microphone, Speech Recognition | Voice | Only for voice |

## Windows

The portable targets (`VersaillesCore`, `VersaillesProviders`,
`VersaillesPlatform`, `VersaillesRuntime`, `versailles-mcp`) build on
Windows, along with a full Windows platform layer, a desktop app, and a
CLI agent.

Prerequisites: Visual Studio 2022 (any edition) with the **C++ workload**
and a Windows 11 SDK, plus Swift 6.4+ (`winget install --id Swift.Toolchain`).

### Desktop app — `VersaillesWinApp`

A native Win32 shell (no SwiftUI): system-tray icon, a global hotkey
(`Ctrl+Alt+Space` until you record another), a floating invocation bar for
text/voice input, and a Settings window with the nine sections of the Mac's,
in Portuguese or English, that stores API keys in Windows Credential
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

### What it shares with the Mac app

Requests go through the same grammar, planner and safety gate, so these work
the same: tabs by voice, by position or by name; the player ("pausa",
"próxima música", "pula 30 segundos", full screen) and the volume; continuous
scrolling; requests in several steps; opening a site by the short name your
browsers' history knows; the system's default browser; writing straight into
the field; the sound of the computer lowered while you speak; the answer to a question
written under the pill while it comes; and your Claude
plan through an installed Claude Code (`claude.exe`), after a notice of the
risk. The gate also gets the same facts: the clipboard before a paste, the
address and kind of a web page (payment, bank, conversation), and dialogs.

Mac shortcuts are translated on the way out (`Cmd+Q` is `Alt+F4`, full screen
is `F11`, back is `Alt+Left`; the others are the same key with `Ctrl`).

Voice on Windows is recognized on your computer once you download a model in
Settings › Voice: Parakeet v3 (693 MB, the faster one) or
Fluid Speech Pro (822 MB, fewer errors, some seven times slower on a laptop's
processor). Both know 25 languages, Portuguese and English among them, and need
no key. "Voice over the internet" uses your provider's transcription instead.

Not on Windows: calling by name and the stop-only microphone, music and echo
filtering of the microphone, the tab search of a browser whose tab strip
cannot be read, and ChatGPT sign-in.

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
- Screenshot masking covers UIA-reported password fields and what shows of
  the windows of known password managers; there is no OCR-based masking.
- `activate` surfaces Windows' foreground denial as an error instead of
  bypassing it; with `--app-pid` the capture is cropped to that window only
  (otherwise the whole monitor). Config-file ownership is not verified on
  Windows (no POSIX mode/owner model); the agent-test keys file is only
  accepted inside the user profile directory. A wrong-port connection may
  be reported as a timeout instead of unreachable (corelibs URLSession).

## Linux

Ubuntu 26.04 with its GNOME desktop (GNOME Shell 50, on Wayland). Other
desktops and versions are not supported yet; the portable targets build on any
Linux, and the desktop part only where its libraries are.

```sh
sudo apt install libglib2.0-dev libsecret-1-dev libpng-dev libturbojpeg0-dev libpulse-dev libsqlite3-dev dpkg-dev
scripts/package-linux.sh                        # a .deb in ~/.versailles-build/
sudo apt install ~/.versailles-build/versailles_*.deb
```

Open Versailles, then **log out and in again, once**: on Wayland only the shell
may see the windows, press keys and take pictures, so Versailles brings a small
GNOME extension, which GNOME loads at login. It obeys only the programs in
`/usr/lib/versailles`, takes no picture and presses nothing while the system
asks for a password, and is off while the screen is locked.

`Ctrl+Alt+Space` opens the bar, until you record another shortcut. The pill,
the questions and the icon by the clock are drawn by the extension and are left
out of the pictures sent to providers. Keys go to the system keyring. Speech is
recognized on the computer, with the models of Settings › Voice. The natural
voice of the answers, in Portuguese and English, is a download there too
(169 MB); without it, and in other languages, eSpeak NG reads them.

It shares the session, the grammar, the safety gate and Settings with the
Windows app, so what is in "What it shares with the Mac app" works here too.

`versailles-linux` does from a terminal what is useful to diagnose: `probe`,
`windows`, `screenshot`, `run "…"`, `open`, `say`, `listen`, `permissions`,
`hardware` and `secrets`. For the extension to answer a build of yours, start
the shell with `VERSAILLES_SHELL_TRUSTS=<folder of the build>/` (the last slash counts). More in
[`docs/arquitetura/linux.md`](docs/arquitetura/linux.md) (Portuguese).

## Privacy

- **No telemetry.** The app sends no usage data or error reports on its own.
  The local error log is off until you turn it on.
- **Voice is transcribed on your Mac** with the Apple voice, Parakeet or
  both. If you choose cloud transcription, your audio goes to that provider.
- **Models see what they need.** Your decision and text providers can receive
  your request, text from the screen and screenshots.
  When a request goes on from the last one ("and how many people live there?")
  or comes right after it without the name, the text provider also gets your
  last three exchanges, at most two minutes old. If you ask to change or go on
  with a text, the app's or your own, the provider gets that text too. They stay
  in memory, never in a file, and passwords and cards are left out.
- **Listening for the name is off by default.** When on, the microphone stays
  open (macOS shows the orange dot) and audio is checked on the Mac until you
  call. For 25 seconds after a request, a short phrase without the name, or a
  longer one (up to 25 words) that asks for something or lists items, even one
  said to somebody else, may go to the text provider, with the text of the
  window in front and no picture, to tell whether it was for the app. What is
  clearly for somebody in the room stays on the Mac, and so does everything said
  with a password, bank or payment screen in front.
- **The Mac's sound cleans the microphone.** With the microphone open (also
  while it waits for its name) and another app playing through a speaker, the
  app captures the Mac's sound too. It stays in memory: it is not saved to a file
  or sent anywhere. macOS shows its recording sign meanwhile.
- **Updates.** Once a day the app asks GitHub if there is a new version and
  downloads it. The request has nothing about you or your Mac, though GitHub sees
  your IP address, as with any site. The new version only goes in if it has the
  same Apple signature as the app you are running and was approved by Apple. Turn
  it off in Settings › General and the app only asks when you click.
- **Browser history** is read locally to open sites by name. You can turn this
  off in Settings.

## Not there yet

- Linux beyond Ubuntu 26.04 with GNOME.
- A TV, another device or people talking nearby can still confuse it. It only
  removes sound that comes from this Mac.
- The MCP server (`versailles-mcp`) is only a placeholder.

## Documentation

Design notes, measurements and the security model are in [`docs/`](docs/), in
Portuguese. Start with [`docs/PLANO.md`](docs/PLANO.md).

## Contributing

Read [CONTRIBUTING.md](CONTRIBUTING.md), in Portuguese and English, before you
open an issue or a pull request.

## License

Licensed under the Apache License, Version 2.0. See `LICENSE` and `NOTICE`.
