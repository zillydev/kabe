# Changelog

What changed in each release, written for people using the app. Build-time detail is left out; the commit history has it.

> **Maintenance:** add entries under **Unreleased** on the feature branch, alongside the `FEATURES.md` update. At release time that heading becomes the version.

## Unreleased

- Install or update Kabe in `~/Applications` with `make install`, which replaces any existing bundle cleanly, enables launch at login automatically, and reloads `WallpaperAgent` when updating an active wallpaper.
- Configure Kabe live through `~/.config/kabe/config.json` (`video`, `coverage_threshold`, and `power_policy`) with strict key validation and no Dock icon, menu bar item, or CLI.
- Play a local MP4, MOV or M4V as a silent looping desktop and Lock Screen wallpaper with hardware decoding, track orientation support, pause-time decoder teardown, display-layer stall recovery, and automatic window-coverage, battery/Low Power Mode, and sleep suspension.
- Keep battery and Low Power Mode pauses enforced on the Lock Screen while playing through desktop window coverage.
- See the selected movie in Wallpaper settings and the current frame when macOS requests a still.
- Resume HEVC and H.264 movies made by ffmpeg-based tools without freezing after windows cover the desktop, and restart a movie that hits a playback error.
- Show the held frame on a display connected while playback is paused.
- Restart the companion and wallpaper when a failed `make install` puts the previous version back.
- Delete movie copies left half finished in `/Users/Shared/Kabe` when Kabe was stopped while copying.
- Keep following `~/.config/kabe/config.json` after its folder is deleted and created again.
- Unfreeze the wallpaper within seconds if the background companion dies while playback is paused, and start the companion again.
