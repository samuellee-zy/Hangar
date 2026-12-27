# Hangar connection review

**27 December 2026 · Native Mac 0.2.5 (8) · Apple Silicon, macOS 26 or later**

Build 8 adds the Mac app and browser permission steps for [Okta verification](#workspace-verification). It keeps **Chromium 160 beta**, the [Bluetooth crash fix](#what-happened-with-x) and [in-window playback for X](#video-on-x) for a personal Mac trial. A supported stable version and a new compatibility pass are required before public release. Use [profile recovery](../../native/README.md#local-upgrades-and-recovery) for a managed upgrade. An older browser may be unable to read a migrated profile. [Review the dependency changes](#native-dependencies).

[Open the searchable results for all 73 apps](connection-results.html) in a browser from the checkout. Each row shows the start host, what Hangar displayed, the separate HTTP result and one follow-up task. The report works offline.

## Build 8 verification

**27 December · Signed update.** The locally signed app and installer passed signature checks. A rehearsal on disposable copies covered the update from build 7, rollback and recovery of both profile versions. All 349 app resources matched the development candidate.

The installer preserved the previous app and a private profile copy, then opened build 8 on the test Mac. The running copy matched the signed release. All seven connections kept their account assignments, including the login shared by Gmail and Calendar. The saved login and workspace layout also matched. An independent check of file names and sizes matched the recovery inventory. The account owner confirmed that sign-in worked after [recovering from a saved FastPass block](../connections.md#okta-fastpass-requires-network-permission).

**26 December · Browser tests.** The earlier web-only test returned to Gmail without asking the Mac app to do anything. Replaying a direct Google redirect and a device-link request on the build 7 test app produced a blocked state at each step. Build 8 adds a [packaged FastPass test](../../native/acceptance/okta_verify.py) and a [Mac signature and prompt check](../../native/acceptance/OktaVerifyContract.swift). The test identity provider and simulated Mac service run on different local ports. Chromium classifies only the synthetic identity endpoint as a public website in that test. This makes it exercise the browser’s actual same-device permission prompt. The test target compiles out real Verify launches. The development candidate passed the Mac package and ad hoc signature checks. The [packaging checks](../../native/acceptance/package_checks.py) run in both modes of the Mac test suite. They rejected 26 simulated mistakes including missing permission explanations, registering Hangar as the receiver for Verify links and leaving test sign-in controls in a daily build.

- The 22:53 UTC public browser pass opened all 73 entries. X showed a sign-in form after 1.59 seconds and Teams after 2.91 seconds. Element showed a sign-in link this time. Airtable and Bitbucket showed page content. The final hosts and HTTP status codes matched build 7. The 22:58 UTC direct HTTPS repeat had the same six refusals.
- After the interrupted-load fix, a fresh profile reached live sign-in forms for Gmail, Calendar and X at 23:33 UTC. Each returned HTTP 200 and remained stable for eight seconds. No credentials were entered.
- All 73 local pages passed the five simulated errors and recovered with the original stores. The median local time was 236 ms in the final recovery test. The account selector checked all 5,329 ordered pairs in both active and retained modes.
- A redirect from Google before the first page appeared was blocked in the earlier test build. The corrected route preserves just the preceding HTTPS origin until the document commits. The repeat reached the fictional organization and returned to Gmail.
- All 20 FastPass scenarios passed. The tests cover both forms of the device link, a direct redirect, a delayed request, pop-ups, duplicate requests, rejected frames, enrollment links, cancellation, retry and stale replies. A valid login required a separate response from the test provider in every case.
- A local request worked with and without a click. Cancelling it resulted in no local connection. Resetting an old block let the site ask again. After a simulated service failure, a second local request succeeded with one permission decision. Falling back to a device link required a separate confirmation.
- Both versions of the [profile migration test](../../native/acceptance/profile_lifecycle.py) passed. The build 7 test app saved a shared Gmail and Calendar login alongside an independent Drive profile. Build 8 read the existing sessions, restored the retained login, and removed only the forgotten profile on restart. These checks used a mock Keychain and temporary profiles.
- The [returning account test](../../native/acceptance/workspace_reauth.py) covered nine steps each for the device link and local FastPass. Each Gmail profile at the same test organization made an independent local permission decision. After restart the first profile remembered its permission. When that login expired, the provider still had to verify it again. The device-link path required a fresh confirmation. Calendar shared the renewed login. Both account mappings and the second mailbox survived two restarts in each run.
- The [window check](../../native/acceptance/okta_controls.py) pressed the two sign-in controls in light and dark mode. With simulated focus, background clicks had no effect and foreground clicks started the stand-in app or cleared a prior block. Both foreground actions also worked with real macOS window focus. A repeat on the unlocked Mac passed all four combinations of appearance and prior permission state. The reset action appeared in the bar only for an existing block. Both actions disappeared on return to Gmail. Real Mac app launches are compiled out of these test windows.
- A hidden AppKit test window checked confirmation, cancellation, background requests, an occupied window, duplicate requests and a reply after navigation.
- All 73 local sessions survived restart and stayed signed out after expiry. The window tests covered keyboard search, a retained Google login, opening an existing X connection, duplicate prevention, a stopped browser renderer, and 22 file handoffs that preserved the draft and selected Google account. Going back to Drive after switching to Teams kept verification in the original profile. The focused switcher check preserved the draft, caret and scroll position through Escape and workspace changes. The four-pane test restored keyboard focus and the shared login across a restart. Each of the two Google profiles kept verification in the correct window after its own set of 22 file handoffs.
- On an unlocked desktop, Slack and Teams test calls reused their existing windows. Inline calls, reminders, account selection and the browser history controls also passed. These checks used local pages and made no real calls.
- A [saved permission test](../../native/acceptance/okta_controls.py) reproduced a previous Block surviving a cold restart. Both attempts failed before any contact with the local test service. Reset cleared the decision without granting access. Reload prompted for new consent and contacted the service once. The provider still had to approve sign-in before Gmail opened in the same profile.
- The installed Okta Verify app passed the signature, bundle identity and URL scheme checks. Missing and unrelated apps failed the identity check. No real device challenge was submitted by the test.
- The new X recovery check reproduced a late HTTP 200 hiding the error on a truncated response. With the correction, four different error conditions preserved an unsent post until the test cleared it. Gmail’s separate draft survived. See [X recovery](#what-happened-with-x).

## Build 7 verification

The test app uses isolated, temporary accounts. The checks below use synthetic websites except for the explicitly identified public videos. They cannot establish that a particular organization permits an embedded browser.

- All 73 local sites recovered from 401, 403, 404, 429 and 503 in the same browser profile. The median time to the local page signal was 305 ms in this run. The profile selector accepted 650 compatible combinations and rejected 10,008 incompatible combinations across active and retained logins.
- Slow loads, invalid certificates, interrupted responses and delayed frames used the original X store. Four kinds of errors preserved a test draft until it was cleared. All 22 file handoffs opened once, retained the draft and kept verification inside the selected Google profile.
- A four-account Workspace simulation and an X playback check exercise the paths described below. Both light and dark connection sheets passed. Window-targeted keys covered domain search, a new profile, a retained login, cancellation and recovery after a renderer stopped. The test app contains a local click driver and short-lived test identities. The release check rejects those test switches and verifies a direct AVKit dependency.
- A public browser pass starting at 22:31 UTC reached 73 pages with 32 sign-in forms, 13 sign-in links, 27 other pages with content and one human verification request. The separate direct pass starting at 22:36 UTC had six refusals. A page loading does not establish that its sign-in can finish.
- The signed update from build 6 preserved all seven account and website store mappings and a separate, private pre-update profile. The windowed test suite passed. A repeat measured a 251 ms median for the 73 local pages.
- In the default 30-minute test, 72 background pages slept after 1,801.1 seconds. Spotify stayed visible. All 73 sessions survived wake and restart, expired when requested by the test server, and stayed signed out on another launch. The check used synthetic credentials.

## Build 6 verification

The Mac-only source tree produced a signed release and a separate test app. Build 5 supplied the original comparison baseline. The public checks below used disposable profiles. The installer check used the existing seven connections and did not submit credentials.

- The signed build passed a fresh install, refusal to overwrite an existing app, update, rollback and preservation of both profile versions on disposable copies. It replaced build 5 on the test Mac. All seven connections retained their account and browser store mappings. X returned HTTP 200 after relaunch. The owner later confirmed that X reached the timeline without further crashes.
- The test app and release contained identical catalog, page, filter and push scripts. The full catalog pass and endurance tests started before the Bluetooth declaration was added. They do not exercise the operating system’s permission prompt.

- The 21:27 UTC repeat found the same final hosts, HTTP codes and visible page categories for all 73 entries as the build 5 report. X displayed a sign-in form after 1.59 seconds and Teams after 2.89 seconds. A separate direct HTTPS check again encountered six refusals.
- All 73 local test sites recovered in the original profile after each of five HTTP errors. Active and retained logins passed the same 5,329 ordered pairs in each mode.
- Three four-pane restarts preserved account isolation and the draft checks passed. Background tests used a simulated edit. Foreground keyboard routing needs a separate run on an unlocked Mac.

## Add a connection

Press **⌘N**, click the sidebar **+**, or use **Settings → Connections → Add connection**. The button stays in view as you scroll. Search by name, alias, or domain. The arrow keys move through results. Escape returns to the previous page.

For X, press **⌘K**, enter **x.com** and press Return. An existing X connection opens in its workspace. If it’s missing, **Add X…** opens the setup sheet. Choose the profile there and confirm before Hangar opens X. You can also paste a website address in the switcher to review it in the custom form.

To check an existing connection, search Settings for its name, provider, account, alias or domain. **Page loaded** means a website responded. **Sign-in page** means Hangar recognized a login page. **Sleeping** means its page is inactive. Inspecting the list leaves sleeping accounts alone. Choose **Open website** to confirm which account is signed in. The same aliases work in **⌘K**.

- **Already in this workspace** opens the existing connection. If it is the only matching profile, it is selected for you. Pick **New profile** to open a second independent account.
- **Saved on this Mac** reuses that profile’s local website data with a compatible app. Choose **New profile** to keep accounts separate. Give profiles descriptive names. The picker and Forget confirmation disambiguate repeated names.
- **Custom website** accepts a bare domain or an HTTP(S) URL. A pasted path, port or query is preserved in the custom form. Avoid private links and short-lived sign-in codes. A custom website has a separate profile and limited redirect permissions.
- **Open in Browser** uses the default browser’s own sign-in. It cannot transfer a browser session into Hangar.

[Google profile picker](add-connection-google.png) · [X in dark mode](add-connection-x.png) · [Saved logins and website status](connection-settings.png). These views use fictional accounts.

The design follows Apple’s guidance on [search fields](https://developer.apple.com/design/human-interface-guidelines/search-fields) and [sheets](https://developer.apple.com/design/human-interface-guidelines/sheets). Search and the selected app stay visible together. Choosing a login shows the provider, the profile name and where that profile is already used. The action says **Open connection** when a duplicate exists. Review it with Apple’s [accessibility testing guidance](https://developer.apple.com/documentation/accessibility/performing-accessibility-testing-for-your-app), including VoiceOver and keyboard-only use.

Three optional development skills support future reviews. [SwiftUI Expert](https://github.com/AvdLee/SwiftUI-Agent-Skill) covers view state and navigation, [SwiftUI Accessibility Auditor](https://github.com/rgmez/apple-accessibility-skills) covers input and assistive technology, and [Native App Performance](https://github.com/steipete/agent-scripts/tree/main/skills/native-app-performance) covers Instruments and profiling. None ships in Hangar.

## What happened with X?

The built-in X entry opens `https://x.com/home`. **X**, **Twitter**, **twitter.com** and **x.com** all find it. The build 5 public check first saw content after 0.56 seconds and an X sign-in form after 1.33 seconds. An earlier build 4 run saw only content after 7.3 seconds, while a repeat showed the form for 20 seconds. Page timing varies. Hangar can display X’s own sign-in without an X API key.

**Crash during sign-in.** Two macOS crash reports from build 5 on 26 December and two from build 3 on 25 December all identify the missing `NSBluetoothAlwaysUsageDescription` privacy explanation. In both build 5 crashes, Chromium was checking paired Bluetooth devices. macOS terminated Hangar before it could ask for permission. Loading the public sign-in form did not exercise this step. The reports do not show which sign-in option the user selected.

Build 6 includes [Apple’s required Bluetooth explanation](https://developer.apple.com/documentation/bundleresources/information-property-list/nsbluetoothalwaysusagedescription). One use of Bluetooth in browser sign-in is checking proximity for [passkeys on a phone](https://support.google.com/accounts/answer/13548313?hl=en). This declaration lets macOS ask for permission. It grants no site access by itself. The packaging check rejects missing, blank or non-text descriptions for Bluetooth, camera, microphone and system audio. Cancellation and a provider-supported fallback when Bluetooth is declined still need a separate trial.

**Separate loading indicator issue.** Chromium can report activity for a late iframe or an in-page navigation without another main-document response. Hangar could return to a loading state after a successful response. Hangar now tracks the main document separately, recognizes visible X login controls and common in-page error markers, and permits the Apple sign-in destinations used by X. A local test with a delayed login frame reproduces the timing issue.

**Interrupted loads.** After a partial document committed, [Chromium’s load handler](https://github.com/chromiumembedded/cef/blob/master/include/cef_load_handler.h) could deliver both an error and a completion callback. A late HTTP 200 turned a failed page into a loaded page in the reproduction. Stopping a stalled response to check for a draft could also change the status before the check finished. Build 8 keeps the interrupted state until the next main document commits. The [recovery test](../../native/acceptance/transport.py) exercises late completions after truncation and after stopping a stalled post. Retry preserved the draft, waited for it to be cleared and reopened X using the same profile.

If X asks you to sign in, try your X username or email in its page. If a redirect is blocked, check the displayed host before changing any site permissions. **Retry** reopens the same connection. When an interrupted page still shows an editor, save any draft first. **Open in Browser** is the fallback for unsupported embedded sign-in or verification. See [X’s supported browsers](https://help.x.com/en/using-x/x-supported-browsers). Completing a Google login in another browser does not put that session in X’s Hangar profile.

### Video on X

A muted local playback probe in the bundled browser returned media error 4 for H.264 MP4 with and without AAC audio. Neither file produced frames. The VP9/Opus comparison did play. The request filters allowed the tested X media destinations.

**Play in Hangar** opens an [Apple player view](https://developer.apple.com/documentation/avkit/avplayerview) in a sheet above the current window. A user click can select a progressive MP4 already listed by the page. Quoted posts can resolve through their enclosing post. When a post has several clips, a media ID or direct source is required to identify the correct one. The [implementation notes](../architecture.md#website-verification-and-x-video) describe the per-page lifetime, proxy behavior and privacy limits.

The [packaged browser test](../../native/acceptance/x_video.py) passed both GET and POST timelines, a compressed response, a trusted click on a quoted error card, playback of a local H.264 sample and return to the pane. A synthetic signed link produced no candidate.

The [player check](../../native/acceptance/XVideoContract.swift) decoded local H.264 and H.264/AAC files. Two recent public X video samples from a [public example gallery](https://github.com/aimusicmaker/awesome-music-video-creator-guide/blob/main/docs/gallery-sources.json) produced 854×480 and 1276×720 frames. The test exercised mute, failed-source fallback, pause, seek, resume and dismissal. Two older URLs returned 403 and 404. No personal cookies were needed. Check a real signed-in post separately. A public MP4 may be missing, expired, restricted or replaced by a stream.

### Workspace verification

A browser handoff during Google sign-in leaves the original Hangar profile waiting. The web session lives in that profile. Adding a Gmail API client cannot finish it.

The [Workspace test](../../native/acceptance/workspace_sso.py) initiates login in Google, continues to a fictional [Okta tenant](https://developer.okta.com/docs/guides/find-your-domain/main/) and returns to Google in the same browser store. It checks GET and POST, redirects, a separate window returning to its opener, the modern Google callback, both [legacy Workspace callbacks](https://support.google.com/chrome/a/answer/12103994?hl=en), Calendar sharing and account separation. The [navigation tests](../../native/core/tests/daily.rs) keep unrelated mail links outside that exception and reject lookalike domains.

Build 7 still denied Chromium’s loopback request and did not handle the Mac app’s device verification link. Both could leave a valid web session waiting. The [sign-in guide](../connections.md#google-workspace-with-okta) covers the two prompts and recovery. One real Gmail sign-in succeeded on build 8 after the owner cleared a site block carried over from the earlier installation. Other organizations may require different [Okta Verify on macOS](https://help.okta.com/eu/en-us/Content/Topics/end-user/ov-sign-in-macos.htm) steps.

| Sign-in case | Expected outcome |
| --- | --- |
| Google goes straight to the identity provider, with or without an intermediate page | Continue in this browser store. Preserve any form POST and the window opener. |
| FastPass asks to contact apps on this Mac | The user can allow local services for the displayed site or cancel. For a saved block, choose **Reset FastPass permission**, then **… → Reload** to let the site ask again. |
| The local service hasn’t started | Start Verify from the sign-in bar and choose FastPass again. If the provider instead requests a device link, require separate consent. |
| The page asks to open a device challenge | Ask for confirmation, validate the signed app and keep the original page waiting for the provider. A second immediate request should not open another prompt. |
| A request arrives in an embedded frame, separate window or delayed blank window | Require a current sign-in at the same tenant. Reject unrelated frames and enrollment links. |
| The user cancels or the document changes | No pending challenge goes to a Mac app. Retry on the same page or use a different method offered by the organization. |
| A policy requires a managed browser or phishing resistance | Follow the organization’s instructions. [Okta distinguishes local verification from a custom-link fallback](https://help.okta.com/oie/en-us/content/topics/identity-engine/authenticators/phishing-resistant-auth.htm). Opening the Mac app does not override those requirements. |

## What Hangar can remember

Choose the same profile for Gmail, Calendar, Drive and other Google products. When removing the last compatible connection, **Remove and keep login** retains the profile. Reopen it from **Settings → Connections → Saved logins on this Mac**. **Forget** schedules deletion of its website data at restart. Disconnect optional message access separately before removing its last connection.

Hangar reuses its own account-specific Chromium store. It does not copy passwords or import cookies from other browsers. An expired or revoked session still requires the provider’s sign-in. A third-party app offering “Continue with Google” keeps its own profile. Google’s [OAuth policy](https://developers.google.com/identity/protocols/oauth2/policies) requires an external user agent for app-controlled Google authorization.

An imported connection with a custom start address can share a profile only if the HTTPS origin still matches its catalog entry. Profiles with mixed providers or unrelated sites remain available to open in their original connections. They are excluded from the choices for sharing with a new app.

Older starter layouts sometimes left an unlabelled local Google store behind. Hangar offers **Review profile…** only when the starter IDs, companion Google connection and local directory match. Verify which account opens before using it. Missing directories, symlinks and arbitrary orphan folders are excluded. The older mapping stays intact until you choose to use or forget the candidate. Build 3 can discard the new saved-login records on its next write. When returning to it, restore its matching profile with the [recovery procedure](../../native/README.md#local-upgrades-and-recovery).

## Website sign-in and optional message access

| Feature | What is needed |
| --- | --- |
| Website views | Sign in on the provider’s page. Providers control SSO, two-factor challenges, session expiry and browser eligibility. |
| Gmail read access | Enable the Gmail API, create a [Desktop OAuth client](https://developers.google.com/identity/protocols/oauth2/native-app) and enter the client ID and secret in Message access. The app uses the system browser, PKCE, a loopback callback and Keychain. A public app needs a review of Google’s [restricted Gmail scopes](https://developers.google.com/workspace/gmail/api/auth/scopes). |
| Slack message access | The bundled registration includes a client ID. Confirm workspace approval and the registered desktop redirect. [Slack PKCE](https://docs.slack.dev/authentication/using-pkce/) with a custom scheme uses [rotating credentials](https://docs.slack.dev/authentication/using-token-rotation/). Sending requires a separate grant. |
| WhatsApp and Google Messages | Complete phone pairing in the relevant service. Hangar’s optional WhatsApp message connector has its own pairing. |
| Background notifications | Check macOS permission, provider permission and the [Firebase setup](../../native/README.md#accounts-and-links) where applicable. A sleeping page can miss alerts without a supported background mechanism. |

Google refresh tokens are reused only for the matching OAuth client and account. Each Slack renewal saves the replacement token. Concurrent requests share one renewal. Replacing or disconnecting the account invalidates a pending result. A network failure preserves the stored grant. An explicit revocation leads to a reconnect prompt. Renewals cannot expand granted actions.

## Evidence from this Mac

| Check | Observed result |
| --- | --- |
| Live public pages | All 73 main documents returned HTTP 200 in Chromium 160. The build 8 pass starting at 22:53 UTC found 32 sign-in forms, 12 sign-in links, 28 other pages with content and a verification request from Yahoo Mail. The 73 entries cover 49 provider groups and 72 distinct addresses. Jira and Confluence share a URL. Three earlier full passes on build 4 also reached all 73 pages. |
| Direct HTTPS | 67 entries returned a 2xx status. Asana, Claude, OneDrive and Perplexity returned 403. Outlook and To Do returned 417. All six rendered in the embedded browser. |
| Changed destinations | Drive now uses its file home. Meet, Google Chat and Voice use fixed Google sign-in continuations. Azure DevOps starts at the organization chooser. OneDrive uses its login entry. Copilot can follow the personal-site redirect. |
| Compatibility | All 5,329 ordered app pairs exercised active and saved profile choices. All 650 same-provider choices reused the expected store. All 10,008 cross-provider choices were refused. A shared profile allows cookie reuse where the provider supports it. |
| Isolated local browser | All 73 local HTTPS pages rendered with Chromium 160. Median time to the local page signal was 319 ms on build 8. Each app handled 401, 403, 404, 429 and 503, then reloaded successfully in the same profile. That covers 365 simulated failures per run. X also covered a late frame, same-page history and an in-page error under HTTP 200. |
| Interrupted connections | A loopback X site stalled, closed the connection before replying, presented an untrusted certificate and sent a truncated response. Hangar refused the invalid certificate. Retry recovered the same X session once the server was healthy. A background Gmail draft stayed intact. |
| Unsent posts | The test caught a lost draft on an HTTP 503 page and a partially loaded editor. Retry now protects unsent text on an in-page error, an HTTP error, a stalled page and a page cut short after editing began. All four reopened after clearing the draft. Automatic sleep still refused the incomplete page. |
| Idle sessions | On eight local sites, all seven background pages slept after 30 minutes and four seconds in the first run and 30 minutes and 35 seconds on the revised build. Drive stayed visible. On wake and restart Gmail and Calendar shared the original test login, Drive stayed separate, Slack, Teams, Messenger and WhatsApp retained their sessions, and an expired X login returned to sign-in. A one-minute version passed too. |
| Catalog sessions | On build 5, 72 background pages slept after 63.2 seconds in the one-minute trial. The build 6 test took 1,804.2 seconds with the 30-minute default. Spotify stayed visible. All 73 test logins survived wake and restart. Each site then expired its session and redirected to sign-in. All 73 stayed signed out on the next launch. Gmail and Calendar shared one store. Jira and Confluence stayed separate even with identical addresses. With the default 30-minute setting, the earlier build 4 trials put all 72 background pages to sleep within 5 seconds of the limit. |
| Interface | Light and dark control runs covered alias search, choosing a saved login, browser handoff, invalid addresses, custom sites, duplicate prevention, denied X requests and retry after a simulated renderer termination. Cancelling Forget or Review kept the previous Google profile intact. Opening it explicitly restored its store. Opening and cancelling Add from Settings left the other websites asleep. Window-targeted shortcuts, pop-out zoom and layout restoration passed in light, dark, high-contrast and reduced-motion configurations. |
| Sidebar | In a 29-connection list, Add stayed in view at both ends on the top, bottom, left and right edges in compact and expanded mode. The check exposed a selection that scrolled out of view when changing edges. After the fix, the selected row or its collapsed folder stayed visible. Reordering, folder moves, autoscroll and cancellation passed with standard and reduced motion. |
| Keyboard | ⌘K followed by x.com and Return opened Add for a missing X account. The same test with twitter.com selected the existing connection after setup. Pasting a custom address opened the custom form. Cancelling left the test websites untouched. Reassigning and clearing shortcuts respected the new bindings. |
| Workspace | A four-pane test confirmed keyboard focus and the shared session after restart. Immediate sleep protected an unsaved draft. Local Slack and Teams inline and pop-out calls, account selection, Calendar reminders and browser history passed. All 22 file links opened once, retained drafts and sent Google verification to the returning Drive profile. |
| Local shortcuts | A burst of four requests could lose a reload when a new state was sent just after the client disconnected. Hangar now reads completed requests that were already waiting. The earlier implementation failed the added regression test. The correction passed 12 consecutive runs with 80 fast requests each, plus split and incomplete lines. Two sets of four local test pages each reloaded once without retries. Three subsequent four-pane trials also passed before and after restart, with 24 expected page reloads and no duplicates. Read the [opening state](../../native/README.md#local-shortcuts) before sending a command. |
| Local verification | All 28 Rust tests, formatting, release checks across targets, Clippy, the packaged catalog contract, nested draft tests, OAuth callbacks, Gmail and Slack renewal fixtures, three WhatsApp tests, Go vet, Web Push and control-socket backpressure passed. No messages were sent. |
| Packaging | Both local signatures matched the installed signer. The signed app and the test app shared 350 identical resources. Only the fixture included the public page probe and the mock Keychain switch. An update and rollback rehearsal preserved both versions of a synthetic profile and rejected unexpected links, a busy lock and an incomplete snapshot. The local zip passed a digest check, extraction, code-signature verification and byte comparison of the two executables. |

The public checks use empty, temporary browser profiles in a separate test target. That target uses Chromium’s test Keychain. The installed build excludes the anonymous page probe and test Keychain. A page response, a sign-in prompt and a working authenticated account are separate outcomes. Signal opens its website, Obsidian opens Publish, and the built-in Mastodon entry is for mastodon.social.

## Performance and remaining work

The new native defaults keep up to six eligible background pages and sleep idle pages after 30 minutes. Explicit settings remain in force. Visible pages, unsaved edits, calls, playing media, downloads and exempt connections can exceed the target. Unreadable frames keep a page awake. If a background page cannot sleep, Hangar waits 30 seconds before repeating that automatic check. Manual Sleep still checks immediately.

The build 8 memory test cycled through 73 local pages in a hidden window. It asked each previous page to sleep when moving on. The combined physical footprint was 2,807.1 MiB across 77 processes at the last switch. With one page awake, it fell to 1,843.3 MiB after ten seconds and 612.7 MiB after thirty seconds. It measured 652.6 MiB after a minute and 651.6 MiB across 6 processes at 90 seconds. This tests how quickly helpers close after a burst of switches. It does not predict memory use with real sites or the default idle timer.

On build 4 a rapid traversal of the whole catalog created short-lived Chromium helpers. In a separate run, measured process-tree footprint fell from about 2.1 GiB after ten seconds idle to 662 MiB after thirty seconds. Summing RSS across helpers also counts shared library pages multiple times. An accelerated diagnostic on an inert page ran 18,000 status reads. Its renderer ranged from 29.4 to 31.5 MiB and ended at 30.8 MiB.

On the unlocked desktop the build 5 fixture showed four local pages after 1.63 seconds. Two warm switches took 10 and 8 ms to report the new selection. Page focus was seen after 2 and 9 ms. Both editors reported keyboard focus before and after restart. Maximising and restoring a pane each took 19 ms to the next reported frame. These are local measurements from one run. The earlier eight build 4 trials reported four panes ready in 1.07 to 2.10 seconds and selections in 6 to 22 ms.

### Long sessions

Three build 4 [endurance runs](../../native/acceptance/endurance.py) used 16 local sites, four panes and a simulated unsent draft. The test cycled pane selection every 15 minutes. Each page loaded once. After the idle limit, seven pages remained awake in each run. These were the four visible panes, the draft, a Keep running connection and a site with sleep disabled. All seven continued sending their test signals. The longest observed gap was 61 seconds. All three apps exited normally.

The table uses samples starting 1,900 seconds into each run, after the idle limit and the next sweep. Memory includes all 12 processes. CPU is computed from their reported CPU seconds, where 100% would occupy one core. These measurements come from separate test builds, with some trials running concurrently on a locked Mac.

| Test stage | Duration | First settled footprint | Final footprint | Median CPU |
| --- | ---: | ---: | ---: | ---: |
| Build 4, original idle behavior | 8 hours | 528.5 MiB | 598.4 MiB | 0.72% |
| Build 4, revised idle checks | 3 hours | 500.8 MiB | 527.9 MiB | 0.62% |
| Build 4, revised sidebar and idle checks | 2 hours | 536.5 MiB | 553.1 MiB | 0.62% |
| Build 6, native Chromium 160 | 2 hours | 530.8 MiB | 550.0 MiB | 0.58% |

In the two shorter build 4 runs Hangar checked the protected draft 292 and 176 times respectively before the final manual check. Asking for Sleep immediately triggered another check and preserved the draft in each case. These runs preceded the shortcut delivery fix.

The build 6 repeat ran alongside other tests. Each of the 16 pages loaded once. The 89 settled samples all showed the expected seven active pages and 12 processes. The oldest signal was 45.6 seconds and all seven pages were responsive at the end. Hangar checked the draft 175 times, protected it during a manual sleep attempt and quit normally. This run predates the new video and sign-in features.

Memory grew gradually. Between approximately hour two and the end of the longest run, the main process grew 0.7 MiB. Seven Chromium renderer processes grew by 5.2 to 9.7 MiB each. This warrants profiling on a supported browser. The measurements do not establish a leak, predict battery life or represent real chat, video or mail traffic.

After the shortcut fix, two separate instances ran identical four-pane local layouts for 66 minutes. One used idle pages. The other requested a small local response every 30 seconds per page. Comparing early and late samples, median combined renderer memory rose from 145.2 to 148.0 MiB for idle pages and from 147.3 to 156.1 MiB for pages making requests. All eight pages reloaded exactly once on command. In the second instance the renderers used 156.9 MiB just before the reload and 152.6 MiB two minutes later. Avoid periodic automatic reloads as a memory workaround. They can interrupt work or discard edits.

### Larger workspaces

The build 4 [list test](../../native/acceptance/connection_scale.py) kept Gmail, Calendar, X and Slack open on local pages. Gmail and Calendar shared a login. The other connections had separate profiles with deliberately repeated labels. Each run switched between the first two and last two connections 24 times. There were three runs per size before and after the sidebar changes. The table shows the median of each set of three results.

| Connections | Earlier median | Final median | Final 95th percentile | Final first page |
| ---: | ---: | ---: | ---: | ---: |
| 7 | 1.3 ms | 1.4 ms | 6.0 ms | 1.12 s |
| 73 | 21.4 ms | 12.5 ms | 16.4 ms | 1.23 s |
| 250 | 63.3 ms | 28.6 ms | 37.3 ms | 1.58 s |
| 500 | 143.8 ms | 56.7 ms | 72.7 ms | 2.00 s |

Switch timing starts after reading the initial state and ends when the local socket reports the selected connection. The first page measurement includes launching Hangar and seeing the local page signal a frame. None of the 288 switches in the final series reloaded a page or woke another account. The stored labels and profile mappings survived each run. This measures a large list with four pages open. More active tabs, real provider content and interactive keyboard focus need their own measurements.

Profiling pointed to repeated work in the sidebar. Each row was searching the list, and an intermediate fix made SwiftUI compare the full lookup table inside each row. Hangar now resolves the list before creating the buttons. Each button gets its own selection and status. The Go menu also resolves destinations once per list.

Build 5 repeated all 288 switches while the public browser and sleep checks were running. All kept exactly four pages awake without reloading or mixing accounts. The medians across three runs are below. The extra work on this Mac limits comparisons with the earlier table.

| Connections | Selection median | Selection 95th percentile | First page |
| ---: | ---: | ---: | ---: |
| 7 | 3.0 ms | 11.5 ms | 1.41 s |
| 73 | 22.7 ms | 44.9 ms | 1.44 s |
| 250 | 55.7 ms | 94.8 ms | 2.01 s |
| 500 | 124.9 ms | 171.6 ms | 2.43 s |

One build 6 run kept four pages awake through 96 switches without a reload. The median time for the control socket to report the selection was 1.2, 13.7, 33.5 and 63.9 ms with 7, 73, 250 and 500 connections respectively. The 500-connection workspace used 898 MiB at the sample point. These synthetic checks measure the cost of the workspace list with four local pages open. They cannot predict memory use with hundreds of active websites.

The build 8 test used a hidden window while other local tests were running. With 7, 73, 250 and 500 saved connections, the median selection times were 1.2, 15.5, 34.2 and 67.6 ms. The 95th percentiles were 1.6, 24.9, 59.4 and 97.4 ms. All 96 switches kept exactly four pages awake. There were no reloads and the original store mappings were unchanged. These timings measure the local selection response. A separate test is needed for keyboard focus and visible rendering.

For larger workspaces, profile main-thread view updates and the cost of encoding and transmitting the whole state on each selection. Keep an initial full state for existing clients. Benchmark smaller change notifications before changing that protocol.

### Daily use comes first

Build 5 opened a synthetic login originally created by the installed build 3 using normal macOS Keychain access. The first migration timed out. A stack sample on the repeat showed Chromium waiting inside the macOS Keychain. After access resumed, Gmail shared the login with Calendar, Drive stayed isolated, and keeping, reattaching and forgetting a profile passed across restarts. A Keychain wait can delay multiple sites at once. The [X crash reports](#what-happened-with-x) separately identify a missing Bluetooth privacy explanation.

One managed Mac was updated from 0.2.0 (3) to 0.2.2 (5). The installer preserved the signed old app and a user-only APFS copy of the workspace. All seven connections retained their store assignments and reached HTTP 200. Three showed sign-in, and four reported a loaded page. The original workspace, pane and selection were restored. The check did not submit credentials or verify account identities. Keep personal identifiers and profile contents out of this report.

The subsequent update from build 5 to build 6 created a new private profile copy. The older profile and matching recovery files were retained separately. A rollback always uses the matching installer from the latest managed update. Save drafts and quit Hangar first. Never point an older browser at an upgraded profile. See [recovery and retention](../../native/README.md#local-upgrades-and-recovery).

Remaining checks for daily use

1. Confirm the identity visible inside each daily website after relaunch. Enter any verification code only in its provider’s window. A loaded document or an account chooser cannot establish that the intended account signed in.
2. Manually check VoiceOver, keyboard order, insertion point, contrast and motion on the intended Mac. Automated focus, caret and scroll restoration, narrow split controls, file handoffs and returning Drive verification passed on the unlocked desktop.
3. Check a real unsent draft through sleep and wake, interrupted connectivity and a cancelled download. Repeat a call with another person, device denial and screen sharing. Confirm provider alerts, badge clearing and notification destinations on cold launch.
4. Keep testing ordinary work on battery. Record startup, switches, memory pressure and missed alerts with real pages, including video and background chat. Local fixtures do not measure provider load or battery life.

### Before wider distribution

- Test the real OAuth registrations, grant renewal and revocation on designated accounts. Check provider review and privacy requirements, including Gmail scopes, export behavior and removal of local message credentials.
- Exercise account isolation, cache limits, startup after a crash, UI responsiveness with many accounts and updates on a second clean Mac. Keep diagnostics limited to codes and timing. Never collect page text, cookies, account names or private URLs.
- Establish a release cadence for Chromium updates. Exercise download integrity, upgrade, recovery, login-item ownership, default handlers and Keychain continuity after the signing identity changes. See the [release checklist](release-readiness.md).

### Native dependencies

The signed package uses CEF 160.1.0 with Chromium 160.0.8195.19. On 26 December the [CEF branch table](https://chromiumembedded.github.io/cef/branches_and_building.html) placed the previous branch 8127 under unsupported releases. The newer [Apple Silicon build](https://cef-builds.spotifycdn.com/index.html) was available on the beta channel. [One version file](../../native/chromium/cef.json) now drives the archive checksum, channel, API and Web Push version. The downloaded archive matched the upstream listing and the pinned SHA-256. Retest a supported stable release before distribution.

The upgraded browser still intermittently logged macOS errors for the category and suppression policies in `task_policy_set`, including while the display was awake. Chromium’s [macOS process code](https://github.com/chromium/chromium/blob/main/base/process/process_mac.cc) uses these calls when setting process priority. The affected sidebar and light pop-out checks passed. The impact on background CPU and power is unknown. Profile it during battery and long-session testing.

A local comparison of the [OSV Go and crates.io records](https://google.github.io/osv.dev/data/) using [OSV’s version ranges](https://ossf.github.io/osv-schema/) covered 86 Rust packages in the normal dependency tree, 124 including the build and binding tools, and 21 modules plus the Go standard library in the WhatsApp helper. Withdrawn records were excluded. The only remaining version match concerned a build-time maintenance issue.

| Component | Evidence and next step |
| --- | --- |
| WhatsApp helper | Updated to [Go 1.27.5](https://go.dev/doc/devel/release#go1.27.minor), `golang.org/x/net` 0.65.0 and `go-sqlite3` 1.14.55. Module verification, helper tests, `go vet` and the [Go vulnerability check](https://go.dev/doc/security/vuln/) on the packaged binary passed. |
| Rust JSON | Updated the toolchain to [Rust 1.101.0](https://blog.rust-lang.org/releases/) and `serde_json` to 1.0.157. The earlier [0649](https://rustsec.org/advisories/RUSTSEC-2026-0649.html), [0650](https://rustsec.org/advisories/RUSTSEC-2026-0650.html) and [0659](https://rustsec.org/advisories/RUSTSEC-2026-0659.html) matches cleared. |
| Encrypted storage | `rusqlite` 0.44.0 and `libsqlite3-sys` 0.41.0 use SQLCipher 4.21.0 with SQLite 3.54.1. This includes the [SQLite fix](https://rustsec.org/advisories/RUSTSEC-2026-0459.html). The WhatsApp build uses the active Cargo archives and matching header. A fictional encrypted history passed writes, reads and integrity checks using 4.6.1 → 4.21.0 → 4.6.1 → 4.21.0. This test covers the database format, independently of Chromium profile migration. |
| Binding generator | UniFFI 0.33 still pulls in [unmaintained basic-toml 0.1.10](https://rustsec.org/advisories/RUSTSEC-2026-0374.html) through its build tools. Track the upstream replacement. The normal Rust application dependency tree excludes it. |

These checks cover published dependency records available at the time of testing. They leave browser updates, system frameworks, C libraries, real provider permissions and application behavior to separate tests.

### Website tooling

The Mac app builds its catalog, page probes, filter engine and Web Push codec with Node. Builds 6 through 8 use a standalone lockfile for those inputs and the portable tests. On this Mac a fresh `npm ci --ignore-scripts` installed 106 packages, `npm audit` reported zero known vulnerabilities, and all 173 tests passed. The packaged Mac app runs without a Node installation.

### Apple membership and Homebrew

A paid Apple Developer membership can wait for a personal build. Anyone can create a [Homebrew tap](https://docs.brew.sh/How-to-Create-and-Maintain-a-Tap). Plan on the [Apple Developer Program](https://developer.apple.com/programs/whats-included/) for [Developer ID](https://developer.apple.com/help/account/certificates/create-developer-id-certificates/) signing and [notarization](https://developer.apple.com/documentation/security/notarizing-macos-software-before-distribution) before public distribution. A public Homebrew cask must satisfy [Homebrew’s Gatekeeper requirements](https://docs.brew.sh/Acceptable-Casks). The cask template passed Ruby syntax checking. The local archive has no Apple notarization. Publication and a clean-machine installation remain open.

## Repeat the checks

Run one window test at a time. Two test windows can compete for macOS focus. A locked desktop can prevent both a real foreground sign-in test and a call window from becoming active. Use the simulated window checks while locked and confirm real focus on an unlocked Mac.

From the checkout, follow [the build prerequisites](../../native/README.md#build-and-verify) and run `native/check.sh` with an unlocked desktop. It uses the app under `native/.build/check` and disposable local services. When keyboard focus is unavailable, `native/check.sh --without-focus` covers the local browser, light and dark sheets, window-targeted shortcuts, workspace restart, invitations, 22 file handoffs and verification in a visible Google pane. It skips web editor keyboard input, external sidebar input, returning-tab verification, live call focus and pop-out menu routing. Both modes need a logged-in Mac window session.

To repeat the local failure and login checks after the build, use the commands below. The local HTTPS server never proxies to real providers. The last two commands test sleep and restart with eight and 73 apps respectively. Each takes about 30 minutes with the shipping defaults. Use `--minutes 1` for a shorter run. Keep the Mac awake and avoid rebuilding the fixture app during these checks.

```sh
export HANGAR_NATIVE_APP_DIR="$PWD/native/.build/check"
python3 -B native/acceptance/package_checks.py
python3 -B native/acceptance/workspace_sso.py
python3 -B native/acceptance/okta_verify.py
python3 -B native/acceptance/okta_controls.py
# On an unlocked Mac, also require real system focus in the test window.
python3 -B native/acceptance/okta_controls.py --system-focus
python3 -B native/acceptance/workspace_reauth.py
native/.build/okta-contract
python3 -B native/acceptance/x_video.py
native/.build/video-contract --local
python3 -B native/acceptance/catalog_pages.py --errors
# Sample memory for 90 seconds after cycling through all local pages.
HANGAR_CATALOG_SETTLE=1 HANGAR_BACKGROUND_FIXTURE=1 python3 -B native/acceptance/catalog_pages.py
python3 -B native/acceptance/transport.py
python3 -B native/acceptance/connection_scale.py --report native/.build/connection-scale.json
python3 -B native/acceptance/idle_logins.py --catalog
python3 -B native/acceptance/idle_logins.py
python3 -B native/acceptance/idle_logins.py --catalog --minutes 30
```

To repeat the public checks, use the commands below. They contact third parties through the Mac’s internet connection and write filtered results under the ignored build directory.

```sh
python3 -B native/acceptance/live_connections.py --public --mode http \
  --app native/.build/check/Hangar.app --report native/.build/http-check.json
python3 -B native/acceptance/live_connections.py --public --mode embedded \
  --app native/.build/check/Hangar.app --report native/.build/browser-check.json
```

Use `--only x gmail gcal` to limit either check. For a slower sign-in page, add `--only x teams --settle-seconds 20` to the embedded command. It records changes in the type of visible content and the elapsed time, with a limit of 16 entries per page. It excludes the text of links, forms and page content. A `settled` value of `false` means the stability check hit its time limit. Run the endurance test with a separate output file and avoid rebuilding its app while it is active.

```sh
python3 -B native/acceptance/endurance.py --seconds 28800 \
  --app native/.build/check/Hangar.app --report native/.build/endurance.json
```
