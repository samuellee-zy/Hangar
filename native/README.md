# Hangar for macOS

The native app targets Apple Silicon and macOS 26 or later. It uses AppKit and SwiftUI, a Rust workspace core and Chromium. See the [build 8 connection review](../docs/native/connection-readiness.md) and [release decision map](../docs/native/release-readiness.md) for evidence and outstanding checks. No public binary or cask has been approved.

## Build and verify

Use disposable accounts for initial trials. Builds 5 through 8 use [Chromium 160 beta](../docs/native/connection-readiness.md#native-dependencies). Rehearse [recovery](#local-upgrades-and-recovery) before a personal trial. A public release needs a supported stable browser and another compatibility pass.

Use an Apple Silicon Mac, the macOS 26 SDK with Xcode command-line tools, rustup, Python 3 and Node 24.15+ on the 24.x line or Node 26+. Run these commands from the repository root.

```sh
npm ci --ignore-scripts
npm run check
native/bootstrap.sh
native/check.sh
```

The build renders the app icon using Swift and Core Graphics. Bootstrap fetches the locked Rust dependencies, checks the Go 1.27.5 archive and verifies the WhatsApp modules. Rust uses the version in `native/rust-toolchain.toml`. The CEF version, API, channel and archive checksum live in [cef.json](chromium/cef.json). The build downloads and verifies that archive on first use. Allow network access for dependencies and run the window tests in a logged-in desktop session. CI uses the [macOS 26 arm64 runner](https://docs.github.com/en/actions/reference/runners/github-hosted-runners).

`native/check.sh` builds an optimized disposable app under `native/.build/check`. It checks the package and tests rejection of missing Mac permissions, incorrect URL handlers and test-only sign-in settings in a daily build. It tests the local catalog, saved logins, Workspace federation, Okta Verify and its loopback prompt, X video selection, socket backpressure, drafts, WhatsApp, Web Push, and window and account behavior. The `--fixture` target uses a temporary home and Chromium’s test Keychain so the test suite can verify cookie persistence without prompting for personal credentials. The window driver intercepts browser handoffs in its own process. Public network checks are opt-in and documented in the [connection review](../docs/native/connection-readiness.md).

Use `native/check.sh --without-focus` when macOS cannot deliver keyboard focus. This still needs a logged-in window session. It runs the light and dark sheets with accessibility actions, window-targeted shortcuts, restart, invitation routing and file handoffs in a visible pane. Run the full command on an unlocked desktop to check web editor input, returning tabs, menu routing, calls and focus.

To build the app alone, use `npm run build` or `native/build.sh --candidate`. By default this writes `native/.build/Hangar.app` and `native/.build/hangar-install`. Set `HANGAR_NATIVE_APP_DIR` to choose a separate output directory. This setting changes the build location only. The app and acceptance compilers take turns using shared Swift bindings and Chromium objects, even with separate destinations. GUI candidates use the same bundle ID and profile as the installed native version. Use a separate macOS test account for manual trials.

## Accounts and links

Import an exported Hangar workspace in **Settings → Workspaces**. The native profile has separate website data, so check the service and account label when signing in. Configure message access in **Settings → Connections**. For Gmail, enable the Gmail API and create a [Desktop app OAuth client](https://developers.google.com/identity/protocols/oauth2/native-app). Enter its ID and secret and approve read access for that account. Hangar uses Keychain to retain the supplied credentials. Reconnect the affected account if authorization is revoked. For push, copy the project ID, app ID, API key and messaging sender ID from the [Firebase web app configuration](https://firebase.google.com/docs/web/learn-more) into **Settings → Notifications → Firebase project** and save. Check the status there and allow notifications in macOS.

Files, Google Forms, new tabs and external websites go to the default browser. macOS and [browser settings](https://support.apple.com/guide/safari/tabs-ibrw1045/mac) control where the link appears. Direct links to another supported app in the same provider can use **Route links to configured services**. Hangar prefers a matching login and asks when there are multiple possible accounts. Sign-in, calls and explicit pop-outs retain the connection’s own browser store.

For [Google Workspace with Okta](../docs/connections.md#google-workspace-with-okta), start from the existing connection in Hangar and verify the site before approving FastPass. The Mac sign-in bar can start Okta Verify and reset an earlier blocked permission. Return to the same Hangar page to finish. The browser store stays attached to the chosen Google account. For [X video](../docs/connections.md#play-a-video-on-x), use **Play in Hangar** to open the Mac player without leaving the timeline. The local test suite exercises X using a synthetic timeline. After running `native/check.sh`, pass a local H.264/AAC MP4 to `native/.build/video-contract` to verify decoded frames, mute, fallback, seeking and closing.

## Switch by app and account

Press **⌘K**, type an app and account in either order (for example, **work Gmail**), then press Return. The switcher searches every workspace and shows the destination workspace beside each connection. Open it with an empty query for recent connections, use the arrow keys to choose, or press Escape to return to the previous focus.

Choose **Add connection** or press **⌘N**. Search by app, alias, or domain. For example, **X**, **Twitter**, and **x.com** find the same built-in service. If you type **x.com** in **⌘K** before adding X, press Return on **Add X…** to open the setup sheet. Use the arrow keys to browse. A full address with a path or query can also be added as an isolated custom website. Escape returns to the previous page.

Choose a listed login to share website data across compatible apps. To keep two Google accounts separate, choose **New profile** and give it a name such as Work. If you select a login already used for this app in the current workspace, choose **Open connection** to return to it. **Open in Browser** uses the browser's own session.

Search Settings or **⌘K** by app, domain, alias or account. Connections in Settings show whether the page is sleeping, loading, ready, at sign-in or encountering an error. Checking this list leaves sleeping pages alone. Choose **Open website** to confirm the signed-in account.

When removing the last app for a supported login, choose whether to keep the login. Find retained profiles under **Settings → Connections → Saved logins on this Mac**. Older Google starter profiles require review. Check which account opens. Providers can expire or revoke a session. Forgetting a login schedules removal of the website data on restart. Disconnect any separate message access first. Workspace exports and sync do not include saved website sessions.

## Local shortcuts

The native app’s private socket is at `~/Library/Application Support/Hangar Native/control.sock`. Read the opening newline-delimited JSON state before sending a command. That confirms Hangar has accepted the connection. End every command with a newline. A shortcut may then close immediately. To confirm an action, keep reading for a state change or an error. Match the specific connection ID and avoid recording the state, which can include account and conversation details.

## Muse

Choose **Muse** at the top right of the window or **Toggle Muse** in the command palette. The first open creates a local Chromium store for your personal Meta account. Muse stays available across connections and workspaces. Drag its left divider to resize it, or adjust the divider with VoiceOver. On a narrow window it overlays the workspace. Hiding the panel preserves its draft and lets replies arrive in the background.

The live compatibility check on 8 December 2026 opened the existing conversation at `https://muse.ai/` and received a reply after a Hangar relaunch. Sign-in used `auth.muse.ai`, `auth.meta.com`, `www.facebook.com` and `www.instagram.com`. The main chat used the root address. The panel remembers direct chat paths locally and starts collapsed after relaunch. To repeat the signed-app fixture, run `python3 -B native/acceptance/muse.py` after building the release and the acceptance input helpers.

## Local upgrades and recovery

`npm run build:release` uses the local **Hangar Local** certificate by default. A locally signed build is for testing on a Mac that trusts that certificate. The installer checks the signatures and the recorded bundle hashes. Keep the app and installer from one build together. The generated app includes the required runtime and helper, so end users need no language toolchain.

Save drafts and quit Hangar before changing an installation. The following verbs take the app path from the matching new build, except for rollback. They apply to installations managed by `hangar-install`. Keep the records in `~/Library/Application Support/Hangar Cutover`.

| Command after `native/.build/hangar-install` | When to use it |
| --- | --- |
| `rehearse-native /Applications/Hangar.app native/.build/Hangar.app` | Exercise first install, replacement refusal, same-signer update and rollback on disposable copies, including the APFS recovery path. Test normal Keychain access separately. |
| `install native/.build/Hangar.app` | Install on a Mac without Hangar. This refuses to replace another app. Choose login and default mail behavior in Settings. |
| `update native/.build/Hangar.app` | Update a managed native installation with the same signing certificate. |
| `update native/.build/Hangar.app --backup-profile` | Before a browser upgrade, preserve the old app and make a private APFS copy of its profile. |
| `migrate /path/to/Hangar.app` | First move from a locally signed installation to an accepted, stapled Developer ID build. Use the new distribution’s installer for this step. |
| `rollback-native` | Restore the previous native bundle after an app-only update. The current profile stays in place. |
| `rollback-native --restore-profile` | Restore the previous native bundle and a copy of its matching pre-update profile. Preserve the newer profile separately. |

Keep the matching installer. Save drafts and quit Hangar before rollback. A protected update requires the matching profile restore. It leaves the post-upgrade workspace, downloads inside the profile and any newer local changes in a separate directory. The app will show the workspace as it was before the upgrade. Server-side changes, revoked logins, Keychain changes and files saved outside that profile are unaffected.

The installer prints a private directory under `~/Library/Application Support/Hangar Recovery`. Each snapshot contains sensitive website data. It uses APFS copies on this Mac, omits the inactive socket and Chromium process links, and checks file names and sizes on restore. Keep the folder private. It survives **Forget** in Hangar. After accepting the new version, remove obsolete copies deliberately when you no longer need recovery. A subsequent update changes which release the installer can roll back.

To test browser migration with synthetic accounts, set `HANGAR_NATIVE_APP_DIR` to the new signed build directory and run `python3 -B native/acceptance/profile_lifecycle.py --previous-app /Applications/Hangar.app` after building the acceptance helpers. Both apps run on the same temporary profile in forward order. macOS may request Keychain access. No website passwords are needed.

A clean installation will use the signed app from the final archive or the cask. Keep the existing local installation out of a Homebrew upgrade until the separate migration trial passes. Do not overwrite a managed install in Finder.

## Public distribution

Set the version and increasing build number in `native/mac/Info.plist`. For the authorized release, configure `HANGAR_SIGN_IDENTITY` with the full Developer ID Application identity and `HANGAR_NOTARY_PROFILE` with a notarytool Keychain profile. Run `native/distribute.sh` after the prerequisites and checks above. It signs the app, nested components and installer with hardened runtime and secure timestamps, submits the archive to Apple, checks acceptance, staples the app and runs Gatekeeper assessment. See [Apple’s requirements](https://developer.apple.com/documentation/security/notarizing-macos-software-before-distribution) and [notarization workflow](https://developer.apple.com/documentation/security/customizing-the-notarization-workflow).

Only after those checks does the script assemble the final arm64 zip, SHA-256 file and versioned cask under `native/.build/distribution/<version>`. The cask uses the exact archive digest and a GitHub release URL. Check its contents, download integrity, quarantine behavior and installation on a clean Mac using the [Homebrew Cask Cookbook](https://docs.brew.sh/Cask-Cookbook). The script does not publish files or change a tap.

## Workspace controls and release checks

The [routing history](../docs/native/workflow-routing.md) documents earlier tests. The [current acceptance rules](../docs/native/release-readiness.md) supersede the earlier Forms and document behavior.

The sidebar icon beside the window controls expands the service labels and gives the page the remaining space. The page and sidebar resize together within the same window. Hangar remembers the setting across restarts and follows the Mac’s Reduce Motion preference. The workspace picker appears when there are multiple workspaces.

To see two connections together, open the current page’s **…** menu and choose **Open in Split View…**. Select a connection and a direction, then press Return to place it in the highlighted area. You can also use **View → Open in Split View…** or press **⌘\**. At four panes you can still move an open connection. Escape cancels.

Each split header has a **×** that closes that pane and a maximise button. **Show All Panes** restores a temporarily maximised view. **More → Keep Only This Pane** closes its siblings together. Choose **Restore Previous Layout** or press **⇧⌘T** to bring them back with their original dividers and focus. After a layout edit, ⇧⌘T reopens eligible panes individually. **⌘W** closes the focused pane, or closes the window when one pane remains. At narrow widths, Split and Maximise move into More. Select **Settings → Appearance → Always show detailed pane headers** to include the header in a single pane.

Use the **Back** arrow above a page to step through that connection’s browser history. A single or maximised pane with its header hidden puts Back in the window toolbar. Narrow headers also offer **More → Back**. The arrow is disabled at the first page and after the connection goes to sleep.

Drag a service to either side of a rail item to place it there. The middle of a folder files the service. Holding a drag near the end of an overflowing rail scrolls it. A focused item supports Option–arrow and the corresponding VoiceOver move actions.

Drop on the outer quarter of a page to split it in that direction. The center swaps two open services or replaces the target with a closed service. Drag the new divider to resize the split. Workspaces retain their custom dividers after relaunch.

Run the workspace fixture from the repository root after building the Mac test app. It opens temporary workspaces with loopback pages and exits each app after sampling. The benchmark measures one and four visible panes.

```sh
export HANGAR_NATIVE_APP_DIR="$PWD/native/.build/check"
native/build.sh --fixture
native/acceptance/build-contract.sh
python3 native/acceptance/workspace.py --output native/.build/native-ui-results.json
python3 native/acceptance/workspace.py --benchmark --rounds 3 --output native/.build/performance-final.json
```

The placement fixture posts mouse events to a disposable native window with live Chromium pages. It saves window-only recordings under `native/.build/placement-recordings` and runs again with Reduce Motion enabled inside the fixture process.

```sh
export HANGAR_NATIVE_APP_DIR="$PWD/native/.build/placement"
native/build.sh --candidate
native/acceptance/build-contract.sh
native/acceptance/build-placement-contract.sh
xcrun swiftc -O -module-cache-path native/.build/module-cache native/acceptance/WorkflowInput.swift -o native/.build/workflow-input
python3 -B native/acceptance/muse.py
python3 native/acceptance/placement.py
python3 native/acceptance/pane_controls.py
```

For a keyboard, accessibility and document check without ScreenCaptureKit, run `python3 -B native/acceptance/pane_controls.py --no-capture`. The driver checks live zoom and scroll values after pop-out commands. The visual review and drag recordings still require a desktop that supports window capture.

## Developer comparison builds

These Apple Silicon bundles run on macOS 26 or later. The WebKit and Chromium builds have separate bundle IDs, website stores, workspace files and control sockets. Each starts with Gmail, Calendar, Messenger, Slack, WhatsApp and a second Gmail connection. Gmail and Calendar labelled Google account 1 share a login. Google account 2 has its own login.

## Build and open

Use Node 24 or later and the pinned Rust toolchain. Run from the repository root. The build script selects a full Xcode installation in /Applications when available and honours an explicit DEVELOPER_DIR. The Mac command-line SDK can build the private panes. This workspace also has an isolated pinned toolchain in native/.build/toolchain that the script discovers automatically.

```sh
native/build.sh
open "native/.build/Hangar Native Lab.app"
```

The optional Chromium comparison downloads the pinned Apple Silicon distribution into the ignored build directory. The script verifies the archive digest, compiles the distribution's C++ wrapper, bundles the framework and helpers, and verifies the ad-hoc signature. It uses the project's installed JavaScript dependencies to bundle the Ghostery filter engine for JavaScriptCore. Quit the target bundle before rebuilding it, or set HANGAR_NATIVE_APP_DIR to another output directory.

```sh
native/build.sh --chromium
open "native/.build/Hangar Chromium Lab.app"
```

Both builds use the shared service catalog and generated UniFFI bindings. The browser integration stays in the Mac host. Each account maps to one persistent WebKit store UUID or Chromium request-context directory. Connector tokens belong to the host Keychain. Rails, account labels and the command palette come from the same SwiftUI window.

## Use a copy of a Hangar workspace

Choose **Lab tools → Import workspace copy** and select an exported Hangar configuration. This replaces the private lab’s workspace. The importer reads a copy, retains account and service IDs, preserves saved pane arrangements, and copies chosen PNG icons from the adjacent icons/chosen directory. The native profile assigns store UUIDs once and reuses them on repeat imports. Sign into the new stores through the provider. The feasibility pane displays the focused service from the imported arrangement.

The default profile locations are ~/Library/Application Support/Hangar Native Lab and ~/Library/Application Support/Hangar Chromium Lab. A profile lock protects the atomic workspace write. The local control.sock accepts the existing newline-delimited state and command envelopes for focus-service, set-workspace, show-window, reload-service and open-palette. Full automation compatibility is a later parity gate. Only a signed release declares the Hangar and mail URL schemes.

## Inspect the live pane

- The page header names the connection and account. **Page actions** includes Back, Forward, reload, zoom, find, playback mute, pop-out and sleep. A pop-out has a per-window **Keep on Top** toolbar button.
- **Lab tools → Import blocking rules** takes WebKit JSON in the WebKit lab and an Adblock Plus text list in the latest Chromium build. The Chromium adapter uses network filters and static cosmetic CSS from Ghostery. Dynamic DOM filtering, scriptlets and redirects remain outside this comparison. The default contains four network rules. Set HANGAR_CEF_FILTERS to a text list when packaging a Chromium build to include that list as its default.
- In the signed release, Slack can start or join a huddle from the conversation and populate its own popup. Direct huddle links use an account-bound Chrome-style window. For screen sharing from an embedded conversation, choose **Page actions → Open call window** before starting and select a screen or window in Chromium’s picker. An ordinary outside link opens the default browser. A link’s context menu also has **Open Link in Default Browser**.
- Use Teams’ own chat controls to start or answer calls while the connection is awake. To present from a chat call, choose **Page actions → Open call window** before dialing. A Teams invite clicked in Outlook, Calendar, or another Hangar page opens the call window directly. Hangar uses the matching Teams account, offers a choice when several accounts fit, and opens the default browser when the workspace has no Teams connection. **Return to call** brings the call back after you switch pages. Live participant verification is tracked in the [workflow record](../docs/native/workflow-routing.md).
- **Lab tools → Connector sign-in** opens a separate read-only authorization flow for the selected Gmail or Slack connection. Slack uses its registered callback with ASWebAuthenticationSession. Google uses a desktop registration and an ephemeral IPv4 loopback listener. **Verify read access** performs a bounded read through the Rust v1 grant, deadline, cancellation and generation checks. The lab requests a fresh sign-in when the provider expires its token.
- **Enable sleeping mail notifications** establishes a baseline for the selected Gmail connector. Put that connection to sleep, keep the app running, and receive a new unread thread. The lab checks once a minute and posts a native notification for newly seen unread threads.
- Run `node native/scripts/pane-status.mjs` for WebKit or add `--chromium` for the Chromium lab. The Chromium diagnostic includes the committed hostname, child window count, media request count and successful handoffs to macOS. These counts do not establish audio, video or screen delivery.

**Lab tools → Annotated layouts** opens the three SwiftUI studies. The standalone copies are the [laptop layout](../docs/native/laptop.pdf), [four-pane layout](../docs/native/four-pane.pdf) and [narrow Chats layout](../docs/native/narrow-chats.pdf). The signed executable can regenerate them using `--export-layouts docs/native`.

The [feasibility record](../docs/native/feasibility.md) tracks the engine decision and release gates.
