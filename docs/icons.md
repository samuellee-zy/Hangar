# App and connection icons

## Mac app icon

[make-icon.swift](../scripts/make-icon.swift) draws the sidebar and split panes using Core Graphics. The drawing uses a 1024-point coordinate system and includes its own rounded edges. Each of the five standard sizes is rendered at 1× and 2×. [make-icon.sh](../scripts/make-icon.sh) compiles the ten images with Apple’s `iconutil`.

Run `npm run icon` to regenerate `native/.build/Hangar.icns`. A candidate, fixture, local release or distribution build also runs this when the icon is missing or either source file changes. The packaged icon is `Hangar.app/Contents/Resources/Hangar.icns`.

## Website icons

The catalog names SVG slugs under [assets/icons](../assets/icons). The Mac build copies these files and their [upstream notice](../assets/icons/NOTICE) into `Contents/Resources/icons`. Entries without a logo use initials. The app can display these without contacting an external logo service.

To update a brand icon, edit [the catalog](../src/shared/catalog.ts), run `npm run icons` and review the SVG and notice changes. This maintenance command contacts the upstream provider. Run `npm run check` to verify referenced slugs.

## Local images

In connection settings, choose a PNG, JPEG or TIFF. [Profile.swift](../native/mac/Sources/Profile.swift) saves a PNG by content digest under the Mac profile and records the reference in the workspace. Resetting the icon removes the connection’s override.
