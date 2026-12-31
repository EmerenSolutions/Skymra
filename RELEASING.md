# Releasing Skymra

Use a clean checkout of the reviewed commit on an Apple silicon Mac with full Xcode. This workflow records the exact source commit and build number. Apple timestamps and notarization tickets vary between builds. Keep all private release work outside Git.

## 1. Check the release candidate

For 1.2.0, complete the [updater review checklist](Docs/UpdateReview.md) before release.

- Commit the intended `CFBundleShortVersionString` in `Info.plist`. Fetch tags and check GitHub Releases, including drafts. Stop if that version already exists. Create the tag only after verification.
- Check GitHub Actions for the exact commit. For feature and major releases, record an independent AI review and resolution of findings. Review patches according to risk. See [AGENTS.md](AGENTS.md).
- Set up linting once with `./Tools/quality.sh setup`. Run `python3 Tests/ReleaseTests.py` for offline packaging checks with simulated Apple services. Run `./Tools/test-packaging.sh` to build two disposable copies in parallel, verify the extracted app and confirm that a signed copy missing its location entitlement fails validation.
- Use an existing Apple Development signing identity and an Xcode account with access to the same team's Developer ID Application certificate. The team ID is the ten-character Apple developer team identifier. Use the highest prior build number across release and local builds, including other build machines.

## 2. Prepare locally

For 1.2.0 and later, obtain [Sparkle 2.11.2](https://github.com/sparkle-project/Sparkle/releases/tag/2.11.2) separately. Keep the tar.xz outside the checkout. `Tools/sparkle.py` checks its pinned SHA-256 before extraction. Use the approved EdDSA key for Keychain account `io.emeren.skymra`. Provision and back up that key separately under release authorization. Losing it blocks in-app updates. Never commit private material.

```sh
export SKYMRA_SPARKLE_ARCHIVE="/absolute/path/Sparkle-2.11.2.tar.xz"
export SKYMRA_PUBLIC_KEY="APPROVED_BASE64_PUBLIC_KEY"
```

Keep both variables set for all release steps. The updater build uses arm64 Sparkle without sandbox services and signs the two helpers and framework before the host. Only use disposable ad hoc builds for packaging tests. Library validation requires real same-team signatures for runtime testing.

Run `./Tools/test-packaging.sh` again with those variables set to test the linked app, framework and Settings UI. This uses disposable counters and ad hoc identities, starts no updater and accesses no signing keys. The default CI run intentionally has neither variable set.

Run from the repository root. Replace the three placeholders with local values. Both `prepare` and `submit` require a clean checkout and check for the release tag locally and on `origin`. If Git cannot confirm that the remote tag is unused, the command stops.

```sh
team="TEAM_ID"
last_build="PREVIOUS_BUILD_NUMBER"
SIGN_IDENTITY="APPLE_DEVELOPMENT_IDENTITY" python3 Tools/release.py prepare "$team" --last-build "$last_build"
version=$(plutil -extract CFBundleShortVersionString raw Info.plist)
work="$HOME/Library/Developer/Skymra/Releases/$version"
cat "$work/release.json"
```

Preparation reserves one private directory (0700) per version across all worktrees for this Mac account. It exports the Git commit into a temporary directory, runs linting and offline tests, then calls `build.sh`. The counter starts from the higher of `--last-build` and this checkout’s ignored `build-number.txt`. The build also checks the local cache and installed copies. The app is archived with its development signature. No installation or Apple submission occurs in this step.

Check the recorded commit, team, marketing version and build. Use the original directory for both `submit` and `finish`. If it already exists, inspect it before continuing. Only move aside a failed preparation after confirming that no submission was attempted. Preserve the highest build number.

## 3. Submit to Apple and retrieve the result

Only the first command submits the archive. Run it once when authorized. Xcode uses automatic Developer ID signing with the upload destination and preserves the version and build.

```sh
python3 Tools/release.py submit "$work"
python3 Tools/release.py finish "$work"
```

If Apple is processing the submission, `finish` exits with code 75. Retry **only finish** later from the same commit. A submission marker blocks duplicate uploads even after a connection error. Check the archive in Xcode and confirm the submission state with Apple before any recovery. Investigate rejections before preparing a corrected build.

The tool verifies the accepted app and the copy extracted from its ZIP. Checks cover the identifier, version, build, arm64 executable, license, team, hardened runtime, signed location entitlement, usage descriptions and reduced location accuracy. The final app must have a timestamped Developer ID signature, a valid stapled ticket, passing Gatekeeper and distribution assessments, and the same code directory hash after extraction. The script creates no GitHub release.

`finish` sets 0755 on app directories and the executable and 0644 on data files in the temporary export, even with `umask 077`. It compares every exported file with its extracted copy. Both `finish` and `verify` check the exact bundle layout, file types and permissions in the ZIP and after extraction. When adding a resource, update `BUNDLE_MODES` in [Tools/release.py](Tools/release.py) and the [offline fixtures](Tests/ReleaseTests.py).

## 4. Check the approved app on a test Mac

Use a clean macOS 27.x test account and the ZIP from `$work/assets`. Quit conflicting display tools and follow the [installation instructions](README.md#install-skymra). Verify first launch, the location prompt, denied and granted access, sunrise and sunset, and login registration. A signed entitlement alone cannot demonstrate that the system prompt appears.

Check a complete warmth and restore cycle, disable, sleep, wake and quit. Confirm that display settings return to their baseline and that no recovery journal remains after successful restoration. If recovery is pending, preserve the journal and follow [Display and recovery](Docs/Display.md#display-and-recovery). Record the macOS and hardware versions, performance comparison and any unverified behavior.

## 5. Publish and verify the download

1. Recheck that the tag and release are unused. Tag the exact recorded commit as `vMAJOR.MINOR.PATCH`. Publish 0.x releases as prereleases. Mark stable releases as Latest. Keep the prior download linked until both new assets are publicly verified. Attach only the ZIP and its matching `.zip.sha256` file from `assets`. Keep archives, manifests, credentials and logs private.
2. Download both files into a fresh directory. Compare each byte for byte with the original asset. Set `download` to that directory, then run the checks below from the tagged source.
3. Confirm the public README links, supported systems and installation instructions match the release.

```sh
build=$(plutil -extract build raw "$work/release.json")
zip="Skymra-$version-arm64.zip"
cmp "$work/assets/$zip" "$download/$zip" &&
cmp "$work/assets/$zip.sha256" "$download/$zip.sha256" &&
python3 Tools/release.py verify "$download/$zip" "$team" "$build"
```

## 6. Announce a verified stable release

Only after approval and byte-for-byte verification, sign the downloaded ZIP and a one-item appcast with short plain-text notes. The command checks the Keychain public key against the app, verifies both signatures and writes `appcast.xml` next to the ZIP. It never publishes.

```sh
python3 Tools/appcast.py "$download/$zip" "$team" "$build" "$work/notes.txt"
```

Test with two separately signed and notarized versions in both Applications folders. Verify signature rejection, cancellation, failure during replacement, competing quit, active warmth, Off, recovery, wake, login, MCP grants, relaunch, keyboard navigation and VoiceOver. Confirm the previous build remains usable on failure. Publish only the unchanged XML to the protected `updates` branch at `/appcast.xml` after approval. Disable line-ending conversion, verify the raw HTTPS response against the signed file and retain the previous feed for rollback. Never advertise a draft or prerelease.
