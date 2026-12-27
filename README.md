# Hangar

A Mac workspace for keeping multiple accounts open side by side. Search for **work Gmail**, switch to **personal Gmail**, or put Calendar beside either one. Each profile has its own website data.

**Apple Silicon · macOS 26 or later · personal testing.** The current build uses Chromium 160 beta. Public downloads and Homebrew distribution are pending a stable browser, Developer ID signing and notarization.

## Start with a connection

Press **⌘N** and search by name, domain or alias. **X**, **Twitter** and **x.com** all find the built-in X connection. The website handles sign-in. Use **⌘K** to find a connection across workspaces or **⌘\\** to open a split.

Choose an existing Google profile to share its login with a compatible app. Choose **New profile** for an independent account. Review retained profiles in **Settings → Connections → Saved logins on this Mac**. A provider can ask you to sign in again.

[Connection guide](docs/connections.md) · [Results for all 73 websites](docs/native/connection-results.html) · [What the tests cover](docs/native/connection-readiness.md)

## Build on a Mac

Install Xcode command-line tools with the macOS 26 SDK or later, rustup, Python 3 and Node 24.15+ on the 24.x line or Node 26+. From the repository root, run

```sh
npm ci --ignore-scripts
npm run bootstrap
npm run check
npm run build
```

This produces an ad hoc candidate at `native/.build/Hangar.app`. Use disposable profiles for development. For an existing installation, follow the [signed update and recovery guide](native/README.md#local-upgrades-and-recovery) before launching a different build with your daily accounts.

The app runs SwiftUI and AppKit, a Rust workspace core, Chromium Embedded Framework and a Go helper for WhatsApp. Node runs during development to prepare the catalog and the scripts that inspect web pages, filter requests and decode push messages. End users do not need Node.

## Verify changes

- `npm run check` type-checks the TypeScript sources and runs the portable tests.
- `npm run test:native` builds an isolated Mac fixture and runs the Rust, Swift, Go, browser and UI checks on an unlocked desktop. Keep the test window in focus.
- `native/check.sh --without-focus` runs a subset when keyboard focus is unavailable.
- [Live checks](docs/native/connection-readiness.md#repeat-the-checks) are separate. They contact providers only when you explicitly run them.

## Guides

| Topic | Guide |
| --- | --- |
| Local builds, layout controls and recovery | [Mac guide](native/README.md) |
| Host, browser and account boundaries | [Architecture](docs/architecture.md) |
| Settings, keyboard and automation | [Preferences](docs/preferences.md) · [Shortcuts](docs/keyboard.md) · [Local controls](docs/automation.md) |
| Optional integrations | [Chats and message access](docs/inbox.md) · [Push](docs/push.md) · [Configuration sync](docs/sync.md) |
| Maintaining the catalog | [Icons](docs/icons.md) · [Unread rules](docs/unread-selectors.md) |
| Release preparation | [Packaging](docs/packaging.md) · [Manual checks](docs/manual-checks.md) · [Readiness](docs/native/release-readiness.md) |

[MIT license](LICENSE)
