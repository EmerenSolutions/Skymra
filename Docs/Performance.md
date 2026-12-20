# Measuring Skymra

Skymra runs two processes. The menu app calculates the schedule and the engine controls the display. Compare their combined cost during the same phase, with the same power source and display configuration. A steady daytime interval and a changing nighttime target have different workloads.

## Release observations

The verified [0.4.2 (22) download](https://github.com/EmerenSolutions/Skymra/releases/tag/v0.4.2) contains 1,085,479 bytes of regular files after extraction. Normal scheduling on this version has not yet been measured.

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
