# Measuring Skymra

Skymra runs two processes. The menu app calculates the schedule and the engine controls the display. Compare their combined cost during the same phase, with the same power source and display configuration. A steady daytime interval and a changing nighttime target have different workloads.

## Morning fade and daylight

On 2026-12-20 an M5 Pro MacBook Pro running macOS 27.3 (26C62) used its built-in display on external power. The menu was closed and location was already available. Each row gives the median of three 90-second runs with the menu app and engine continuously present. CPU is a percentage of one core. Wakeups and writes are totals per run.

| Workload | Build | CPU | Peak sampled footprint | Interrupt wakeups | Disk bytes written |
| --- | --- | ---: | ---: | ---: | ---: |
| Morning fade | 0.4.2 (22) | 0.0196% | 17.95 MiB | 22 | 0 |
| Morning fade | [Source build 25](https://github.com/EmerenSolutions/Skymra/commit/36eeefa15f4e1576ab5bf03c595125d8f94c7288) | 0.0454% | 18.64 MiB | 22 | 0 |
| Daylight after launch | 0.4.2 (22) | 0.0002% | 15.97 MiB | 2 | 0 |
| Daylight after launch | Source build 25 | 0.0005% | 17.06 MiB | 4 | 0 |
| Daylight after the fade | Source build 25 | 0.0000% | 18.92 MiB | 0 | 0 |

Build 22 came from the release archive before distribution signing, so both versions could use the same local signing identity and existing location permission. Build 25 contained 1,160,290 bytes of regular files. The two fade series ran at different points in the same morning. Compare the daylight launches with each other. The last row shows what happened when the app stayed open through daylight. Zero means no measured counter change during those windows. They describe one Mac and do not predict battery life.

During the fade the difference was about 23 milliseconds of CPU time per 90 seconds. Build 25 checks ownership before an adjustment, reads back the result and confirms each request. In three additional fade samples, the median CPU split for build 25 was 0.0133% for the menu and 0.0312% for the engine. These short measurements cannot isolate the cost of each change. Keeping the checks helps prevent Skymra from overwriting manual display changes. The daylight difference after launch was under a millisecond of CPU time per run. Longer solar and location checks fall outside these short windows.

## Live recovery checks

On the same Mac, build 25 restored the recorded settings after an explicit Off command at 3400 K, closure of the command pipe at 2500 K and running `--recover-if-owned` after interrupting the test helper following a 3400 K wake command. During a separate live morning fade the app automatically returned the display to the same baseline at daylight, with no pending recovery. An independent readback compared Night Shift, the target and range, transition settings, True Tone, mapping and Lab values. They also checked for leftover recovery files.

The wake command exercised the helper directly. Physical sleep and wake, the 07:00 system cutoff and the location prompt on a fresh account remain unverified for this build. No physical color measurements were taken.

## Earlier observations

The verified [0.4.2 (22) download](https://github.com/EmerenSolutions/Skymra/releases/tag/v0.4.2) contains 1,085,479 bytes of regular files after extraction.

| Build | Extracted app | Observed workload | Mean CPU (% of one core) | Peak sampled footprint | Interrupt wakeups |
| --- | ---: | --- | ---: | ---: | ---: |
| 0.4.1 (17) | 1,085,351 bytes | Waiting for location, 60 seconds | 0.0021% | 16.4 MiB | 8 |

On 2026-12-20 an M5 Pro MacBook Pro on macOS 27.3 recorded two paired samples on external power. The release could not request location on that installation. These figures describe a blocked launch only. They cannot establish normal scheduling cost or battery life. The original sampler did not record disk writes. Bundle size sums regular files in the extracted ZIP.

## Repeat the measurement

Start the installed app normally. Check that it has a location and record the displayed phase and macOS build. Close the popover and leave the display awake. Run from the repository root with Xcode command-line tools installed.

```sh
app="/Applications/Skymra.app"
plutil -extract CFBundleShortVersionString raw "$app/Contents/Info.plist"
plutil -extract CFBundleVersion raw "$app/Contents/Info.plist"
work=$(mktemp -d)
xcrun clang -O2 -Wall -Wextra -Werror Tests/performance.c -o "$work/measure"
for trial in 1 2 3; do
    "$work/measure" "$app/Contents/MacOS/Skymra" 130
done
```

For a source install use `app="$HOME/Applications/Skymra.app"`. The [sampler](../Tests/performance.c) reads process counters every five seconds. It never launches Skymra or accesses the location, display settings or journal. It rejects missing, additional or restarted processes, decreasing counters, sleep and sampling delays of one second or more. Discard runs that change power source or cross a phase boundary. Repeat separately for a steady phase and a fade.

Compare the medians of the three runs for each workload. CPU includes user and kernel time. `cpu_pct_one_core` combines both processes. The `menu_` and `engine_` fields show how they split that total. Footprint is the largest sampled sum of both processes. Write and wakeup counts are totals for each interval. Shared macOS services and the display's power use are outside these counters.
