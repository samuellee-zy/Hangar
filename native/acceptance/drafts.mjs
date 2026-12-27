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
  assert.equal(inspect(false).childrenComplete, false, 'ordinary polling must never authorize Retry');
  assert.equal(inspect().complete, true);
  assert.equal(inspect().draft, false);
  Object.defineProperty(document, 'readyState', { configurable: true, get: () => 'loading' });
  assert.equal(inspect().complete, false, 'incomplete main document must stay awake');
  assert.equal(inspect().childrenComplete, true, 'an interrupted main document can still have readable controls');
  delete document.readyState;
  const login = document.createElement('input');
  login.autocomplete = 'username';
  login.getClientRects = () => [{}];
  document.body.append(login);
  assert.equal(inspect(false).xLogin, false, 'a different origin must not look like X');
  dom.reconfigure({ url: 'https://x.com/home' });
  assert.equal(inspect(false).xLogin, true);
  login.getClientRects = () => [];
  assert.equal(inspect(false).xLogin, false, 'hidden login form');
  const error = document.createElement('div');
  error.dataset.testid = 'errorPage';
  error.getClientRects = () => [{}];
  document.body.append(error);
  assert.equal(inspect(false).xError, true, 'X can render its own error under HTTP 200');
  login.getClientRects = () => [{}];
  assert.equal(inspect(false).xError, false, 'avoid hiding a login challenge');
  login.remove();
  dom.reconfigure({ url: 'https://x.com.fixture.test/' });
  assert.equal(inspect(false).xError, false, 'unrelated websites cannot report X status');
  error.remove();
  dom.reconfigure({ url: 'https://fixture.test/' });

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
  Object.defineProperty(frame.contentDocument, 'readyState', { get: () => 'loading' });
  assert.equal(inspect().childrenComplete, false, 'unfinished children prevent Retry');
  Object.defineProperty(frame, 'contentDocument', { get: () => null });
  assert.equal(inspect().complete, false, 'an unreadable frame must keep the page awake');
  assert.equal(inspect().childrenComplete, false, 'unreadable children prevent Retry');
  console.log('Passed immediate, controlled, shadow-root, nested and inaccessible draft checks.');
} finally {
  window.close();
}
