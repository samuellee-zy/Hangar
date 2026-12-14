# Forms links and Slack huddles

**Historical record.** Follow the [current release map](release-readiness.md) and [native build guide](../../native/README.md) for the new candidate. Forms, Drive and shared documents now open in the default browser.

The signed native release was exercised with four occupied panes and two isolated Google stores. All provider pages were synthetic. The fixture serves them on loopback through Hangar’s per-profile proxy. Its temporary leaf certificate is installed only in the disposable Chromium stores. The fixture never forwards a request. It records scenario names, counters and pass/fail values.

## Google Forms

A click on a Forms product path or a Forms short link opens a temporary window. The originating Google store takes precedence. From another provider, Hangar uses the sole Google store in that workspace, offers an account chooser for multiple stores, or hands the link to the default browser when the workspace has none. The original address goes to Chromium intact. The temporary window follows the short-link redirect and Google sign-in or access flow. The context menu’s **Open Link in Default Browser** goes directly to macOS.

On the previous installation, a direct Forms link opened inside the Drive pane. The fixture observed the form load and counted zero temporary windows. On the updated build, direct, shortened and new-window links each opened one Forms window. Both synthetic stores delivered their own cookies, the query and fragment survived, and the originating draft stayed in place. The fixture also exercised the Google access prompt, cancellation and retry of the account chooser, and automatic selection when Slack shared a workspace with one Google account.

## Shared files in Gmail Chat and Teams

Click a shared document or its **Open** button to open it in the Mac’s default browser. Gmail allows its embedded Google Chat page to request the new tab. Google Docs, Sheets, Slides and Drive file links use the browser even when a matching editor is present in the Hangar workspace. In Teams, the same action handles SharePoint and OneDrive shares and Teams file cards. When a card supplies a recognized file address in `objectUrl`, Hangar opens that address. Google redirect links and Microsoft Safe Links keep their original URL so the provider can perform its usual checks.

The disposable Chromium test clicked a document in Gmail’s embedded Chat frame, opened it in a new tab, and exercised a card that resolves the document address after the click. It also clicked a SharePoint link and a Teams file card. In all six cases the Mac browser opener received the expected URL exactly once and the original chat draft remained editable. Run `python3 -B native/acceptance/workflows.py --chat-files` after building the AppKit fixture.

## Slack huddles

The Start fixture opens a blank window and writes the call controls through the returned JavaScript window object. The Join fixture covers a populated popup, an ordinary link, and an inline call. For script-created popups, Hangar lets Chromium preserve the opener, account context and runtime style. Changing an embedded pane’s popup to Chrome style crashed during creation on this Mac. A direct huddle link can use a standalone Chrome-style window because the original page does not require a JavaScript opener for that navigation.

The earlier installation replaced the conversation with the direct huddle URL. Reloading the Slack service reloaded the call. The signed fix kept the conversation and its draft, let Slack populate its popup, returned keyboard focus to the existing direct-call window on repeat activation, and opened it again after the user closed it. Device access still requires consent. The standalone Chrome-style call window provides Chromium’s screen picker. For screen sharing from an embedded pane or its script-created popup, use **Page actions → Open call window**. On 8 December 2026, the user confirmed that a real Slack huddle worked on their installed Mac. The report did not specify which media or screen-sharing features they exercised.

In the Slack conversation or its popup, **Always allow for this site** saves the selected devices in the account’s Chromium site settings. **Not now** dismisses the request until Slack asks again. The dedicated call window uses Chromium’s permission controls and the same account settings. To clear a site’s decisions, open **Settings → Connections → Edit connection settings…** for the Slack account, check the site address, then choose **Reset microphone and camera permissions**. The Slack login stays active.

The signed capture fixture obtained two live audio tracks from one approval during a simulated join and repeated the join after a full app restart. It verified approval in both directions between the pane and the direct call window, capture from Slack’s initially blank popup, cancellation on popup navigation and close, a camera-only prompt after microphone approval, independent account and site decisions, an existing Chromium block, and reset with the login cookie intact. Chromium’s screen picker opened and cancellation returned control to the page. Testing with macOS microphone access disabled and a two-person Slack Huddle remain pending.

