# Mac automation

Hangar accepts a small set of URL and command-line actions. The signed app declares the `hangar` and `mailto` schemes. Candidate, fixture and lab builds omit those declarations. Use the installed app’s executable at `/Applications/Hangar.app/Contents/MacOS/Hangar` for command-line requests.

## URLs and command line

| URL | Equivalent arguments |
| --- | --- |
| `hangar://show` | Pass the URL directly |
| `hangar://open/ID` | `--open ID` |
| `hangar://open/ID?pane=new` | `--open ID --new-pane` |
| `hangar://workspace/NAME` | `--workspace NAME` |
| `hangar://dnd/on?for=45` | `--dnd on --for 45` |
| `hangar://dnd/off` | `--dnd off` |
| `hangar://mute/ID?for=tomorrow` | `--mute ID --for tomorrow` |
| `hangar://unmute/ID` | `--unmute ID` |
| `hangar://read/ID` | `--mark-read ID` |
| `hangar://read/all` | `--mark-read all` |

Use the connection ID for a specific account. The resolver also understands a unique connection name or catalog ID. It refuses ambiguous matches. A workspace can be addressed by its ID, unique name or one-based position. Percent-encode spaces in URLs. See [the Rust resolver](../native/core/src/automation.rs).

## Local socket

The running Mac app listens at `~/Library/Application Support/Hangar Native/control.sock`. Clients run as the same macOS user. The socket is private to that user, accepts up to eight clients and applies input, rate and output limits. Keep the state private. It can contain account labels, conversation names, unread counts and call status.

1. Connect over a Unix stream socket and read one newline-delimited JSON record with `type` equal to `state`.
2. Use the returned service and workspace IDs. Send a newline-terminated JSON object for each request.
3. Read subsequent state changes and any `error` records. A state update may arrive while a previous request is being handled.

To show the window, send

```json
{"type":"command","command":{"type":"show-window"}}
```

To focus an existing connection, replace the sample ID with the one from the state snapshot.

```json
{"type":"command","command":{"type":"focus-service","serviceId":"example-id"}}
```

Use `set-workspace` before focusing a connection in a different workspace. A sleeping page may need to wake before it accepts reload, conversation or call actions. For `set-dnd`, pass a Boolean `on` and an `until` value in epoch milliseconds, or null for no expiry.

[ControlSocket.swift](../native/mac/Sources/ControlSocket.swift) handles framing and same-user access. [Lab.swift](../native/mac/Sources/Lab.swift) builds state and validates actions. The [acceptance inventory](native/parity.md#external-controls) and [socket tests](../native/acceptance/control_socket.py) cover additional requests and error paths.
