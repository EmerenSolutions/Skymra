# Skymra

[![Offline checks](https://github.com/EmerenSolutions/Skymra/actions/workflows/test.yml/badge.svg?branch=main)](https://github.com/EmerenSolutions/Skymra/actions/workflows/test.yml) [![Latest stable release](https://img.shields.io/github/v/release/EmerenSolutions/Skymra?label=stable)](https://github.com/EmerenSolutions/Skymra/releases/latest)

Skymra gradually warms your Mac’s display around sunset. The amber deepens through the evening and gently fades back to your original colors around sunrise. The schedule follows you as you travel.

**Free forever** · [Open source (MIT)](LICENSE) · [Lightweight · About 2.7 MB on disk](Docs/Performance.md)

**[Download Skymra 1.2.1 (ZIP)](https://github.com/EmerenSolutions/Skymra/releases/download/v1.2.1/Skymra-1.2.1-arm64.zip)** · [SHA-256 checksum](https://github.com/EmerenSolutions/Skymra/releases/download/v1.2.1/Skymra-1.2.1-arm64.zip.sha256) · [Release notes](https://github.com/EmerenSolutions/Skymra/releases/tag/v1.2.1)

Requires Apple silicon and macOS 27.x. Signed with Developer ID and notarized by Apple.

**Using an external monitor?** Skymra needs an active built-in display with mirroring off. Its [display adjustments](Docs/Display.md#display-and-recovery) can also affect connected screens.

<img src="Docs/Preview.png" width="740" alt="Skymra showing an evening target of 3400 K and a night target of 1900 K in Stockholm">

<details>
<summary>Settings in light and dark mode</summary>

<img src="Docs/Settings.png" width="740" alt="Skymra Settings in light and dark mode, with evening and night temperature sliders, login and update switches, and the installed version">

</details>

## Install Skymra

1. Quit other display color apps. In **System Settings > Displays > Night Shift**, set the schedule to **Off** and turn off any manual override.
2. [Download the ZIP](https://github.com/EmerenSolutions/Skymra/releases/download/v1.2.1/Skymra-1.2.1-arm64.zip), double-click it and drag **Skymra** into **Applications**.
3. Open **Skymra** and allow approximate location so it can calculate sunrise and sunset. Look for the sun over water in the menu bar.

## How it works

Click the menu bar icon to see the current warmth and the next change. Use the gear to adjust evening and night temperatures or change **Open at login**, which is on by default.

| Local time | Default behavior |
| --- | --- |
| Daylight | Original display settings |
| 30 minutes before to 30 minutes after sunset | Fade to 3400 K |
| Rest of the first third of the night | Deepen to 1900 K |
| Middle third | Hold at 1900 K |
| Final third through 30 minutes after sunrise | Gradually restore your original colors |

Switch Skymra off to restore your display settings at any time. Wait for **Restoring…** to clear before doing color-critical work.

## Privacy

Skymra calculates sunrise and sunset on your Mac and saves one approximate location for offline use. Apple Maps may receive rounded coordinates to look up the city name. No account or analytics.

## Updates

Using 1.1.0 or earlier? [Upgrade manually once](Docs/Support.md#manual-upgrade) to enable update checks.

Skymra checks GitHub daily and asks before installing unless you opt in to automatic installation. For manual checks only, turn off **Check for updates automatically** in Settings and use **Check for Updates…**.

## Documentation and contributing

- [Updates, privacy and uninstalling](Docs/Support.md)
- [Display settings and recovery](Docs/Display.md#display-and-recovery)
- [MCP controls](Docs/MCP.md) let approved local clients check status and control Skymra.
- [Install from source](CONTRIBUTING.md#install-from-source) · [Contribute](CONTRIBUTING.md) · [Source for v1.2.1](https://github.com/EmerenSolutions/Skymra/tree/v1.2.1)

## License

[MIT](LICENSE)
