# Chats and optional message access

**⌘⇧I** opens Chats. To authorize a supported account, open **Settings → Connections** and choose **Message access…** next to that connection. A signed-in website does not by itself grant API access. Opening the normal Gmail, X, Slack or WhatsApp website needs no Hangar API key.

| Connection | Authorization and limits |
| --- | --- |
| Slack | The registered app uses desktop OAuth with PKCE. The read grant covers direct and group-message history, user information and search subject to the scopes the workspace allows. Sending requires additional write scopes and approval. |
| Gmail | Enable the Gmail API, create a [Desktop OAuth client](https://developers.google.com/identity/protocols/oauth2/native-app) and provide its client ID and secret. The requested grant is Gmail read-only. Email is separate from chat. |
| WhatsApp | Pair the optional linked-device helper from your phone. Its pairing is independent of the browser’s WhatsApp Web session. |
| Other websites | Use their website panes. A catalog entry alone cannot promise message history, search, replies or background delivery. |

Confirm the account shown by the provider before approving. Slack uses the registered `hangar://oauth/slack` redirect. Gmail returns to a temporary loopback listener. The [authorization flow](../native/mac/Sources/OAuth.swift) checks the pending request. [Connector credentials](../native/mac/Sources/ConnectorCredentials.swift) limit reuse to the right grant. The Mac [connector](../native/mac/Sources/ConnectorProbe.swift) stores OAuth credentials in Keychain. A revoked grant may require reconnecting that account. A temporary network failure should not erase it.

## Verification

Test sign-in, cancellation, expiry, refresh and revocation separately. Confirm the sender account and conversation before any send test. Use test accounts for sending and confirm the received message independently. Check history gaps and offline behavior with the provider. See [what has been tested](native/connection-readiness.md) and the [remaining release checks](native/release-readiness.md).

The [connector research](unified-dm-chat-plan.md) describes additional product goals and experiments. Some require provider approval or further native implementation.
