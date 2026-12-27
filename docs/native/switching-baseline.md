# Switching in the native workspace before the redesign

On 8 December 2026, an automated walkthrough exercised the pre-redesign SwiftUI workspace and embedded Chromium on an Apple Silicon Mac. The fixture substituted an AppKit input driver at the application entry point and used a disposable profile with four synthetic pages. The driver operated the window's accessibility buttons and sent key events. Each destination page independently reported document focus. **The human comparison is incomplete.** The first participant reached Work Gmail in the browser prototype several times. The redesigned task prompt now advances through the remaining destinations.

## Three tasks

Daily opened in **Gmail · Personal**, with **Gmail · Work** immediately below it in the expanded left sidebar. Projects last had **Slack · Studio** focused and also contained **Calendar · Work**. Both workspaces had one pane. Personal Gmail contained the draft “Confirm the Tuesday meeting”, with the caret after “Confirm” and the page scrolled 610 CSS pixels.

| Task | What happened in the native window | Elapsed in one automated run |
|---|---|---:|
| Open work Gmail | Both Gmail buttons exposed the app and account name. Pressing **Gmail · Work** focused its Chromium document on the first attempt. | 0.255 s |
| Open the work calendar | ⌘K focused the search field. Typing `Calendar Work` in Daily produced an empty list. Return left the sheet open. Escape dismissed it. ⌥⌘2 restored Projects with Slack focused. Pressing **Calendar · Work** in the sidebar focused Calendar. | 1.823 s |
| Return to the personal draft and type at the original caret | Control-Tab from Calendar focused Slack, the previous connection in Projects. ⌥⌘1 restored Daily to Gmail · Work. Pressing **Gmail · Personal** returned to its original textarea. Typing `x` produced “Confirmx the Tuesday meeting”. The page still had 610 pixels of scroll and had loaded once. | 0.793 s |

The elapsed times include input dispatch, polling and deliberate waits to inspect intermediate controls. The first two tasks ended on target document focus. The third included checking the resumed edit. The script explicitly chose the correct Gmail row both times. On the return trip, restoring Daily briefly focused the other Gmail account. The existing performance benchmark starts its switch timer after the destination is already known. [Native benchmark method](performance.md)

## Where the switcher lost the route

- **Opening ⌘K** showed Toggle Muse, Gmail · Personal and Gmail · Work in that order, even immediately after activating Work. The empty search field received keyboard focus.
- **Searching again** reopened the previous `Calendar Work` query. After clearing it, `Gmail Work` yielded a single matching button. Return left the query focused and Gmail · Personal active.
- **Cancelling from an editor** restored the active textarea. Typing `z` after Escape placed it immediately after the `x` inserted on the previous task. The caret moved to offset 9 and the scroll position held.

## Repeat with a person

Use the same starting pages, sidebar order, workspace focus and in-progress draft for each design. Give the three prompts in the table without naming the controls. Start a new timer when each prompt appears. For the first two tasks, stop when the requested account can accept keyboard input. For the third, stop after the participant appends a character at the original caret.

Record elapsed time, input method, failed searches or commands, every unintended connection brought into focus, and whether the participant could identify the account before activating it. Distinguish an explicitly chosen wrong account from one restored automatically by a workspace change. Record the draft text, caret and scroll before leaving and after returning. Rotate design order across participants and compare per-task medians and wrong-account counts. The local prototype supplies the three prompts and alternative layouts. [Switching comparison](switching-prototype.html)

## Check a native candidate

An earlier December 8 signed candidate (code directory hash `d0d1e531bfcd210afb275cfe0d97c8b72a88f665`) passed with keyboard input targeted at its process. The AppKit fixture passed the same checks. Reversed search terms selected the named account across workspaces, and the previous connection appeared first when the switcher reopened. The search field cleared on reopen, Down then Return activated the second recent connection, and Return on an empty list kept the switcher open. Escape restored the original editor. The next character appeared at the saved caret with the scroll position intact.

The final local preview (code directory hash `dc9bdb8f94a76eb42bc712fe240eeffa3f7e6b89`) passed the same walkthrough using the in-process AppKit driver. External input had mixed results on this desktop. One attempt selected the correct account but its document reported no keyboard focus. On another attempt the switcher closed during text entry. On the locally installed release (code directory hash `6678062a310e5673bde601192c6a2b7130459aca`), the complete external walkthrough passed after the driver waited for the draft to load and raised the disposable window at setup.

The following timings used three new disposable profiles per build. The driver pressed the Work Gmail sidebar row on both. On the baseline it knew the workspace shortcuts and sidebar labels for Calendar and Personal Gmail. On the candidate it opened ⌘K, typed the app and account, inspected the matching result and pressed Return. Timing ended at focused content for the first two tasks and at the verified keystroke in the draft for the third.

| Task | Baseline samples, ms | Baseline median | Candidate samples, ms | Candidate median |
|---|---|---:|---|---:|
| Open Gmail · Work | 322, 243, 324 | 322 ms | 265, 278, 318 | 278 ms |
| Open Calendar · Work | 192, 285, 259 | 259 ms | 958, 917, 900 | 917 ms |
| Resume Gmail · Personal | 146, 134, 136 | 136 ms | 852, 915, 827 | 852 ms |

The known workspace shortcut completed both cross-workspace tasks faster than searching by name in this script. The script incurred sheet transitions and accessibility polling for search and spent no time discovering a workspace shortcut. The human comparison above is still needed to determine which design gets a person to the intended account sooner.

After the release and workspace contract builds, run `python3 -B native/acceptance/switching.py --app native/.build/Hangar.app` to exercise a candidate with external Accessibility input. For in-process input, run `native/acceptance/build-placement-contract.sh` followed by `python3 -B native/acceptance/switching.py --in-process`. To reproduce the timed tasks, add `--measure workspace` for the known-workspace route or `--measure switcher` for the global-search route. [Acceptance runner](../../native/acceptance/switching.py)
