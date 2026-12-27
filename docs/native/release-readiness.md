# What makes Hangar ready for daily use and public release?

The [connection review](connection-readiness.md) covers the build 5 baseline, [build 6 verification](connection-readiness.md#build-6-verification), [build 7 tests](connection-readiness.md#build-7-verification) and [build 8 FastPass checks](connection-readiness.md#build-8-verification). See [results for every catalog entry](connection-results.html) for public page checks and the next account-specific task for each app.

**27 December 2026 update.** The locally signed build 8 passed the update and rollback rehearsal. It replaced build 7 on the test Mac and preserved all seven connections, the saved login and the workspace layout. Build 8 handles verification on the same Mac, an explicit Okta Verify prompt and recovery of previously blocked FastPass access. The owner confirmed a real Gmail sign-in after clearing a saved FastPass block. Build 7 added [in-window X playback](connection-readiness.md#video-on-x) and [Google Workspace verification through Okta](connection-readiness.md#workspace-verification). Check a signed-in X video and other organizations’ sign-in policies before wider use. Build 6 added the missing [Bluetooth usage description](connection-readiness.md#what-happened-with-x) after a crash during X sign-in. Build 5 replaced the [retired CEF 8127 branch](https://chromiumembedded.github.io/cef/branches_and_building.html) with Chromium 160 beta for a local trial. The installer now supports [profile recovery](../../native/README.md#local-upgrades-and-recovery). Retest a supported stable build before distribution. See the [dependency review](connection-readiness.md#native-dependencies).

**14 December 2026 · 0.2.0, build 3 · Apple Silicon, macOS 26+ · Publication blocked**

Build 3 moves Muse to the top right of the window. The pane controls fixture checks its position in the single-pane window and the 480-point split layout. The performance and migration results below refer to build 2.

This is a local test candidate. Keep the installed version and its recovery records until the migration trial passes. The [original Wayfinder map](wayfinder.md) retains the sidebar, global switcher, accessibility, performance and human comparison decisions from 8 December. The [build and recovery guide](../../native/README.md) describes the current commands.

For each trial, record the revision, version, macOS build, account aliases, exact steps, observations and any recovery required. Keep messages, tokens and private URLs out of the record. A missing result, an unexpected account, a lost draft or an abandoned browser window blocks publication.

## Which links belong in the browser?

**Agreed in the review. Local automation passed.** Chromium supplies the initiating frame, gesture, window disposition, HTTP method and redirect chain. The [Rust policy](../../native/core/src/browser.rs) decides the destination and the [Mac host](../../native/mac/Sources/LinkRouting.swift) hands browser links to Launch Services. Browser tab preferences belong to the user.

| Action | Expected result |
| --- | --- |
| External page, Google document, spreadsheet, presentation, Drive, Forms, SharePoint, OneDrive or shared file | One handoff of the complete destination, including query and fragment. The source draft survives. |
| New tab, Command-click, middle-click or delayed blank-window destination | One browser handoff. Remove any temporary child when done. |
| In-service navigation, sign-in or verification | Continue in the original account context. Preserve the method and the opener required by the provider. |
| Huddle, Teams invite, meeting controls or explicit pop-out | Preserve dedicated windows and controls. Match the originating login or ask the user to choose. |
| Supported direct sibling-app link with routing enabled | Use the same provider in the current workspace. Ask when ambiguous. A dirty destination stays intact. |

The [handoff fixture](../../native/acceptance/workflows.py) ran with configured routing enabled. All 22 eligible actions produced the exact expected list, including redirects, embedded Chat, modified clicks and delayed Slack links. Temporary children closed and the original drafts remained. The fixture intercepts the system opener. Still exercise real browser preferences, refused handoffs, Retry, Copy Link, provider pop-ups and sign-in with two live accounts.

## When is it safe to unload a connection?

**Immediate priority. Local regressions passed.** Require a fresh, complete check of every affected page. Keep it awake for edits, missing or unreadable frames, changed documents, input during inspection, calls, playback, downloads, capture, child windows and timeouts. The [Chromium adapter](../../native/chromium/ChromiumPane.swift) checks the results together before the workspace changes. A background poll cannot authorize disposal.

Both the signed executable and AppKit driver refused Sleep immediately after an edit. The [bundled reader checks](../../native/acceptance/drafts.mjs) cover controlled inputs, open shadow roots, nested editors and inaccessible frames. Unchanged sync, destructive sync and an import that would remove the editor all preserved the original live document. Import and sync share the [replacement path](../../native/mac/Sources/Lab.swift). Unaffected stores and views stay alive. Waking the Mac no longer reloads a page for an unrelated error.

Before closing this ticket, repeat manual and automatic sleep, import, sync conflict resolution and Mac wake with real editors, nested frames, unsent messages, downloads and capture. Verify the draft, scroll, caret and layout after every interruption. Test a clean page too. It should sleep at the configured age and resume in the correct store.

## How do we guarantee the correct account and focused page?

**Immediate priority. Human walkthrough open.** Use service and account identity in the rail, switcher, Settings, Chats, menus, confirmations, split previews and pop-outs. Duplicate labels need distinct spoken names and compact marks. Ambiguous deep links require a unique connection ID. A stale notification must never activate a different store.

The Rust tests distinguish identical account names. The [switching fixture](../../native/acceptance/switching.py) verifies account search, cross-workspace selection, Escape, recents, draft, caret and scroll. The [Muse fixture](../../native/acceptance/muse.py) verifies that ⌘W returns focus to the work page without closing the underlying pane. The first light, dark, Increase Contrast and Reduce Motion runs passed keyboard, accessibility actions, layout and relaunch checks with identically named accounts. Captures showed distinct compact marks and spoken-label text. A later pop-out test exposed Chromium sharing site zoom between windows. Hangar now applies zoom per document. A subsequent ScreenCaptureKit run failed to start recording. The final independent control tests passed all four modes with recording disabled. The driver measured 110% zoom only in the pop-out, then 100% after Reset Zoom. The four work pages kept their scale, draft, scroll and document identity. Window controls also exercise quiet-period expiry, notification targets and isolation of account counts. Inspecting accessibility labels alone cannot verify spoken output.

Use two identically named Gmail accounts and a second workspace on a narrow display. With keyboard alone, then VoiceOver, identify and activate the requested account, move it, split it, cancel a removal, and resume an interrupted draft. Repeat Find, Back, zoom, reload and close in Muse and a pop-out. Confirm focus and pane membership. Repeat the [three-way human comparison](switching-baseline.md) and record the median, wrong-account count and participant observations. Required results include zero wrong-account activations and no lost state.

## Can every existing integration complete its real workflow?

**Depends on navigation and account identity. Live verification open.** The local Slack and Teams pages exercise inline controls, provider pop-ups, call reuse, a sleeping destination, multiple accounts and no eligible accounts. The local suite also covers Calendar reminders, message isolation, WhatsApp helper operations and Web Push encryption and decoding. Use the [parity inventory](parity.md) to check every service, command, preference and external control on the candidate.

- [ ] Authenticate, reauthenticate and sign out separately in two logins. Check verification, SSO, account sharing, revocation, expired credentials, reconnect and retained Keychain data.
- [ ] Complete two-person calls with answer, decline, mute, camera, microphone, screen sharing, permission denial, retry and hang-up. Check Slack, Teams, Meet and other supported providers.
- [ ] Read and send supported messages and attachments in each connector. Check history, sync, pagination, search, offline errors, disconnected Chats, reconnect and account-scoped removal.
- [ ] Deliver foreground, background and sleeping notifications. Click banners on warm and cold launch. Check badges, Activity, duplicate suppression, menu bar, mute, Do Not Disturb expiry across restart and export, and disconnect isolation.
- [ ] Save, cancel and reveal downloads, including a moved file. Verify proxy, filtering, custom services, new-connection zoom, shortcuts, mail links, window restoration, launch at login and crash recovery.

## Can Hangar run for a full working day without losing state?

**Depends on reliability and performance. Working-day trial open.** The host defers unused filtering, schedules fewer background polls, avoids scanning every editor during routine badge checks and tracks inactivity per connection. Fresh unload checks remain separate.

| Four-pane loopback sample | Launch | Idle process-tree RSS | Warm focus frame |
| --- | ---: | ---: | ---: |
| Approved review baseline | 2.37 s | about 1.43 GiB | 4 ms |
| Local candidate, round 1 | 1.119 s | 1,468.7–1,468.8 MiB | 2, 2 ms |
| Local candidate, round 2 | 0.884 s | 1,464.3 MiB | 7, 4 ms |
| Signed draft regression under build load | 1.876 s | 1,436.6–1,472.8 MiB | 10, 8 ms |
| Ad hoc build from an isolated export | 23.591 s | 1,247.6–1,247.7 MiB | 9, 2 ms |
| Signed candidate after per-document zoom | 13.342 s | 1,471.0–1,471.1 MiB | 6, 2 ms |

Each successful run recovered the layout, keyboard focus and shared cookie on relaunch. Two earlier runs timed out before the loopback server saw a request. A separate reduced-motion drag trial timed out on relaunch during concurrent builds. The standard and reduced-motion trials both passed when repeated sequentially. The occasional slow starts and earlier timeout remain unexplained. The signed runs vary widely. Treat startup consistency as an open issue. RSS includes shared pages across processes. The short samples show similar idle memory and cannot establish sustained speed or battery use. See the [measurement method](performance.md) and [restart test](../../native/acceptance/workspace.py).

Run a complete working day on battery with four panes and background connections. Log battery level, energy impact, memory pressure, process-tree memory, CPU and switching latency at start, after idle, after calls, after sleep and at end. Include network loss, lid sleep, an interrupted draft, a long inactive interval, account switches and recovery. Investigate startup stalls, sustained growth, missed alerts or wrong focus before sign-off.

## Can another Mac build, install, upgrade and recover Hangar?

**A clean-machine trial is still open.** The source includes the host, pinned toolchains, checksummed Chromium and filter inputs, helper, installer, acceptance harness and CI. A clean install of the reduced dependency tree passed type checking and 173 tests. The [Mac guide](../../native/README.md) lists the full verification sequence.

The signed build 6 [installer rehearsal](../../native/installer/Install.swift) verified first install, refusal to overwrite an app, same-signer updates, older record fields, rollback and two-profile recovery. A managed update from build 5 verified all seven account assignments. Keep the matching installer with each signed app.

- [ ] Build from the reviewed revision on a fresh Apple Silicon Mac with no local caches. Repeat CI and exercise the app without development tools.
- [ ] On a separate test Mac, install the quarantined download, verify Gatekeeper, the checksum and cask installation. Repeat an upgrade via the intended channel.
- [ ] Test the local-to-Developer-ID migration with test credentials, shared and separate stores, encrypted messages, custom layouts, handlers, socket, login item and recovery after interrupted swaps. Roll back, reopen and check each account and preference again.

## Is the release candidate ready to publish?

**Depends on all six decisions above. No.** Only a local signing identity was available. A Developer ID Application certificate and Apple notarization credentials are needed for the [distribution script](../../native/distribute.sh). No notarized download, release checksum or published Homebrew cask exists for this candidate.

Close each open test with evidence from the exact release revision. Verify hardened runtime, timestamps, accepted notarization, stapling, Gatekeeper, archive layout, the final SHA-256, cask URL and installation. Compare the downloaded archive to the pinned digest. Follow [Apple’s distribution requirements](https://developer.apple.com/documentation/security/notarizing-macos-software-before-distribution) and the [Homebrew Cask Cookbook](https://docs.brew.sh/Cask-Cookbook). Publish only after every existing feature and recovery path passes.
