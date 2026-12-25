# Config-driven UX, pause policy, and silent runtime

Kabe runs silently in the background with no Dock icon, menu bar item, or user-facing CLI. All user preferences live in `~/.config/kabe/config.json`, which the companion watches live and syncs into `/Users/Shared/Kabe/` for the sandboxed wallpaper extension. See [Architecture & Rendering](2026-12-12-kabe.md) for the video pipeline, IPC boundary, and verification plan.

## User configuration

`~/.config/kabe/config.json` accepts exactly three keys (unknown keys are rejected so camelCase or typoed fields fail loudly rather than silently falling back to defaults):

```json
{
  "video": "~/Movies/loop.mp4",
  "coverage_threshold": 90,
  "power_policy": "low"
}
```

- `video` (required): non-whitespace path to a readable `.mp4`, `.mov`, or `.m4v` with a playable video track. A leading `~` or `~/` expands against the current user's home directory.
- `coverage_threshold` (optional, default `90`): integer percentage `1...100`. Desktop playback pauses when opaque normal-level windows cover at least this percentage of every active display.
- `power_policy` (optional, default `"low"`): `"low"` (Low Power Mode on any supply or below 20% on internal battery), `"battery"` (whenever on internal battery), or `"off"` (ignore power changes).

## Live watching and staging

The companion creates `~/.config/kabe` if absent, logs any directory or file-descriptor watch errors, and watches both the parent directory and `config.json` with `DispatchSource` filesystem events (handling atomic editor saves that replace the file via rename). When the directory is deleted, it watches the nearest existing ancestor until the directory returns, and does not create it again itself. Events coalesce over a 100 ms debounce before reloading under an advisory `.sync.lock`:

- When `coverage_threshold` or `power_policy` changes while the resolved movie file (path, size, and modification timestamp) is unchanged, the companion writes an updated `control.json` keeping the same staged video ID so playback continues without interruption or copying.
- When `video` points to a different or modified movie, the companion copies the file off the cooperative thread pool, validates playability, stages a 640 px midpoint PNG poster with track orientation applied under `/Users/Shared/Kabe/`, writes `control.json` atomically, posts `com.zillydev.kabe.control`, and removes the old staged copy and poster.
- Every sync with a usable config first deletes staged movies and posters (`<uuid>.<mp4|mov|m4v>[.png]`) that `control.json` does not select, which clears copies cut short when the companion was stopped. Files with other names, folders, symlinks, and the configured source movie stay. Nothing is deleted up front while `control.json` exists but can't be read.
- When `config.json` is missing, malformed, contains unknown keys, is out of range, or points to an unreadable movie, the companion logs the error and preserves the last valid staged selection.

## Pause policy and Lock Screen state machine

Six pause reasons govern playback: `systemSleep`, `displaySleep`, `battery`, `coverage`, `locked`, and `inactive`.

```mermaid
stateDiagram-v2
    [*] --> Stopped
    Stopped --> Playing: video loaded & effectiveReasons == []
    Stopped --> Paused: video loaded & effectiveReasons != []
    Playing --> Paused: any effective reason set (rate = 0.0)
    Paused --> Playing: all effective reasons cleared (rate = 1.0)
    Playing --> Stopped: invalidate / video unloaded
    Paused --> Stopped: invalidate / video unloaded
```

**Effective pause invariant**

- On the desktop (`locked` absent): `systemSleep`, `displaySleep`, `battery`, `coverage`, and `inactive` pause playback.
- On the Lock Screen (`locked` present): `coverage` is ignored because desktop windows sit behind the lock UI, while `systemSleep`, `displaySleep`, `battery`, and `inactive` remain enforced.
- Exhaustive property tests check all `2^6 * 2 = 128` combinations of `(loaded, PauseReasons)`.

## Diagnostics-only status output

During normal playback, `KabeWallpaperExtension` writes no status files to disk and `VideoRenderer` runs no periodic status callback. Status reporting to `/Users/Shared/Kabe/status.json` activates only when diagnostics are explicitly enabled (unit tests or the presence of `/Users/Shared/Kabe/diagnostics` for VM proofs and troubleshooting).

## Installation and launch at login

`make install` verifies the signed `Kabe.app` and `KabeWallpaperExtension.appex` inside a staging directory under `~/Applications`, stops any running installed companion, atomically replaces an existing `~/Applications/Kabe.app` bundle (rejecting symlinks and rolling back if login registration fails, then reopening the companion it stopped and reloading `WallpaperAgent` onto the restored bundle), enables the `SMAppService.mainApp` login item via the installed bundle's internal `--enable-login` flag, opens the companion in the background, and reloads `WallpaperAgent` when updating an active Kabe bundle. If the companion can't be opened, the new bundle stays installed and the command fails with a hint to open it by hand. Users who want to disable launch at login toggle Kabe off in System Settings → General → Login Items & Extensions.
