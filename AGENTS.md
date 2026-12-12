# Kabe

Native local video wallpaper for arm64 macOS 26+. Swift 6, SwiftPM, Apple Command Line Tools and Python 3. The silent companion and sandboxed wallpaper extension play [one shared local video](docs/specs/2026-12-12-video-loop.md) with [automatic desktop suspension](docs/specs/2026-12-12-auto-pause.md) and support a [two-color diagnostic](docs/specs/2026-12-12-wallpaper-probe.md).

## Map

- [Product spec and milestones](docs/specs/2026-12-12-kabe.md) cover the pause policy, process boundary and acceptance criteria. For the private API probes see `~/my/Dev/Personal/kb/macos/wallpaper-extensionkit-macos27.md`.
- `KabeCore` owns pure playback decisions. Both the companion (`KabeApp`) and rendering library (`KabeWallpaperKit`) depend on it. `KabeWallpaperExtension` is the thin ExtensionFoundation entry point over the rendering library.
- Tests exercise the installed framework headlessly. The picker model, snapshot and remote context in `KabeWallpaperKit` use the Aerial wire format. [MIT notice](Aerial-LICENSE.txt).
- The [power policy](docs/specs/2026-12-12-power-policy.md) combines the selected rule with the current supply, charge and Low Power Mode. `SystemPower` reads IOKit in the companion. Keep the window sampling timer independent of power reads.
- [Installation and login](docs/specs/2026-12-12-login-install.md) use a signed local archive and the installed companion's main app login item. The guest runs the same installer as `make install`. Only the installed copy accepts login commands.
- The companion owns `control.json` (user commands) and `desktop.json` (live observations). The monitor holds the directory lock. The extension owns `status.json` and combines reasons in `KabeCore`. Keep system and display sleep independent.
- [Wallpaper snapshots and Lock Screen playback](docs/specs/2026-12-12-wallpaper-snapshots.md) use the current renderer. The companion stages a poster for the picker. Keep the snapshot wire layout checks next to the private encoder.
- The extension keeps one `WallpaperHost` on the main actor across XPC connections. A `VideoRenderer` owns a reader task and shared timebase per selected video. Keep decoded frames out of status files and UI callbacks.
- `Tests/KabeWallpaperKitTests/MovieFixture.swift` generates the test movie for both the headless tests and the VM. CLI tests use a private `KABE_DIRECTORY` and skip the Darwin notification.

## Commands

Run from the current worktree. Bare `make` prints help.

| Command | What it does |
|---|---|
| `make lint` | Strict Swift formatting, checkout-local build paths, executable mappings, target graph and imports |
| `make app` | Build, sign and verify `build/Kabe.noindex/Kabe.app` locally |
| `make package` | Create `build/Kabe.zip` containing the signed app and license notice |
| `make install` | User action only. Install and open the background companion in `~/Applications` |
| `make hardware` | Measure isolated 1080p release playback, pause and resume in `build/hardware.json` |
| `make test` | Lint, required playback and ABI tests with Swift warnings as errors, release bundle and harness self-tests |
| `make proofs` | Install Kabe in a fresh headless Tart clone, check launch at login across two boots, verify desktop colors, video looping, power rules, manual and automatic pauses, snapshots and Lock Screen motion, and save evidence under `screenshots/video-*` |

`make proofs` needs Tart and uv. The pinned Cirrus macOS 27.2 image requires a 30 GB initial download. Tart caches the image and the driver removes each test clone after the second boot. The image has SIP enabled and Gatekeeper assessments disabled.

## Definition of done

1. Run `make test`. For a new custom check, plant a failing example in the corresponding `scripts/test_*.py` module.
2. Exercise the affected path headlessly and inspect its output. Keep the host wallpaper untouched. Never launch, register or install a worktree bundle on the host. Use `make proofs` for live activation changes and inspect its screenshots and logs.
3. Report mechanical evidence and remaining live or hardware checks separately. No guided hardware mode is available.
