// Project the service catalog into the fields decoded by the Mac app and Rust core.
import { writeFile } from 'node:fs/promises';
import { catalog } from '../../src/shared/catalog.ts';
const entries = catalog.map(({ id, name, aliases, caveat, icon, color, initials, provider, url, allowedHosts, passthrough, unread, blankPopups }) =>
  ({ id, name, aliases, caveat, icon, color, initials, provider, url, allowedHosts, passthrough, endpoint: unread?.endpoint, blankPopups: blankPopups === true }));
await writeFile(process.argv[2], JSON.stringify(entries));
