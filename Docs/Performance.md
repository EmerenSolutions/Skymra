# Measuring Skymra

Skymra runs two processes. The menu app calculates the schedule and the engine controls the display. Compare their combined cost during the same phase, with the same power source and display configuration. A steady daytime interval and a changing nighttime target have different workloads.

## Skymra 1.2.1

The verified [1.2.1 download](https://github.com/EmerenSolutions/Skymra/releases/tag/v1.2.1) is 1,361,692 bytes compressed. The notarized app contains 2,569,178 bytes of regular files and occupied 2,686,976 bytes on disk after extraction on the test Mac. The smaller app icon accounts for the reduction.

On 2026-12-31, matched development builds of `v1.2.0` and the 1.2.1 candidate ran with simulated display and location services on macOS 27.3.1. Each host checked a signed same-version loopback feed. These are medians of five 12-second windows across the menu controller and engine.

| Phase | Version | CPU ms | Peak MiB | Interrupt wakeups | Bytes written |
| --- | --- | ---: | ---: | ---: | ---: |
| Idle | 1.2.0 | 0.454 | 11.69 | 2 | 0 |
| Idle | 1.2.1 | 0.428 | 11.80 | 2 | 0 |
| Dawn fade | 1.2.0 | 2.707 | 12.17 | 3 | 0 |
| Dawn fade | 1.2.1 | 2.517 | 12.02 | 3 | 0 |

CPU ranges overlapped. Both fades progressed from 5070 K to 5160 K and restored the simulated display on exit. The background test excludes SwiftUI. In a separate offscreen test, opening Settings used 11.1 ms of CPU in 1.2.0 and 11.9 ms in 1.2.1 across three runs of 40 visits after warmup. These measurements cannot predict battery life or perceived latency.

## Skymra 1.2.0

The verified [1.2.0 download](https://github.com/EmerenSolutions/Skymra/releases/tag/v1.2.0) is 1,498,634 bytes compressed. The notarized app contains 2,704,995 bytes of regular files.

### Development comparison

On 2026-12-31, `v1.1.0` and `dec816b` ran side by side with the same simulated location, display and AppKit startup on macOS 27.3.1. Both used Swift `-Osize` with whole-module optimization and disposable ad hoc hosts. Each updater host made one request to a signed same-version loopback feed. These are medians of five 12-second windows after startup, counting the menu and engine together.

| Phase | Version | CPU ms | Peak MiB | Interrupt wakeups | Bytes written |
| --- | --- | ---: | ---: | ---: | ---: |
| Idle | 1.1.0 | 0.144 | 10.34 | 2 | 0 |
| Idle | 1.2.0 | 0.167 | 11.61 | 2 | 0 |
| Dawn fade | 1.1.0 | 1.820 | 10.56 | 3 | 0 |
| Dawn fade | 1.2.0 | 1.911 | 11.89 | 3 | 0 |

Both fades progressed from 5070 K to 5160 K. All four helpers restored and exited with no simulated journal. A shorter three-window run against an empty local feed showed 0.079 ms less idle CPU and 0.310 ms more fade CPU. The differences are small relative to variation between runs. The repeatable cost is about 1.3 MiB of memory with checks enabled. These samples exclude real hardware, the open menu, public network transfers, installation and battery impact.

Matched ad hoc arm64 builds grew from 1,295,905 to 2,636,989 regular-file bytes and from 972,943 to 1,475,610 ZIP bytes. The main cost is bundling Sparkle's installer and resources. The framework excludes development files, Intel code and optional sandbox services. See the [review and release gates](UpdateReview.md).

## Skymra 1.1.0

The verified [1.1.0 download](https://github.com/EmerenSolutions/Skymra/releases/tag/v1.1.0) is 979,282 bytes compressed. The extracted app contains 1,313,751 bytes of regular files.

On an M5 Pro MacBook Pro running macOS 27.3.1, the installed build 46 resumed the evening fade after a physical lid close and reopen. Off and Quit restored the saved display settings and software white point. Across three 12-second samples during the evening fade, median combined CPU use was 0.0372% of one core. The median peak footprint was 24.64 MiB, with three interrupt wakeups and zero disk bytes written per sample. The simulation below excludes the full menu UI and hardware services, so its memory figures are lower.

On macOS 27.3.1, the 1.0.3 and 1.1.0 menu and engine sources ran side by side with simulated display and location services. These are medians of three 12-second windows per workload.

| Phase | Version | CPU seconds | Peak MiB | Interrupt wakeups | Bytes written |
| --- | --- | ---: | ---: | ---: | ---: |
| Idle | 1.0.3 | 0 | 5.33 | 0 | 0 |
| Idle | 1.1.0 | 0 | 5.34 | 0 | 0 |
| Dawn fade | 1.0.3 | 0.001737 | 5.83 | 2 | 0 |
| Dawn fade | 1.1.0 | 0.001806 | 5.67 | 2 | 0 |

Both fades moved from 5070 K to 5120 K and restored the simulated display on quit. The 69 microsecond difference in median CPU time was smaller than the variation between runs. These short simulations exclude the real display, location services, open menu, MCP sessions and power consumption. They cannot predict battery life.

## Skymra 1.0.3

The verified [1.0.3 download](https://github.com/EmerenSolutions/Skymra/releases/tag/v1.0.3) is 909,095 bytes compressed. The extracted app contains 1,160,583 bytes of regular files.

On macOS 27.3.1, the 1.0.2 and 1.0.3 sources ran side by side with simulated location and display services. Each row gives the median of three 12-second windows across the menu and engine processes.

| Phase | Version | CPU seconds | Peak MiB | Interrupt wakeups | Bytes written |
| --- | --- | ---: | ---: | ---: | ---: |
| Idle | 1.0.2 | 0 | 5.27 | 0 | 0 |
| Idle | 1.0.3 | 0 | 5.24 | 0 | 0 |
| Dawn fade | 1.0.2 | 0.000871 | 5.69 | 3 | 0 |
| Dawn fade | 1.0.3 | 0.000933 | 5.74 | 2 | 0 |

These short runs exclude app launch, shutdown and physical display delays. They do not measure battery life.

## Skymra 1.0.2

The verified [1.0.2 download](https://github.com/EmerenSolutions/Skymra/releases/tag/v1.0.2) is 909,463 bytes compressed. The extracted app contains 1,160,583 bytes of regular files, 336 bytes more than 1.0.1.

### Offline comparison with 1.0.1

On macOS 27.3.1 (26C91), the two versions ran side by side using simulated display and location services. Each row gives the median of three ten-second windows, combining the menu and display engine processes. CPU time and interrupt wakeups are per window.

| Workload | Version | CPU time | Peak sampled footprint | Interrupt wakeups |
| --- | --- | ---: | ---: | ---: |
| Daylight | 1.0.1 | 0 ms | 5.39 MiB | 0 |
| Daylight | 1.0.2 | 0 ms | 5.36 MiB | 0 |
| Morning fade | 1.0.1 | 1.29 ms | 5.77 MiB | 2 |
| Morning fade | 1.0.2 | 1.32 ms | 5.86 MiB | 2 |

Both versions recorded zero disk bytes written during the sample windows. The measurements exclude startup, restoration and physical display delays. These short simulations cannot predict battery life.

## Skymra 1.0.1

The verified [1.0.1 download](https://github.com/EmerenSolutions/Skymra/releases/tag/v1.0.1) is 908,125 bytes compressed. The extracted app contains 1,160,247 bytes of regular files, 288 bytes more than 1.0.0.

### Offline comparison with 1.0.0

On macOS 27.3.1 (26C91), the two versions ran side by side with simulated display and location services. Each result is the median of three 15-second samples of both processes combined. The runs started 2.5 seconds apart. CPU time and interrupt wakeups are scaled to one minute.

| Workload | Version | CPU time per minute | Peak sampled footprint | Interrupt wakeups per minute |
| --- | --- | ---: | ---: | ---: |
| Daylight | 1.0.0 | 0 ms | 5.27 MiB | 0 |
| Daylight | 1.0.1 | 0 ms | 5.38 MiB | 0 |
| Morning fade | 1.0.0 | 6.55 ms | 5.78 MiB | 12 |
| Morning fade | 1.0.1 | 7.00 ms | 5.83 MiB | 12 |

Both versions recorded zero disk bytes written in the sample windows. The fade CPU ranges overlapped. These short simulations do not measure display power or predict battery life. The live measurements below used a different workload.

## Skymra 1.0.0

The verified [1.0.0 download](https://github.com/EmerenSolutions/Skymra/releases/tag/v1.0.0) is 906,976 bytes compressed. The extracted app contains 1,159,959 bytes of regular files, about 1.2 MB. The measurements below used development builds with the same app source as 1.0.0. The comparison with 0.4.2 uses the earlier app source.

## Morning fade and daylight

On 2026-12-20 an M5 Pro MacBook Pro running macOS 27.3 (26C62) used its built-in display on external power. The menu was closed and location was already available. Each row gives the median of three 90-second runs with the menu app and engine continuously present. CPU is a percentage of one core. Wakeups and writes are totals per run.

| Workload | Build | CPU | Peak sampled footprint | Interrupt wakeups | Disk bytes written |
| --- | --- | ---: | ---: | ---: | ---: |
| Morning fade | 0.4.2 (22) | 0.0196% | 17.95 MiB | 22 | 0 |
| Morning fade | [Source build 25](https://github.com/EmerenSolutions/Skymra/commit/36eeefa15f4e1576ab5bf03c595125d8f94c7288) | 0.0454% | 18.64 MiB | 22 | 0 |
| Daylight after launch | 0.4.2 (22) | 0.0002% | 15.97 MiB | 2 | 0 |
| Daylight after launch | Source build 25 | 0.0005% | 17.06 MiB | 4 | 0 |
| Daylight after the fade | Source build 25 | 0.0000% | 18.92 MiB | 0 | 0 |

Build 22 came from the release archive before distribution signing, so both versions could use the same local signing identity and existing location permission. Build 25 contained 1,160,290 bytes of regular files. These measurements describe one Mac and do not predict battery life.

The fade series ran at different points in the same morning. Build 25 used about 23 milliseconds more CPU time per 90 seconds. In three additional samples the median CPU split was 0.0133% for the menu and 0.0312% for the engine. Build 25 checks ownership before an adjustment, reads back the result and confirms each request. These checks help protect manual display changes. The samples cannot isolate the cost of each change.

After launch in daylight, the CPU difference was under a millisecond per run. The last row shows what happened when the app stayed open through the fade. Zero means no measured counter change during those windows. Longer solar and location checks fall outside these short samples.

## Live recovery checks

Build 25 restored the recorded settings in four cases on the same Mac.

- Off at 3400 K.
- Closure of the helper's command pipe at 2500 K.
- Interruption of the helper after a 3400 K wake command, followed by `--recover-if-owned`.
- Automatic restoration at daylight after the live morning fade.

An independent readback compared Night Shift, the target and range, transition settings, True Tone, mapping and Lab values. No recovery journal or conflict marker remained.

The wake command exercised the helper directly. Physical sleep and wake, the 07:00 system cutoff and the location prompt on a fresh account remain unverified for this build. No physical color measurements were taken.

## Overnight observation

Local build 26 used the [app source for 1.0.0](https://github.com/EmerenSolutions/Skymra/commit/9fdc26381dff414fc452845c471a88e2a4facc87) on the same Mac. On 2026-12-21, macOS reported Night Shift enabled 0.543 seconds after a logged wake from hibernation. The first awake sample requested 2021.28 K against a 2021.31 K solar target. These software events cannot establish when the lid opened or when the first warm frame appeared.

Later that morning all 108 readings from 06:55:05 through 07:04:00 showed one active session on the awake screen. Each request advanced toward daylight and stayed within 0.5 K of the plan through 07:00. This observation used a development signature and existing location permission.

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
