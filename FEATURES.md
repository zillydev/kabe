# kabe — Features

Kabe plays local movies as native macOS desktop wallpaper using Swift and VideoToolbox.

> **Maintenance:** this is the index of what the app can do now. Add an entry on the feature branch, as the last step before merging a NEW capability, so it lands in the same commit as the feature. Only a substantive, user-facing capability gets one: a bug fix, a restored default, a keybinding that makes something work as anyone would expect, or plumbing gets none, and when unsure, add nothing. Group entries under area headings. Each is `- **Name** — one or two lines on what it does for the user. Reach: how a user gets there. Proof: scripts/proofs/<name>.sh`, ending with `→ <spec name>` when it has a design spec in `docs/specs/`. `Reach` and `Proof` make this the feature map agents verify and explore from: a feature the UI shows gets a proof, and a project without `scripts/proofs` leaves `Proof` out.

## Setup

- **Local installation and launch at login** — Install or replace the silent companion in `~/Applications`, enable launch at login automatically, and reload `WallpaperAgent` when updating an active bundle. Reach: run `make install` from the checkout; toggle off in System Settings → General → Login Items & Extensions. Proof: `scripts/proofs.py` → [Config-driven UX](docs/specs/2026-12-13-config-driven-ux.md)

## Playback

- **Config-driven local movie loop** — Play an MP4, MOV or M4V silently, filling the desktop while preserving aspect ratio, track orientation, and native bit depth, reloading automatically when `~/.config/kabe/config.json` changes. Reach: set `"video"` in `~/.config/kabe/config.json` and choose the Kabe tile in System Settings → Wallpaper. Proof: `scripts/proofs.py` → [Config-driven UX](docs/specs/2026-12-13-config-driven-ux.md)
- **Automatic desktop pause** — Playback pauses and releases the hardware decoder when opaque windows cover at least 90% of every active display, the session becomes inactive, or the display or system sleeps, and resumes seamlessly when all pauses clear. Reach: adjust `"coverage_threshold"` (1–100) in `~/.config/kabe/config.json`. Proof: `scripts/proofs.py` → [Architecture & rendering](docs/specs/2026-12-12-kabe.md)
- **Battery-aware playback** — By default, pause in Low Power Mode or below 20% while on battery across both desktop and Lock Screen. Reach: set `"power_policy"` to `"low"`, `"battery"`, or `"off"` in `~/.config/kabe/config.json`. Proof: `scripts/proofs.py` → [Architecture & rendering](docs/specs/2026-12-12-kabe.md)
- **Wallpaper previews and stills** — Wallpaper settings shows a frame from the selected movie. Kabe supplies the current frame when macOS requests a still. Reach: configure a movie in `~/.config/kabe/config.json` and open System Settings → Wallpaper. Proof: `scripts/proofs.py` → [Architecture & rendering](docs/specs/2026-12-12-kabe.md)
- **Lock Screen playback** — The wallpaper plays behind the awake Lock Screen even when desktop windows cover the screen, while continuing to respect battery, Low Power Mode, and display or system sleep. Reach: select Kabe as the desktop wallpaper and lock the Mac. Proof: `scripts/proofs.py` → [Config-driven UX](docs/specs/2026-12-13-config-driven-ux.md)
