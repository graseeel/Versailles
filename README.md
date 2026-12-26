# Versailles

Versailles is a free, open-source voice assistant that uses your Mac or Windows
PC for you. You speak or type, it looks at the screen, clicks, types and
scrolls, and you can stop it at any moment.

It is bring-your-own-key (BYOK): you choose the models and use your own API
keys or subscriptions. Nothing that exists today will be locked behind a paid
plan. It is written in Swift 6.

**Pre-alpha.** Things change quickly and some of them will break.

## Download and install

Get the installer and its `.sha256` file from
[Releases](https://github.com/graseeel/Versailles/releases).

### Mac

You need a Mac with Apple Silicon (M1 or later) and macOS 14 or later. The app
is signed and notarized by Apple.

1. Download `Versailles-<version>.dmg` and `Versailles-<version>.dmg.sha256`.
2. To check the download (optional), run this in the folder with both files:
   `shasum -a 256 -c Versailles-<version>.dmg.sha256`
3. Open the `.dmg`, drag Versailles to Applications, and open it from there. It
   lives in the menu bar and walks you through the setup.

From 0.2.1 on, Versailles updates itself: it downloads new versions in the
background and installs them when you restart from the menu or quit. You can
turn this off in Settings › General. To update an older version, quit it and
replace the copy in Applications.

### Windows

You need Windows 10 version 1709 or later, or Windows 11, on a 64-bit Intel or
AMD processor, or an ARM PC with Windows 11.

The installer has no paid digital certificate, so your browser and Windows warn
you before opening it. Download it only from the Releases page.

1. Download `Versailles-Setup-<version>.exe` and
   `Versailles-Setup-<version>.exe.sha256`.
2. To check the file (optional), open PowerShell or Terminal in that folder, run
   `Get-FileHash .\Versailles-Setup-<version>.exe -Algorithm SHA256`, and
   compare the `Hash` with the code inside the `.sha256` file.
3. Open `Versailles-Setup-<version>.exe`. On the blue screen **"Windows
   protected your PC"**, click **More info** and then **Run anyway**. If there is
   no **Run anyway**, Smart App Control is on, and Versailles cannot be installed
   on that PC yet. Do not turn the protection off.
4. Click **Install**, then leave **Launch Versailles** checked and click
   **Finish**. It installs only for your account — no administrator password is
   needed. The icon sits near the clock (it may start behind the `^` arrow), and
   the first launch walks you through setup.

Step-by-step guide with screenshots (including browser warnings and Windows 11
Smart App Control): [docs/windows/install.md](docs/windows/install.md) (in
Portuguese: [docs/windows/instalar.md](docs/windows/instalar.md)).

Updates on Windows are signed with a key held only by the project's author. The
app checks the signature and the SHA-256, and installs the update when you quit
or click **Restart and Update**. If the new version fails to start, the app goes
back to the previous one. You can turn automatic updates off in Settings ›
General.

What is different from the Mac:

- **Shortcut:** `Ctrl+Alt+Space` instead of `⌥Space`.
- **Voice:** you download it in the setup or in Settings › Voice. It needs 6 GB
  of memory. With Parakeet v3 loaded, the app takes 700 to 950 MB; when idle,
  about 100 MB or less.
- **Permissions:** only the microphone. Windows does not ask before an app reads
  the screen, clicks or types.
- **Out of reach:** programs opened as administrator, and the password and
  permission windows of Windows.
- **Open tabs:** the search through all of them works in Edge and Chrome only.

This is the first Windows version. It was tested on Windows 11 in a virtual
machine, with a real microphone, and on test machines in the cloud. See
[Not there yet](#not-there-yet) for what has not been proven.

## What it does today

- **Voice or text.** Hold the shortcut to talk (`⌥Space` on Mac,
  `Ctrl+Alt+Space` on Windows; both can be changed in Settings), or tap it to
  type. Optionally, call it by name ("Versailles, open YouTube"). It can filter
  out sound your computer plays through speakers: on Mac, once allowed to hear
  system audio, it removes it from the microphone (otherwise it lowers the
  volume while you speak, except with headphones); on Windows, it captures
  system output directly without a permission prompt. On both systems,
  Settings › Voice has a switch to lower the volume while you speak, and your
  choice there always wins. Names it keeps mishearing go in Settings › Voice ›
  Words you use.
- **Acts on the screen.** Opens and closes apps, clicks, types, scrolls and
  works through requests with several steps. Say "click" and what a button or a
  link says.
- **Posts.** Likes, saves, reposts, comments, follows and unfollows for you, on
  X and other sites: "like Debora's post", "comment on this post: nice day",
  "stop following Ana Luz". When more than one post fits, it asks which one, and
  you answer "Caio's" or "the second one".
- **Writes and corrects.** With a note or a document open, "write a poem" goes
  straight into it. With another app in front, "create a note" (or document, or
  spreadsheet) opens Notes, Pages or Numbers on Mac, or Notepad (or an open
  notes app), Word, Excel or LibreOffice on Windows, and makes it there. Then
  say "go on", "make it shorter", "change the title to Tide" or "delete the last
  line". It works on your own text too, and changes only what you asked for.
- **Conversation.** With "Listen when I call Versailles" on, you can go on right
  after a request without the name: "a bit more", "now in English", "open the
  second one". It remembers the last few exchanges for up to two minutes.
- **Browser.** Opens sites by name (including sites your browser history knows),
  switches tabs, searches open tabs (on Windows, Edge and Chrome support the
  tab-search shortcut), and searches YouTube, Google, Wikipedia, GitHub, Amazon
  and Mercado Livre (plus YouTube Music on Windows).
- **Music and video.** Play, pause, skip, seek, volume and full screen.
- **Questions and sums.** Answers appear in the pill, the small panel where you
  talk to it, and can be read aloud. The app answers simple sums, the time and
  date (here or in another city), "good morning" and "who are you?" locally.
- **Confirmations.** By default it asks before deleting something for good and
  before using password managers or installers. When you speak without the
  shortcut, it also asks before sending, publishing, paying or buying. To post
  and send without being asked, turn off "Send or publish, when I speak without
  the shortcut". In Settings you can have it ask every time before sending,
  paying, quitting apps and more. Some things, such as password, card and tax ID
  fields, are always blocked. When you asked by voice, answer with a click, or
  just say "confirm" or "cancel". Paying, sharing and the like also need its
  name ("Versailles, confirm"). Deleting, installers, password managers, the
  terminal and system settings need the shortcut held down to confirm, or a
  click.
- **Stops when told.** Say "stop" (or "pare"), press Escape twice (or once to
  close the bar or an open conversation), move or click the mouse, or press a key.

Simple commands run on your computer without calling a model. Everything else
needs a decision model.

The app follows your system's language: Portuguese if that is the first one,
English otherwise. Commands work in both.

## Model providers

You add them in Settings. Keys are stored in the macOS Keychain on Mac and in
Windows Credential Manager on Windows.

| Used for | Options |
|---|---|
| Decisions (what to do next) | TypeSafe Jev, Google Gemini Decisions, OpenCode, QuebraGalho, or none (local commands only) |
| Text (multi-step requests, writing, answers) | OpenAI, Anthropic, Google Gemini, OpenRouter, Ollama, LM Studio, OpenCode, QuebraGalho, any OpenAI- or Anthropic-compatible endpoint, your ChatGPT plan, or your Claude subscription through an installed Claude Code (after a risk notice) |
| Speech to text (Mac) | Apple (on the Mac, macOS 26+), Apple + Parakeet (both on the Mac, checking each other; Apple Silicon; Parakeet Ultra, with 25 languages including English and Portuguese, is downloaded on request and works alone before macOS 26), or OpenAI-compatible (cloud) |
| Speech to text (Windows) | Downloaded on request in Settings › Voice (requires at least 6 GB of RAM): Parakeet v3 (~693 MB, faster) or Fluid Speech Pro (~822 MB, slower on CPU); both support 25 languages including English and Portuguese with no key, and when both are installed the second checks unclear phrases locally. An OpenAI-compatible cloud provider can also be turned on as a reserve |
| Spoken replies | Off until you turn them on in Settings; macOS voices (Mac), Windows voices (Windows), or an OpenAI-compatible cloud provider |

## Permissions

Only you can grant them. The app shows what is missing and opens the right page
in your system settings.

### Mac

| Permission | Why | Required |
|---|---|---|
| Accessibility | Read what is on screen and act on it | Yes |
| Screen & System Audio Recording | See images on the screen, and take the sound your Mac plays out of the microphone | No. Without it, the app only knows the text and buttons that apps report, and music on the speakers can cover your voice, so the app turns it down while you speak. For the music alone, macOS 14.2 or later can allow just the sound: click **Allow** on this line |
| Input Monitoring | Notice when you take over | Yes |
| Microphone, Speech Recognition | Voice | Only for voice |

### Windows

Windows does not ask for permissions to read the screen, click, type, or capture
system output for music filtering. Only **Microphone** access needs to be turned
on in Windows Settings › Privacy & security › Microphone (including desktop
apps) if you want to use voice.

Windows does not let Versailles act on programs opened as administrator, nor on
Windows password or UAC prompts.

## Privacy

- **No telemetry.** The app sends no usage data or error reports on its own.
  The local error log is off until you turn it on. A problem report only leaves
  when you choose to copy, save or send it.
- **Voice is transcribed on your computer** when you use local speech (Apple or
  Parakeet on Mac; Parakeet v3 or Fluid Speech Pro on Windows). If you turn on
  cloud transcription, your audio goes to that provider. The small model that
  hears "Versailles" by sound always runs locally and keeps no audio.
- **Models see what they need.** Your decision and text providers can receive
  your request, text from the screen and screenshots.
  When a request goes on from the last one ("and how many people live there?")
  or comes right after it without the name, the text provider also gets your
  last three exchanges, at most two minutes old. If you ask to change or go on
  with a text, the app's or your own, the provider gets that text too. They stay
  in memory, never in a file, and passwords, cards and password-manager windows
  are kept out.
- **Listening for the name is off by default.** When on, the microphone stays
  open (macOS shows the orange dot; Windows shows a microphone icon on the
  taskbar) and audio is checked locally until you call. For 25 seconds after a
  request, a short phrase without the name, or a longer one (up to 25 words)
  that asks for something or lists items, even one said to somebody else, may go
  to the text provider, with the text of the window in front and no picture, to
  tell whether it was for the app. What is clearly for somebody in the room
  stays on your computer, and so does everything said with a password, bank or
  payment screen in front, or containing a code.
- **Your computer's sound cleans the microphone.** With the microphone open
  (also while it waits for its name) and another app playing through speakers,
  the app captures the system's sound too. It stays in memory: it is not saved
  to a file or sent anywhere. On Mac, macOS shows its recording sign meanwhile.
- **Updates.** Once a day the app asks GitHub if there is a new version and
  downloads it (skipping metered networks and low battery). The request has
  nothing about you or your computer, though GitHub sees your IP address, as
  with any site. On Mac, a new version only goes in if it has the same Apple
  signature and was notarized by Apple. On Windows, it only goes in if its
  signature matches the author's key and the SHA-256 matches. Turn automatic
  updates off in Settings › General and the app only checks when you ask.
- **Browser history** is read locally (only after initial setup) to open sites
  by name. You can turn this off in Settings › Privacy.

## Not there yet

- Linux. It can be built for Ubuntu 26.04 with GNOME ([how](#linux)), and there is
  no release yet.
- A TV, another device or people talking nearby can still confuse it. It only
  removes sound that comes from the same computer.
- Not proven on Windows yet: calling it by name, "stop" in the middle of a
  request, reminders and calendar, hearing you over music, and use for days on
  end. With AI models, it was tested on requests given as text, not by voice.
  It has not been tested on an ordinary Intel or AMD PC, or on Windows 10.
- On Windows, holding the shortcut without speaking sometimes becomes a short
  word, such as "Yeah", and is taken as a request.
- The MCP server (`versailles-mcp`) is only a placeholder.

## Build from source

### Mac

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

### Windows

Prerequisites, building `VersaillesWinApp`, packaging the installer, the
`versailles-win` CLI, and Windows platform internals are documented in
[docs/windows/build.md](docs/windows/build.md).

### Linux

Ubuntu 26.04 with its GNOME desktop (GNOME Shell 50, on Wayland). There is no
release yet. The portable targets build on any Linux, and the desktop part only
where its libraries are.

```sh
sudo apt install libglib2.0-dev libsecret-1-dev libpng-dev libturbojpeg0-dev libpulse-dev libsqlite3-dev dpkg-dev
scripts/package-linux.sh                        # a .deb in ~/.versailles-build/
sudo apt install ~/.versailles-build/versailles_*.deb
```

Open Versailles, then **log out and in again, once**: on Wayland only the shell
may see the windows, press keys and take pictures, so Versailles brings a small
GNOME extension, which GNOME loads at login. It talks only to the app it opened
itself, by a private channel, takes no picture and presses nothing while the system
asks for a password, and is off while the screen is locked.

`Ctrl+Alt+Space` opens the bar, until you record another shortcut. The pill,
the questions and the icon by the clock are drawn by the extension and are left
out of the pictures sent to providers. Keys go to the system keyring. Speech is
recognized on the computer, with the models of Settings › Voice. The natural
voice of the answers, in Portuguese and English, is a download there too
(169 MB); without it, and in other languages, eSpeak NG reads them.

`versailles-linux` does from a terminal what is useful to diagnose: `probe`,
`windows`, `screenshot`, `run "…"`, `open`, `say`, `listen`, `permissions`,
`hardware` and `secrets`. The ones that need the screen work only with
`Resources/linux/development.js` copied beside the extension, which the package
never has. More in [`docs/arquitetura/linux.md`](docs/arquitetura/linux.md)
(Portuguese).

## Documentation

Design notes, measurements and the security model are in [`docs/`](docs/), in
Portuguese. Start with [`docs/PLANO.md`](docs/PLANO.md).

## Contributing

Read [CONTRIBUTING.md](CONTRIBUTING.md), in Portuguese and English, before you
open an issue or a pull request.

## License

Licensed under the Apache License, Version 2.0. See `LICENSE` and `NOTICE`.
