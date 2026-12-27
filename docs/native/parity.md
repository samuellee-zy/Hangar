# Mac acceptance inventory

Use this list for manual review. The [Swift action table](../../native/mac/Sources/NativeAction.swift) defines the shortcuts, and [Settings](../../native/mac/Sources/WorkspaceSettings.swift) defines the visible preferences. Check the [release map](release-readiness.md) for open trials.

## Menu actions and shortcuts

| Action | Default chord | Menu | Acceptance |
| --- | --- | --- | --- |
| Unified chats | shift+meta+i | view | Invoke `inbox` from the native action list and its assigned chord. Compare the focused pane and persisted state. |
| Settings… | meta+, | app | Invoke `settings` from the native action list and its assigned chord. Compare the focused pane and persisted state. |
| Keyboard shortcuts | meta+/ | help | Invoke `shortcuts` from the native action list and its assigned chord. Compare the focused pane and persisted state. |
| Add connection… | meta+n | file | Invoke `add-connection` from the native action list and its assigned chord. Compare the focused pane and persisted state. |
| Print… | meta+p | file | Invoke `print` from the native action list and its assigned chord. Compare the focused pane and persisted state. |
| Close pane | meta+w | file | Invoke `close-pane` from the native action list and its assigned chord. Compare the focused pane and persisted state. |
| Reopen closed pane | shift+meta+t | file | Invoke `reopen-pane` from the native action list and its assigned chord. Compare the focused pane and persisted state. |
| Command palette | meta+k | view | Invoke `palette` from the native action list and its assigned chord. Compare the focused pane and persisted state. |
| Find in page… | meta+f | view | Invoke `find` from the native action list and its assigned chord. Compare the focused pane and persisted state. |
| Zoom in | meta+= | view | Invoke `zoom-in` from the native action list and its assigned chord. Compare the focused pane and persisted state. |
| Zoom out | meta+- | view | Invoke `zoom-out` from the native action list and its assigned chord. Compare the focused pane and persisted state. |
| Actual size | meta+0 | view | Invoke `zoom-reset` from the native action list and its assigned chord. Compare the focused pane and persisted state. |
| Open in Split View… | meta+\ | view | Invoke `split` from the native action list and its assigned chord. Compare the focused pane and persisted state. |
| Maximise pane | shift+meta+enter | view | Invoke `maximise-pane` from the native action list and its assigned chord. Compare the focused pane and persisted state. |
| Focus previous pane | alt+meta+arrowleft | view | Invoke `focus-prev-pane` from the native action list and its assigned chord. Compare the focused pane and persisted state. |
| Focus next pane | alt+meta+arrowright | view | Invoke `focus-next-pane` from the native action list and its assigned chord. Compare the focused pane and persisted state. |
| Move pane left | alt+shift+meta+arrowleft | view | Invoke `move-pane-left` from the native action list and its assigned chord. Compare the focused pane and persisted state. |
| Move pane right | alt+shift+meta+arrowright | view | Invoke `move-pane-right` from the native action list and its assigned chord. Compare the focused pane and persisted state. |
| Widen pane | ctrl+meta+arrowright | view | Invoke `widen-pane` from the native action list and its assigned chord. Compare the focused pane and persisted state. |
| Narrow pane | ctrl+meta+arrowleft | view | Invoke `narrow-pane` from the native action list and its assigned chord. Compare the focused pane and persisted state. |
| Switch between side by side and one large pane | Unbound | view | Invoke `layout-shape` from the native action list and its assigned chord. Compare the focused pane and persisted state. |
| Make panes equal size | Unbound | view | Invoke `equal-widths` from the native action list and its assigned chord. Compare the focused pane and persisted state. |
| Back | meta+[ | view | Invoke `back` from the native action list and its assigned chord. Compare the focused pane and persisted state. |
| Forward | meta+] | view | Invoke `forward` from the native action list and its assigned chord. Compare the focused pane and persisted state. |
| Reload page | meta+r | view | Invoke `reload` from the native action list and its assigned chord. Compare the focused pane and persisted state. |
| Reload page, ignoring the cache | shift+meta+r | view | Invoke `hard-reload` from the native action list and its assigned chord. Compare the focused pane and persisted state. |
| Next service with unread | shift+meta+u | go | Invoke `next-unread` from the native action list and its assigned chord. Compare the focused pane and persisted state. |
| Previous service | ctrl+tab | go | Invoke `previous-service` from the native action list and its assigned chord. Compare the focused pane and persisted state. |
| Mark all as read | Unbound | go | Invoke `mark-all-read` from the native action list and its assigned chord. Compare the focused pane and persisted state. |
| Recent notifications and downloads… | shift+meta+j | go | Invoke `activity` from the native action list and its assigned chord. Compare the focused pane and persisted state. |
| Sleep background services | Unbound | view | Invoke `sleep-others` from the native action list and its assigned chord. Compare the focused pane and persisted state. |

