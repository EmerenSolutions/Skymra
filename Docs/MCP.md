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

The client starts a child process on demand. It speaks newline-delimited JSON-RPC over standard input and output, accepts lines up to 64 KiB and exits on EOF. Discovery works with the menu closed. Each tool call uses a temporary local socket and a random notification token addressed to the matching menu process. Both processes check the macOS user, executable path and running build using kernel credentials and code signatures. There is no network service or persistent listening socket. If you replace the app, restart both the menu and the client.

## First connection

After initialization, the menu asks whether to allow the connection. If the menu app was closed, the first tool request after opening it starts the prompt. A tool request received before approval returns an error. Retry it after approval. Skymra never queues a change for later execution.

- **Deny** refuses this connection. Disconnect and reconnect to request a new decision.
- **Allow Once** grants access for this stdio connection until it closes, Skymra quits or you revoke access.
- **Always Allow** remembers a verified, directly launching app by its signing team and signing identifier. A normal update retaining that identity keeps access. A different team or identifier needs a fresh decision.

In Skymra, **Settings > MCP Access** appears only while an approved client is connected. Choose **Revoke** beside a connected client to remove its access. For remembered clients that are disconnected, use the key icon beside **Settings** to revoke saved access. Revocation applies to new requests from connected clients immediately. Previously committed settings stay in effect. MCP cannot grant or revoke permission.

Skymra verifies the direct launcher using macOS code signing, independently of the name a client sends over MCP. Persistent approval requires a top-level Mac App Store or Developer ID app with a verifiable main executable, or the signed OpenAI Codex CLI (signing identifier `codex`, team `2DC432GLL2`). Skymra checks the direct launcher's running signature. Other command-line helpers, shells, scripts and unverifiable launchers get temporary access only.

For Codex CLI, Always Allow applies to every session using that verified executable identity under your macOS account, including sessions started by other software. It is independent of the project, conversation and Codex login. Use Allow Once for a single test.

Always Allow trusts the whole signed launching app. Skymra cannot identify individual extensions, models, conversations or other software that app serves. Use Allow Once if you do not want to trust all connections from that launcher. Only approve prompts you expect.

## Tools

- `skymra_status` takes `{}`. Returns automatic warmth, configured temperatures, confirmed menu target in kelvin, phase, local ISO 8601 sunrise and sunset, location availability and display state. Brightness is a read-only percentage when macOS supplies a normalized reading. The stdio child waits up to 500 ms for brightness, Night Shift and True Tone. A stalled read returns null for those fields and leaves menu controls available. Missing solar events are null. The location status is `off`, `permissionPending`, `permissionRequired` (denied), `restricted`, `unavailable`, `cached` or `available`. Only the last two can include solar times and phase. The target matches the last confirmed menu reading, rounded to 10 K and adjusted for fallback limits. It cannot measure the physical color of the screen.
- `skymra_diagnostics` takes `{}`. Reports controller errors and warnings as flags, restoration, recovery file presence, conflicts, the macOS display check (`verified`, `pending` or `unknown`) and login approval state. The `availableAction` field identifies the current recovery or permission action, if any. This response omits the OS build number, preference values and raw error text.
- `skymra_settings` takes one or more of `enabled` and `login` (booleans), `evening` (3000-5000 K) and `night` (1900-3000 K). Temperatures use 100 K steps. Unknown fields or invalid values reject the whole request before application.
- `skymra_action` takes a single `action` field. Use `showMenu`, `showSettings` or `closeMenu` to navigate. Use `retry`, `openLocationServices` or `openLoginItems` only when diagnostics offers that action. The links open System Settings and leave permission decisions to you. The `quit` action acknowledges the request before starting the same shutdown and restoration path as Quit Skymra. Reopen Skymra to resume service.

For example, call `skymra_settings` with `{"evening":4100,"night":2200}` to adjust the schedule or `{"enabled":false}` to switch off and request restoration. These use the menu controller and its existing display safeguards. Responses contain the requested changes. Recheck status and diagnostics after a change or timeout. Restoration can take time and macOS can require approval for login or location.

## Local access and privacy

Review the exact command and arguments in the client before connecting. Keep the app and local preferences under the control of your macOS account. The access list is local to that account. It assumes you trust software that can edit your preferences or replace the app.

The menu accepts up to 12 reads and 6 combined settings and action requests per rolling second across all clients. It handles at most four simultaneous calls and tracks up to 32 client sessions. If a request times out, check status before retrying. These limits do not apply when you use the menu directly.

Keep client confirmation enabled for writes. Tools omit coordinates and place names. Solar times and UTC offsets can still suggest a region. The client controls where it sends and stores tool results.
