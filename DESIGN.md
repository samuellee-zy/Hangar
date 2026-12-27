---
name: Hangar
description: Native macOS workspace for switching between web apps and accounts.
colors:
  selection-light: "#536914"
  selection-dark: "#BAEC47"
  selection-high-light: "#354908"
  selection-high-dark: "#D6FF70"
  workspace-light: "#F5F3EE"
  workspace-dark: "#202022"
  panel-light: "#FBFAF6"
  panel-dark: "#29292B"
  detail-light: "#474740"
  detail-dark: "#CECEC7"
  detail-high-light: "#20201D"
  detail-high-dark: "#F2F2ED"
  divider-light: "#DAD7CE"
  divider-dark: "#343436"
  divider-high-light: "#8B887F"
  divider-high-dark: "#747477"
  report-warning-light: "#913C08"
  report-warning-dark: "#FFB575"
typography:
  sheet-title:
    fontFamily: system-ui
    fontWeight: 600
  service:
    fontFamily: system-ui
    fontWeight: 500
  account:
    fontFamily: system-ui
rounded:
  result: "5px"
  find-field: "3px"
spacing:
  result-inset: "8px"
  sheet-header-inset: "12px"
components:
  rail-row:
    typography: "{typography.service}"
    height: "40px"
  rail-row-compact:
    height: "40px"
  switcher-result:
    rounded: "{rounded.result}"
    height: "32px"
    padding: "0 8px"
  pane-header:
    backgroundColor: "{colors.panel-light}"
    height: "34px"
  pane-header-stacked:
    backgroundColor: "{colors.panel-light}"
    height: "52px"
  find-field:
    padding: "4px"
    rounded: "{rounded.find-field}"
---

# Hangar native workspace

## Overview

Give the web app most of the window. Someone looking for work Gmail should recognize both the service and its account before opening it. Keep the sidebar stable, use a single accent for selection, and let the page accept the next keystroke. [Product brief](PRODUCT.md)

The approved plan calls for testing this account-labelled sidebar and global switcher against the current workspace and a recents-led alternative. The values below describe the native candidate. Human task times, wrong-account activations, compact account recognition and VoiceOver use still need to be measured before choosing a workspace model. [Comparison tasks and protocol](docs/native/switching-baseline.md)

## Colors

In the [connection report](docs/native/connection-results.html), warm brown in light mode and apricot in dark mode draw attention to a trial build, a verification request, a limited service or an HTTP refusal. Keep the explanation or status code visible so the meaning survives grayscale and high contrast.

The workspace and toolbar share a warm neutral surface. Pane headers use the panel color. A solid olive mark in light appearance or lime mark in dark appearance identifies the selected connection and active pane. The detail color identifies account names beside a service name, account captions in the expanded sidebar, and workspace names and section headings in the switcher. Increased Contrast changes the detail, selection and divider colors. Service artwork retains its own colors. [Workspace palette](native/mac/Sources/WorkspaceStyle.swift) · [Switcher captions](native/mac/Sources/ConnectionSwitcher.swift)

These contrast ratios use the relative luminance of opaque sRGB foreground and background tokens. The switcher adds a translucent highlight beneath the selected result. In the rendered switcher, small account labels measured 6.87∶1 in ordinary light and 11.94∶1 with Increase Contrast. Workspace captions measured 5.80∶1 and 9.83∶1 respectively. [Color definitions and roles](native/mac/Sources/WorkspaceStyle.swift)

| Appearance | Detail on workspace | Detail on panel | Selection on workspace | Selection on panel | Divider on workspace | Divider on panel |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| Light | 8.44∶1 | 8.96∶1 | 5.57∶1 | 5.92∶1 | 1.30∶1 | 1.38∶1 |
| Dark | 10.28∶1 | 9.18∶1 | 11.75∶1 | 10.49∶1 | 1.31∶1 | 1.17∶1 |
| Increased Contrast, light | 14.73∶1 | 15.64∶1 | 8.98∶1 | 9.54∶1 | 3.20∶1 | 3.39∶1 |
| Increased Contrast, dark | 14.48∶1 | 12.93∶1 | 14.25∶1 | 12.72∶1 | 3.49∶1 | 3.12∶1 |

## Typography

Use macOS system text styles. A connection title reads **Gmail · Work** on one line, with a medium-weight service name and the account in the detail color. An expanded sidebar row puts the account on a second line in caption style. A compact vertical row uses a 10 pt medium label under the icon. Switcher section labels use semibold caption. Sheet titles use semibold title2. [Connection title](native/mac/Sources/WorkspaceStyle.swift) · [Sidebar rows](native/mac/Sources/WorkspaceRailButton.swift) · [Switcher sections](native/mac/Sources/ConnectionSwitcher.swift)

## Layout

