# Battery-aware desktop playback

## Rules

The desktop uses one of three persistent rules. The default keeps a well-charged laptop playing when unplugged and honors the user's Low Power Mode setting on any supply. Treat an attached UPS separately from an internal battery. An unavailable battery percentage cannot establish a low charge.

| Command | Add the battery pause when |
|---|---|
| `Kabe power low` (default) | Low Power Mode is active, or the Mac draws from its internal battery with less than 20% remaining |
| `Kabe power battery` | The Mac draws from its internal battery at any charge |
| `Kabe power off` | Never |

Change the rule after selecting a movie. Preserve the selection, manual intent and coverage threshold. Play, pause, resume, coverage changes and diagnostics retain the rule. Missing policy fields decode to the default. Invalid arguments leave the request untouched. Report the selected rule on the acknowledged request and observed source, optional battery percentage and Low Power Mode separately in `Kabe status --json`.

## Ownership and efficiency

The companion observes IOKit supply changes and Foundation power-state changes. Read on selection, power events and wake. Cache readings between events so window sampling does not poll power. Publish the raw reading with the desktop observation. Computing the battery reason in the shared policy lets an updated rule take effect against the same reading. No observer edits the command file.

The [desktop suspension state machine](2026-12-12-auto-pause.md) owns every pause. A battery hold suspends decoding and slows window checks to 15 seconds. Coverage alone needs one-second checks to detect exposure. Sleep stops scheduled sampling until a wake event. Changing a rule or restoring external power releases only the battery reason. Check coverage again when power changes to avoid resuming under a covered screen.

## Verification

Exercise every rule across power sources, missing readings, charge boundaries and Low Power Mode. Check control persistence, overlapping pauses and a real renderer with controlled observations. Compare the native reader against the machine's reported state without changing system settings. Use a disposable guest for CLI, live extension status and desktop checks. A guest without an internal battery cannot establish physical unplug behavior or energy savings.

## Evidence

The arm64 host's IOKit reading and `pmset -g batt` agreed on AC power and 80% charge with the battery present. The macOS 27.2 guest reported AC, no internal capacity and Low Power Mode disabled. In the guest, selecting `battery`, `off`, then `low` kept the same movie and extension process at rate 1 with increasing frame counts and visible desktop motion.

The headless renderer test supplies controlled power readings to the extension's observation file. At 19% on battery it holds the clock and frame count. With Low Power Mode on AC under a covered desktop, both battery and coverage reasons remain active. Exposing the desktop at 20% on battery with Low Power Mode disabled restores motion. The policy matrix checks each rule against four sources, eight capacity readings and both Low Power Mode states.
