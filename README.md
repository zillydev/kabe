# Kabe

Kabe plays a local movie as native macOS wallpaper on the desktop and Lock Screen. It runs silently without a Dock icon or menu bar item. The build targets Apple silicon and macOS 26 or later. The wallpaper extension uses private macOS interfaces tested on macOS 27.2.

## Install a local build

Build with Apple Command Line Tools, Swift 6.4 and Python 3. From the checkout, `make package` creates `build/Kabe.zip` without installing or launching anything. The archive is signed ad hoc for local use and is not notarized.

To install, run `make install` from the checkout. It verifies the signed app and extension, installs `Kabe.app` in your home Applications folder and starts the companion in the background. It refuses to replace an existing copy. Wallpaper selection and launch at login are separate choices.

## Play a movie

In the examples, `Kabe` means the executable at `~/Applications/Kabe.app/Contents/MacOS/Kabe`. The installer prints its full path. It leaves your shell configuration alone.

1. Run `Kabe play PATH` with the full path to a readable MP4, M4V or MOV. Kabe stages a private copy and prints the selected movie and settings.
2. In System Settings → Wallpaper, select the Kabe tile showing your movie. Selecting another movie with `play` replaces the staged copy.
3. Use `Kabe status --json` to inspect the wallpaper's last report. It is available after activation and can outlive the running extension.

| Command | Effect |
|---|---|
| `Kabe login status` | Read the system login item setting. A fresh install starts with it off. |
| `Kabe login on` / `Kabe login off` | Start the companion automatically at sign-in or remove it from login items. If approval is required, check Login Items in System Settings. |
| `Kabe pause` / `Kabe resume` | Hold or release the desktop frame. Other automatic pause reasons still apply. |
| `Kabe coverage 90` | Pause when windows cover at least 90% of every active display. Accepts 1–100. |
| `Kabe power low` | Pause in Low Power Mode or below 20% on battery. This is the default. |
| `Kabe power battery` / `Kabe power off` | Pause whenever on battery or ignore power changes. |

The awake Lock Screen plays through manual, coverage and power pauses. Display or system sleep suspends the movie. Screen Saver support is outside the scope of this app.

## Remove or replace

Choose another wallpaper, run `Kabe login off` and quit Kabe in Activity Monitor. Move the installed app to the Trash. The staged movie, poster and preferences remain in `/Users/Shared/Kabe`. Keep this folder to reuse the selection. Remove it only if you own it and want to discard the data.

## Development

See [the command map](AGENTS.md), [feature index](FEATURES.md) and [verification criteria](docs/specs/2026-12-12-kabe.md). Use `make test` for headless checks, `make hardware` for an isolated renderer measurement and `make proofs` for installation, sign-in and live wallpaper checks in a disposable Mac.
