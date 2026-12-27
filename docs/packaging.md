# Packaging Hangar for Mac

Use the [Mac guide](../native/README.md) for prerequisites, account safety and recovery. Build from the repository root. The build compiles Swift and Rust, embeds the pinned Chromium framework and its helpers, builds the Go connector and renders the icon with macOS tools.

| Command | Artifact and use |
| --- | --- |
| `npm run build` | Ad hoc engineering candidate. Omits URL handler registration. |
| `native/build.sh --fixture` | Optimized test app with a disposable home, test Keychain and public-page diagnostics. |
| `npm run build:release` | Locally signed Hangar and matching installer for the signing Mac. |
| `native/distribute.sh` | Developer ID release, Apple notarization, verification, archive and cask preparation. Requires configured credentials and a release decision. |

The first and third commands use `native/.build` by default. Set `HANGAR_NATIVE_APP_DIR` to separate candidates from local releases. Keep the installer that came with each signed build. Build scripts stage outputs before publication and never update `/Applications` by themselves.

## Personal Mac

A paid membership is optional for local testing. If you need a stable identity for signed local updates and already have **Hangar Local**, reuse that certificate. For first-time setup only, `npm run cert:local` creates a private signing identity in the login Keychain and asks macOS to trust it for code signing. Do not recreate the key for every build.

A first installation uses `hangar-install install` with a matching signed app. It refuses to overwrite an installed app. Use `update` for a managed installation. Save drafts, quit Hangar and use `--backup-profile` before browser changes. A protected rollback uses `rollback-native --restore-profile`. The [installer](../native/installer/Install.swift) verifies signatures and hashes, and [profile recovery](../native/installer/ProfileRecovery.swift) retains the newer profile separately. Keep recovery directories private.

## Distribution

The current browser pin is a beta. Review the [release gates](native/release-readiness.md) before publishing. The [distribution script](../native/distribute.sh) needs a Developer ID Application identity and a notarytool Keychain profile. It checks Apple's result before generating a versioned zip, digest and Homebrew cask. It does not publish the artifacts.

[Creating a tap](https://docs.brew.sh/How-to-Create-and-Maintain-a-Tap) is a Git repository operation. Shipping a trusted, notarized Mac build needs [Developer ID](https://developer.apple.com/help/account/certificates/create-developer-id-certificates/) and the Apple Developer Program. Check [Homebrew's cask requirements](https://docs.brew.sh/Acceptable-Casks) separately for submission to its public catalog.
