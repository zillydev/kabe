# Kabe

Native local video wallpaper for arm64 macOS 26+. Swift 6, SwiftPM, Apple Command Line Tools and Python 3. The silent companion watches `~/.config/kabe/config.json` and drives a sandboxed wallpaper extension playing one shared local video with automatic suspension.

## Map

- [Architecture & rendering spec](docs/specs/2026-12-12-kabe.md) and [config-driven UX spec](docs/specs/2026-12-13-config-driven-ux.md) cover the video pipeline, config file, pause policy, process boundary and acceptance criteria. For the private API probes see `ccm kb show macos/wallpaper-extensionkit-macos27.md`.
- `KabeCore` owns pure playback decisions, strict config decoding, power rules and coverage geometry with zero framework imports. Both the companion (`KabeApp`) and rendering library (`KabeWallpaperKit`) depend on it. `KabeWallpaperExtension` is the thin ExtensionFoundation entry point over the rendering library.
- `WallpaperConnection` dispatches XPC handlers FIFO on `DispatchQueue.main`. The picker model, snapshot and remote context in `KabeWallpaperKit` use the Aerial wire format ([MIT notice](LICENSES/Aerial-MIT.txt)); keep snapshot wire layout checks next to the private encoder.
- `SystemPower` reads IOKit in the companion independently of the window sampling timer. `DesktopMonitor` accepts an injectable `Environment` for unit tests and holds the exclusive directory lock on `/Users/Shared/Kabe/` while publishing `desktop.json`.
- `ConfigSync` serializes staging under `/Users/Shared/Kabe/.sync.lock`, copies media off the cooperative thread pool, extracts a 640 px midpoint poster with track orientation applied, and atomically publishes `control.json`.
- `CompanionApp` lets the extension reopen a companion it has seen die. `WallpaperHost` owns one `VideoRenderer` on the main actor across XPC connections and caches BGRA `IOSurface` snapshots per surface key. `VideoRenderer` demuxes compressed samples through a single generation-guarded real-time `VTDecompressionSession`, reorders B-frames dynamically up to 16 frames, applies track `preferredTransform`, tears down the decoder after 800 ms paused, and seek-resumes cleanly. Diagnostics write `status.json` only in tests or when `/Users/Shared/Kabe/diagnostics` exists.
- Installation uses `scripts/install.sh` on `build/Kabe.zip` to verify signatures, stop the running companion, replace `~/Applications/Kabe.app` (with rollback on `--enable-login` failure), open the companion in the background, and reload `WallpaperAgent` when replacing an active Kabe bundle.
- `Tests/KabeWallpaperKitTests/MovieFixture.swift` generates the test movie for both headless tests and the VM. Config-sync tests use private `KABE_DIRECTORY` and `KABE_CONFIG` overrides and skip Darwin notifications.

## Commands

Run from the current worktree. Bare `make` prints help.

| Command | What it does |
|---|---|
| `make lint` | Strict Swift formatting, checkout-local build paths, executable mappings, target graph and imports |
| `make app` | Build, sign and verify `build/Kabe.noindex/Kabe.app` locally |
| `make package` | Create `build/Kabe.zip` containing the signed app and license notice |
| `make install` | Install or update Kabe in `~/Applications`, enable launch at login, and open the companion. Agents run it only after the user says "merge", from the main copy: `make -C "$(ccm repo ls kabe --path)" install`. Never from a worktree |
| `make hardware` | Measure isolated 1080p release playback, pause and resume in `build/hardware.json` |
| `make test` | Lint, Swift unit and ABI tests with warnings as errors, release bundle and harness self-tests |
| `make proofs` | Install Kabe in a fresh headless Tart clone, verify launch at login across two boots, config-driven video looping, power rules, coverage suspension, snapshots and Lock Screen playback, and save evidence under `screenshots/video-*` |

`make proofs` needs Tart and uv. The pinned Cirrus macOS 27.2 image requires a 30 GB initial download. Tart caches the image and the driver removes each test clone after the second boot. The image has SIP enabled and Gatekeeper assessments disabled.

## Definition of done

1. Run `make test`. For a new custom check, plant a failing example in the corresponding `scripts/test_*.py` module.
2. Exercise the affected path headlessly and inspect its output. Keep the host wallpaper untouched. Never launch, register or install a worktree bundle on the host. Use `make proofs` for live activation changes and inspect its screenshots and logs.
3. Report mechanical evidence and remaining live or hardware checks separately. No guided hardware mode is available.
4. After the user says "merge", and never before: land with `ccm repo land <dir> -m "<subject>"` from the workspace root, close finished todos (`ccm todo done <id>`), then run `make -C "$(ccm repo ls kabe --path)" install` and report its result.
