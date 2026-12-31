# Skymra support

## Location and privacy

If the location prompt does not appear, check **System Settings > Privacy & Security > Location Services**. Skymra leaves your display unchanged until it gets a location.

Skymra uses Core Location and stores one location on your Mac, rounded to 0.1 degrees, with a timestamp and optional city name. Apple Maps may receive the rounded coordinates to look up that name. Skymra can calculate solar times offline using the saved location.

Switching Skymra off or quitting keeps the location. To clear it, quit Skymra and run:

```sh
defaults delete io.emeren.skymra lastSolarLocation
```

Skymra will need a new location the next time it runs.

## Updates

Since 1.2.0, Skymra checks GitHub daily by default. GitHub receives the IP address and app version. Checks send no location, display settings, MCP authorizations or system profile. Change the check frequency to manual by turning off **Check for updates automatically** in Settings.

Skymra downloads and verifies a stable release before showing its notes. **Later** defers the update. **Install and Restart** first requires confirmation that Skymra restored your display settings and the display helper exited. Sparkle then downloads and verifies the ZIP again for installation.

The first prompt offers an unchecked option to install future releases automatically. It takes effect only if you choose **Install and Restart**. You can change it in Settings. Manual checks always ask.

### Manual upgrade

If you use 1.1.0 or earlier, upgrade manually once. Quit Skymra and wait for your original colors to return. Download the ZIP from [Releases](https://github.com/EmerenSolutions/Skymra/releases), unzip it and replace the app in Applications. Restart any connected MCP clients.

For a [source installation](../CONTRIBUTING.md#install-from-source), update from source using the same signing method.

## Uninstall

Turn off **Open at login** in Settings and quit Skymra. Once your original colors return, move Skymra from Applications to Trash.

If warmth remains, keep Skymra installed and leave `~/Library/Application Support/Skymra/Display.json` in place. Follow the [recovery instructions](Display.md#restore-your-display) before uninstalling.
