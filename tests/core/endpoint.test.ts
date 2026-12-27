// Asking a sleeping service's own API for its unread count.
//
// The whole feature is one authenticated request the user did not ask for, so most of what is
// tested here is the refusals: what makes it not fire, and what stops a failure being read as an
// empty inbox. A count that clears itself because the service returned a 401 is worse than no
// count at all — it looks like the app working.

import { describe, it, expect } from 'vitest';
import {
  MIN_POLL_SECONDS,
  endpointDue,
  pollIntervalSeconds,
  pollJitterMs,
  resolveEndpoint,
  unreadFromEndpoint,
} from '@core/notify/endpoint';
import type { EndpointRule } from '@shared/types';

const json = (path: string): EndpointRule => ({ url: 'https://x.test/a', extract: { json: path } });
const ok = (body: string) => ({ status: 200, body });

describe('reading a count out of a response', () => {
  it('pulls a number off a JSON path', () => {
    expect(unreadFromEndpoint(json('counts.total'), ok('{"counts":{"total":7}}'))).toBe(7);
  });

  it('indexes into arrays on the way down', () => {
    expect(unreadFromEndpoint(json('boxes.0.unread'), ok('{"boxes":[{"unread":3}]}'))).toBe(3);
  });

  it("an array's length is the count, which covers the 'here are your unread items' shape", () => {
    expect(unreadFromEndpoint(json('items'), ok('{"items":[1,2,3]}'))).toBe(3);
    // And an empty one is a real zero, not an absent answer.
    expect(unreadFromEndpoint(json('items'), ok('{"items":[]}'))).toBe(0);
  });

  it('parses a string like a badge, and a boolean as any-or-none', () => {
    expect(unreadFromEndpoint(json('n'), ok('{"n":"12 unread"}'))).toBe(12);
    expect(unreadFromEndpoint(json('any'), ok('{"any":true}'))).toBe(1);
    expect(unreadFromEndpoint(json('any'), ok('{"any":false}'))).toBe(0);
  });

  it('an empty path is the whole body, for an endpoint that returns a bare number', () => {
    expect(unreadFromEndpoint(json(''), ok('4'))).toBe(4);
  });

  it('reads a regex capture, which is what a non-JSON feed needs', () => {
    const rule: EndpointRule = {
      url: 'https://x.test/a',
      extract: { regex: '<fullcount>(\\d+)</fullcount>' },
    };
    expect(unreadFromEndpoint(rule, ok('<feed><fullcount>5</fullcount></feed>'))).toBe(5);
    expect(unreadFromEndpoint(rule, ok('<feed></feed>')), 'no match is no information').toBe(null);
  });

  it('A FAILURE IS NEVER ZERO — that is the difference between a bug and a cleared badge', () => {
    // Signed out, rate-limited, service down. Every one of these would otherwise wipe a real count
    // and look exactly like the feature working.
    for (const status of [301, 401, 403, 429, 500, 503]) {
      expect(unreadFromEndpoint(json('n'), { status, body: '{"n":9}' }), String(status)).toBe(null);
    }
    expect(unreadFromEndpoint(json('n'), null), 'and a request that never completed').toBe(null);
  });

  it('a body or a path that no longer fits the rule says nothing', () => {
    expect(unreadFromEndpoint(json('n'), ok('<html>sign in</html>'))).toBe(null);
    expect(unreadFromEndpoint(json('a.b.c'), ok('{"a":{}}'))).toBe(null);
    expect(unreadFromEndpoint(json('n'), ok('{"n":null}'))).toBe(null);
    expect(unreadFromEndpoint(json('n'), ok('{"n":{"deep":1}}'))).toBe(null);
    expect(unreadFromEndpoint({ ...json(''), extract: { regex: '([' } }, ok('x'))).toBe(null);
  });

  it('a negative or fractional count is normalised rather than believed', () => {
    expect(unreadFromEndpoint(json('n'), ok('{"n":-4}'))).toBe(0);
    expect(unreadFromEndpoint(json('n'), ok('{"n":2.7}'))).toBe(2);
  });
});

describe('how often it asks', () => {
  it('FLOORS THE INTERVAL, so a typo cannot become a load test', () => {
    expect(pollIntervalSeconds({ ...json('n'), everySeconds: 1 })).toBe(MIN_POLL_SECONDS);
    expect(pollIntervalSeconds({ ...json('n'), everySeconds: 0 })).toBe(MIN_POLL_SECONDS);
    expect(pollIntervalSeconds({ ...json('n'), everySeconds: 600 })).toBe(600);
  });

  it('a never-polled service is due immediately', () => {
    expect(endpointDue(json('n'), undefined, 1_000_000)).toBe(true);
  });

  it('waits out the interval', () => {
    const rule = { ...json('n'), everySeconds: 300 };
    expect(endpointDue(rule, 1_000_000, 1_000_000 + 299_000)).toBe(false);
    expect(endpointDue(rule, 1_000_000, 1_000_000 + 300_000)).toBe(true);
  });

  it('A CLOCK THAT WENT BACKWARDS does not park the next poll days out', () => {
    // A laptop waking in another timezone, or an NTP correction.
    expect(endpointDue(json('n'), 5_000_000, 1_000_000)).toBe(true);
  });
});

describe('per-service jitter, so a wake does not put every service in lockstep', () => {
  const rule = json('n');
  const interval = pollIntervalSeconds(rule) * 1000;

  it('never asks sooner than the interval — the floor is a rate limit, not a target', () => {
    // The one property that must not break. `MIN_POLL_SECONDS` exists so a typo'd rule cannot turn
    // into an accidental load test against someone's inbox, so jitter may only ever defer.
    for (const id of ['a', 'b', 'gmail-1', 'zzzz', '']) {
      expect(pollJitterMs(id, rule), id).toBeGreaterThanOrEqual(0);
    }
  });

  it('stays a fraction of the interval, so a poll is late rather than skipped', () => {
    for (const id of ['a', 'b', 'gmail-1', 'zzzz']) {
      expect(pollJitterMs(id, rule), id).toBeLessThan(interval);
    }
  });

  it('is stable for a given service, or the schedule would wander on every sweep', () => {
    expect(pollJitterMs('gmail-1', rule)).toBe(pollJitterMs('gmail-1', rule));
  });

  it('differs between services, which is the entire point', () => {
    expect(pollJitterMs('gmail-1', rule)).not.toBe(pollJitterMs('slack-1', rule));
  });

  it('defers the poll rather than bringing it forward', () => {
    const offset = pollJitterMs('gmail-1', rule);
    const last = 1_000_000;
    expect(endpointDue(rule, last, last + interval, offset)).toBe(offset === 0);
    expect(endpointDue(rule, last, last + interval + offset, offset)).toBe(true);
  });
});

describe('resolveEndpoint', () => {
  const catalogRule = json('catalog');

  it('follows the catalog when the service says nothing', () => {
    expect(resolveEndpoint(catalogRule, undefined)).toBe(catalogRule);
  });

  it('NULL IS "CALL NOTHING", and is not the same as unset', () => {
    // The way to stop a background request without turning the service's notifications off.
    expect(resolveEndpoint(catalogRule, null)).toBe(null);
  });

  it("a service's own rule replaces the catalog's", () => {
    const mine = json('mine');
    expect(resolveEndpoint(catalogRule, mine)).toBe(mine);
  });
});
