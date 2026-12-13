# Changelog

What changed in each release, written for people using the app. Build-time detail is left out; the commit history has it.

> **Maintenance:** add entries under **Unreleased** on the feature branch, alongside the `FEATURES.md` update. At release time that heading becomes the version.

## Unreleased

- Install or update Kabe in `~/Applications` with `make install`, which cleanly replaces any existing bundle and enables launch at login automatically.
- Configure Kabe live through `~/.config/kabe/config.json` (`video`, `coverage_threshold`, and `power_policy`) with no Dock icon, menu bar item, or CLI.
- Play a local MP4, MOV or M4V as a silent looping desktop and Lock Screen wallpaper with automatic window-coverage, battery/Low Power Mode, and sleep suspension.
- Keep battery and Low Power Mode pauses enforced on the Lock Screen while playing through desktop window coverage.
- See the selected movie in Wallpaper settings and the current frame when macOS requests a still.
- Eliminate background `status.json` disk writes during normal playback.
