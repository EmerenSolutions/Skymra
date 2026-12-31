# Skymra 1.2.0 release checklist

Local engineering checks on 2026-12-31. Publication, production keys, signing and live testing require separate authorization.

## Design

Sparkle 2.11.2 couples automatic downloads to installation on quit. Skymra disables that path. It holds Sparkle's initial decision while an ephemeral session downloads the signed stable ZIP and CryptoKit verifies its length and Ed25519 signature. The prompt shows plain-text notes from the signed feed. A failed check or Later leaves no installer waiting for quit. A cached or installing session without current authorization is canceled; a manual check can offer that version again.

The display engine must acknowledge a fresh Off request and exit successfully before Skymra replies Install. This leaves the user's saved warmth preference intact. Sparkle downloads the ZIP again and verifies it before extracting. This costs a second transfer on installation and can leave the display neutral during the transfer. It avoids custom installation, private hooks and any pre-consent installation window. An interrupted transfer resumes the engine and recomputes the schedule. The updater runs only in the normal menu controller.

## Independent review

- Reviewed `v1.1.0` through `4def0d81d6a4e21e9b1a3e1f311eaffcc7572408`, including pinned Sparkle behavior, display safety, privacy, maintenance, test evidence and performance.
- The reviewer identified two issues: dismissal could retain a resumed installation on quit, and a modal error could leave warmth paused. `dec816b70fb048df1ceaa24475bfb576b71c34ad` cancels resumed installations, resumes control once on terminal error and rejects malformed or inherited consent.
- Independent recheck of that fix against Sparkle 2.11.2 confirmed both resolutions and found no further code blockers. The reviewer retained the live release gates below.

## Verification

- A disposable app, two builds, loopback feed and temporary signing key exercised quit before consent, Later, repeated prompts, failed display gate and corrupt download. The instrumented driver used a loopback URL and simulated alert responses. It checked the checkbox state, accessibility titles and Return and Escape bindings offscreen.
- Removing the ZIP after a successful simulated gate caused Sparkle's second download to return HTTP 404. The driver resumed once before cycle completion without a modal error. Neither test replaced an application.
- Both packaging configurations passed. The optional test covers the linked framework, arm64 binaries, cancellation choice, single resume and Settings layout. The release suite uses simulated Apple services. Sparkle's `sign_update` also signed and verified a disposable archive and generated XML with an ephemeral test key.
- `./Tools/quality.sh`, `./test.sh` (163 controller checks and 679 compatibility cases) and `python3 Tests/ReleaseTests.py` (15 tests) passed. MCP tests emitted sandbox extension warnings for disposable fixtures and passed their assertions.

## Release verification

- [PR 18](https://github.com/EmerenSolutions/Skymra/pull/18) records the final independent review and CI results. Hardened Apple Development fixtures completed Sparkle replacement and relaunch with simulated display services. A competing quit left the old fixture intact. Modified feeds, a feed for another bundle and a modified second ZIP were rejected.
- Offscreen keyboard events selected Later with Escape and Install and Restart with Return in light, dark and both high-contrast appearances. Spoken VoiceOver output, both Applications folders, live display recovery, login and MCP continuity, and interruption during file replacement were not verified for build 47.
- The owner confirmed signing key backup. The public [1.2.0 release](https://github.com/EmerenSolutions/Skymra/releases/tag/v1.2.0) matched the approved ZIP and checksum byte for byte. The extracted app passed Developer ID, notarization, stapling and Gatekeeper checks. Both the [signed feed](https://raw.githubusercontent.com/EmerenSolutions/Skymra/updates/appcast.xml) and its ZIP signature were verified after publication.
