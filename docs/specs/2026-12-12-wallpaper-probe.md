# Two-color wallpaper probe

The first live milestone answers whether a disposable macOS guest with System Integrity Protection enabled can launch the ad-hoc signed extension, show its remote layer, and redraw it in response to the companion. It uses a single virtual display. Video, snapshots, Lock Screen behavior, hardware performance and real installation are outside this experiment.

## Control and observations

- The development companion accepts `probe coral`, `probe indigo` and `status --json`. A silent launch starts the desktop monitor. The probe uses the private directory created by the companion at `/Users/Shared/Kabe/`. It never selects a wallpaper itself.
- The companion atomically publishes a color and unique request ID in `control.json`, then posts a Darwin notification. The extension reads the current file on acquire and on notification. It holds active contexts across XPC reconnects until explicit invalidation.
- The extension reports its PID, acknowledged request, color and active context count in `status.json`. A matching acknowledgment is evidence of handling. The screenshot of the guest desktop is the independent check of display output.
- The app sandbox exception covers only the Kabe directory. The framework canary exercises the settings model and remote context code used by the extension. The probe rejects incompatible runtime layouts before constructing a remote reply.

## Verification

`make proofs` builds a signed development bundle and clones the pinned Cirrus macOS 27.2 image with SIP enabled. The image has Gatekeeper assessments disabled, so default Gatekeeper acceptance requires a separate test. Keep the host out of registration and selection. Record the guest build, registration, extension launch and requests. Select Kabe through the guest's Wallpaper settings and close Settings before sampling. For each of the two requests, wait for the matching status and the expected desktop color at multiple points. Retain both full guest screenshots and a log under `screenshots/`. A missing launch, an undecodable XPC message, a stale acknowledgment or a static preview fails the proof. The driver stops and deletes the guest after each run.

The proof uses one headless Tart connection and an isolated shared directory. The guest verifies the signature and opens the companion through Launch Services. It records the extension registration, the two request IDs and the CLI status from the live extension process. The driver selects the movie tile in Wallpaper settings and then closes the window. Nine sample points on the unobstructed desktop must each match the requested sRGB color within 12 levels per channel. WallpaperAgent receives solid-color snapshots during the color checks.
