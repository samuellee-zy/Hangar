// Catalog and page inspection data used by the Mac browser bundles.

/**
 * One way to read an unread count out of a service's own DOM.
 *
 * **Data, not code.** Rambox ships a JavaScript file per service and `eval`s it in the page. That
 * reaches anything, and it also means 90 unauditable scripts, no way to unit-test a rule, and a
 * syntax error taking out a service. A rule is declarative instead: one evaluator, in core, tested
 * once, driving every entry.
 *
 * The rules for an entry are tried in order and the first one that has anything to say wins, so a
 * precise selector can lead and a broad fallback can follow.
 */
export interface DomUnreadRule {
  /** CSS selector for the badge element(s). */
  selector: string;
  /**
   * How to turn the matches into a number:
   *   - `text` (default) — parse a count out of the first match's text. "12", "12 unread", "9+".
   *     Non-empty text with no digits reads as 1, which covers a bare dot.
   *   - `count` — the number of matching elements *is* the count, for a badge per row.
   *   - `attr` — read `attr` off the first match, for `aria-label="3 unread"` and friends.
   *   - `sum` — add up the numbers in every match, for a count per row that the service never
   *     totals: WhatsApp's per-chat badges. Matches with no number in them add nothing.
   */
  read?: 'text' | 'count' | 'attr' | 'sum';
  /** Attribute name for `read: 'attr'`. Ignored otherwise. */
  attr?: string;
  /**
   * Proof that the app has actually rendered.
   *
   * Without it, "no badge on the page" is ambiguous — it is either zero unread or an SPA that
   * hasn't drawn its sidebar yet, and guessing zero clears a real count on every reload. With an
   * anchor present and the badge absent, zero is a fact. With the anchor absent we say nothing and
   * the previous count stands.
   *
   * Omit only when the selector's own container is always present.
   */
  anchor?: string;
}

/**
 * What the page found for one rule. The page-side code does no arithmetic: it collects strings and
 * main parses them, so the parsing is a pure function in core rather than a copy inlined in a
 * serialised main-world closure that no test can reach.
 */
export interface DomUnreadProbe {
  /** Whether the rule's anchor was found — always true for a rule that declares none. */
  anchored: boolean;
  /** Text (or attribute value) of each matching element, in document order. */
  values: string[];
}

/** A meeting control a Stream Deck (or script) can read and press. */
export type MeetingControl = 'mute' | 'video' | 'share' | 'hand' | 'leave';

/**
 * How to find one meeting control in a service's page. Data, like `DomUnreadRule`: one evaluator in
 * core/services/meeting.ts reads every entry, and the page-side probe only collects strings.
 */
export interface MeetingControlRule {
  /** CSS selector for the control. */
  selector: string;
  /**
   * How to tell whether it's ON (muted, camera on, sharing, hand raised):
   *   - `label` (default) — its aria-label, title or text starts with one of `on`;
   *   - `attr` — attribute `attr` is one of `on`;
   *   - `child` — it contains a match for `child`.
   * A control with no `on` (leave) is only ever pressed.
   *
   * `off` is what OFF looks like, and makes the reading three-way: ON, OFF, or unknown (`null`).
   * Required for `label`: labels are English text that changes with the UI's language and with
   * redesigns, and "doesn't say ON" read as OFF — so in another language the camera would always
   * read off, and a press meant to turn it off would be skipped. Optional for `attr`, whose values
   * (`aria-pressed`, `data-is-muted`) don't change with language; without it, anything but ON is OFF.
   */
  read?: 'label' | 'attr' | 'child';
  attr?: string;
  child?: string;
  on?: string[];
  off?: string[];
}

export interface MeetingRules {
  /** A selector present only while you're in a call. */
  inCall: string;
  controls: Partial<Record<MeetingControl, MeetingControlRule>>;
  /**
   * Also look in the windows the page opens. Slack runs a huddle in its own `about:blank` window,
   * so its controls are never in the service's view.
   */
  popups?: boolean;
}

/** What a service's meeting looks like right now: ON/OFF per control, null when found but unreadable. */
export interface MeetingState {
  inCall: boolean;
  controls: Partial<Record<MeetingControl, boolean | null>>;
}

/**
 * How to read a chat service's conversation list — who's waiting on you — from its own UI. Data,
 * like `DomUnreadRule` and `MeetingRules`: one evaluator in core/services/conversations.ts reads
 * every entry, and the page-side probe only collects strings. Selectors are relative to a row
 * except `row` itself. Several rules may be given; the first whose `row` matches anything is used,
 * so a redesign can be met by adding one without losing the other.
 */
