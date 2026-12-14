// Exercise the reader actually packaged for Chromium without starting a browser.
import assert from 'node:assert/strict';
import { readFile } from 'node:fs/promises';
import { join } from 'node:path';
import { JSDOM } from 'jsdom';

const source = await readFile(join(process.argv[2], 'page-tools.js'), 'utf8');
const dom = new JSDOM('<textarea></textarea><div></div>', {
  url: 'https://fixture.test/', runScripts: 'outside-only',
});
const { window } = dom;
const { document } = window;
const reader = window.eval(source + '\nHangarPage');
const inspect = (unloading = true) => reader.inspect({}, null, null, unloading);
try {
  if (document.readyState !== 'complete') {
    await new Promise(resolve => window.addEventListener('load', resolve, { once: true }));
  }
  assert.equal(inspect(false).complete, false, 'ordinary polling must never authorize unloading');
  assert.equal(inspect().complete, true);
  assert.equal(inspect().draft, false);

  const editor = document.querySelector('textarea');
  editor.value = 'changed immediately after polling';
  assert.equal(inspect().draft, true);
  editor.dispatchEvent(new window.Event('input', { bubbles: true }));
  editor.value = editor.defaultValue;
  assert.equal(inspect().draft, true, 'controlled input reset masked a real edit');
  editor.dispatchEvent(new window.Event('input', { bubbles: true }));
  assert.equal(inspect().draft, false);

  const shadow = document.querySelector('div').attachShadow({ mode: 'open' });
  shadow.innerHTML = '<input>';
  shadow.firstChild.value = 'draft in a web component';
  assert.equal(inspect().draft, true);
  shadow.firstChild.remove();

  const frame = document.createElement('iframe');
  document.body.append(frame);
  frame.contentDocument.body.innerHTML = '<textarea></textarea>';
  frame.contentDocument.querySelector('textarea').value = 'nested draft';
  assert.equal(inspect().frames, 2);
  assert.equal(inspect().draft, true);
  Object.defineProperty(frame, 'contentDocument', { get: () => null });
  assert.equal(inspect().complete, false, 'an unreadable frame must keep the page awake');
  console.log('Passed immediate, controlled, shadow-root, nested and inaccessible draft checks.');
} finally {
  window.close();
}
