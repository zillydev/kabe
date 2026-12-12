# kabe — Features

Kabe plays local movies as native macOS desktop wallpaper using Swift and AVFoundation.

> **Maintenance:** this is the index of what the app can do now. Add an entry on the feature branch, as the last step before merging a NEW capability, so it lands in the same commit as the feature. Only a substantive, user-facing capability gets one: a bug fix, a restored default, a keybinding that makes something work as anyone would expect, or plumbing gets none, and when unsure, add nothing. Group entries under area headings. Each is `- **Name** — one or two lines on what it does for the user. Reach: how a user gets there. Proof: scripts/proofs/<name>.sh`, ending with `→ <spec name>` when it has a design spec in `docs/specs/`. `Reach` and `Proof` make this the feature map agents verify and explore from: a feature the UI shows gets a proof, and a project without `scripts/proofs` leaves `Proof` out.

## Setup

- **Local installation and launch at login** — Install the silent companion and choose whether to start it when you sign in. Reach: `make install` puts Kabe in `~/Applications`. Use the installed executable with `login status`, `login on` or `login off`. Proof: `scripts/proofs.py` → [Installation and login](docs/specs/2026-12-12-login-install.md)

## Playback

- **Loop a local movie** — Play an MP4, MOV or M4V silently, filling the desktop while preserving the aspect ratio. Reach: Select a file with `Kabe play PATH` and choose the Kabe tile in System Settings → Wallpaper. Proof: `scripts/proofs.py` → [Local video loop](docs/specs/2026-12-12-video-loop.md)
- **Automatic desktop pause** — Playback pauses when windows cover at least 90% of every active display, the session becomes inactive, or the display or system sleeps. It resumes when all pauses clear. Reach: Play a movie, then use `Kabe coverage PERCENT` to adjust the threshold and `Kabe status --json` to see the reasons. Proof: `scripts/proofs.py` → [Automatic desktop suspension](docs/specs/2026-12-12-auto-pause.md)
- **Battery-aware playback** — By default, pause in Low Power Mode or below 20% while on battery. Reach: After selecting a movie, use `Kabe power battery` to pause at any charge on battery, `Kabe power off` to ignore power and `Kabe power low` to restore the default. `Kabe status --json` reports the current power reading. Proof: `scripts/proofs.py` → [Battery-aware desktop playback](docs/specs/2026-12-12-power-policy.md)
- **Wallpaper previews and stills** — Wallpaper settings shows a frame from the selected movie. Kabe supplies the current frame when macOS requests a still. Reach: Choose a movie and open System Settings → Wallpaper. Proof: `scripts/proofs.py` → [Wallpaper snapshots](docs/specs/2026-12-12-wallpaper-snapshots.md)
- **Lock Screen playback** — The wallpaper plays behind the lock UI, even when desktop playback is paused manually or by coverage or battery rules. Display and system sleep pause the movie. Reach: Select Kabe as the desktop wallpaper and lock the Mac. Proof: `scripts/proofs.py` → [Lock Screen playback](docs/specs/2026-12-12-wallpaper-snapshots.md)
- **Pause and resume** — Hold the current frame and continue from that position. Reach: `Kabe pause`, `Kabe resume`, and `Kabe status --json` for playback progress. Proof: `scripts/proofs.py` → [Local video loop](docs/specs/2026-12-12-video-loop.md)