export interface ConversationRule {
  /** One conversation in the list. */
  row: string;
  /** Inside the row: its name. Its text, or attribute `nameAttr` when given. */
  name: string;
  nameAttr?: string;
  /** Inside the row: the unread badge. Its number is the count; no number reads as 1. */
  badge?: string;
  /** Inside the row (or the row itself): marks it unread without a count — bold text, a dot. */
  unread?: string;
  /** The row's aria-label containing this (case-insensitive) marks it unread. Teams says so there. */
  unreadLabel?: string;
  /** Inside the row (or the row itself): you're mentioned, or it's a direct message. */
  mention?: string;
  /** Inside the row (or the row itself): muted. Left out. */
  muted?: string;
  /** An attribute on the row, or on `idFrom` inside it, that names it stably. Else its name. */
  idAttr?: string;
  idFrom?: string;
  /** Inside the row: what to click to open it. Default: the row. */
  click?: string;
}

/** One conversation with something unread, as a client is told. */
export interface Conversation {
  /** Stable within the service: `idAttr`'s value, or the name. */
  id: string;
  name: string;
  unread: number;
  mention: boolean;
  /** Its place in the app's own list, 0 at the top — the app's own idea of recent. */
  order: number;
}

/**
 * An endpoint of the service's own that reports its unread count, called with the login the service
 * already has. See core/notify/endpoint.ts for what it is for and what guards it.
 */
export interface EndpointRule {
  /** Absolute URL, and enforced to be on the service's own host allowlist. */
  url: string;
  /** A dotted JSON path, or a regex whose first capture group is the count. */
  extract: { json: string } | { regex: string };
  /** Polling interval, floored at one minute. */
  everySeconds?: number;
}

/** A template in the catalog. Adding a service instance copies from one of these. */
export interface CatalogEntry {
  id: string;
  name: string;
  url: string;
  /**
   * dashboard-icons slug, vendored into assets/icons/. See scripts/fetch-icons.mjs.
   *
   * Optional: not every service has a logo upstream, and omitting the field is honest where
   * declaring a slug that 404s is indistinguishable from a typo. `initials` covers it.
   */
  icon?: string;
  /**
   * Other names people search for. The picker matched the display name only, so "twitter" found
   * nothing and "microsoft" didn't find Outlook. The provider is searched too; this is for the
   * names that aren't a provider — a rebrand, a product's old name, an obvious synonym.
   */
  aliases?: string[];
  /** Initials appear when no icon is available. */
  initials: string;
  /** Brand color in hex notation. */
  color: string;
  /**
   * Hosts allowed to navigate inside the view or open an in-app popup. Anything else goes to the
   * system browser. Auth hosts must be listed or sign-in silently dies.
   */
  allowedHosts: string[];
  /**
   * Identity provider. Services sharing a provider can share an Account — one Google sign-in
   * covers Gmail, Calendar and Drive. Rambox gives every app its own jar, which is why it makes
   * you sign into Google once per Google app.
   */
  provider: string;
  /**
   * What this entry can't do, said before it is added.
   *
   * Some products have no web client at all, so the honest URL is a marketing page. Adding one
   * looks like adding any other service and then simply doesn't work, and the natural fix —
   * deleting the entry — is worse: a `catalogId` that stops resolving strands every existing
   * instance on a blank pane (see `isOrphaned`). Saying so in the picker costs nothing and is the
   * only version of this that helps.
   */
  caveat?: string;
  /** How to read and press this service's meeting controls — see `MeetingRules`. */
  meeting?: MeetingRules;
  /** How to read who's waiting on you in its conversation list — see `ConversationRule`. */
  conversations?: ConversationRule[];
  /**
   * Let the page open `about:blank` windows, kept in the service's cookie jar. Off everywhere else,
   * since a blank window is how some pages open an external link before pointing it somewhere, and
   * the allowlist can only judge a real URL. Slack needs it for the huddle window.
   */
  blankPopups?: boolean;
  /**
   * How to read this service's unread count from its own UI. Opt-in per entry, and deliberately
   * absent for custom connections: a universal title parser produces phantom counts from any page
   * whose title happens to contain a number in brackets. See core/notify/unread.ts.
   *
   * A DOM rule can defer to a title pattern while the page is loading.
   *
   * `endpoint` sits alongside either, because it only ever runs when the service has no live view:
   * a page that isn't rendered cannot be read, which is precisely the hibernated case the other two
   * cannot cover.
   */
  unread?: { titlePattern?: string; dom?: DomUnreadRule[]; endpoint?: EndpointRule };
  /**
   * Chords this service is known to bind itself, which Hangar therefore leaves alone. Slack's ⌘K
   * is the motivating case. A default, not a rule: `keyboardPassthrough` overrides
   * it in either direction.
   */
  passthrough?: string[];
}
