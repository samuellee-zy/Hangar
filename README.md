# Hangar

Hangar keeps your web apps in one Mac window. Each account has a separate browser store. Connections such as Gmail and Calendar can share one login when you choose the same account.

[![CI](https://github.com/samuellee-zy/Hangar/actions/workflows/ci.yml/badge.svg)](https://github.com/samuellee-zy/Hangar/actions/workflows/ci.yml)
[![License: MIT](https://img.shields.io/badge/license-MIT-blue.svg)](LICENSE)

## Native Mac preview

**Apple Silicon · macOS 26 or later.** The Swift, Rust and Chromium build is in local testing. Public downloads and Homebrew installation are pending signing, notarization and [release checks](docs/native/release-readiness.md).

For a development build, use Node 24, npm, rustup, Xcode command-line tools with the macOS 26 SDK, and Python 3. From the repository root run

```sh
npm ci
npm run icon
native/bootstrap.sh
native/build.sh --candidate
```

This creates `native/.build/Hangar.app`. The candidate uses the same profile and bundle ID as the installed native app. Use a separate macOS test account to try it. For disposable automated profiles, run `native/check.sh`. The native profile lives in `~/Library/Application Support/Hangar Native`. Import a copy of an Electron configuration through **Settings → Workspaces**.

See the [native guide](native/README.md) for setup, shortcuts, upgrades and rollback. Save drafts before testing Sleep. For a link that fails on an earlier build, use **Open Link in Default Browser** in its context menu.

## Legacy Electron reference

The following features, npm launch commands and packaging notes describe the Electron version. Its configuration lives in `~/Library/Application Support/Hangar/config.json`. Use `npm run dev:isolated` for a separate development profile.

**Panes.** 1–4 web views side by side, inset as rounded cards.
- `⌘\` splits, `⌘⌥←/→` moves focus, and `⇧⌘⌥←/→` moves the pane itself.
- Drag the gap between two panes to resize them, across or down; `⌃⌘←/→` does it from the
  keyboard.
- The one large pane and the rest stacked beside it is a toggle in the View menu.
- `⇧⌘T` reopens the pane you just closed.
- The arrangement, widths, heights and shape included, is remembered per workspace across restarts.
- A header on each pane is optional. It has the service's name and page, back, forward and
  reload, and dragging it moves the pane.

**⌘K finds anything.** Services, most recent first, workspaces, and every action by its menu name,
with its shortcut. It also has verbs for the service you're in: reload, mute, mark read, pop out,
Settings for it.

**Accounts and multi-login.** An account owns one cookie jar. Gmail, Calendar and Drive share one
Google login; a *second* Gmail gets its own. Unlimited, because a partition costs nothing.

**Workspaces and folders.** Separate rails for separate contexts, each remembering its own pane
layout, switchable with ⌘⌥1…9. Folders group services within a rail, one level deep, with unread
rolled up.

**Connections.** A catalog of common services, most with a vendored logo, plus any website by URL —
those, and catalog entries without a logo yet, get their favicon captured from the page itself.

**Notifications.** A service's own notifications are intercepted and attributed, so the dock badge,
tray count and folder roll-ups all reflect real unread, and Settings says where each service's count
comes from. Do Not Disturb silences the banner but keeps counting; muting a service does neither,
and Badge only counts without a banner. They can be timed — for an hour, until tomorrow — and ⇧⌘J
lists the notifications you missed and your downloads. A service set to keep running loads at launch
and never sleeps, so it notifies without a pane — or every service, with one switch. Nothing in a
call or playing sound is put to sleep without asking.

**Links and mail.** A link that leaves one service can open in the service it belongs to — a Jira
ticket from Slack in your Jira — instead of the browser (opt-in). Hangar can also be your default
email app: `mailto:` links anywhere on the Mac open a new message in Gmail, Outlook or Yahoo here.

**Automation.** `hangar://open/Slack`, `hangar://dnd/on?for=45` and the same as command-line
flags. Shortcuts, Raycast and Focus can switch services, workspaces and Do Not Disturb. What a link
can do is a short list on purpose. For a Stream Deck or a script that also needs to *see* Hangar,
a control socket streams each service's unread count, Do Not Disturb and mutes, and takes a short
list of commands. See [automation.md](docs/automation.md).

**Calls.** Teams and Google Meet calls run in their panes, and a Slack huddle in the window Slack
opens for it, microphone and screen sharing included. Over the control socket, a key can show
whether you're muted, on camera, sharing or have a hand up, and press each.

**Panes and windows.** Maximise the focused pane (⌘⇧↵), with a ring marking which one has focus;
pop any service into a window of its own, still signed in — for a call beside something else.

**Configurable.** Rail on any edge, theme, density, rail size, labels, hibernation, tray, launch at
login, global shortcut, proxy, downloads, and per service: start page (including a self-hosted
copy), colour, zoom, how long to stay signed in, user agent, extra allowed hosts, custom CSS/JS.
Settings is grouped and searchable; ⌘/ lists every shortcut.

**Web Push** — a hibernated service can still reach you, so sleeping one is a saving rather than
silence. Needs a free Firebase project of your own; see [push.md](docs/push.md) for why.

**Browser affordances.** Find in page (⌘F) with match counts, zoom per service (⌘+/−/0), print, a
window title that follows the focused service, screen sharing through a picker, and downloads that
say when they're done — a banner naming the file and the service, progress on the Dock icon — listed
in the tray and ⇧⌘J.

**Right-click everywhere** — including inside the web views, where Electron gives you nothing by
default: copy/paste, open-link-in-browser, and spelling suggestions.

## Legacy Electron scripts

| Command | What it does |
| --- | --- |
| `npm run dev` | electron-vite dev server with HMR |
| `npm run dev:isolated` | The same, on a separate profile. Needed once the packaged app is installed — the single-instance lock is keyed on `userData`, so otherwise the dev copy hands off to the running one and exits |
| `npm start` | Build and run the production bundle |
| `npm run check` | Typecheck the app and portable code, run ESLint, and enforce module boundaries |
| `npm test` | Vitest in watch mode |
| `npm run test:coverage` | Vitest with coverage |
| `npm run test:e2e` | Build, then the Playwright suite against a real Electron |
| `npm run typecheck` / `typecheck:tests` | Typecheck the application or test sources |
| `npm run check:boundaries` | `dependency-cruiser` alone |
| `npm run graph` | Render the dependency graph to SVG. Needs Graphviz |
| `npm run install:local` | Install or update Electron only. Refuses to replace native Hangar |
| `npm run cert:local` | Once, optionally: a local signing certificate, so camera and microphone grants survive rebuilds |
| `npm run dist` | Unsigned DMG into `dist/` |
| `npm run dist:signed` | The same with a Developer ID, if you have one |
| `npm run icons` | Re-vendor catalog icons from dashboard-icons |
| `npm run icon` | Rebuild the app icon itself, `.icns` from the SVG |

`dev`, `start` and `icon` go through `scripts/run-electron.mjs`, which strips an inherited
`ELECTRON_RUN_AS_NODE`. Some terminals set it, and with it set Electron runs as plain Node — the app
exits instantly with no window and no error.

## Testing

Run `npm run check`, `npm run typecheck:tests`, `npm test -- --run` and `npm run test:e2e` for the shared and Electron suites. CI also builds the native candidate and runs the [native contracts](native/check.sh) on Apple Silicon.

## Docs

| | |
| --- | --- |
| [architecture.md](docs/architecture.md) | Process model, view tree, state flow, boot order, conventions |
| [connections.md](docs/connections.md) | Catalog vs instance vs account; folders; custom connections |
| [preferences.md](docs/preferences.md) | Every setting, what it does, and what isn't wired yet |
| [icons.md](docs/icons.md) | Icon sourcing, protocols, CSP |
| [keyboard.md](docs/keyboard.md) | Shortcut map, context menus, and why it works the way it does |
| [automation.md](docs/automation.md) | `hangar://` links, command-line flags and the control socket, for Shortcuts, Raycast, Focus and a Stream Deck |
| [manual-checks.md](docs/manual-checks.md) | What only a real page can prove, to check after installing |
| [backlog.md](docs/backlog.md) | **What isn't done**, and why — blockers, gaps, deferred work |
| [Unified chats](docs/inbox.md) | Slack DM reader, account setup, history pagination and coverage limits |
| [AI search](docs/ai-search.md) | Codex/Claude Code sign-in, source scope, citations and runtime compatibility |
| [AI and unified inbox plan](docs/ai-and-unified-inbox-plan.md) | Approved two-phase implementation, research, scope choices and delivery status |
| [Unified DM chat plan](docs/unified-dm-chat-plan.md) | Messaging and portable connector architecture, pilot status and remaining delivery gates |
| [Resource use](docs/resource-use.md) | Background cache, safe sleep and wake, process measurements and benchmark results |
| [packaging.md](docs/packaging.md) | Building the DMG, signing, the asar trap |
| [push.md](docs/push.md) | Web Push setup and design |
| [unread-selectors.md](docs/unread-selectors.md) | Finding the element a service draws its unread count in |
| [sync.md](docs/sync.md) | Config sync across machines: setup, what travels, conflicts |
| [decisions.md](docs/decisions.md) | **Every finding that cost real time. Start here.** |

## Legacy Electron status

**Built:** the shell (panes with resizable splits and optional headers, the command palette,
keyboard, application menu, context menus), `hangar://` links and command-line flags, the control
socket and meeting controls, accounts and multi-login, icons, the connection picker with custom
URLs, folders, rail reordering, dragging a tile onto a pane, dragging one into and out of a folder,
the compact rail's chevron, keyboard rebinding with per-service passthrough, unread from the page's
own badge and from a sleeping service's own API, Web Push, the preferences system with a Settings
window and reset-to-defaults, rail placement on any edge, theming, hibernation, `powerMonitor`
handling, tray, git-backed config sync, config export/import, and launch-at-login with optional
relaunch — which works on an unsigned build, via a LaunchAgent rather than the API macOS refuses
([decisions #93](docs/decisions.md)).

**Also built:** a [read-only Slack DM pilot](docs/inbox.md) with a chat timeline and paginated
history, a portable capability-based connector broker, and an [AI search panel](docs/ai-search.md)
with Slack/Gmail readers, isolated Codex/Claude Code runtimes, selected sources and citations.
Slack's public client registration is bundled; Gmail uses developer setup. Signing in to a web pane
alone does not grant message-history API access. The pilot has been exercised with live Slack
accounts; the complete messaging scope remains unfinished.

[Resource controls](docs/resource-use.md) bound cached background services, stagger loads and wake
refreshes, retain pages with detected activity or drafts, and release closed interface renderers.
Settings can show process resource measurements. Existing preferences are retained.

**Not built:**

- Group chats, starting conversations, inline sending, WhatsApp/Messenger message adapters and
  encrypted durable history remain [Phase 1 delivery gates](docs/unified-dm-chat-plan.md#execution-status-and-remaining-gates).
  The current Slack pilot is read-only. Persistent message indexing and proactive AI also remain
  unfinished.
- **Unread selectors for eight of the catalog's services.** The mechanism ships; the selectors are
  deliberately not guessed ([decisions #90](docs/decisions.md)).

## Contributing

`main` is protected: it requires a pull request and a green CI run
(static checks and the Mac build). Fork, branch, open a PR.

Before changing behaviour, read [decisions.md](docs/decisions.md). It is a long list of things that
looked correct, passed their tests, and were wrong anyway — a duplicated block that fired a full
sync on an unrelated click, a "Keep repo" button that did the opposite of its label, three
dependency rules that silently matched nothing. The recurring lesson is that **verification has to
be adversarial**: if you add a guard, break the thing it guards and watch it fail. Several guards
here were found to be inert exactly that way, after months of passing.

## Licence

MIT — see [LICENSE](LICENSE).

One exception: the service icons under `assets/icons/` are vendored from
[dashboard-icons](https://github.com/homarr-labs/dashboard-icons) under Apache-2.0 and are **not**
covered by that grant. Brand marks remain the property of their respective owners. The attribution
lives in [assets/icons/NOTICE](assets/icons/NOTICE) and ships inside the packaged app — the
`extraResources` filter in `electron-builder.yml` explicitly lets `NOTICE` through for that reason.