## Configuration

| Portable preference or local override | Native acceptance |
| --- | --- |
| `appearance.railPosition` | Import the value, change it in Settings, restart and exercise the associated behavior. |
| `appearance.railSize` | Import the value, change it in Settings, restart and exercise the associated behavior. |
| `appearance.compactRail` | Import the value, change it in Settings, restart and exercise the associated behavior. |
| `appearance.theme` | Import the value, change it in Settings, restart and exercise the associated behavior. |
| `appearance.density` | Import the value, change it in Settings, restart and exercise the associated behavior. |
| `appearance.gutter` | Import the value, change it in Settings, restart and exercise the associated behavior. |
| `appearance.showLabels` | Import the value, change it in Settings, restart and exercise the associated behavior. |
| `appearance.showTrayIcon` | Import the value, change it in Settings, restart and exercise the associated behavior. |
| `appearance.paneHeaders` | Import the value, change it in Settings, restart and exercise the associated behavior. |
| `behaviour.globalShortcut` | Import the value, change it in Settings, restart and exercise the associated behavior. |
| `behaviour.hibernateAfterMinutes` | Import the value, change it in Settings, restart and exercise the associated behavior. |
| `behaviour.maxCachedServices` | Import the value, change it in Settings, restart and exercise the associated behavior. |
| `behaviour.launchAtLogin` | Import the value, change it in Settings, restart and exercise the associated behavior. |
| `behaviour.relaunchOnCrash` | Import the value, change it in Settings, restart and exercise the associated behavior. |
| `behaviour.closeToTray` | Import the value, change it in Settings, restart and exercise the associated behavior. |
| `behaviour.keepAllRunning` | Import the value, change it in Settings, restart and exercise the associated behavior. |
| `behaviour.routeLinks` | Import the value, change it in Settings, restart and exercise the associated behavior. |
| `behaviour.mailtoServiceId` | Import the value, change it in Settings, restart and exercise the associated behavior. |
| `behaviour.confirmQuit` | Import the value, change it in Settings, restart and exercise the associated behavior. |
| `behaviour.defaultZoom` | Import the value, change it in Settings, restart and exercise the associated behavior. |
| `behaviour.spellcheckLanguages` | Import the value, change it in Settings, restart and exercise the associated behavior. |
| `notifications.enabled` | Import the value, change it in Settings, restart and exercise the associated behavior. |
| `notifications.sound` | Import the value, change it in Settings, restart and exercise the associated behavior. |
| `notifications.dnd` | Import the value, change it in Settings, restart and exercise the associated behavior. |
| `notifications.dndUntil` | Import the value, change it in Settings, restart and exercise the associated behavior. |
| `notifications.push` | Import the value, change it in Settings, restart and exercise the associated behavior. |
| `notifications.firebase.projectId` | Import the value, change it in Settings, restart and exercise the associated behavior. |
| `notifications.firebase.appId` | Import the value, change it in Settings, restart and exercise the associated behavior. |
| `notifications.firebase.apiKey` | Import the value, change it in Settings, restart and exercise the associated behavior. |
| `notifications.firebase.messagingSenderId` | Import the value, change it in Settings, restart and exercise the associated behavior. |
| `network.proxy.mode` | Import the value, change it in Settings, restart and exercise the associated behavior. |
| `network.proxy.host` | Import the value, change it in Settings, restart and exercise the associated behavior. |
| `network.proxy.port` | Import the value, change it in Settings, restart and exercise the associated behavior. |
| `network.blockAds` | Import the value, change it in Settings, restart and exercise the associated behavior. |
| `sync.repoPath` | Import the value, change it in Settings, restart and exercise the associated behavior. |
| `sync.allowPublicRepo` | Import the value, change it in Settings, restart and exercise the associated behavior. |
| `downloads.folder` | Import the value, change it in Settings, restart and exercise the associated behavior. |
| `downloads.askWhereToSave` | Import the value, change it in Settings, restart and exercise the associated behavior. |
| `downloads.openOnComplete` | Import the value, change it in Settings, restart and exercise the associated behavior. |
| `downloads.notify` | Import the value, change it in Settings, restart and exercise the associated behavior. |

