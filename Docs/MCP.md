# Skymra over MCP

Use a build that includes `--mcp`. The public 1.0.3 download predates this feature. Open that same build as a menu app before calling tools. Configure a trusted MCP client with the absolute path to the executable inside the app. Replace YOUR_NAME or adjust the path for your installation.

```json
{
  "mcpServers": {
    "skymra": {
      "command": "/Users/YOUR_NAME/Applications/Skymra.app/Contents/MacOS/Skymra",
      "args": ["--mcp"]
    }
  }
}
```

The client starts a child process on demand. It speaks newline-delimited JSON-RPC over standard input and output, accepts lines up to 64 KiB and exits on EOF. Discovery works with the menu closed. Each tool call uses a temporary local socket and a random notification token addressed to the matching menu process. Both processes check the peer's user and executable path. There is no network service or persistent listening socket. If you replace the app, restart both the menu and the client.

## Tools

- `skymra_status` takes `{}`. Returns automatic warmth, configured temperatures, confirmed menu target in kelvin, phase, local ISO 8601 sunrise and sunset, location availability and display state. Brightness is a read-only percentage when macOS supplies a normalized reading. The stdio child waits up to 500 ms for brightness, Night Shift and True Tone. A stalled read returns null for those fields and leaves menu controls available. Missing solar events are null. The location status is `off`, `permissionPending`, `permissionRequired` (denied), `restricted`, `unavailable`, `cached` or `available`. Only the last two can include solar times and phase. The target matches the last confirmed menu reading, rounded to 10 K and adjusted for fallback limits. It cannot measure the physical color of the screen.
- `skymra_diagnostics` takes `{}`. Reports controller errors and warnings as flags, restoration, recovery file presence, conflicts, the macOS display check (`verified`, `pending` or `unknown`) and login approval state. This response omits the OS build number, preference values and raw error text.
- `skymra_settings` takes one or more of `enabled` and `login` (booleans), `evening` (3000-5000 K) and `night` (1900-3000 K). Temperatures use 100 K steps. Unknown fields or invalid values reject the whole request before application.

For example, call `skymra_settings` with `{"evening":4100,"night":2200}` to adjust the schedule or `{"enabled":false}` to switch off and request restoration. These use the menu controller and its existing display safeguards. Responses contain the requested changes. Recheck status and diagnostics after a change or timeout. Restoration can take time and macOS can require approval for login or location.

## Local access and privacy

The peer checks identify the Skymra executable and macOS user. They do not identify or approve the client that launched it. Any process running as that user with permission to run the helper can request the same controls. Use a client you trust and review the exact command and arguments before enabling the integration.

The menu accepts up to 12 reads and 6 settings requests per rolling second across all clients. It handles at most four simultaneous connections. If a request times out, check status before retrying. These limits do not apply to menu actions.

Keep client confirmation enabled for writes. Tools omit coordinates and place names. Solar times and UTC offsets can still suggest a region. The client controls where it sends and stores tool results.
