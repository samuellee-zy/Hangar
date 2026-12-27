// JavaScriptCore has no DOM or Node runtime. Resolve portable package entry points.
import { rolldown } from 'rolldown';
import { cp, mkdir, readdir } from 'node:fs/promises';
import { join } from 'node:path';

const resources = process.argv[2];
const push = process.argv[3] === 'push';
const bundle = await rolldown({
  input: push ? 'push/wire.mjs' : 'chromium/filters.mjs', platform: 'neutral', resolve: { mainFields: ['module', 'main'] },
});
try {
  const { output } = await bundle.write({
    file: join(resources, push ? 'push-wire.js' : 'filters.js'), format: 'iife', name: push ? 'HangarPushWire' : 'HangarFilters',
  });
  const dependencies = new Set(Object.keys(output[0].modules).flatMap(path => {
    const match = path.match(/\/node_modules\/((?:@[^/]+\/)?[^/]+)\//);
    return match ? [match[1]] : [];
  }));
  for (const name of dependencies) {
    const directory = join('..', 'node_modules', name);
    const licenses = (await readdir(directory)).filter(file => /^licen[sc]e/i.test(file));
    const destination = join(resources, 'licenses', name);
    await mkdir(destination, { recursive: true });
    for (const license of licenses) await cp(join(directory, license), join(destination, license));
  }
} finally {
  await bundle.close();
}
