# How Skymra controls the display

## Solar timing

The scheduler uses [USNO solar coordinates](https://aa.usno.navy.mil/faq/sun_approx) and the standard -0.8333 degree sunrise horizon. It computes crossings in UTC. The clock labels use the Mac's time zone. Short days and nights compress the fades. When there is no upcoming solar event in the schedule, the menu shows **Polar day** at neutral or **Polar night** at the night target. Regular checks continue and the time returns when an event is available.

During fades Skymra samples a smooth curve in reciprocal kelvin about every five seconds. CoreBrightness interpolates ordinary steps over 4.8 seconds. The app uses slower checks during steady periods, with a separate white point check about every two seconds during deep warmth. No screen overlays, frame rendering or gamma table modifications are required.

The display helper receives fractional targets. The panel rounds to 10 K and the menu bar tooltip rounds to 1 K. If the built-in display is unavailable, mirrored or blocked by a controller error, Skymra skips the five-second checks. It still updates at solar events and checks every 15 minutes. A display change or Retry triggers an immediate check. macOS can delay long waits by up to one second to combine timer wakeups.

### Archipelago lighting

Each time you open the menu, Skymra takes a snapshot of the local solar position and whether warmth is enabled. The illustration stays still until you close and reopen the menu, even if the time, location or settings change. Temperature readings and controls continue to update independently. The illustration has no timer or animation.

The sun's elevation blends the [color palettes](../Tools/Landscapes.swift) across the [shoreline](../Tools/Archipelago.svg), sky, water and cabin. Low sunlight adds haze and longer reflections. Stars appear and windows light up as daylight fades. The crescent follows a stylized arc from sunset to the following sunrise. It does not predict lunar phases or actual moonrise.

During polar days and nights Skymra uses apparent solar time if there are no nearby crossings. Without a location it shows a neutral daytime scene. The artwork is muted if automatic warmth is off when you open the menu.

## Display and recovery

Skymra uses undocumented CoreBrightness interfaces. A macOS update may make it incompatible. Each time the display helper starts, it checks the supported macOS major version, framework, method signatures, live property formats and any saved recovery settings before writing to the display. If a check fails, the menu shows the reason and offers Retry. The app waits for an active, unmirrored built-in screen. Settings are system-wide and may affect other compatible displays.

While active it controls Night Shift and temporarily overrides True Tone. Below 2600 K it also adjusts the True Tone mapping and Lab shift. The 1900 K target is an approximation based on the software white point. Room lighting and the panel can affect the result. Large jumps approach deep warmth in smaller steps as the display nears the limit. The readout shows the requested settings while the display settles. If macOS ignores a setting, Skymra stops adjusting the display and attempts to restore the previous settings. Excessive warmth triggers a correction and can limit the target to 2700 K. Physical output requires a colorimeter to verify.

A separate process saves the original settings in `~/Library/Application Support/Skymra/Display.json` before making changes. It restores them when switched off, during daylight, on sleep notification, on quit or when the main process exits unexpectedly. After an interrupted restore, the next launch retries. Leave the file in place while recovery is pending.

### Daylight and Off in Skymra 1.0.2

macOS can report a warm Night Shift temperature while Night Shift is off, including a temperature without a transition after a restart. On macOS 27.3.1, requesting 2700 K during cleanup can leave the display amber at zero strength. Setting the strength to zero again did not clear the tint. A temporary 6500 K request returned the reported white point to daylight.

When True Tone starts off, Skymra records the software white point’s CIE x coordinate in the recovery file. For a neutral starting point (x up to 0.36) and an uncommitted idle temperature below 6500 K, Skymra requests 6500 K over 0.1 seconds when releasing its temperature override. This can change the live Night Shift slider reading. The request uses the non-committing setting. Skymra retains the original target in the recovery file for ownership checks until restoration succeeds. If macOS has already restored the original settings and white point, Skymra leaves them alone.

If x is more than 0.02 above the starting value, Skymra reports the residual warmth and keeps the recovery file. The comparison is skipped for older journals without a reading and when True Tone was originally on, since room lighting can change the white point. Without a journal, `--check` flags x above 0.40 when both controls are off. These thresholds are heuristics. A warm display preset can also trigger a warning. Without a saved session, Skymra leaves the display alone.

### Screen sleep and wake in Skymra 1.0.3

If the screen goes dark before Skymra can verify the restored white point, the menu stays on **Restoring…**. Skymra keeps its recovery file and pauses color adjustments. After wake, it checks the settings and white point again before resuming the current schedule. A slow sensor gets up to three short waits. A persistent failure or a conflicting edit stops automatic recovery.

On macOS 27.3.1 the fade duration for an inactive Night Shift strength can change from -1 to 0 after sleep. Skymra accepts that one difference without writing to the display only when the neutral 6500 K request and all other settings match, Night Shift and True Tone are off, no override or dispute is present and the saved white point passes verification. Active warmth and custom fade durations still require the original checks.

### Recovery in Skymra 1.0.0 and later

The [0.4.2 download](https://github.com/EmerenSolutions/Skymra/releases/tag/v0.4.2) uses the earlier recovery behavior.

The menu shows **Restoring…** until the helper confirms the current request. Skymra updates its reading only after the helper checks the requested settings. During a fade, it keeps only the newest waiting target. Off cancels that target and takes priority over late replies.

If startup, an adjustment or restoration takes longer than five seconds of awake time, the menu shows **Check display** with **Retry**. Skymra stops sending commands and closes the pipe so the helper can restore when macOS responds. A stuck system call can delay restoration. Retry waits for the previous helper to exit before starting another.

On screen sleep, Skymra requests restoration. When the display wakes and the user session is active, it recalculates the current solar target before enabling warmth. The journal records this immediate transition separately so recovery can distinguish it from a manual change. Skymra compares the display with its saved settings and the values it requested before writing again.

- If the original settings and the expected white point are already in place, Skymra clears the journal without writing to the display.
- A recognizable interrupted adjustment can be restored automatically. If only partial evidence remains, quit Skymra and use `--restore` to confirm recovery.
- If new settings have replaced the old ones, `--restore` keeps the new settings and archives the journal as `Display-<id>.superseded`.
- Conflicting settings block recovery, including `--restore`. Skymra retains the journal and can leave an empty `Display.conflict` marker so a relaunch respects the change. Check Night Shift, its schedule and True Tone in Displays. Quit other display controllers and run `--check` before retrying.

## After a macOS update

On the first run and whenever the macOS build changes, Skymra checks one normal warmth and restore cycle. It reads back the recovery file before changing the display, inspects the active settings after applying warmth, then checks the original settings a second time after restoration. It waits for the normal schedule or switch to do this. There is no test flash, added timer or success notification.

The check stays pending while Skymra is off or waiting for the first complete cycle. A failed verification shows a warning in the menu bar and triggers recovery. After success, Skymra saves only the macOS build number in `~/Library/Application Support/Skymra/VerifiedOSBuild`. The usual safety checks still run on every launch. New major versions beyond macOS 27 require compatibility testing and an app update.

These examples assume a ZIP installation in `/Applications`. For an installation from source, substitute `~/Applications`.

Both diagnostic commands below show the build verification status. The read-only check can pass while the first live cycle is still pending.

To check compatibility after a macOS update, run this command with Skymra on or off. It reads the live display configuration without starting a controller, writing to the display or changing the recovery file.

```sh
/Applications/Skymra.app/Contents/MacOS/Skymra --check
```

Exit code 0 means the read-only checks passed. Code 1 means the interface, settings or recovery file could not be validated. Code 2 means the display is unavailable, another schedule is active or recovery needs attention. A passing result cannot prove that macOS will honor a future write or that the panel emits the requested color. Skymra checks the stored targets after actual writes. A failed command stops queued warmth changes until you retry or re-enable Skymra.

Check status without changing the screen.

```sh
/Applications/Skymra.app/Contents/MacOS/Skymra --status
```

## Restore your display

If warmth remains after quitting, keep Skymra installed and leave `~/Library/Application Support/Skymra/Display.json` in place. Run this command with Skymra closed. If you installed in your home folder, use `~/Applications` instead of `/Applications`.

```sh
/Applications/Skymra.app/Contents/MacOS/Skymra --restore
```

If that fails, check Night Shift and True Tone in System Settings > Displays. Avoid running multiple color controllers at once.
