# AGENTS.md

Versailles is a Mac voice assistant that reads the screen and acts on it. It is a Swift package.
Read [CONTRIBUTING.md](CONTRIBUTING.md) for what can be sent and how. This file is what is easy to get wrong.

## Commands

Use the full Xcode 27 or newer.

```sh
scripts/check-portable.sh                      # seconds
scripts/test.sh                                # warnings are errors; first build takes about 5 min (M1, 8 GB)
scripts/test.sh --filter VersaillesCoreTests   # one test target or suite; builds only that target
scripts/package-app.sh                         # signed .app under ~/.versailles-build/; first time about 9 min
```

- Test with `scripts/test.sh`, not bare `swift test`: it skips the tests that need a permission or a screen.
- To only compile, use the flags of `scripts/test.sh`: `swift build --build-tests -Xswiftc -warnings-as-errors`.
  A plain `swift build` in the same folder recompiles everything, and so does the next `scripts/test.sh` (7 min each
  on a busy M1, against 5 s).
- With no graphical session (SSH, login window) some tests still fail. Say so; do not edit them to pass.
- Never run the bare app executable: macOS would give its permissions to the terminal.

## Map

- `Sources/VersaillesCore`: shared types, `FastPath` grammar, safety gate, events, journal. Builds on Linux.
- `Sources/VersaillesPlatform`: protocols for screen, input, apps, audio, overlay and secrets. Builds on Linux.
- `Sources/PortableAccelerate`: the functions of Accelerate the listening uses, in plain Swift, for systems without it. Builds on Linux.
- `Sources/VersaillesProviders`: decision, text and speech model providers. Builds on Linux.
- `Sources/VersaillesRuntime`: agent loop, planner, routing, execution, settings, onboarding. Builds on Linux.
- `Sources/VersaillesMac`: Accessibility, capture, input, audio, speech, overlay, windows, updates. Mac only.
- `Sources/VersaillesApp`: entry point and menu bar. Mac only.
- `Sources/VersaillesLinux`, `Resources/linux`: Ubuntu with GNOME. Linux only. See `docs/arquitetura/linux.md`.
- `relay/`: Node server that turns "Report a problem" into an issue. Test: `cd relay && node --test`.
- `bench/`: measurements. `spikes/`: early experiments. Neither is part of the root package or CI.

## Hard rules

- Add no third-party dependency.
- Keep Swift 6 concurrency checking clean. Support macOS 14: put newer APIs behind `#available`.
- In code that builds on Linux, import no Apple-only framework (`AppKit`, `AVFoundation`, `Security`, `os`...).
  Do not use `precondition` or `fatalError` there without `// portable-allow-trap: <reason>`.
- Write every shown or spoken text in Portuguese, with accents, and in English. Use `appText("…", "…")`;
  below `VersaillesRuntime`, use `localizedText`.
- An idle app costs nothing: add no loop, timer, polling or capture that runs while it waits.
- Never put what the person said, screen text or keys in a log, error, file or test. Invent test data.
- The safety gate (`Sources/VersaillesCore/Safety`) has the last word. Do not loosen it.
  Give a new action its risk in `RiskClassifier` and its `ConfirmationCategory`, when one fits.
  Keep these always blocked: passwords, card data, identity and bank numbers, and acting on a page whose
  text gives orders to the agent.
- In `FastPath`, write a general mechanism, never a canned answer for one phrase. Test a new phrasing in
  Portuguese and English, plus a near miss that must not fire.
- Add a test that fails without your fix. Use Swift Testing. A new test never waits on the real clock (inject
  it and step it, see `SteppedObservationClock`), plays sound, opens an app or asks for a permission.
- Do not change macOS permissions (TCC) or the person's keychains. Do not click system dialogs.
  `scripts/package-app.sh` may create its own signing keychain.
- Write comments in English that say why, with no names of people or tools.
- Leave `.github/workflows` and `scripts/release.sh` alone unless they are the subject.

## Before you hand it over

- Run `scripts/check-portable.sh` and `scripts/test.sh`. Report what failed.
- Screen changes need an image. One subject per pull request. No AI co-author or footer in commits.
- A new feature needs an issue and a "go ahead" first.
- The person opens the issue and the pull request, not you.

## Read more (in Portuguese)

- `docs/PLANO.md`: goals and decisions.
- `docs/arquitetura/contratos.md`: shared types and protocols. Add to them, and record the change there.
- `docs/arquitetura/ciclo.md`: the real-time loop.
- `docs/arquitetura/fastpath.md`: local commands. Tests read `fastpath-corpus.jsonl` beside it.
- `docs/arquitetura/testhost.md`: tests that need macOS permissions.
- `docs/seguranca/modelo-de-ameacas.md` and `politica-safetygate.md`: threats and the gate's rules.
