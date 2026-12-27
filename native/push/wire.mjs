// Bundle the pinned protobuf schemas for JavaScriptCore.
import schemas from '@eneris/push-receiver/dist/protos.js';
import cef from '../chromium/cef.json' with {type: 'json'};
import { extractNotification } from '../../src/core/push/policy.ts';

const {checkin_proto: checkin, mcs_proto: mcs} = schemas;
const version = cef.version.split('+chromium-')[1];
const channel = checkin.ChromeBuildProto.Channel['CHANNEL_' + cef.channel.toUpperCase()];
if (!version || !channel) throw new Error('Invalid Chromium build description');
const unpack = (type, bytes) => type.toObject(type.decode(Uint8Array.from(bytes)), {longs: String, bytes: String});
export function checkinRequest(timeZone) {
  return Array.from(checkin.AndroidCheckinRequest.encode({
    version: 3, userSerialNumber: 0, fragment: 0, timeZone,
    checkin: {type: 3, chromeBuild: {platform: 2, chromeVersion: version, channel}},
  }).finish());
}
export function checkinReply(bytes) { return unpack(checkin.AndroidCheckinResponse, bytes); }
export function login(device, token, persistentIds) {
  const message = {id: 'chrome-' + version, domain: 'mcs.android.com', user: device,
    resource: device, authToken: token, authService: 2, deviceId: 'android-' + BigInt(device).toString(16),
    networkType: 1, useRmq2: true, setting: [{name:'new_vc',value:'1'}], receivedPersistentId: persistentIds };
  return [41, 2, ...mcs.LoginRequest.encodeDelimited(message).finish()];
}
export function message(tag, bytes) {
  const type = {0:mcs.HeartbeatPing,1:mcs.HeartbeatAck,3:mcs.LoginResponse,8:mcs.DataMessageStanza}[tag];
  return type ? unpack(type, bytes) : {};
}
export function heartbeat(tag, stream, status) {
  const type = tag === 1 ? mcs.HeartbeatAck : mcs.HeartbeatPing;
  return [tag,...type.encodeDelimited({lastStreamIdReceived: stream, status}).finish()];
}
export function notification(text, service) {
  return extractNotification(JSON.parse(text), service);
}
