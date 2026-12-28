# Contributing to Skymra

For a bug, [open an issue](https://github.com/EmerenSolutions/Skymra/issues/new/choose) with reproduction steps, the app version, macOS build and Mac model. For larger changes, discuss the behavior first.

## Local checks

Use a recent Xcode and Python 3.8 or newer on a Mac with a desktop session. The offline tests simulate display services, time and location. The live app requires Apple silicon and macOS 27.x. See [source installation](README.md#install-from-source).

Keep the display lock exclusive. Save and validate the user's settings before changing them. Preserve the recovery file until restoration succeeds. Exercise failure, interruption and recovery with test doubles. Never change real display settings in CI.

From the repository root, install the pinned SwiftLint version once with `./Tools/quality.sh setup`. The script checks the download against its SHA-256 digest. Run both checks before submitting a change.

```sh
./Tools/quality.sh
./test.sh
```

Use `./Tools/quality.sh format` for intentional formatting and review the diff before committing. Keep unrelated reformatting separate.

For changes to signing, packaging or build numbers, also run `python3 Tests/ReleaseTests.py` and `./Tools/test-packaging.sh`. These use disposable files, isolated counters and ad hoc signatures. They never install or launch Skymra.

## Pull requests

1. Branch from current `main` in your fork. Keep the change focused and include a regression test for a fix.
2. Describe the behavior before and after the change, how you tested it and any remaining hardware limitations. For UI changes, include a screenshot and check keyboard access and VoiceOver.
3. For background work, compare [performance](Docs/Performance.md) under the same conditions. For schedule changes, include daylight saving, travel and polar cases. For display changes, test rejected or ignored writes and interrupted recovery. Crop city labels from screenshots. Omit coordinates, preferences and recovery files.
4. Open a pull request against `main`. The `offline` check must pass on an up-to-date branch. Leave signing credentials, local measurements and generated bundles out of Git.

## Where checks run

Fork pull requests run the offline suite on a GitHub-hosted Mac. The public repository has no self-hosted runner. For owner pushes, a disposable macOS VM tests the exact commit offline with no shared folders or GitHub credentials. A GitHub-hosted job checks the owner's reported result for that commit. Same-repository owner pull requests also require the branch to contain the current base commit.

The required check remains `offline`. Missing or unsuccessful results block merging. Local runs use the same Swift, packaging and simulated display checks as the hosted Mac job.
