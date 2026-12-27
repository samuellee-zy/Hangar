# Web Push on Mac

An open web page may report notifications directly. A sleeping page can receive Web Push only if the site supports it, has permission, and has registered a usable subscription. A successful website login by itself is insufficient.

## Enable it

1. In **Settings → Notifications**, enable notifications. Choose **Enable macOS banners…** and check the system permission for Hangar.
2. Open **Firebase project**. Copy the project ID, app ID, API key and messaging sender ID from the web app configuration of your own project. Choose **Save project**. Keep these settings local. See [Firebase web configuration](https://firebase.google.com/docs/web/learn-more).
3. Enable **Receive Web Push while connections sleep**. Check the per-connection setting and unmute the account you want to test.
4. Open the website, allow notifications where appropriate and check the active subscription count in Settings. Test delivery to the selected account while awake, then asleep. Compare a real event with the provider before depending on background delivery.

## What Hangar does

[PushSettings](../native/push/PushSettings.swift) edits the project. [Coordinator](../native/push/Coordinator.swift) checks the profile, opt-in state, mute status and current connection before acting on a registration or message. [Registration](../native/push/Registration.swift) and [Receiver](../native/push/Receiver.swift) handle the provider wire protocol. [subscription.js](../native/push/subscription.js) runs in the browser. [wire.mjs](../native/push/wire.mjs) is bundled for JavaScriptCore and uses the portable [payload extractor](../src/core/push/policy.ts).

## Verification limits

The [wire tests](../native/acceptance/push-wire.mjs) check the packaged Chromium version, protobuf messages and heartbeat encoding. The [Swift contract](../native/acceptance/PushContract.swift) checks decryption and refusal of invalid data. [Portable tests](../tests/core/push.test.ts) cover payload shapes, duplicate handling and reconnect policy. Live registration, refresh and delivery for a specific site require that provider’s participation.
