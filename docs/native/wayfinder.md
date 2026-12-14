# How should Hangar feel to use every day?

The [release readiness map](release-readiness.md) carries these decisions forward and records the remaining trials.

**Decision on 8 December 2026.** The account-labelled sidebar and global switcher are installed locally for daily use. It reaches the requested account across workspaces and resumes a live draft. The scripted comparison gave the pre-existing workspace shortcuts a time advantage on two tasks. A person has yet to complete the three-way comparison or a working-day trial. Promotion and public distribution are still open. [Switching walkthrough and timings](switching-baseline.md) · [Product brief](../../PRODUCT.md)

## Where does switching lose time today?

In the original app, searching for Calendar in another workspace gave no results. Reopening the switcher retained its query, Return did not activate a sole match, and Previous Connection stayed in the current workspace. The original live page kept its draft and insertion point throughout. The test reproduced each step against the real window and synthetic provider pages. [Walkthrough](switching-baseline.md) · [Workspace vocabulary](../../GLOSSARY.md)

## Which workspace model earns the next build?

The local comparison has three versions with the same two Gmail accounts, Calendar, Slack and an interrupted Personal draft. A models the current workspace, B keeps the sidebar and adds global search, and C leads with recents and can recall a two-pane arrangement. Each task ends on activation or, for the interrupted draft, on the first new character. The results record elapsed time, unintended destinations and wrong-account activations. Open the HTML file in Safari or Chrome. [Interactive comparison](switching-prototype.html)

The first participant got to Work Gmail several times but restarted the exercise. The page now hides Start during a task, advances the prompt in place, and offers the next version on completion. Service icons are embedded for offline use. The initial attempts cover one destination in A. A human median across models and a zero-error comparison remain open.

B is the candidate from the approved plan. In its native implementation, Return opens the selected result and Escape returns focus to the initiating view. Empty search offers recently used connections. Search terms can match service, account and workspace in either order. The app keeps each workspace's arrangement when focusing a pane already present there. Adding Gmail to a fresh profile establishes a named account. Adding Calendar presents that account alongside the choice to create another. [Native switcher](../../native/mac/Sources/ConnectionSwitcher.swift) · [Account form](../../native/mac/Sources/AddConnectionForm.swift)

## How should the winning design look and move?

Use the service icon and account name wherever two identities can be confused. In the compact sidebar, show the account name when it fits and a distinct short mark when it does not. Both ordinary and increased-contrast appearances have a dedicated selection color. Ordinary switches are immediate. Moving or splitting panes uses the existing placement animation and obeys Reduce Motion. At narrow pane widths, the header places the service icon and account above its controls. Hovering exposes the full identity. The design guide records the candidate's dimensions, color contrast and keyboard behavior. Rendered switcher account text measured 6.87∶1 in ordinary light and 11.94∶1 with Increase Contrast. Workspace captions measured 5.80∶1 and 9.83∶1 respectively. Hands-on account recognition and VoiceOver speech still need a participant. [Design guide](../../DESIGN.md) · [Switcher capture](connection-switcher.png) · [480 pt four-pane capture](compact-panes.png)

## How much of Hangar needs rebuilding?

The native slice uses the existing persistent browser sessions and workspace transaction. A cross-workspace activation commits the layout and selection once. The automated regression checks the unchanged document, draft, caret, scroll, focused frame, and membership. No engine replacement was needed for these tasks. [Switching regression](../../native/acceptance/switching.py) · [Native benchmark method](performance.md)

With all connections' blocking disabled, the candidate postpones constructing the JavaScript filter engine until the first request that needs it. In nine consecutive local constructor calls, the median fell from 7.27 ms to 0.002 ms; the first call fell from 38.55 ms to 5.49 ms. This measurement excludes reading the filter list. Eager and deferred first-request blocking, cosmetic styles and invalid custom imports passed the existing contract. Whole-app startup includes CEF, profile loading, page rendering and test-host variation. [Filter implementation](../../native/chromium/Filters.mm) · [Contract](../../native/acceptance/FilterContract.mm)

### Whole-app measurements

The three-round rerun used disposable profiles, loopback pages and the same Electron package. Each layout has three launches, six warmed page-focus frames and nine idle RSS samples. All 24 native and Electron focus samples returned a rendered frame. These figures cover the signed local candidate, including the compact pane headers and deferred filter setup. The native candidate used more idle memory and took longer to launch than Electron in both layouts. Its four-pane focused frame arrived in 5.5 ms. These synthetic measurements include test-host variation. [December baseline](switching-research.md) · [Rerun samples](switching-performance.json)

| Build | Panes | Launch to usable | Warm switch to focused frame | Idle RSS | Idle CPU |
| --- | ---: | ---: | ---: | ---: | ---: |
| Native candidate | 1 | 1,676 ms | 22 ms | 721 MiB | 4.6% |
| Electron | 1 | 557 ms | 10 ms | 457 MiB | 0% |
| Native candidate | 4 | 1,996 ms | 5.5 ms | 1,201 MiB | 3.1% |
| Electron | 4 | 754 ms | 7 ms | 958 MiB | 0% |

The standard drag fixture passed its window, document and restart checks. Eight sidebar reorderings took a median 1.45 ms from posting mouse-up to publishing the saved workspace change (3.65, 1.58, 1.29, 7.82, 1.31, 1.36, 1.20 and 1.54 ms). A previous run measured 4.1 ms. With Reduce Motion enabled, the separate drag fixture intermittently left the first item in place when dropped at the end of the right sidebar. The installation-day rerun passed standard and reduced-motion drag, document and restart checks. A separate relaunch check recovered the four-pane layout, keyboard focus and the shared cookie. [Drag and drop fixture](../../native/acceptance/PlacementContract.swift) · [Restart fixture](../../native/acceptance/workspace.py)

The final candidate passed the in-process keyboard walkthrough, Reduce Motion and Increase Contrast pane controls, and a Muse round trip that preserved the original Gmail draft and the chat after relaunch. The externally driven switching check was intermittent on this desktop. The requested connection was selected in one failed run, but the destination document reported no keyboard focus. Before installation, the release passed the complete external walkthrough after the driver waited for the draft to load and raised the test window once. [Keyboard observations](switching-baseline.md) · [Muse fixture](../../native/acceptance/muse.py)

A first-launch UI run used a disposable copy with the catalog pointed at loopback. It started with an empty workspace, entered Work as the first Gmail account name, verified Calendar required a login choice, and checked that the saved connections referenced the same account. The core regression separately checked the shared store ID after restoring the profile.

## What would make it ready for a public download?

The approved gates are a faster human median with zero wrong-account activations, preserved state in the fixtures, and a working day with real accounts. Record provider sign-in, a call, an interrupted draft, four panes, sustained idle use and battery impact during that trial. The public release also needs reproducible sources, Developer ID signing, notarization, a checksum-pinned cask, and clean-install and upgrade tests, including an existing local install. The release research records exactly which pieces exist. [Working-day protocol and release prerequisites](switching-research.md)
