// Runs in the page reader's isolated world on the built-in X connection.
// The website never receives a host bridge or a reference to a player.
// A same-document route change can reinstall the reader in the same world.
// Keep button ownership and pending clicks together for this document.
const controls = globalThis.hangarXVideos ??= { mounts: new Map(), pending: null };
const { mounts } = controls;
const component = '[data-testid="videoComponent"]';
const player = '[data-testid="videoPlayer"],[data-testid="videoPlayerContainer"]';

function mediaId(raw) {
  if (!raw || raw.length > 4096) return '';
  return /^https:\/\/(?:pbs|video)\.twimg\.com\/(?:ext_tw_video|amplify_video)(?:_thumb)?\/(\d{1,22})\//.exec(raw)?.[1]
    ?? /^https:\/\/(?:pbs|video)\.twimg\.com\/tweet_video(?:_thumb)?\/([\w-]{1,128})\./.exec(raw)?.[1] ?? '';
}

function postId(root) {
  const post = root?.querySelector('a[href*="/status/"] time')?.closest('a')
    ?? root?.querySelector('a[href*="/status/"]');
  if (!post || post.origin !== 'https://x.com') return '';
  return /^\/(?:[\w]{1,32}|i(?:\/web)?)\/status\/(\d{1,22})(?:\/|$)/.exec(post.pathname)?.[1] ?? '';
}

function sourceFor(box) {
  const video = box.querySelector('video');
  const src = [video?.currentSrc, video?.src, box.querySelector('source')?.src]
    .find(url => url?.startsWith('https://video.twimg.com/')) ?? '';
  const poster = video?.poster || box.querySelector('img[src*="twimg.com/"]')?.src;
  const media = mediaId(poster) || mediaId(src);
  const post = postId(box.closest('[data-testid="quoteTweet"]')) || postId(box.closest('article'))
    || /^\/(?:[\w]{1,32}|i(?:\/web)?)\/status\/(\d{1,22})(?:\/|$)/.exec(location.pathname)?.[1] || '';
  const direct = src.length <= 1024 && /^https:\/\/video\.twimg\.com\/[\w/-]+\.mp4(?:\?tag=\d{1,10})?$/.test(src) ? src : '';
  return { media, post, direct };
}

function unmount(box) {
  const previous = mounts.get(box);
  if (!previous) return;
  previous.button.remove();
  if (previous.position !== undefined && box.style.position === 'relative') box.style.position = previous.position;
  mounts.delete(box);
}

function mount(box) {
  const previous = mounts.get(box);
  const video = box.querySelector('video');
  if (video?.readyState >= 2 && !video.error) return unmount(box);
  if (previous?.button.parentNode === box) return;
  unmount(box);
  const rect = box.getBoundingClientRect();
  if (rect.width < 140 || rect.height < 64 || rect.bottom < 0 || rect.top > innerHeight) return;
  const initial = sourceFor(box);
  if (!initial.media && !initial.direct && !initial.post) return;
  box.querySelector(':scope > button[data-hangar-video]')?.remove();
  const button = document.createElement('button');
  button.type = 'button';
  button.dataset.hangarVideo = '';
  button.setAttribute('aria-label', 'Play video in Hangar');
  button.style.cssText = 'position:absolute;inset:12px auto auto 12px;z-index:4;pointer-events:auto;' +
    'display:inline-flex;align-items:center;gap:7px;padding:9px 13px;border:1px solid #c8d0d6;' +
    'border-radius:20px;color:#101418;background:#fff;cursor:pointer;font:600 13px/16px system-ui;' +
    'box-shadow:0 2px 6px #0003;white-space:nowrap';
  const glyph = document.createElement('span');
  glyph.setAttribute('aria-hidden', 'true');
  glyph.textContent = '▶';
  const caption = document.createElement('span');
  caption.textContent = 'Play in Hangar';
  button.append(glyph, caption);
  button.addEventListener('focus', () => { button.style.outline = '3px solid #0071bc'; });
  button.addEventListener('blur', () => { button.style.outline = ''; });
  button.addEventListener('pointerenter', () => { button.style.background = '#edf6ff'; });
  button.addEventListener('pointerleave', () => { button.style.background = '#fff'; });
  button.addEventListener('click', event => {
    event.stopPropagation();
    event.preventDefault();
    if (!event.isTrusted || !box.isConnected || button.parentNode !== box || controls.pending || button.disabled) return;
    const current = sourceFor(box);
    if (!current.media && !current.direct && !current.post) return;
    controls.pending = { ...current, path: location.pathname, time: performance.now() };
    button.disabled = true;
    caption.textContent = 'Opening…';
    setTimeout(() => {
      button.disabled = false;
      caption.textContent = 'Play in Hangar';
    }, 1600);
  });
  const position = getComputedStyle(box).position === 'static' ? box.style.position : undefined;
  if (position !== undefined) box.style.position = 'relative';
  box.append(button);
  mounts.set(box, { button, position });
}

// Some X error cards replace the entire video subtree. Require the adjacent
// Reload control inside the same card. Never match text in the post itself.
function errorCard(retry) {
  if (retry.textContent.trim() !== 'Reload') return null;
  let parent = retry.parentElement;
  for (let depth = 0; depth < 4 && parent && !parent.matches('article,[data-testid="tweetText"]'); ++depth) {
    if (parent.querySelector('[data-testid="tweetText"],a,article')) break;
    if (parent.textContent.includes('The media could not be played.')) return parent;
    parent = parent.parentElement;
  }
  return null;
}

export function xVideoControl(login) {
  if (login || location.origin !== 'https://x.com' || /^\/(?:i\/(?:flow|chat)|messages|login|logout|settings)(?:\/|$)/.test(location.pathname)) {
    controls.pending = null;
    for (const box of mounts.keys()) unmount(box);
    return null;
  }
  const action = controls.pending;
  controls.pending = null;
  controls.needsPlayer ??= !document.createElement('video').canPlayType('video/mp4; codecs="avc1.42E01E, mp4a.40.2"');
  if (controls.needsPlayer) {
    const containers = new Set();
    for (const node of document.querySelectorAll(component + ',' + player + ',article video,article button,article [role="button"]')) {
      if (node.dataset.hangarVideo !== undefined) continue;
      let box = node.closest(component) || node.closest('[data-testid="videoPlayerContainer"]') || node.closest(player);
      if (!box) box = node.matches('video') ? node.parentElement : errorCard(node);
      if (box) containers.add(box);
      if (containers.size >= 32) break;
    }
    for (const box of mounts.keys()) if (!containers.has(box)) unmount(box);
    for (const box of containers) mount(box);
  }
  if (!action || action.path !== location.pathname || performance.now() - action.time > 4000) return null;
  return { media: action.media, post: action.post, direct: action.direct };
}
