# Automatic desktop suspension

Kabe renders one movie across the desktop. Pause for coverage only when every active display meets the threshold. Pausing on the first covered display would freeze a visible second screen. The [Lock Screen](2026-12-12-wallpaper-snapshots.md) uses the same surface and keeps desktop pauses pending until unlock.

## Inputs and ownership

The silent app observes system and display sleep, session activity and lock changes independently. Each wake clears only its matching flag. A background launch and the bundled play command ensure a single monitor. An isolated CLI directory never starts an app. The companion samples onscreen, normal-level window bounds with alpha of at least 0.95 across all active displays in one Core Graphics pass per second. Use global display coordinates, clip and union rectangles exactly, skip unchanged geometry and slow to one sample per 15 seconds under a manual, session or [power](2026-12-12-power-policy.md) pause. Stop the sampling timer during display or system sleep. Refresh immediately on commands and lifecycle events. Coverage is an estimate based on bounds, with no pixel capture or window titles. Missing geometry cannot establish coverage.

The user selects an integer coverage threshold from 1 to 100 percent, default 90. Keep manual intent, the threshold and the command ID in the atomic control file. A separate atomic observation for the current movie lets the companion report changes without racing the CLI. The monitor holds an exclusive advisory lock on the directory throughout its lifetime. The extension combines both inputs on acquisition and notification, ignoring observations from a different movie or an absent monitor. Status reports lock activity and the reasons actually applied alongside the observed clock and frame count. Releasing a reason must never clear another one.

```mermaid
stateDiagram-v2
    [*] --> Idle
    Idle --> Playing: movie and surface available, no pauses
    Idle --> Held: movie and surface available, any pause
    Playing --> Held: first pause
    Held --> Held: some reasons still set
    Held --> Playing: last reason cleared
    Playing --> Idle: lost last surface or removed movie
    Held --> Idle: lost last surface or removed movie
```

## Verification

Check geometry against a pixel oracle including overlap and negative coordinates. Exercise all pause masks and lifecycle orderings, renderer suspension, CLI persistence and stale observations. Cover and uncover the real guest desktop with a regular window. Require a frozen clock and frame count under coverage, renewed motion on exposure and preservation of manual pause. Exercise guest lock and display sleep where supported. Reserve dark wake and physical display transitions for hardware.

## Guest measurements

On the pinned macOS 27.2 (26B123) guest the normal-level window covered 92.34% of the display. The clock held at 6.140293792 seconds and frame 153 through coverage, overlapping manual pause and removal of the window. With only coverage active, removal restored rate 1 and visible movement. The measurements come from guest desktop captures and CLI status collected by `make proofs`. Lock, sleep and wake checks are specified in [Wallpaper previews, snapshots and Lock Screen playback](2026-12-12-wallpaper-snapshots.md).

The proof leaves the session locked. Unlock, system sleep, dark wake and real multi-display transitions require separate verification.
