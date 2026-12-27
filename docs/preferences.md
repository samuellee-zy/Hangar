# Mac settings

Open **Settings** with **⌘,**. Search by setting, app, site or account name. [WorkspaceSettings.swift](../native/mac/Sources/WorkspaceSettings.swift) defines the panels and [ServiceSettings.swift](../native/mac/Sources/ServiceSettings.swift) defines the connection editor.

| Section | What to change |
| --- | --- |
| Appearance | Rail location, density, compact labels, pane headers, theme and menu bar item |
| Workspaces | Switch, rename and organize workspaces and folders. Import or export a workspace copy. |
| Connections | Add and open websites, review saved logins and page errors, manage individual accounts and [message access](inbox.md). |
| Notifications | App permission, sound, scheduled Do Not Disturb, per-connection levels and [Web Push](push.md) |
| Shortcuts | Assign the global summon key or [change app shortcuts](keyboard.md). |
| Advanced | Cache size, sleep interval, link routing, launch and quit behavior, mail service, proxy, zoom, blocking and profile maintenance |

## Which setting affects which account?

A connection has its own name, sleep policy, notification choice, shortcut passthrough and optional site customizations. A login can be shared by compatible apps. Check the account label before signing out or clearing website data. Review any custom script before giving it access to a signed-in page.

[Saved logins](connections.md#google-profiles) stay on this Mac. **Clean unused website stores…** schedules unused data for removal on restart. The cleanup excludes active connections and retained profiles.

## Background behavior

**Keep running when the workspace window closes** controls what happens when the window closes. **Launch at login** configures the installed app at `/Applications/Hangar.app`. **Relaunch after crash** requires launch at login. Changes take effect at the next login.

**Route links to configured services** can open supported direct links in the workspace. Hangar considers the target account. Files, forms, external websites and new tabs generally open in the default browser.

[Config sync](sync.md) and file export have different scopes. Neither transfers a live sign-in to another Mac.
