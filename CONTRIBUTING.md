# Contributing

## Build and test

Requires macOS 15 or later and Xcode 16.

```sh
swift build
swift test
scripts/bundle.sh             # build/Headroom.app
scripts/bundle.sh --install   # also installs it and the command line tool
```

`bundle.sh` builds with `-j 4` on purpose: this app exists because full-core builds in parallel swamp a Mac. Set `JOBS` to change it, and `SIGN_IDENTITY` to sign with something other than an ad-hoc signature.

## Screenshots

The app can draw its menu to a PNG without opening a window. `--demo` uses made-up data, so a picture never shows real process, project or branch names. Use it for anything that goes into a pull request.

```sh
APP="$(swift build --show-bin-path)/HeadroomApp"
"$APP" --render now.png --demo                    # short of memory
"$APP" --render hot.png --demo --hot               # hot, with builds slowed
"$APP" --render calm.png --demo --calm --dark     # calm, dark
"$APP" --render update.png --demo --calm --update # a new version is ready
"$APP" --render list.png --demo --page processes --filter apps --open
```

Pages: `processes`, `activity` (History), `rules` (Settings), `disk`, `ask`.

## The icon

An H: the crossbar is how full the memory is, and the space above it is the headroom. The source is `Resources/AppIcon.icon` (opens in Icon Composer). After a change, run `scripts/icon.sh` (Xcode 26 or later) and commit the compiled files with it.

## Where things go

| Change | Place |
|---|---|
| A new kind of thing to recognise | `Attribution.swift`, with a process tree in `AttributionTests.swift` |
| A new rule for what is wrong | `Detectors.swift` |
| Something Headroom does by itself | A setting in `Settings.swift`, a row on the Settings page, and an event on the History page. Nothing automatic without all three. |
| A new command for agents' builds to wait on | `BuildGate.heavyPatterns` |

## Conventions

- Logic lives in `HeadroomCore` and is tested there; views stay thin.
- Tests that touch real processes start their own and never change the user's settings file.
- Anything that ends or deletes something is off by default and says what it will do before it does it.
- Commits follow Conventional Commits (`feat:`, `fix:`, `docs:`…). One pull request per logical change, with before and after pictures when the menu changes.
