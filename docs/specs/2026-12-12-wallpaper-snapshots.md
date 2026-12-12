# Wallpaper previews, snapshots and Lock Screen playback

## Scope

Show a representative frame of the selected movie in Wallpaper settings. Answer the system's still-image requests with the current wallpaper. Play the movie behind the Lock Screen while the display is awake. Screen Saver integration is outside the product scope.

## Images

The companion extracts a bounded, transformed poster while staging a movie. Publish it under the same unique selection ID before publishing the command. Keep it for pause, resume and policy changes. Replacing the movie releases both files. The picker reads the current selection even before a context exists. The diagnostic tile remains available without a video.

A poster alone can be many seconds away from the frame the user paused on. Retain references to the most recent presentable video sample and queued samples within the short decode lead. Pick by presentation time on the shared clock. Convert on demand, aspect-fill the destination in pixels, and reuse the same immutable BGRA IOSurface on repeated requests for the same frame and size. Use the staged poster during startup and the requested solid color in diagnostics. Check the runtime layout and encoder before handing the surface to WallpaperAgent. Keep the private wire code in the extension library.

## Playback

The native wallpaper context remains hosted behind the lock UI on macOS 27.2. Use the companion's session lock observation to run that same renderer. On lock, suppress manual, coverage and battery pauses while retaining their state. Sleep, an inactive session and forced policy still suspend work. The companion refreshes observations on unlock. The effective reasons drive both the producer and the timebase. Status reports lock activity independently of effective pauses.

```mermaid
stateDiagram-v2
    Desktop --> Locked: session locks
    Locked --> Desktop: session unlocks
    Locked --> Suspended: display or system sleeps
    Suspended --> Locked: all sleep reasons clear while locked
    Suspended --> Desktop: awake and unlocked
```

## Checks

Test the private interface, output dimensions, pixel colors, frame retention, invalidation, poster lifecycle and every pause mask. In the disposable guest, inspect a real movie tile and successful system snapshots. Lock the guest while manually paused. Require advancing frames and changed wallpaper pixels behind the clock, a held renderer during display sleep and playback on wake while still locked. Test restoration on unlock headlessly without entering credentials.

## Guest evidence

On macOS 27.2 (26B123), Wallpaper settings showed the 640 × 360 sun-and-mountains poster. The extension supplied a 2048 × 1536 BGRA surface. WallpaperAgent logged completion of both the snapshot request and the wallpaper export. The live export request arrived during initial selection. Headless tests check the paused sample against the playhead, repeat requests, aspect-fill crop and color changes.

With a manual pause still set, the Lock Screen sky changed from night to daylight. The sampled green channel ranged from 31 to 99 before sleep and from 31 to 94 on wake. Display sleep held frame 463 at 19.090868583 seconds. On wake the same extension reported rate 1 and frame 469. Evidence comes from the picker and lock screenshots, status samples and extension log collected by `make proofs`. The guest remained locked. Live unlock and physical sleep transitions remain hardware checks.
