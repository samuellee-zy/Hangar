// Test the generated, isolated reader with the exact catalog flags shipped to Chromium.
import assert from 'node:assert/strict';
import { readFile } from 'node:fs/promises';
import { join } from 'node:path';
import { JSDOM } from 'jsdom';

const bundle = process.argv[2];
const source = await readFile(join(bundle, 'page-tools.js'), 'utf8');
const rules = JSON.parse(await readFile(join(bundle, 'page-rules.json'), 'utf8'));
assert.deepEqual(Object.keys(rules).filter(key => rules[key].inspect.includes('"xVideo":true')), ['x']);
const html = '<article><a href="/example/status/123"><time></time></a>' +
  '<div data-testid="quoteTweet"><a href="/quoted/status/321"><time></time></a>' +
  '<div data-testid="videoComponent"><div data-testid="videoPlayerContainer">' +
  '<video poster="https://pbs.twimg.com/ext_tw_video_thumb/456/pu/img/a.jpg"></video></div></div>' +
  '</div></article>';
const select = 'button[data-hangar-video]';
const direct = 'https://video.twimg.com/ext_tw_video/456/pu/vid/avc1/160x90/example.mp4?tag=1';

function page(markup = html, url = 'https://x.com/home', supported = false) {
  const dom = new JSDOM(markup, { url, runScripts: 'outside-only', pretendToBeVisual: true });
  const { window } = dom;
  const { document } = window;
  const clicks = new WeakMap();
  const add = window.EventTarget.prototype.addEventListener;
  window.EventTarget.prototype.addEventListener = function(type, handler, ...rest) {
    if (type === 'click' && this.matches?.(select)) clicks.set(this, handler);
    return add.call(this, type, handler, ...rest);
  };
  window.HTMLMediaElement.prototype.canPlayType = () => supported ? 'probably' : '';
  window.HTMLElement.prototype.getBoundingClientRect = () => ({ width: 400, height: 220, bottom: 220, top: 0 });
  const reinstall = () => window.eval(source + '\nHangarPage');
  reinstall();
  const inspect = (unload = false) => window.eval('((unloading) => ' + rules.x.inspect + ')(' + unload + ')').xVideo;
  const buttons = () => Array.from(document.querySelectorAll(select));
  // Exercise event processing without relaxing the production isTrusted requirement.
  // A real browser-generated click is tested independently by x_video.py.
  const act = button => clicks.get(button)({ isTrusted: true, preventDefault() {}, stopPropagation() {} });
  return { dom, document, window, inspect, buttons, act, reinstall };
}

for (const url of ['https://x.com.login.test/home', 'https://x.com:444/home', 'https://x.com/i/flow/login',
  'https://x.com/login', 'https://x.com/settings/profile', 'https://x.com/messages/1', 'https://x.com/i/chat/1',
  'https://twitter.com/home', 'https://example.test/']) {
  const t = page(html, url);
  try { assert.equal(t.inspect(), null); assert.equal(t.buttons().length, 0); } finally { t.window.close(); }
}
for (const supported of [true, false]) {
  const t = page(html, undefined, supported);
  try {
    assert.equal(t.inspect(true), null);
    assert.equal(t.buttons().length, 0, 'no injection during unload');
    assert.equal(t.inspect(), null);
    if (supported) { assert.equal(t.buttons().length, 0); continue; }
    const [button] = t.buttons();
    assert.equal(button.getAttribute('aria-label'), 'Play video in Hangar');
    t.reinstall();
    t.inspect();
    assert.equal(t.buttons().length, 1, 'no duplicates after a client-side navigation');
    button.click();
    assert.equal(t.inspect(), null, 'a script cannot open the player');
    t.act(button);
    assert.equal(button.disabled, true);
    assert.deepEqual({ ...t.inspect() }, { post: '321', media: '456', direct: '' });
    assert.equal(t.inspect(), null, 'consume one trusted click once');
    const video = t.document.querySelector('video');
    Object.defineProperty(video, 'readyState', { value: 2 });
    t.inspect();
    assert.equal(t.buttons().length, 0, 'avoid covering a working player');
  } finally { t.window.close(); }
}
{
  const t = page('<article><a href="/a/status/123"><time></time></a><div style="position:static">' +
    '<span>The media could not be played.</span><div><button>Reload</button></div></div></article>');
  try {
    t.inspect();
    const [button] = t.buttons();
    assert.equal(t.buttons().length, 1);
    const box = button.parentElement;
    assert.equal(box.style.position, 'relative');
    t.act(button);
    t.dom.reconfigure({ url: 'https://x.com/other/status/888' });
    assert.equal(t.inspect(), null, 'a stale request cannot play on the next page');
    t.dom.reconfigure({ url: 'https://x.com/messages' });
    t.inspect();
    assert.equal(t.buttons().length, 0);
    assert.equal(box.style.position, 'static');
  } finally { t.window.close(); }
}
{
  const t = page('<article><a href="/a/status/123"><time></time></a><div data-testid="tweetText">' +
    '<span>The media could not be played.</span><button>Reload</button></div></article>');
  try { t.inspect(); assert.equal(t.buttons().length, 0); } finally { t.window.close(); }
}
{
  const t = page('<article><div><video src="' + direct + '"></video></div>' +
    '<div><video poster="https://pbs.twimg.com/amplify_video_thumb/777/img/cover.jpg"></video></div></article>');
  try {
    t.inspect();
    assert.equal(t.buttons().length, 2);
    t.act(t.buttons()[0]);
    assert.deepEqual({ ...t.inspect() }, { media: '456', post: '', direct });
    t.act(t.buttons()[1]);
    assert.deepEqual({ ...t.inspect() }, { media: '777', post: '', direct: '' });
    const password = t.document.createElement('input');
    password.type = 'password';
    password.getClientRects = () => [{}];
    t.document.body.append(password);
    t.inspect();
    assert.equal(t.buttons().length, 0, 'a login prompt hides playback controls');
  } finally { t.window.close(); }
}
console.log('Passed X controls, error card, quote, multiple clips, signed-out, working video, navigation and click checks.');
