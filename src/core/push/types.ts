// Wire data passed to the push payload extractor.
export interface MessageEnvelope {
  /** The decrypted payload. Site-defined — see `extractNotification`. */
  message: unknown;
  /** FCM's id for the delivery, used to suppress replays on reconnect. */
  persistentId: string;
}

/** The three values a site needs to complete `pushManager.subscribe()`. */
export interface PushSubscriptionData {
  endpoint: string;
  p256dh: string;
  auth: string;
}
