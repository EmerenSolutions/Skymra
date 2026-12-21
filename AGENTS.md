# Skymra

## App boundaries

- In short descriptions, convey that warmth changes over time. Mention the deepening evening amber and morning fade where space permits.
- Apple silicon, macOS 27.x. Swift 5 language mode. ScheduleCoordinator.swift owns the solar timer. Controller.swift coordinates the menu and DisplayEngineClient.swift supervises the engine. Keep all private framework loading in DisplayPlatform.swift. Refuse unknown signatures or unsupported systems.
- `./build.sh` creates a local app with ad hoc signing by default. `./install.sh` installs into the home Applications directory. Run only offline tests in CI. Never launch the installed app, access live location or change display settings during a test.
- Preserve the exclusive lock, capture the baseline before writes and retain the recovery journal until restoration is confirmed. Never delete user recovery state to fix a test.
- Verify sleep, wake, travel, daylight saving time and restoration with the simulated fixtures. Compare idle and fading periods separately, including the engine process. Keep location data private.

## Development

- Use native Swift and system frameworks by default. Document non-obvious invariants, trade-offs and failure behavior with `///`. Keep behavior changes separate from mechanical formatting.
- Run `./Tools/quality.sh setup` once for the pinned SwiftLint download. Use `./Tools/quality.sh format` for intentional formatting, then `./Tools/quality.sh` and `./test.sh`. Check the diff. Keep tests offline, deterministic and independent of formatting.
- Add a regression test for each fix. Verify keyboard and VoiceOver behavior for UI changes. Avoid collecting personal data, hardware identifiers or secrets in diagnostics.
- Compare background CPU, memory, wakeups, writes and installed size with the prior release under equivalent conditions. Investigate repeatable regressions before shipping.

## Releases

- Follow [RELEASING.md](RELEASING.md) to prepare and verify an archive. Use semantic versions, 0.x for betas and a separate increasing build number for each installable build. Never publish from a test workflow.
- Before feature and major releases, require a separate AI reviewer to examine the diff, test evidence, performance, privacy and maintainability. Record the reviewed commit, findings and resolution in the PR or release checklist. Scale patch review to risk.
- Verify the signed, notarized app from the extracted release ZIP, its license, stapled ticket, Gatekeeper acceptance and SHA-256. Keep signing material and local logs out of Git.
