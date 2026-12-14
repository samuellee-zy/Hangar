// Runs inside a host-owned JavaScriptCore VM. Filter text is parsed as data.
import './text-codec.mjs';
import { FiltersEngine, Request } from '@ghostery/adblocker';
import { parse } from 'tldts-experimental';

export function compile(list) {
  if (!/^\s*\[Adblock(?: Plus)? [\d.]+\]/i.test(list)) throw new Error('Choose an Adblock Plus filter list.');
  const engine = FiltersEngine.parse(list, { loadExtendedSelectors: false, loadCSPFilters: false });
  return {
    blocks(url, sourceUrl, type) {
      return engine.match(Request.fromRawDetails({ url, sourceUrl, type })).match;
    },
    styles(url) {
      const { hostname, domain } = parse(url);
      if (!hostname) return '';
      const result = engine.getCosmeticsFilters({
        hostname, domain, url, getBaseRules: true, getRulesFromHostname: true,
        getRulesFromDOM: false, getInjectionRules: false, getExtendedRules: false,
      });
      return result.active ? result.styles : '';
    },
  };
}
