// Check the packaged codec offline. No push registration or account is used.
import assert from 'node:assert/strict';
import { readFile } from 'node:fs/promises';
import { join } from 'node:path';
import { runInNewContext } from 'node:vm';
import schemas from '@eneris/push-receiver/dist/protos.js';
import cef from '../chromium/cef.json' with { type: 'json' };

const source = await readFile(join(process.argv[2], 'push-wire.js'), 'utf8');
const codec = runInNewContext(source + '\nHangarPushWire');
const version = cef.version.split('+chromium-')[1];
assert.match(version, /^\d+\.\d+\.\d+\.\d+$/);
assert.equal(parseInt(version, 10) * 100, cef.api);
const checkin = schemas.checkin_proto.AndroidCheckinRequest.decode(
  Uint8Array.from(codec.checkinRequest('UTC'))
);
assert.equal(checkin.checkin.chromeBuild.chromeVersion, version);
const channels = schemas.checkin_proto.ChromeBuildProto.Channel;
assert.equal(checkin.checkin.chromeBuild.channel,
  { stable: channels.CHANNEL_STABLE, beta: channels.CHANNEL_BETA }[cef.channel]);
const login = schemas.mcs_proto.LoginRequest.decodeDelimited(
  Uint8Array.from(codec.login('1', '2', [])).subarray(2)
);
assert.equal(login.id, 'chrome-' + version);
console.log('Packaged Web Push check-in and login match Chromium', version, cef.channel);
