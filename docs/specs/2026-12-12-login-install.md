# Local installation and launch at login

## User path

Build a local ad hoc signed archive with `make package`. Include the Aerial notice in the signed app. The installer stages the archive under the user's Applications folder, verifies both signed identities, refuses an occupied destination and opens the installed companion in the background. Installation leaves wallpaper and login preferences alone. Upgrades require an explicit removal of the existing copy after disabling login.

The installed CLI accepts `login status`, `login on` and `login off`. Use the main app login item so the same silent companion monitors the desktop at sign-in. Only accept the installed bundle in the user or system Applications directory. Isolated CLI tests and worktree builds cannot change login items.

## State

ServiceManagement owns the setting. Read the system status for every query and after mutations. In the macOS 27.2 guest, the installed app reports `notFound` before its first registration. Treat an absent or unregistered item as off. Only an explicit on request may register it. Unregister enabled or approval-pending items and leave repeated requests alone. Surface pending user approval with a System Settings instruction. Fail an unmet request, including a missing service after registration, or an unexpected status. Login operations do not read or modify the movie selection.

## Verification

- Check the archive, occupied destinations, invalid commands, isolated CLI refusal and the login decision table headlessly.
- Install the packaged build in a disposable macOS guest. Check the default and repeated toggles in separate processes, leave login enabled and exercise the wallpaper. Boot the same clone again. Observe one running installed companion before invoking Kabe and verify the setting can be disabled. Keep screenshots and logs from both boots.
- Run an isolated release renderer with a generated 1080p H.264 clip on the physical Mac. Measure frame progression, loop count, paused stability, resumption, process CPU and memory. Report decoder capability separately from decoder use. No host bundle activation, registration, login item changes or wallpaper changes.
- Record outstanding physical checks for default Gatekeeper, sign-in, live wallpaper, power transitions, sleep, lock and multi-display behavior. Screen Saver is excluded.

## Observations

The signed archive installed under `~/Applications` in a SIP-enabled macOS 27.2 (26B123) guest with Gatekeeper assessments disabled. Independent CLI invocations saw off, on, off and on, including repeated requests. After the companion exited and the verifier removed its desktop observation, the guest boot session changed. Exactly one installed companion was running before the next CLI invocation. Its fresh observation identified the same movie. The CLI read back on, disabled login and independently read back off.

The physical arm64 Mac on macOS 27.2.1 (26B131) ran the isolated release test on AC with the guest stopped. The 1080p, 24 fps H.264 clip produced 217 frames and three loop boundaries in 9.03 s. The test process averaged 2.40% of one CPU core and ended that interval at 62.8 MiB resident. During the 4.26 s pause it averaged 0.04% of a core with zero new frames and zero media time elapsed. Resumption produced 49 frames in 2.02 s. These are short test-process samples, including the test runner and excluding system services. VideoToolbox reports H.264 hardware support. The active decoder and the installed app's total energy cost remain unmeasured.

Evidence is in `screenshots/video-20261212-214639/` at the repository root. See `guest.log`, `login.png`, `login.json`, `samples.log` and `hardware.json`. The local archive has SHA-256 `35a2da47f750ce9b3f0f7216e2712b0f7c93461cee457d0a6bc7ffe9200608fd`.