## Other integrations, ranked by impact

| Priority | Reproduction | Layer and outcome |
| --- | --- | --- |
| 1 | Enable service-link routing. Open a Sheets document from Drive, with both Docs and Sheets configured. Repeat with a Docs document. | The previous host and origin rules could keep the document inside Drive or select another connection on the shared host. The Rust product-path classification and workspace selection now take precedence for user clicks. Both document types reached their own connections in the signed fixture. |
| 2 | In the Meet or Teams fixture, start inline and then try a blank popup populated by its opener. | Native meeting inspection recognized both inline calls. Teams now allows a Teams page to populate its call popup in the same account. The Meet fixture still declines a blank popup. |

## Teams calls and Back

Teams meeting invites and direct call links open in a Chromium call window using the selected Teams store. Legacy meeting links, short meeting IDs and direct-call URLs retain their original query and fragment. Reopening the same invite raises its window. In a Teams chat, the provider can start inline or populate a child window. Choose **Open call window** before starting a chat call that needs the screen picker.

The AppKit fixture exercised Teams popup controls, answering a simulated call in an awake background connection, Outlook account matching, chooser cancellation, repeat focus, and preservation of the source draft. With one Teams account, the invite woke the sleeping connection and reused its login. With zero, the fixture recorded the intact URL at the default-browser handoff. Back returned to the previous document and to the previous view within a document, and its enabled state followed the browser across sleep and wake.

The signed release recognized a synthetic Teams call and opened the account’s dedicated call window. Live incoming and outgoing calls, two-way audio, camera, screen selection, cancellation and stop-sharing need a second participant using the signed release.

Calendar’s four reported start-reminder variants also returned from Chromium’s JavaScript alert handler without a modal dialog. The Swift contract checks that unrelated hosts, ports and messages retain ordinary alert behavior.

## Installed release

On 25 November 2026, the updater installed and relaunched the Hangar Local signed release at `/Applications/Hangar.app`. Deep signature verification matched the tested bundle and the completed updater journal at code directory hash `a177f4ffd50e5dc6aa6dc24ade49a4a547897323`. The installed process opened its daily workspace and reported a visible window. All 13 Rust contracts passed locally. The repository CI workflow includes the same Rust test command.

## Repeat the checks

On an Apple Silicon Mac with the native build prerequisites, run the following from the repository root. The window driver uses the Mac’s Accessibility permission for fixture input. The Rust suite also runs in the CI check job.

```sh
(cd native && cargo test --locked --test daily)
native/build.sh --release
native/acceptance/build-contract.sh
xcrun swiftc -module-cache-path native/.build/module-cache native/acceptance/WorkflowInput.swift -o native/.build/workflow-input
python3 native/acceptance/workflows.py --app native/.build/Hangar.app
python3 native/acceptance/huddle_permissions.py --app native/.build/Hangar.app
```

The capture fixture uses disposable accounts and stops each local media track as soon as it checks its state. Its success path requires a microphone, camera and macOS access to both. On a Mac where Hangar’s microphone access is denied, use `--os-denied` to exercise the refusal path.

The fixture accepts a signed bundle path so the installed copy can be checked in a fresh temporary profile. Its HTML covers same-window links, new-window links, short redirects, provider-owned popups, inline calls and dialog variants. The provider behavior represented by the fixtures is documented in [Google Forms sharing](https://support.google.com/docs/answer/2839588?hl=en) and [Slack huddles](https://slack.com/help/articles/4402059015315-Use-huddles-in-Slack).

For a session where macOS cannot deliver external test keystrokes, build the AppKit fixture with `native/acceptance/build-placement-contract.sh` after the native build, then run `python3 native/acceptance/workflows.py --in-process`. It dispatches input inside the disposable test window using the production browser and workspace code.