## Command inventory

The table groups behavior by operation. Exercise each through its originating control with two accounts and a populated workspace. Check focus, persistence and errors against the intended Mac behavior.

| Command | Native implementation or review location | Acceptance scenario |
| --- | --- | --- |
| `focus-service` | Lab.swift, NativeCommands.swift and WorkspaceSettings.swift | Invoke the originating control, check its target and dismiss it from the keyboard. |
| `open-in-new-pane` | WorkspaceGrid.swift and layout.rs | Use four panes. Compare order, focus and both divider proportions. Undo or reopen where available. |
| `focus-pane` | WorkspaceGrid.swift and layout.rs | Use four panes. Compare order, focus and both divider proportions. Undo or reopen where available. |
| `close-pane` | WorkspaceGrid.swift and layout.rs | Use four panes. Compare order, focus and both divider proportions. Undo or reopen where available. |
| `split` | WorkspaceGrid.swift and layout.rs | Use four panes. Compare order, focus and both divider proportions. Undo or reopen where available. |
| `cycle-pane` | WorkspaceGrid.swift and layout.rs | Use four panes. Compare order, focus and both divider proportions. Undo or reopen where available. |
| `set-workspace` | Lab.swift, WorkspaceSettings.swift and workspace_edit.rs | Use a populated workspace. Exercise the rail or Settings, verify membership and order, then reopen. |
| `navigate` | NativeCommands.swift, ChromiumPane.swift and Chromium.mm | Invoke the operation on the second account pane. Repeat with a pop-out and after wake. |
| `open-palette` | Lab.swift, NativeCommands.swift and WorkspaceSettings.swift | Invoke the originating control, check its target and dismiss it from the keyboard. |
| `open-shortcuts` | NativeCommands.swift and WorkspaceSettings.swift | Rebind an action, restart and check both the new chord and a site-owned chord. |
| `set-dnd` | Lifecycle.swift, Lab.swift and ConnectorProbe.swift | Compare banner, count, Activity, Dock and status item before and after marking a service read. |
| `mute-service` | Lifecycle.swift, Lab.swift and ConnectorProbe.swift | Compare banner, count, Activity, Dock and status item before and after marking a service read. |
| `mark-read` | Lifecycle.swift, Lab.swift and ConnectorProbe.swift | Compare banner, count, Activity, Dock and status item before and after marking a service read. |
| `mark-all-read` | Lifecycle.swift, Lab.swift and ConnectorProbe.swift | Compare banner, count, Activity, Dock and status item before and after marking a service read. |
| `open-activity` | Lifecycle.swift, Lab.swift and ConnectorProbe.swift | Compare banner, count, Activity, Dock and status item before and after marking a service read. |
| `open-inbox` | ChatsView.swift and Lab.swift | Open Chats, select a conversation, type a draft, return to the workspace and reopen. |
| `close-inbox` | ChatsView.swift and Lab.swift | Open Chats, select a conversation, type a draft, return to the workspace and reopen. |
| `drag-split` | WorkspaceGrid.swift and layout.rs | Use four panes. Compare order, focus and both divider proportions. Undo or reopen where available. |
| `drag-row-split` | WorkspaceGrid.swift and layout.rs | Use four panes. Compare order, focus and both divider proportions. Undo or reopen where available. |
| `resize-pane` | WorkspaceGrid.swift and layout.rs | Use four panes. Compare order, focus and both divider proportions. Undo or reopen where available. |
| `end-split` | WorkspaceGrid.swift and layout.rs | Use four panes. Compare order, focus and both divider proportions. Undo or reopen where available. |
| `reset-splits` | WorkspaceGrid.swift and layout.rs | Use four panes. Compare order, focus and both divider proportions. Undo or reopen where available. |
| `toggle-layout-shape` | WorkspaceGrid.swift and layout.rs | Use four panes. Compare order, focus and both divider proportions. Undo or reopen where available. |
| `move-pane` | WorkspaceGrid.swift and layout.rs | Use four panes. Compare order, focus and both divider proportions. Undo or reopen where available. |
| `reopen-pane` | WorkspaceGrid.swift and layout.rs | Use four panes. Compare order, focus and both divider proportions. Undo or reopen where available. |
| `set-account-adblock` | ServiceSettings.swift, WorkspaceSettings.swift and workspace_edit.rs | Change one of two similarly named connections and verify which settings and website login are shared. |
| `clear-account-cache` | Profile.swift and WorkspaceSettings.swift | Use a disposable account, exercise the file chooser or confirmation, and inspect only that account after restart. |
| `focus-next-unread` | Lifecycle.swift, Lab.swift and ConnectorProbe.swift | Compare banner, count, Activity, Dock and status item before and after marking a service read. |
| `focus-previous-service` | Lab.swift, NativeCommands.swift and WorkspaceSettings.swift | Invoke the originating control, check its target and dismiss it from the keyboard. |
| `reveal` | Downloads.swift, WorkspaceSettings.swift and installer/Install.swift | Select a local fixture, confirm the intended Finder location or selected scheme handler, and restore the prior choice. |
| `make-default-mail-app` | Downloads.swift, WorkspaceSettings.swift and installer/Install.swift | Select a local fixture, confirm the intended Finder location or selected scheme handler, and restore the prior choice. |
| `pop-out-service` | NativeCommands.swift, ChromiumPane.swift and Chromium.mm | Invoke the operation on the second account pane. Repeat with a pop-out and after wake. |
| `duplicate-service` | ServiceSettings.swift, WorkspaceSettings.swift and workspace_edit.rs | Change one of two similarly named connections and verify which settings and website login are shared. |
| `choose-service-icon` | Profile.swift and WorkspaceSettings.swift | Use a disposable account, exercise the file chooser or confirmation, and inspect only that account after restart. |
| `reset-service-icon` | Profile.swift and WorkspaceSettings.swift | Use a disposable account, exercise the file chooser or confirmation, and inspect only that account after restart. |
| `toggle-maximise-pane` | WorkspaceGrid.swift and layout.rs | Use four panes. Compare order, focus and both divider proportions. Undo or reopen where available. |
| `reveal-download` | Downloads.swift, WorkspaceSettings.swift and installer/Install.swift | Select a local fixture, confirm the intended Finder location or selected scheme handler, and restore the prior choice. |
| `choose-folder` | Downloads.swift, WorkspaceSettings.swift and installer/Install.swift | Select a local fixture, confirm the intended Finder location or selected scheme handler, and restore the prior choice. |
| `move-to-workspace` | Lab.swift, WorkspaceSettings.swift and workspace_edit.rs | Use a populated workspace. Exercise the rail or Settings, verify membership and order, then reopen. |
| `open-connections` | Lab.swift, NativeCommands.swift and WorkspaceSettings.swift | Invoke the originating control, check its target and dismiss it from the keyboard. |
| `close-overlay` | Lab.swift, NativeCommands.swift and WorkspaceSettings.swift | Invoke the originating control, check its target and dismiss it from the keyboard. |
| `add-service` | ServiceSettings.swift, WorkspaceSettings.swift and workspace_edit.rs | Change one of two similarly named connections and verify which settings and website login are shared. |
| `add-custom-service` | ServiceSettings.swift, WorkspaceSettings.swift and workspace_edit.rs | Change one of two similarly named connections and verify which settings and website login are shared. |
| `rename-service` | ServiceSettings.swift, WorkspaceSettings.swift and workspace_edit.rs | Change one of two similarly named connections and verify which settings and website login are shared. |
| `begin-rename-service` | WorkspaceGrid.swift and layout.rs | Use four panes. Compare order, focus and both divider proportions. Undo or reopen where available. |
| `begin-rename-folder` | WorkspaceGrid.swift and layout.rs | Use four panes. Compare order, focus and both divider proportions. Undo or reopen where available. |
| `remove-service` | ServiceSettings.swift, WorkspaceSettings.swift and workspace_edit.rs | Change one of two similarly named connections and verify which settings and website login are shared. |
| `rename-account` | ServiceSettings.swift, WorkspaceSettings.swift and workspace_edit.rs | Change one of two similarly named connections and verify which settings and website login are shared. |
| `sign-out-account` | Profile.swift and WorkspaceSettings.swift | Use a disposable account, exercise the file chooser or confirmation, and inspect only that account after restart. |
| `open-settings` | Lab.swift, NativeCommands.swift and WorkspaceSettings.swift | Invoke the originating control, check its target and dismiss it from the keyboard. |
| `set-preference` | Lab.swift, NativeCommands.swift and WorkspaceSettings.swift | Invoke the originating control, check its target and dismiss it from the keyboard. |
| `create-workspace` | Lab.swift, WorkspaceSettings.swift and workspace_edit.rs | Use a populated workspace. Exercise the rail or Settings, verify membership and order, then reopen. |
| `rename-workspace` | Lab.swift, WorkspaceSettings.swift and workspace_edit.rs | Use a populated workspace. Exercise the rail or Settings, verify membership and order, then reopen. |
| `delete-workspace` | Lab.swift, WorkspaceSettings.swift and workspace_edit.rs | Use a populated workspace. Exercise the rail or Settings, verify membership and order, then reopen. |
| `reorder-workspaces` | Lab.swift, WorkspaceSettings.swift and workspace_edit.rs | Use a populated workspace. Exercise the rail or Settings, verify membership and order, then reopen. |
| `purge-orphan-partitions` | Profile.swift and WorkspaceSettings.swift | Use a disposable account, exercise the file chooser or confirmation, and inspect only that account after restart. |
| `reveal-path` | Downloads.swift, WorkspaceSettings.swift and installer/Install.swift | Select a local fixture, confirm the intended Finder location or selected scheme handler, and restore the prior choice. |
| `sync-now` | ConfigSync.swift | Change both copies of a private fixture clone, resolve the conflict and repeat after a failed push. |
| `resolve-sync` | ConfigSync.swift | Change both copies of a private fixture clone, resolve the conflict and repeat after a failed push. |
| `reset-preferences` | Lab.swift, NativeCommands.swift and WorkspaceSettings.swift | Invoke the originating control, check its target and dismiss it from the keyboard. |
| `open-find` | NativeCommands.swift, ChromiumPane.swift and Chromium.mm | Invoke the operation on the second account pane. Repeat with a pop-out and after wake. |
| `close-find` | NativeCommands.swift, ChromiumPane.swift and Chromium.mm | Invoke the operation on the second account pane. Repeat with a pop-out and after wake. |
| `find` | NativeCommands.swift, ChromiumPane.swift and Chromium.mm | Invoke the operation on the second account pane. Repeat with a pop-out and after wake. |
| `zoom` | NativeCommands.swift, ChromiumPane.swift and Chromium.mm | Invoke the operation on the second account pane. Repeat with a pop-out and after wake. |
| `print` | NativeCommands.swift, ChromiumPane.swift and Chromium.mm | Invoke the operation on the second account pane. Repeat with a pop-out and after wake. |
| `reload-service` | NativeCommands.swift, ChromiumPane.swift and Chromium.mm | Invoke the operation on the second account pane. Repeat with a pop-out and after wake. |
| `meeting-control` | Lab.swift, ChromiumPane.swift and PageInspection.inc | Use two signed-in accounts. Confirm the requested call or conversation belongs to the named service. |
| `open-conversation` | Lab.swift, ChromiumPane.swift and PageInspection.inc | Use two signed-in accounts. Confirm the requested call or conversation belongs to the named service. |
| `sleep-service` | NativeCommands.swift, ChromiumPane.swift and Chromium.mm | Invoke the operation on the second account pane. Repeat with a pop-out and after wake. |
| `show-service-menu` | Lab.swift, WorkspaceSettings.swift and workspace_edit.rs | Use a populated workspace. Exercise the rail or Settings, verify membership and order, then reopen. |
| `show-rail-menu` | Lab.swift, WorkspaceSettings.swift and workspace_edit.rs | Use a populated workspace. Exercise the rail or Settings, verify membership and order, then reopen. |
| `show-workspace-menu` | Lab.swift, WorkspaceSettings.swift and workspace_edit.rs | Use a populated workspace. Exercise the rail or Settings, verify membership and order, then reopen. |
| `create-folder` | Lab.swift, WorkspaceSettings.swift and workspace_edit.rs | Use a populated workspace. Exercise the rail or Settings, verify membership and order, then reopen. |
| `rename-folder` | Lab.swift, WorkspaceSettings.swift and workspace_edit.rs | Use a populated workspace. Exercise the rail or Settings, verify membership and order, then reopen. |
| `delete-folder` | Lab.swift, WorkspaceSettings.swift and workspace_edit.rs | Use a populated workspace. Exercise the rail or Settings, verify membership and order, then reopen. |
| `toggle-folder` | Lab.swift, WorkspaceSettings.swift and workspace_edit.rs | Use a populated workspace. Exercise the rail or Settings, verify membership and order, then reopen. |
| `move-to-folder` | Lab.swift, WorkspaceSettings.swift and workspace_edit.rs | Use a populated workspace. Exercise the rail or Settings, verify membership and order, then reopen. |
| `move-item` | Lab.swift, WorkspaceSettings.swift and workspace_edit.rs | Use a populated workspace. Exercise the rail or Settings, verify membership and order, then reopen. |
| `begin-tile-drag` | WorkspaceGrid.swift and layout.rs | Use four panes. Compare order, focus and both divider proportions. Undo or reopen where available. |
| `begin-pane-drag` | WorkspaceGrid.swift and layout.rs | Use four panes. Compare order, focus and both divider proportions. Undo or reopen where available. |
| `drag-tile-to` | WorkspaceGrid.swift and layout.rs | Use four panes. Compare order, focus and both divider proportions. Undo or reopen where available. |
| `drop-tile` | WorkspaceGrid.swift and layout.rs | Use four panes. Compare order, focus and both divider proportions. Undo or reopen where available. |
| `cancel-tile-drag` | WorkspaceGrid.swift and layout.rs | Use four panes. Compare order, focus and both divider proportions. Undo or reopen where available. |
| `toggle-rail` | Lab.swift, WorkspaceSettings.swift and workspace_edit.rs | Use a populated workspace. Exercise the rail or Settings, verify membership and order, then reopen. |
| `rebind` | NativeCommands.swift and WorkspaceSettings.swift | Rebind an action, restart and check both the new chord and a site-owned chord. |
| `show-folder-menu` | Lab.swift, WorkspaceSettings.swift and workspace_edit.rs | Use a populated workspace. Exercise the rail or Settings, verify membership and order, then reopen. |
| `sleep-others` | NativeCommands.swift, ChromiumPane.swift and Chromium.mm | Invoke the operation on the second account pane. Repeat with a pop-out and after wake. |
| `show-window` | Lab.swift, NativeCommands.swift and WorkspaceSettings.swift | Invoke the originating control, check its target and dismiss it from the keyboard. |
| `export-config` | Profile.swift and WorkspaceSettings.swift | Use a disposable account, exercise the file chooser or confirmation, and inspect only that account after restart. |
| `import-config` | Profile.swift and WorkspaceSettings.swift | Use a disposable account, exercise the file chooser or confirmation, and inspect only that account after restart. |
| `update-service` | ServiceSettings.swift, WorkspaceSettings.swift and workspace_edit.rs | Change one of two similarly named connections and verify which settings and website login are shared. |

