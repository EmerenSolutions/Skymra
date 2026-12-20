# Skymra

Skymra is a macOS menu bar app that warms your display at sunset, deepens the amber through the evening and restores your original colors after sunrise. The schedule follows your location as you travel.

<img src="Docs/Preview.png" width="740" alt="Skymra showing an evening target of 3400 K and a night target of 1900 K in Stockholm">

*Evening and night in the same menu, using example data. The landscape changes with the sun.*

## Before you install

Skymra is a **source-only beta** for Apple silicon Macs running macOS 27.x. It has been tested on an M5 Pro MacBook Pro with a built-in Liquid Retina XDR display and macOS 27.3. Other models and external displays are unverified.

Skymra uses Apple's private CoreBrightness framework to control Night Shift and temporarily adjust True Tone. An OS update can change that behavior. Skymra waits for an active, unmirrored built-in screen. Its changes are system-wide and may affect connected displays. For color-critical work, switch Skymra off.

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

## Daily use

Click the sun over water in the menu bar to see the current target and next change. The switch restores your original display settings and stays off across launches. The gear opens evening and night temperature controls, **Open at login** and **Quit Skymra**.

| Local time | Default behavior |
| --- | --- |
| Daylight | Original display settings |
| 30 minutes before sunset to 30 minutes after | Fade to 3400 K |
| Remainder of the first third of the night | Continue to 1900 K |
| Middle third | Hold at 1900 K |
| Final third through 30 minutes after sunrise | Reverse the fade and restore the display |

The temperature is a software target. At deep warmth, ambient light and the display can affect the result. Skymra recalculates its schedule as the seasons change and compresses the fades on short days or nights.

## Location and privacy

Skymra uses Core Location and keeps one fix locally, rounded to 0.1 degrees, with a timestamp and optional city name. Apple Maps may receive the rounded coordinates to look up that label. Solar times are calculated on the Mac and keep working offline with a cached fix. Without a first fix, the display stays at its original settings. Skymra has no analytics or account system.

## Updates and recovery

Quit Skymra from the gear menu before updating. Download the next release or run `git pull --ff-only` on your branch, then repeat the install steps with the same signing method. To uninstall, disable **Open at login**, quit, confirm that your colors are back to normal and move `~/Applications/Skymra.app` to Trash.

On a new macOS build, Skymra verifies the first ordinary warmth and restore cycle. If a check fails, the menu shows a warning. If warmth remains after quitting, keep the app installed and run this recovery command with Skymra closed.

```sh
"$HOME/Applications/Skymra.app/Contents/MacOS/Skymra" --restore
```

Keep `~/Library/Application Support/Skymra/Display.json` in place while recovery is pending. See [display control and recovery](Docs/Display.md) for diagnostic messages, update checks, polar conditions and how deep warmth works.

## Development

Run `./build.sh` to build without installing. It prints the app path under your local cache. The release version is in `Info.plist`. Build numbers are local and increment on every successful build.

Run `./test.sh` in a macOS desktop session with Python 3.8 or newer. Tests cover solar cycles, simulated travel and sleep, controller failures, the menu artwork and [display compatibility](Tests/Compatibility/README.md). They use simulated display services and leave the real display alone.

## License

Skymra is released under the [MIT License](LICENSE). Each app build includes a copy in `Contents/Resources/LICENSE`.
