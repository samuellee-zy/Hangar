// @vitest-environment jsdom
import { readFileSync } from 'node:fs';
import { expect, it } from 'vitest';

// Run before compiling Chromium. The packaging check repeats the privacy check
// against the finished app, where macOS looks for these declarations.
const source = readFileSync('native/mac/Info.plist', 'utf8');
const plist = new DOMParser().parseFromString(source, 'application/xml');

function stringValue(key: string): string {
  const matches = [...plist.querySelectorAll('plist > dict > key')].filter(node => node.textContent === key);
  expect(matches, key).toHaveLength(1);
  const value = matches[0].nextElementSibling;
  expect(value?.localName, key).toBe('string');
  return value?.textContent?.trim() ?? '';
}

it('declares Bluetooth use before a website checks for a nearby sign-in device', () => {
  // The public X form loaded successfully on builds that crashed at the next step.
  expect(stringValue('NSBluetoothAlwaysUsageDescription')).toMatch(/sign[- ]in|passkey/i);
});

it('includes a purpose for each capture permission in calls', () => {
  for (const kind of ['Camera', 'Microphone', 'AudioCapture']) {
    expect(stringValue(`NS${kind}UsageDescription`)).not.toBe('');
  }
});

it('uses the same release version in the build tools and the app', () => {
  const manifest = JSON.parse(readFileSync('package.json', 'utf8'));
  expect(stringValue('CFBundleShortVersionString')).toBe(manifest.version);
  expect(stringValue('CFBundleVersion')).toMatch(/^[1-9]\d*$/);
});
