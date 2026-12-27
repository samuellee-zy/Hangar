# Hangar on macOS

Hangar has one shipping app. The [SwiftUI entry point](../native/mac/Sources/HangarApp.swift) starts the AppKit integration, opens a private Mac profile and hosts Chromium panes. The [build script](../native/build.sh) links the Rust library into the arm64 executable and embeds the browser and helper programs.

## From a search to a signed-in page

1. [ConnectionSwitcher](../native/mac/Sources/ConnectionSwitcher.swift) searches workspaces and the catalog. [AddConnectionForm](../native/mac/Sources/AddConnectionForm.swift) resolves aliases, an existing connection, an active or saved profile, or a new login.
2. [Workspace](../native/core/src/workspace.rs) checks the provider and address, assigns the account and browser store, and applies the layout transition. [Profile](../native/mac/Sources/Profile.swift) atomically saves the workspace and local icon references. A writer lock prevents two app instances from changing the same profile.
3. [Lab](../native/mac/Sources/Lab.swift) coordinates the window, sessions, menus and control socket. [WorkspaceGrid](../native/mac/Sources/WorkspaceGrid.swift) lays out up to four panes. [NativeAction](../native/mac/Sources/NativeAction.swift) defines the default shortcuts in Swift.
4. [ChromiumPane](../native/chromium/ChromiumPane.swift) and the [Objective-C++ bridge](../native/chromium/Chromium.mm) attach each web view to its assigned store. [Rust navigation policy](../native/core/src/browser.rs) uses frame, origin, gesture and destination information. [ConnectionHealth](../native/mac/Sources/ConnectionHealth.swift) separates a loaded document, a sign-in page and an error.

Gmail and Calendar can share a Google login by explicit choice. Separate accounts of the same service retain independent stores. A settings export carries configuration. Passwords, website cookies, connector credentials and saved login data stay on the Mac.

## What runs where

| Boundary | Responsibility |
| --- | --- |
| Mac host | Window lifecycle, permissions, native menus, Keychain, downloads, notifications, account selection and settings |
| Rust core via UniFFI | Workspace operations, navigation decisions, saved-login eligibility, persistence rules and message storage |
| Chromium Embedded Framework | Website rendering, website sign-in, isolated browser stores, media and page events |
| JavaScriptCore and page scripts | Filter rules, push data and bounded page observations |
| Go helper | WhatsApp linked-device operations with the selected SQLCipher library |

The website session and optional programmatic access have separate authorization paths. [OAuth](../native/mac/Sources/OAuth.swift) and [connector credentials](../native/mac/Sources/ConnectorCredentials.swift) handle optional grants. The host limits each grant to the selected account and granted operations. [WhatsAppHelper](../native/mac/Sources/WhatsAppHelper.swift) manages the bundled helper.

## Website verification and X video

The [navigation policy](../native/core/src/browser.rs) recognizes an HTTPS handoff from Google Accounts to a single Okta tenant in a Google connection. The host keeps the original request, form body and browser store. It can follow a return to Google Accounts or the legacy Workspace SAML endpoint. The exception grants no media permissions or site data from another profile. A redirect arriving before Google displays its first page uses the immediately preceding accepted HTTPS origin for the same browser. This temporary record ends when the document commits.

The [FastPass browser adapter](../native/chromium/OktaVerify.inc) tracks the exact Okta site and document that a Google sign-in reached. Only that site can ask for Chromium’s [loopback permission](https://developer.chrome.com/docs/modern-web-guidance/guides/security/local-network-access). It permits connections to local services on the Mac. General network permissions remain blocked. A user can reset the site’s loopback choice in the current account. A custom allowed web host cannot opt into these native actions.

A device challenge goes through a separate [native confirmation](../native/mac/Sources/OktaVerify.swift). The generic link router continues to reject the scheme. Hangar checks the committed source and frame ancestry, validates the device request shape and bounds its size. Navigation, closure or a changed profile invalidates pending consent. After consent it verifies the installed app’s bundle identifier, Apple signature and Okta team before asking [macOS to open the request in that specific application](https://developer.apple.com/documentation/appkit/nsworkspace/open(_:withapplicationat:configuration:completionhandler:)). Hangar neither records the challenge nor forwards it to a general scheme handler. The site still controls whether sign-in succeeds.

On built-in X pages the [response filter](../native/chromium/XVideo.inc) passes through selected timeline responses unchanged. It temporarily buffers up to four responses of at most 4 MiB each. A bounded background task extracts [media IDs, post IDs and approved MP4 variants](../native/mac/Sources/XVideoIndex.swift) from the JSON already sent to the page. It drops the response after parsing. The lookup keeps at most 100 posts in memory per view. Reload and disposal clear it. The filter excludes login requests, messages, other sites and subframes.

The [isolated reader](../native/chromium/x-video.mjs) offers a button for unsupported video. An explicit click in a visible X pane can start [AVKit playback](../native/mac/Sources/XVideoPlayer.swift). The player requests a progressive MP4 at `video.twimg.com` without exporting browser cookies or signed links. It does not use an external downloader. The Mac player uses system network settings, so the app prevents requests when the workspace has a different proxy selection.

## Build inputs

The [catalog](../src/shared/catalog.ts) supplies the picker and browser rules. Node projects it into `catalog.json` and [builds page probes](../native/chromium/page-plan.mjs). [Rolldown](../native/chromium/bundle-filters.mjs) bundles the filter engine and push codec. Swift and Core Graphics [draw the icon](../scripts/make-icon.swift). The [bundle check](../native/scripts/check-app.py) validates the host, helpers, resources, licenses and catalog before signing.

The portable TypeScript tests cover catalog data, DOM probes, unread and notification rules, push payloads and an experimental [connector broker](../src/connectors/broker.ts). The broker's [iOS simulator probe](../spikes/mobile-contract/probe.ts) is a separate experiment. The Mac app owns its own platform integrations.

## Verification

The [Mac checks](../native/check.sh) combine language-level tests with disposable workspaces, loopback sites and real window input. The fixture uses a separate bundle identifier and refuses a normal home directory. Daily builds exclude its page probe and mock Keychain. Live provider checks require a separate command. See [connection evidence](native/connection-readiness.md) and the [release checklist](native/release-readiness.md).
