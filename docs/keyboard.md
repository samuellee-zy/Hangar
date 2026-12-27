# Keyboard shortcuts

Open **Settings → Shortcuts** to review or change bindings. Hangar applies a user assignment before looking up the built-in default. A website can keep its own shortcuts. Review **Settings → Connections → Edit… → Use catalog shortcut passthrough** if a shortcut works in one pane and stays with the website in another.

For example, Slack and Notion use **⌘K** for their own search. With passthrough enabled, open **View → Command palette** to search across Hangar instead.

| Shortcut | Action |
| --- | --- |
| ⌘N | Add a connection |
| ⌘K | Find a connection or command across workspaces |
| ⌘, | Settings |
| ⌘/ | Keyboard shortcuts |
| ⇧⌘I | Chats |
| ⌘\\ | Open in Split View |
| ⌘W | Close pane |
| ⇧⌘T | Reopen or restore the previous layout |
| ⇧⌘Return | Maximise a pane or show all panes |
| ⌥⌘← / → | Focus the previous or next pane |
| ⇧⌥⌘← / → | Move a pane |
| ⌃⌘← / → | Make a pane narrower or wider |
| ⌃Tab | Previous service |
| ⇧⌘U | Next service with unread items |
| ⇧⌘J | Recent notifications and downloads |
| ⌘F | Find in the focused page |
| ⌘[ / ⌘] | Back / forward |
| ⌘R / ⇧⌘R | Reload / reload without the cache |
| ⌘= / ⌘− / ⌘0 | Zoom in / zoom out / actual size |
| ⌘P | Print |

The global summon shortcut is optional. If macOS reports that the selected combination is already in use, choose another one.

[NativeAction.swift](../native/mac/Sources/NativeAction.swift) defines the 31 standard actions. The release build also offers **Toggle Muse**. [NativeCommands.swift](../native/mac/Sources/NativeCommands.swift) handles dispatch, menu bindings and pop-out windows. [Manual checks](native/parity.md#menu-actions-and-shortcuts) include unbound actions.
