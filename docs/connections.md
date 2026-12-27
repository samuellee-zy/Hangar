# Connections and saved logins

A **service** is a catalog entry such as Gmail. A **connection** is one instance in a workspace, such as Work Gmail. A **profile** owns local browser storage. Two connections can use the same Google profile, while a second Gmail account can have independent website data.

## Add or open an app

1. Press **⌘N**, choose **+** in the sidebar, or open **Settings → Connections → Add connection**.
2. Search by name, alias or domain. **x.com** and **Twitter** both find X. An existing connection appears with its account and workspace.
3. Choose the account and confirm. **Open connection** returns to an existing app. **New profile** creates separate website data. A listed compatible login reuses the existing local store.
4. Complete sign-in and any verification on the provider’s screen. In **Settings → Connections**, **Page loaded** confirms a response. Check the account inside the site to confirm authentication.

[Google profile picker](native/add-connection-google.png) · [X setup](native/add-connection-x.png) · [Connection settings](native/connection-settings.png)

For a site outside the catalog, choose **Custom website**. A bare domain is accepted. Pasting a full URL preserves the path, port and query. Use a stable home page and keep one-time links, passwords and tokens out of the address. Custom sites cannot claim an unrelated provider’s saved login.

## Google profiles

Use an existing Google profile to open Calendar with the login you use in Gmail. Create a new one for a different mailbox. A profile label helps you recognize it and does not prove which account is currently authenticated.

When removing the last app for a reusable login, choose whether to keep that profile. Saved logins appear under **Settings → Connections → Saved logins on this Mac**. Choose **Use…** to pick a compatible app. **Review profile…** flags an older local profile that still needs identity confirmation. Review it before relying on the account label.

**Forget…** removes the retained login from the active workspace. Separate recovery copies can still contain that site's data. A provider can expire or revoke a session at any time. Reauthenticate on its page. Hangar does not import passwords or cookies from other browsers.

## Google Workspace with Okta

Open the existing Gmail connection in Hangar. If you already verified in another browser, save any draft and start a fresh sign-in from Gmail in Hangar. The browser has its own session and cannot finish a pending sign-in in Hangar.

1. Continue from Google to your organization’s Okta page. Check the hostname in Hangar’s sign-in bar. Stop if you don’t recognize it.
2. On build 8 or later, click **Open Okta Verify** in the sign-in bar if Verify isn’t running. This starts the Mac app without submitting a request. Return to Hangar and choose **Sign in with Okta FastPass**. [Okta recommends having Verify running](https://help.okta.com/oie/en-us/Content/Topics/identity-engine/devices/ov-autolaunch-on-restart.htm) for silent sign-in in Chrome.
3. If Hangar asks whether the site can contact apps on this Mac, **Allow** lets that site reach local services, including Okta Verify. An **Open Okta Verify?** prompt is a separate decision to send the current device request to the signed app. Only approve a request you just initiated for the expected site.
4. Complete verification in Okta Verify. If you have [more than one account at the same organization](https://help.okta.com/eu/en-us/Content/Topics/end-user/ov-sign-in-macos.htm), choose the one that matches Gmail. Return to the same Hangar window and check the mailbox. Choose this same Google profile for Calendar.

### “Okta FastPass requires network permission”

If **Reset FastPass permission** appears next to **Open Okta Verify**, Hangar has a saved block for this site. It can survive an upgrade along with your login. The browser will skip the permission prompt while the block is in place. [Okta FastPass needs permission to contact Verify on this Mac](https://support.okta.com/help/s/article/configure-chrome-to-suppress-the-local-network-access-prompt-for-okta-fastpass?language=en_US).

1. Check that the hostname in Hangar’s sign-in bar matches your organization. Choose **Reset FastPass permission**. This clears the saved decision for just this site and profile. It doesn’t grant access.
2. Select **… → Reload** in Hangar’s Page actions menu. If the request expired, start again from the existing Gmail connection.
3. Choose FastPass again if prompted. Select **Allow** only for the expected site during a sign-in you started. Complete verification in Okta Verify and return to Gmail.

If the permission is still blocked after reset, use another method offered by your organization or check with your administrator. If you see no reset button and no prompt, open Verify, return to Hangar and try FastPass again. The Page actions menu also lets you reset a prior Allow decision.

**If you use two work profiles**, each can ask for local access separately. A remembered permission lets the site contact the Mac app. Okta can still require you to verify again after the Google session expires.

A standard Okta tenant needs no added host. For a custom web sign-in domain, confirm the exact hostname with your administrator before allowing it in **Settings → Connections → Edit**. Adding a host only allows web navigation. Never paste a one-time link into settings. [Okta’s authentication policy](https://help.okta.com/oie/en-us/content/topics/identity-engine/authenticators/phishing-resistant-auth.htm) can require same-device verification or a managed browser. Use the approved browser when required.

## Play a video on X

On build 7 or later, choose **Play in Hangar** on a video that Chromium cannot play. The Mac player opens over your current window. Use the player controls to pause, seek or change volume. **Done** or Escape returns you to the timeline. X may still display its own **Reload** button.

This feature uses public MP4 versions supplied by X. It cannot play every live stream, protected clip or expired link. When playback fails, use **Retry** or **Open post in browser** if offered. The player follows macOS network settings. Hangar skips playback if the app has a separate proxy setting.

## When a site will not sign in

If Hangar itself closes during X sign-in on build 5 or earlier, update to build 6 or later before retrying. macOS could terminate older builds during a Bluetooth check. You can keep the existing X connection. If macOS asks about Bluetooth, a nearby phone may need it for passkey sign-in. Choose a different sign-in method on X if you prefer and X offers one.

Open the connection and check its status. If X reaches its sign-in screen, its website can handle authentication without an X API registration. If a provider blocks the embedded browser, **Open in Browser** opens the website using the default browser's own session. The website session and [optional message access](inbox.md) are separate.

[The connection review](native/connection-readiness.md) explains known provider restrictions, local failure cases and the limits of the [live results](native/connection-results.html).

## Maintain the catalog

Edit [catalog.ts](../src/shared/catalog.ts). Give each entry a unique ID, the correct provider, the normal HTTPS start URL and the hosts required for navigation and sign-in. Add search aliases and a vendored [icon](icons.md) or initials. Use declarative [unread selectors](unread-selectors.md). Run `npm run check` and the Mac acceptance suite. Test the normal sign-in flow, a second account, an expired session, refusal of unrelated hosts and wake after idle.
