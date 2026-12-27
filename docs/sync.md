# Configuration sync

Sync is optional. It uses a local Git clone and a single file named `hangar.config.json`. Use a dedicated private repository you control. Account labels, service URLs, host lists, custom styles and workspace names can reveal sensitive information even after credential removal. Never sync your profile directory or recovery copies.

## Set up

1. Create or clone a private repository with an `origin` remote. Use its root directory. Configure Git authentication for fetch and push without interactive prompts.
2. Choose that clone in Hangar’s sync settings. Leave **Allow public config repository** off. The visibility check covers some hosts and cannot certify that every remote is private.
3. Choose **Sync now**. Check the destination and review the first configuration commit before configuring a second Mac.

## What travels

The Rust [configuration exporter](../native/core/src/workspace_edit.rs) includes account labels and identifiers, services, workspace membership and selected preferences. Sync excludes pane layouts, browser storage, saved login data, connector credentials, custom JavaScript, the Firebase project, local proxy and download settings, login items and the clone path. An explicit workspace file export can also contain pane layouts.

## Conflicts and recovery

[ConfigSync.swift](../native/mac/Sources/ConfigSync.swift) fetches from origin and fast-forwards the tracking branch. It compares the portable workspace and remote file with a local base for the current clone, origin and branch. A one-sided change travels to the other copy. If both changed, choose **Keep this Mac’s workspace** or **Keep repository workspace** after checking the differences. Changing either copy invalidates a pending conflict choice.

Resolve unrelated changes, a non-fast-forward branch or a missing upstream in the clone before retrying. Hangar confines its commit to the configuration file and checks outstanding commits before retrying a push. A synced account may still need to sign in locally.