## External controls

ControlSocket.swift validates same-user clients and Lab.swift handles the allowlisted commands. Open the private socket, read the initial state, invoke each operation with a valid target and repeat with an invalid target. Verify errors and subsequent state updates.

- `focus-service`
- `open-in-new-pane`
- `set-workspace`
- `set-dnd`
- `mute-service`
- `mark-read`
- `mark-all-read`
- `focus-next-unread`
- `focus-previous-service`
- `toggle-maximise-pane`
- `split`
- `cycle-pane`
- `reopen-pane`
- `reload-service`
- `sleep-service`
- `open-palette`
- `open-activity`
- `show-window`
- `meeting-control`
- `open-conversation`

## URLs and command line

automation.rs resolves the following verbs. HangarApp.swift forwards command-line requests to a running workspace and Lab.swift applies each intent. Exercise each on cold launch and with the app running.

| URL | CLI | Expected result |
| --- | --- | --- |
| hangar://show | Direct URL | Show the workspace window. |
| hangar://open/ID?pane=new | --open ID --new-pane | Open the selected connection in a new pane. |
| hangar://workspace/NAME | --workspace NAME | Restore the named workspace and its focused pane. |
| hangar://dnd/on?for=15 | --dnd on --for 15 | Count quietly for 15 minutes. Verify off and tomorrow as well. |
| hangar://mute/ID?for=15 | --mute ID --for 15 | Mute the named service until the requested time. |
| hangar://unmute/ID | --unmute ID | Restore its prior notification level. |
| hangar://read/ID | --mark-read ID | Clear the selected count. Repeat for all. |
| mailto:address | System URL handler | Open the selected mail service with recipient, subject and body. |

## Mac entry points

Exercise AppKit About, Services, Hide, Hide Others, Show All, Quit, Undo, Redo, Cut, Copy, Paste, Paste and Match Style, Select All, Minimise, Zoom and Bring All to Front. Test Go service and workspace positions, Show Hangar after closing a window, Dock unread items and Do Not Disturb. The host entry points are HangarApp.swift, NativeCommands.swift, Lifecycle.swift and MacIntegration.swift.
