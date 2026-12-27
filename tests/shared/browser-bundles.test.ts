// Exercise the same script generators used by the Mac package without opening a browser.
import { execFileSync } from 'node:child_process';
import { mkdtempSync, readFileSync, rmSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join, resolve } from 'node:path';
import { runInNewContext } from 'node:vm';
import { afterAll, expect, it } from 'vitest';
import { catalog } from '@shared/catalog';

const output = mkdtempSync(join(tmpdir(), 'hangar web bundles '));
afterAll(() => rmSync(output, { recursive: true, force: true }));

function generate(script: string, ...args: string[]) {
  execFileSync(process.execPath, [script, ...args], { cwd: resolve('native'), timeout: 20_000 });
}

const read = (file: string) => readFileSync(join(output, file), 'utf8');

it('packages the same services for the Swift picker, Rust navigation and page reader', () => {
  generate('scripts/catalog.mjs', join(output, 'catalog.json'));
  generate('chromium/page-plan.mjs', output);
  const entries = JSON.parse(read('catalog.json'));
  const rules = JSON.parse(read('page-rules.json'));
  expect(entries.map(({ id }: { id: string }) => id)).toEqual(catalog.map(({ id }) => id));
  expect(Object.keys(rules).sort()).toEqual(catalog.map(({ id }) => id).sort());
  expect(entries).toContainEqual(expect.objectContaining({
    id: 'x', provider: 'x', aliases: expect.arrayContaining(['twitter']), url: 'https://x.com/home',
    allowedHosts: expect.arrayContaining(['twitter.com', 'x.com']),
  }));
  expect(runInNewContext(read('page-tools.js') + '\ntypeof HangarPage.inspect')).toBe('function');
  generate('acceptance/drafts.mjs', output);
}, 30_000);

it('loads the bundled request filter without access to any desktop APIs', () => {
  generate('chromium/bundle-filters.mjs', output);
  const filter = runInNewContext(read('filters.js') + '\nHangarFilters');
  const engine = filter.compile('[Adblock Plus 2.0]\n||blocked.example^');
  expect(engine.blocks('https://blocked.example/asset.js', 'https://site.test/', 'script')).toBe(true);
  expect(engine.blocks('https://allowed.example/asset.js', 'https://site.test/', 'script')).toBe(false);
}, 30_000);

it('generates a standalone push codec for the pinned Chromium version', () => {
  generate('chromium/bundle-filters.mjs', output, 'push');
  generate('acceptance/push-wire.mjs', output);
}, 30_000);
