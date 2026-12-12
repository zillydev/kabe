# Local video loop

The desktop plays one shared, silent local movie. One reader feeds every active remote surface through an aspect-fill sample buffer display layer per surface. A single timebase keeps them in sync. A reader per surface would duplicate decoding when macOS acquires both a preview and the desktop. The [desktop monitor](2026-12-12-auto-pause.md) supplies automatic pauses, including [battery holds](2026-12-12-power-policy.md). The [snapshot and Lock Screen spec](2026-12-12-wallpaper-snapshots.md) covers stills and session transitions.

## Controls

The silent companion stages a local MP4, M4V or MOV file with `Kabe play PATH`. The sandbox exception covers only `/Users/Shared/Kabe/`. Publish the selected copy atomically after validating its video track. A failed selection preserves the previous control. Pause and resume keep the same staged file and playhead. Every command has its own ID. `Kabe status --json` reports the extension's acknowledgment, live context count, timebase rate and position, decoded frame count, loop progress and errors independently of the request. The two-color probe remains available for diagnosing activation.

## Rendering

Normalize each reader's first presentation timestamp to the end of the preceding sequence. Preserve the spacing of subsequent timestamps and the final frame's duration. Feed the next sequence before that boundary, keep the clock running and retain the last frame across it. Bound queued work by renderer readiness and presentation time. Pause freezes the clock and suspends the producer. Resume wakes it. The status field `minimumLoopLeadSeconds` measures the shortest time between enqueueing the first sample of a repeat and its scheduled presentation. It is absent until the first repeat is queued. A different source or loss of the last context cancels decoding and detaches the layers. A stale task cannot enqueue into its replacement.

## Acceptance

Use an original short, periodic H.264 movie generated with AVAssetWriter. Check timestamps across wraps, reader output, paused clock and frame count, resume, invalid input, replacement and teardown in headless tests. In a disposable macOS guest select the extension in Wallpaper settings, exercise the color checks, then play the movie through the companion. Require positive queue lead and a daylight, night, daylight sequence on the guest desktop. Verify an unchanged clock, frame count and nine sampled desktop pixels during pause, then renewed motion on resume. These checks measure scheduling and sampled desktop output. They cannot rule out every dropped display refresh. Keep the guest screenshots and logs. Hardware decoding efficiency, battery impact and default Gatekeeper acceptance require separate hardware verification.

## Measured playback

On the macOS 27.2 (26B123) guest, a three-second 960 × 540 H.264 movie at 24 fps produced a daylight, night, daylight sequence. The first repeated frame entered the queue 188 ms before its presentation time. During pause, the clock stayed at 4.284109041 seconds, the frame count stayed at 108 and all nine sampled colors matched. After resume, the same extension process reported rate 1, 121 frames and 4.798 seconds. The measurements come from the companion status and guest desktop samples collected by `make proofs`.
