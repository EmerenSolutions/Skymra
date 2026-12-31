# Contributing to Skymra

For a bug, [open an issue](https://github.com/EmerenSolutions/Skymra/issues/new/choose) with reproduction steps, the app version, macOS build and Mac model. For larger changes, discuss the behavior first.

## Install from source

Use a native Terminal session on Apple silicon with macOS 27.x and recent Xcode command-line tools. The tested toolchain is Xcode 27.3. The default source build has no third-party package dependencies and omits automatic updates.

1. Follow the [Night Shift setup instructions](README.md#install-skymra).
2. Clone the repository or unpack the source and open Terminal in the folder containing `install.sh`.
3. Build, install and run the read-only compatibility check:

```sh
./install.sh
"$HOME/Applications/Skymra.app/Contents/MacOS/Skymra" --check
```

If the display is ready, open Skymra in your home Applications folder and allow approximate location. Skymra registers to open at login on first launch. The first [warmth and restore check](Docs/Display.md#after-a-macos-update) stays pending until a complete cycle finishes.

The default build uses ad hoc signing. Using the same Apple Development identity across builds helps preserve macOS permissions. To choose one, list your identities and supply its fingerprint when installing:

```sh
security find-identity -v -p codesigning
SIGN_IDENTITY="YOUR_CERTIFICATE_SHA1" ./install.sh
```

To upgrade a clone, quit Skymra, wait for the original colors to return, run `git pull --ff-only` and repeat the installation with the same signing method.

## Development

The main branch may include unreleased changes. See the [README](README.md#documentation-and-contributing) for the source matching the current download and [AGENTS.md](AGENTS.md) for engineering guidance.

Run `./build.sh` to build without installing. It prints the app path under your local cache. The release version is in `Info.plist`. Local build numbers increment on each successful build. The app includes the MIT license in `Contents/Resources/LICENSE`.

## Local checks

Use a recent Xcode and Python 3.8 or newer on a Mac with a desktop session. The offline tests simulate display services, time and location. They cover solar cycles, travel, sleep, controller failures, menu artwork and [display compatibility](Tests/Compatibility/README.md).

Keep the display lock exclusive. Save and validate the user's settings before changing them. Preserve the recovery file until restoration succeeds. Exercise failure, interruption and recovery with test doubles. Never change real display settings in CI.

From the repository root, install the pinned SwiftLint version once with `./Tools/quality.sh setup`. The script checks the download against its SHA-256 digest. Run both checks before submitting a change.

```sh
./Tools/quality.sh
./test.sh
```

Use `./Tools/quality.sh format` for intentional formatting and review the diff before committing. Keep unrelated reformatting separate.

The artwork tests check directional text shadows and Increase Contrast at 1x and 2x, lighting, reflections and static menu snapshots. To inspect sun and moon positions, run `SKYMRA_PREVIEW=/path/to/existing/folder ./test.sh`. The tests write ten PNGs to that folder. The build verifies every icon size after compression with Xcode's `pngcrush`.

For changes to signing, packaging or build numbers, also run `python3 Tests/ReleaseTests.py` and `./Tools/test-packaging.sh`. These use disposable files, isolated counters and ad hoc signatures. They never install or launch Skymra.

## Pull requests

1. Branch from current `main` in your fork. Keep the change focused and include a regression test for a fix.
2. Describe the behavior before and after the change, how you tested it and any remaining hardware limitations. For UI changes, include a screenshot and check keyboard access and VoiceOver.
3. For background work, compare [performance](Docs/Performance.md) under the same conditions. For schedule changes, include daylight saving, travel and polar cases. For display changes, test rejected or ignored writes and interrupted recovery. Crop city labels from screenshots. Omit coordinates, preferences and recovery files.
4. Open a pull request against `main`. The `offline` check must pass on an up-to-date branch. Leave signing credentials, local measurements and generated bundles out of Git.

## Where checks run

Fork pull requests run the offline suite on a GitHub-hosted Mac. The public repository has no self-hosted runner. For owner pushes, a disposable macOS VM tests the exact commit offline with no shared folders or GitHub credentials. A GitHub-hosted job checks the owner's reported result for that commit. Same-repository owner pull requests also require the branch to contain the current base commit.

The required check remains `offline`. Missing or unsuccessful results block merging. Local runs use the same Swift, packaging and simulated display checks as the hosted Mac job.
