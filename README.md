# Skymra

[![Offline checks](https://github.com/EmerenSolutions/Skymra/actions/workflows/test.yml/badge.svg?branch=main)](https://github.com/EmerenSolutions/Skymra/actions/workflows/test.yml) [![Latest stable release](https://img.shields.io/github/v/release/EmerenSolutions/Skymra?label=stable)](https://github.com/EmerenSolutions/Skymra/releases/latest)

Skymra gradually warms your Mac’s display around sunset and gently fades back to your original colors around sunrise. The amber deepens through the evening, and the schedule follows you as you travel.

**Free forever** · [Open source (MIT)](LICENSE) · [About 2.7 MB installed](Docs/Performance.md)

**Light on CPU.** Skymra calculates sunrise and sunset on your Mac and schedules its next display update with a one-time timer. It pauses those updates when you switch it off.

**[Download Skymra 1.2.0 (ZIP)](https://github.com/EmerenSolutions/Skymra/releases/download/v1.2.0/Skymra-1.2.0-arm64.zip)** · [SHA-256 checksum](https://github.com/EmerenSolutions/Skymra/releases/download/v1.2.0/Skymra-1.2.0-arm64.zip.sha256) · [Release notes](https://github.com/EmerenSolutions/Skymra/releases/tag/v1.2.0)

For Apple silicon Macs with macOS 27.x. Signed with Developer ID and notarized by Apple.

<img src="Docs/Preview.png" width="740" alt="Skymra showing an evening target of 3400 K and a night target of 1900 K in Stockholm">

*Skymra 1.1.0 with example data. Each time you open the menu, the sky, reflections and text shadows follow the sun or moon. The scene stays still while the menu is open.*

## Before you install

| Environment | Coverage |
| --- | --- |
| M5 Pro MacBook Pro, built-in Liquid Retina XDR, macOS 27.3.1 | The notarized 1.1.0 app resumed evening warmth after physical sleep and wake. Off and Quit restored the original display settings. |
| M5 Pro MacBook Pro, built-in Liquid Retina XDR, macOS 27.3 | Local display control and restoration tested on development builds |
| Other Apple silicon Macs running macOS 27.x | Unverified. Requires an active, unmirrored built-in screen |
| External displays | Unverified. System-wide changes can affect other screens |
| Intel Macs and other macOS major versions | Unsupported |

Skymra uses Apple's private CoreBrightness framework to control Night Shift and temporarily adjust True Tone. An OS update can change that behavior. Skymra waits for an active, unmirrored built-in screen. Its changes are system-wide and may affect connected displays. Before color-critical work or manually adjusting Night Shift or True Tone, switch Skymra off and check that your original settings have returned.

## Install Skymra

1. Quit other display color apps. In **System Settings > Displays > Night Shift**, set the schedule to **Off** and disable any manual override.
2. [Download the ZIP](https://github.com/EmerenSolutions/Skymra/releases/download/v1.2.0/Skymra-1.2.0-arm64.zip), double-click it and drag **Skymra** into **Applications**.
3. Open **Skymra** and allow approximate location so it can calculate sunrise and sunset. Look for the sun over water in the menu bar.

If the location prompt does not appear, check **System Settings > Privacy & Security > Location Services**.

The location prompt on a fresh macOS account is unverified. Skymra opens at login by default. The first cycle stays pending until Skymra has warmed the display and restored its original settings.

## Daily use

Click the sun over water in the menu bar to see the current target and next change. Switch Skymra off to restore your original settings. Wait for **Restoring…** to clear. Skymra stays off across launches. The gear opens evening and night temperature controls, **Open at login** and **Quit Skymra**.

| Local time | Default behavior |
| --- | --- |
| Daylight | Original display settings |
| 30 minutes before sunset to 30 minutes after | Fade to 3400 K |
| Remainder of the first third of the night | Continue to 1900 K |
| Middle third | Hold at 1900 K |
| Final third through 30 minutes after sunrise | Reverse the fade and restore the display |

The temperature is a software target. At deep warmth, ambient light and the display can affect the result. Skymra recalculates its schedule as the seasons change and compresses the fades on short days or nights.

## Optional MCP controls

An optional [MCP interface](Docs/MCP.md) lets an approved local client read status and control Skymra over stdio. Approve one connection or remember a verified launcher. Revoke connected clients under **Settings > MCP Access**. For saved permissions while disconnected, use the key beside **Settings**.

Brightness is read-only and may be unavailable on some Macs. Solar times can suggest your region.

## Location and privacy

Skymra uses Core Location and keeps one fix locally, rounded to 0.1 degrees, with a timestamp and optional city name. Apple Maps may receive the rounded coordinates to look up that label. Solar times are calculated on the Mac and keep working offline with a cached fix. Without a first fix, the display stays at its original settings. Skymra has no analytics or account system.

## Updates and recovery

Starting with 1.2.0, choose **Check for Updates…** in Settings. Users of 1.1.0 and earlier need one manual upgrade. Normal source builds stay offline for updates.

The menu app checks GitHub daily by default. GitHub receives normal network request information, including the IP address and app version. Update checks send no location, display settings, MCP authorizations or system profile. Turn off **Check for updates automatically** for manual checks only.

Skymra downloads and verifies a stable release before showing its notes. **Later** or dismissal leaves installation off and allows another prompt on the next check. **Install and Restart** requires a confirmed display restore and helper exit. Sparkle downloads and verifies the ZIP again for installation. The first prompt offers an unchecked option to install future releases automatically. It takes effect only with **Install and Restart**. Change it anytime in Settings. Manual checks always ask.

For a manual upgrade, quit Skymra from the gear menu and wait for the original colors to return. Get the new ZIP from [Releases](https://github.com/EmerenSolutions/Skymra/releases), unzip it and replace the app in Applications. Restart any connected MCP clients. For source builds, run `git pull --ff-only` and repeat the source installation with the same signing method.

To uninstall, disable **Open at login**, quit, confirm that your colors are back to normal and move Skymra from its Applications folder to Trash.

Turning Skymra off or quitting keeps the last location for offline use. To remove just that saved location after quitting, run `defaults delete io.emeren.skymra lastSolarLocation`. Skymra will need a new fix next time.

On a new macOS build, Skymra verifies the first ordinary warmth and restore cycle. If a check fails, the menu shows a warning. If warmth remains after quitting, keep the app installed and run this recovery command with Skymra closed.

```sh
/Applications/Skymra.app/Contents/MacOS/Skymra --restore
```

If you installed in your home folder, use `~/Applications` instead of `/Applications`.

Keep `~/Library/Application Support/Skymra/Display.json` in place while recovery is pending. See [display control and recovery](Docs/Display.md) for diagnostic messages, update checks, polar conditions and how deep warmth works.

## Install from source

Use a native Terminal session with a recent Xcode and its command-line tools. The tested toolchain is Xcode 27.3. Skymra has no third-party package dependencies.

1. Quit other display color apps. In **System Settings > Displays > Night Shift**, set the schedule to **Off** and disable any manual override.
2. Download and unpack the source, or clone this repository. Open Terminal in the folder containing `install.sh`.
3. Build, install and run the read-only compatibility check.

```sh
./install.sh
"$HOME/Applications/Skymra.app/Contents/MacOS/Skymra" --check
```

If the check says the display is ready, open **Skymra** in your home Applications folder. A pending first warmth and restore cycle is expected. Allow approximate location so Skymra can calculate sunrise and sunset. Skymra registers to open at login on first launch.

The default build uses local ad hoc signing. If you have an Apple Development identity, using the same identity across builds helps preserve macOS permissions. To choose one, list the available identities and supply its fingerprint when installing.

```sh
security find-identity -v -p codesigning
SIGN_IDENTITY="YOUR_CERTIFICATE_SHA1" ./install.sh
```

## Development

For the exact source of the download, use [v1.2.0](https://github.com/EmerenSolutions/Skymra/tree/v1.2.0). The main branch may include changes for upcoming releases.

See [Contributing](CONTRIBUTING.md) for setup and pull requests, [Performance](Docs/Performance.md) for measurements and [AGENTS.md](AGENTS.md) for engineering guidance.

Run `./build.sh` to build without installing. It prints the app path under your local cache. The release version is in `Info.plist`. Build numbers are local and increment on every successful build.

Run `./test.sh` in a macOS desktop session with Python 3.8 or newer. Tests cover solar cycles, simulated travel and sleep, controller failures, the menu artwork and [display compatibility](Tests/Compatibility/README.md). They use simulated display services and leave the real display alone.

The artwork tests check directional text shadows and the macOS Increase Contrast setting at 1x and 2x, along with lighting, reflections and static menu snapshots. To inspect the individual sun and moon positions, run `SKYMRA_PREVIEW=/path/to/existing/folder ./test.sh`. The tests write ten PNGs to that folder. The build also verifies every icon size after compression with Xcode's `pngcrush`.

## License

Skymra is released under the [MIT License](LICENSE). Each app build includes a copy in `Contents/Resources/LICENSE`.
