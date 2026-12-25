# Kabe

Kabe plays a local movie as native macOS wallpaper on the desktop and Lock Screen. It runs silently without a Dock icon, menu bar item, or CLI. The build targets Apple silicon and macOS 26 or later. The wallpaper extension uses private macOS interfaces tested on macOS 27.2.

## Install a local build

Build with Apple Command Line Tools, Swift 6.4 and Python 3. From the checkout, `make package` creates `build/Kabe.zip` without installing or launching anything. The archive is signed ad hoc for local use and is not notarized.

To install or update, run `make install` from the checkout. It verifies the signed app and extension, replaces any existing `~/Applications/Kabe.app`, enables launch at login in System Settings → General → Login Items & Extensions, and starts the companion in the background. Wallpaper selection stays in System Settings.

## Configure a movie

Edit `~/.config/kabe/config.json`. Kabe watches the file live and reloads automatically on save:

```json
{
  "video": "~/Movies/loop.mp4",
  "coverage_threshold": 90,
  "power_policy": "low"
}
```

| Key | Default | Effect |
|---|---|---|
| `video` | *(required)* | Path to a readable MP4, M4V or MOV (`~` expands to your home directory). Kabe stages a private copy and poster in `/Users/Shared/Kabe`. |
| `coverage_threshold` | `90` | Pause desktop playback when opaque windows cover at least this percentage (1–100) of every active display. |
| `power_policy` | `"low"` | `"low"` pauses in Low Power Mode or below 20% on battery; `"battery"` pauses whenever on battery; `"off"` ignores power changes. |

1. Save `~/.config/kabe/config.json` with your movie path.
2. In System Settings → Wallpaper, select the Kabe tile showing your movie.

The awake Lock Screen plays through window-coverage pauses while continuing to respect battery, Low Power Mode, and display or system sleep. Screen Saver support is outside the scope of this app.

## Remove

Choose another wallpaper in System Settings first, because the Kabe wallpaper reopens its companion when it stops. Then toggle Kabe off in System Settings → General → Login Items & Extensions, quit Kabe in Activity Monitor, and move `~/Applications/Kabe.app` to the Trash. Remove `~/.config/kabe/config.json` and `/Users/Shared/Kabe` if you want to discard your settings and staged media.

## Development

See [the command map](AGENTS.md), [feature index](FEATURES.md) and [configuration spec](docs/specs/2026-12-13-config-driven-ux.md). Use `make test` for headless checks, `make hardware` for an isolated renderer measurement and `make proofs` for installation, sign-in and live wallpaper checks in a disposable Mac.

## Acknowledgments

`WallpaperExtensionKit` XPC selectors and wire formats in `KabeWallpaperKit` are adapted from [Aerial](https://github.com/JohnCoates/Aerial) ([MIT License](LICENSES/Aerial-MIT.txt)).
