// Read the focused pane's click counters and hostname after a manual sign-in attempt.
import { createConnection } from 'node:net';
import { homedir } from 'node:os';
import { join } from 'node:path';
import { createInterface } from 'node:readline';
const profile = process.argv[2] === '--chromium' ? 'Hangar Chromium Lab' : 'Hangar Native Lab';
const socket = createConnection(join(homedir(), 'Library/Application Support', profile, 'control.sock'));
socket.setTimeout(3000, () => socket.destroy(new Error('The native lab did not reply.')));
socket.on('error', error => { console.error(error.message); process.exitCode = 1; });
const lines = createInterface({ input: socket });
lines.on('error', () => lines.close());
lines.once('line', line => {
  try {
    const { state } = JSON.parse(line);
    const focused = state.services.find(service => service.id === state.focusedServiceId);
    console.log(JSON.stringify({ service: focused?.catalogId, sleeping: focused?.sleeping, ...focused?.navigation }));
  } finally {
    lines.close();
    socket.destroy();
  }
});