The expanded vertical sidebar defaults to 190 pt. Its compact strip is 52 pt. Vertical connection rows are 40 pt high at comfortable density and 34 pt at compact density. A one-pane workspace can place navigation in the window toolbar. Multiple visible panes each get an account header and share adjustable gutters, 6 pt by default. In the portable frontmatter, one CSS pixel represents one native layout point. [Workspace layout](native/mac/Sources/Lab.swift) · [Sidebar sizing](native/mac/Sources/WorkspaceSidebarLayout.swift) · [Pane geometry](native/mac/Sources/WorkspaceGrid.swift)

Each pane header responds to its own width. Below 320 pt it moves secondary actions into the menu. Below 205 pt a pane with siblings has a 52 pt header that stacks the service icon and account above the actions. The account name yields to a short mark when space is tight. Hovering over the identity reveals the full service and account. The lower row retains Back at widths of 96 pt or more and the actions menu at 52 pt or more. [Pane header](native/mac/Sources/Lab.swift)

## Elevation & Depth

Use a one-point divider between the panel and its content. The switcher and account form use native sheet presentation. The switcher marks its highlighted row with a 14% selection tint and a visible Return glyph. The stronger solid accent remains available for the active pane. [Surface modifiers](native/mac/Sources/WorkspaceStyle.swift) · [Switcher row](native/mac/Sources/ConnectionSwitcher.swift)

## Shapes

The active pane has a 3 × 14 pt vertical mark beside its title. A vertical sidebar uses a 3 × 18 pt mark on the page-facing edge. A horizontal bar puts a 3 pt underline below the service icon. The switcher uses gently rounded selection rectangles. The in-page Find field draws a two-point ring with the system keyboard focus indicator color when focused. [Workspace shapes](native/mac/Sources/WorkspaceStyle.swift) · [Sidebar marks](native/mac/Sources/WorkspaceSidebarLayout.swift)

## Components

- **Sidebar.** In the compact sidebar, connections sharing an icon show their account name when it fits. The fallback uses the initial or final numeric word when it distinguishes accounts. If marks collide, each account gets an ordinal. For two different accounts both named Work, the compact labels can read “Work (1)” and “Work (2)”, shortening to “1” and “2”. Connections sharing the same login keep the same mark. The sidebar button and pane identity expose the full, disambiguated name in their tooltip and accessibility label. The switcher includes that name and the workspace in the result’s accessibility label. [Account marks](native/mac/Sources/WorkspaceStyle.swift) · [Sidebar and pane header](native/mac/Sources/Lab.swift) · [Switcher rows](native/mac/Sources/ConnectionSwitcher.swift)
- **Connection switcher.** An empty query prioritizes recently used connections. Search accepts service, account and workspace words across workspaces. Each connection row names the account and destination workspace. Up and Down move the highlight while the query retains its insertion point. Return opens the highlighted result after the sheet closes. Escape asks the app to restore the initiating responder, with the active page as a fallback. Marked text takes precedence during input-method composition. [Switcher](native/mac/Sources/ConnectionSwitcher.swift) · [Focus restoration](native/mac/Sources/Lab.swift)
- **Pane movement.** Ordinary connection changes are immediate. Rearranging panes can animate their frames over 220 ms with ease-in/out. The sidebar extent changes over 200 ms and its selection mark moves over 160 ms. Each path reads Reduce Motion. The pane grid settles an in-flight transition when the preference turns on. [Pane motion](native/mac/Sources/WorkspaceMotion.swift) · [Pane grid](native/mac/Sources/WorkspaceGrid.swift) · [Sidebar motion](native/mac/Sources/WorkspaceSidebarLayout.swift)
- **Add connection.** Keep Add visible outside the scrolling list on each sidebar edge. In the switcher, an exact match for a missing app opens the [connection sheet](native/mac/Sources/AddConnectionForm.swift) for review. The sheet pairs searchable apps with the selected service’s login choices. Keep the workspace name and the destination host visible. Ask explicitly before sharing a login, and show the services associated with it. Mark inactive profiles saved on this Mac. A previously detached starter profile requires review before opening. When the same connection is already present, offer to open it. Keep the app selection, entered name and address intact when validation fails.

The automated keyboard fixture exercised search, Return, Escape and typing at the restored caret. The code requests announcements for the highlighted result and workspace when VoiceOver is enabled, and for the pane position, service and account after a pane change. A hands-on VoiceOver pass still needs to check spoken order, interruptions, distinguishing same-name accounts and returning to the draft. [Keyboard fixture results](docs/native/switching-baseline.md) · [Result announcements](native/mac/Sources/ConnectionSwitcher.swift) · [Pane announcements](native/mac/Sources/Lab.swift)

## Do's and Don'ts

- Do keep the service and account together wherever the same service can open different logins.
- Do reserve pane movement for changes in spatial arrangement.
- Don't choose a provider login on the user's behalf.
- Don't use a service icon alone to distinguish two accounts.
