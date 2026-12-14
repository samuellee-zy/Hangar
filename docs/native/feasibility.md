# Native browser feasibility

Recorded on 21 November 2026 on Apple Silicon, macOS 27.2, with the macOS 27.2 SDK and Rust 1.91.1. The signed Electron 45.4.1 workspace build in dist/mac-arm64 is the comparison baseline. The native build identity is dev.hangar.native.probe. The Chromium comparison uses dev.hangar.native.chromium and CEF 158.0.3 with Chromium 158.0.8127.18.

## Live observations

| Workflow | WebKit | Chromium comparison |
| --- | --- | --- |
| Gmail website sign-in and restart | Signed-in inbox visible after relaunch. Gmail warns about browser support and disables Google Chat within Gmail. | Renderer committed mail.google.com. Account sign-in and persistence pending. |
| Calendar shares the Studio Google account | Pending account confirmation | Pending |
| Second Google identity remains isolated across restart | Pending two-account check | Pending |
| Messenger conversation list with blocking enabled | Pending live list and rule-set confirmation | Full EasyList compiled in the host JavaScriptCore VM. Authenticated list and reload pending. |
| Slack daily workspace | Provider displays its unsupported-browser page | User opened an authenticated conversation. |
| WhatsApp device pairing and chats | Provider displays its Safari 15+ requirement in place of pairing | User opened an authenticated conversation. |
| Real call, microphone, camera and screen sharing | Pending | Account-bound Slack call window opened in Chrome style. User deferred the live huddle and participant check. |
| Sleeping-service notification, wake and playback mute | Pending | Pending |
| Website sign-in popup and external link | Pending | User clicked an outside link in Slack. The default browser opened and the conversation stayed in place. Sign-in popup pending. |
| System-browser OAuth and account-scoped read | Pending | Pending |

The initial Gmail verification page appeared to stop at Next. WebKit reported a policy-interrupted main-frame load. The specific destination and click-to-navigation relationship were unavailable in that run. The subsequent build restored regional Google Accounts routing, added a host-labelled approval for unfamiliar sign-in redirects and moved the focus border behind the web view. The inbox was already signed in after relaunch. Which change affected the original symptom remains unknown.

Slack and WhatsApp triggered the plan’s Chromium comparison. A successful provider landing page alone establishes only that the first browser check was cleared. Device pairing, loading an authenticated conversation and calls each need their own result.

The user subsequently opened an existing conversation in each service using Chromium. Slack documents huddles in Chrome and Firefox. The embedded Chromium runtime still needs a real huddle check. A code review found that the first comparison build granted desktop capture without choosing a source. The revised host routes Slack’s blank huddle popup to a Chrome-style window and delegates source selection to Chromium. The embedded pane declines desktop capture. A separate **Page actions → Open call window** opens the current conversation in the same account for providers that run calls inline. [Slack huddles](https://slack.com/help/articles/4402059015315-Use-huddles-in-Slack) · [CEF media permission handling](https://github.com/chromiumembedded/cef/blob/master/libcef/browser/media_access_query.cc)

After the comparison app restarted, the private diagnostic reported app.slack.com, one Chrome-style child window and one successful handoff to macOS. The user confirmed that the outside link opened in the default browser and Slack retained its place. The media request count was zero when the user deferred the real call. The prior build had stalled during Quit with a background browser still attached. The updated close handler releases each embedded browser view during shutdown. A subsequent clean quit with several live services still needs confirmation.

## Manual pass

1. Open Gmail · Studio, then Calendar · Studio. Confirm the account locally. Use a different Google identity in Gmail · Personal. Quit and relaunch, then confirm both identities and their separation.
2. Open Messenger with account blocking enabled. In the WebKit lab, import the published EasyList WebKit JSON using Lab tools, then open a conversation and return to the list. Record the list digest and whether the list remains populated after reload. The downloaded copy for this run contains 45,962 rules and has SHA-256 8c9864c1daabaa1f77f8033e6f91868dda97a673ca0596c3a7e83f9240a1444e. The separate Chromium build in native/.build/easylist bundles EasyList version 202611212229 with SHA-256 216b762d385a368b3843c1e3dedd80e3c5cdf18e6adcbb667c3731b630ec29f0. It applies network and static cosmetic filters. The already open Slack call build uses starter rules.
3. Open the Slack workspace and pair WhatsApp locally. Exercise a real call with a consenting participant, switch services during the call, and confirm the other participant received the selected screen or window.
4. Play media, toggle playback mute and confirm time continues advancing. Unmute, pop out the page, and repeat. Stop media, put the connection to sleep, wake it and repeat the muted-playback check. Check the separate pop-out pin on two windows.
5. Exercise a sign-in popup and open a regular external link. Confirm the popup stays in the same account and the external link opens in the system browser.
6. Use the connector sign-in panel for its independent read-only authorization. For Gmail, enable sleeping notifications, sleep the page, and receive a new unread thread in that account. Record delivery and that the browser pane stayed asleep.

Record service, engine, outcome, and the exact provider warning where relevant. Screen contents, account names, codes, cookies, tokens, and conversation text are unnecessary for the record.

## Release gates

The approved native release uses Chromium. Current engineering status and cutover evidence are tracked in the [delivery record](delivery.md). Final keyboard, VoiceOver, appearance, account and call checks use the release candidate.

Measure release builds of both engines on the same Mac with the same accounts, cache and services. Record launch-to-usable time, warm pane-switch time, resize responsiveness, idle memory and CPU, and wake peak for one and four panes. No native performance result is available yet. The previous Electron comparison measured a lower wake peak and higher idle memory. [Electron measurements](../resource-use.md)
