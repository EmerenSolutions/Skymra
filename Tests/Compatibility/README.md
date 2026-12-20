# Offline display compatibility tests

From the Skymra directory, run `python3 Tests/Compatibility/run.py` on macOS with the Swift command line tools. No installed copy of Skymra is needed.

The runner compiles the production engine, brightness logic and update checks with a test implementation of DisplayPlatform. It excludes the live adapter and rejects direct access to private framework loaders and real preference paths. The executable and state live in a unique directory under /private/tmp. The fixture exposes only local NSObject subclasses. The engine's signature checks, dynamic calls, command handling, journal and restore checks run against those objects. Every mock write requires an existing test journal. The test removes the temporary directory on exit.

- `PASS` means the control worked or the worker rejected the simulated fault as expected. The restoration failure case requires retaining the temporary recovery journal.
- `GAP` means a mock setter returned success without changing its value and the worker still reported OK. The test returns a nonzero exit code for gaps.
- `FAIL` indicates another mismatch or crash.

The read-only cases cover idle, active and conflicting Night Shift states, a missing built-in screen, malformed settings and pending recovery. They require zero writes and unchanged recovery files. Other cases simulate ignored writes when leaving deep warmth, queued commands after an error and an explicit retry. The tests cannot establish whether a real OS release, display or driver accepts a change, how quickly it becomes visible, or how much light the display emits.

The update tests restart the worker with different simulated macOS build IDs. They inject faults during the first warmth change and the extra restore check. The worker must save the build ID only after a successful cycle, retry failed checks and retain normal display safeguards on an already verified build.
