# Manual checks on a Mac

Use disposable accounts for destructive checks and test calls. Record the app version, Mac version, test ID, outcome and elapsed time. Keep passwords, verification codes, private URLs, account names and message bodies out of reports. The [automated results](native/connection-readiness.md) cover different questions from a successful real-account session.

## Everyday accounts

| Try | Confirm |
| --- | --- |
| Search for **X**, **Twitter** and **x.com** using ⌘N and ⌘K | All reach the built-in X entry. Recover from a network error and finish a sign-in challenge on the provider’s own page. Reopen the existing connection without creating a duplicate. |
| Continue beyond the X sign-in form on a disposable account | If a Bluetooth prompt appears, try declining and using another method. Separately try a nearby-device passkey where available. Hangar should stay open on sign-in, cancellation and retry. Verify the intended identity after restart. |
| Play a regular and quoted X video, then a post with multiple clips | Choose **Play in Hangar**. Confirm the correct clip, mute, pause, seek, fullscreen, Done and Escape. The same post and any draft stay in place. An unavailable source or separate proxy gives an explanation. |
| Verify Gmail through a Google Workspace identity provider | Check the provider hostname. Complete verification in Hangar, then open Calendar on the same profile. Check an independent second login, cancellation, retries and a managed-browser requirement. No callback should open in a different browser. |
| Use Okta Verify on the same Mac | Start with Verify open, then with it quit. Check the exact organization hostname. Test the local access prompt and **Open Okta Verify** separately. Cancel, retry, close the temporary sign-in window and check that navigating away cancels a pending request. Only approve a challenge you initiated. |
| Recover a blocked FastPass prompt | Use **Reset FastPass permission** on the affected tenant. Check that the site asks again and the other profile is unchanged. Verify that missing Verify, an expired challenge and a policy requiring a managed browser offer a safe way to continue. |
| Add Gmail and Calendar using one profile, then add another Gmail using **New profile** | The first two use the intended identity. The second Gmail remains separate after wake and restart. |
| Remove the last app for a test login, retain the profile, then choose **Use…** | Only compatible apps are offered. Review an older login before relying on its label. Forgetting the test profile must leave unrelated logins intact. |
| Join a test call using Teams, Meet or a Slack huddle | Check account choice, pop-out, camera and microphone denial, permission reset, audio, return to call and hang-up. No call should move to a different account. |
| Pair a test phone in WhatsApp or Messages | Verify continuity after restart and sign-out. Check linked-device management from the phone. |
| Approve and revoke optional Gmail or Slack access | The affected account reports the missing grant. Other accounts continue working. Check read and write scopes independently. |
| Open a file, form, outside link and direct product link | Verify the configured routing rule. A URL with more than one possible account should ask when necessary. |
| Paste a custom domain, URL with a path, malformed address and unsafe scheme | The result must be clear. Check the host and account before confirming. |

## Mac behavior

- Navigate Add Connection, Settings, the switcher and a four-pane layout using only the keyboard. Verify Escape, focus restoration and site-owned shortcuts. Repeat with VoiceOver, Reduce Motion, increased contrast and light and dark appearance.
- Wake a sleeping pane, minimize the window, switch workspace and quit with an unsent test draft. Check which operations preserve the draft and which require saving it first.
- Compare website unread changes with the sidebar, Dock, activity list and notifications. Test mute, badge-only, scheduled quiet hours, Web Push and expired credentials separately.
- Disconnect the network, restore it, lock and wake the Mac, and leave the daily mix open for a working day. Check resource use, session expiry and recovery after a browser process exits.
- Rehearse installation and rollback on disposable copies. Check signature, version, profile recovery, website data and login behavior before changing the daily installation.

[Checks by app](native/connection-results.html) · [Shortcut and control inventory](native/parity.md) · [Release gates](native/release-readiness.md)
