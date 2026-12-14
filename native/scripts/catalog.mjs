// Use Node's TypeScript stripping to project the same catalog the Electron app loads.
import { writeFile } from 'node:fs/promises';
import { catalog } from '../../src/shared/catalog.ts';
const entries = catalog.map(({ id, name, icon, color, initials, provider, url, allowedHosts, passthrough, unread, blankPopups }) =>
  ({ id, name, icon, color, initials, provider, url, allowedHosts, passthrough, endpoint: unread?.endpoint, blankPopups: blankPopups === true }));
await writeFile(process.argv[2], JSON.stringify(entries));
