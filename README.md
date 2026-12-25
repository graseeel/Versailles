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

- Windows and Linux. Parts of the code are portable, but there is no app.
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
