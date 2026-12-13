# Config-driven UX, pause policy, and silent runtime

Kabe runs silently in the background with no Dock icon, menu bar item, or user-facing CLI. All user preferences live in `~/.config/kabe/config.json`, which the companion watches live and syncs into `/Users/Shared/Kabe/` for the sandboxed wallpaper extension.

## User configuration

`~/.config/kabe/config.json` accepts three keys:

```json
{
  "video": "~/Movies/loop.mp4",
  "coverage_threshold": 90,
  "power_policy": "low"
}
```

- `video` (required): path to a readable `.mp4`, `.mov`, or `.m4v` with a playable video track. A leading `~` or `~/` expands against the current user's home directory.
- `coverage_threshold` (optional, default `90`): integer percentage `1...100`. Desktop playback pauses when opaque normal-level windows cover at least this percentage of every active display.
- `power_policy` (optional, default `"low"`): `"low"` (Low Power Mode on any supply or below 20% on battery), `"battery"` (whenever on battery), or `"off"` (ignore power changes).

## Live watching and staging

The companion creates `~/.config/kabe` if absent and watches both the parent directory and `config.json` with `DispatchSource` filesystem events (handling atomic editor saves that replace the file via rename). Events coalesce over a short debounce before reloading:

- When `coverage_threshold` or `power_policy` changes while the resolved movie file (path, size, and modification timestamp) is unchanged, the companion writes an updated `control.json` keeping the same staged video ID so playback continues without interruption or copying.
- When `video` points to a different or modified movie, the companion validates playability, stages a private copy and a 640px mid-point PNG poster under `/Users/Shared/Kabe/`, writes `control.json` atomically, posts `com.zillydev.kabe.control`, and removes the old staged copy and poster.
- When `config.json` is missing, malformed, out of range, or points to an unreadable movie, the companion logs the error and preserves the last valid staged selection.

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

`make install` verifies the signed `Kabe.app` and `KabeWallpaperExtension.appex` inside a staging directory under `~/Applications`, stops any running installed companion, atomically replaces an existing `~/Applications/Kabe.app` bundle (rejecting symlinks), enables the `SMAppService.mainApp` login item via the installed bundle's internal `--enable-login` flag, and opens the companion in the background. Users who want to disable launch at login toggle Kabe off in System Settings → General → Login Items & Extensions.

## Verification

- `make test` runs `make lint` (Swift formatting + `scripts/check_structure.py`), `swift test -Xswiftc -warnings-as-errors` directly, `make package`, and the Python bundle, config-sync, and desktop-matcher unit tests.
- Unit tests cover config decoding and validation, live staging and non-copy policy updates, invalid-config preservation, all 128 playback state combinations including Lock Screen battery preservation, zero `status.json` creation when diagnostics are disabled, clean replacement in `install.sh`, and the `WallpaperExtensionKit` ABI canary.
- `make proofs` verifies installation, automatic launch at login across two boots, config-driven movie staging, poster tile activation, video looping, power rules, coverage suspension, and Lock Screen playback/sleep in a disposable Tart guest with `/Users/Shared/Kabe/diagnostics` enabled.
