// Runs inside a named Chromium isolated world. Inputs come solely from the signed host.
// A page exposes DOM state to this reader and has no reference to any native API.
import { xVideoControl } from './x-video.mjs';
import { readMeeting } from '../../src/core/services/meeting.ts';
import { readConversations } from '../../src/core/services/conversations.ts';
import { unreadFromTitle, unreadFromDom } from '../../src/core/notify/unread.ts';

export function inspect(spec, meeting, list, unloading = false) {
  if (!globalThis.hangarEdits) {
    const edited = new Set();
    document.addEventListener('input', e => {
      const node = e.composedPath()[0];
      if (node instanceof HTMLElement) {
        const dirty = node.isContentEditable ? !!node.textContent : node.value !== node.defaultValue;
        if (dirty) edited.add(node); else edited.delete(node);
      }
    }, true);
    globalThis.hangarEdits = edited;
  }
  const edit = globalThis.hangarEdits;
  for (const node of edit) if (!node.isConnected) edit.delete(node);
  let draft = edit.size > 0;
  let childrenComplete = unloading;
  let frames = 0;
  // Unreadable frames and incomplete documents cannot give permission to unload.
  function scan(root) {
    if (!root) { childrenComplete = false; return; }
    if (root.nodeType === Node.DOCUMENT_NODE) {
      frames++;
      if (root !== document && root.readyState !== 'complete') childrenComplete = false;
    }
    // Visit open shadow roots as well as same-origin subdocuments. Keep this
    // full traversal off the timer used for badges and call controls.
    for (const el of root.querySelectorAll('*')) {
      if (el.shadowRoot) scan(el.shadowRoot);
      if (!el.matches('textarea,input,[contenteditable],iframe,frame,select')) continue;
      if (el.matches('iframe,frame')) { scan(el.contentDocument); continue; }
      if (el.isContentEditable) draft ||= !!el.textContent?.trim();
      else if (el.type === 'checkbox' || el.type === 'radio') draft ||= el.checked !== el.defaultChecked;
      else if (el.matches('select')) {
        const options = Array.from(el.options);
        const hasDefault = options.some(opt => opt.defaultSelected);
        draft ||= options.some((opt,i) => opt.selected !== (opt.defaultSelected || (!hasDefault && !el.multiple && i === 0)));
      } else if (el.matches('textarea,input:not([type=hidden])')) draft ||= el.value !== el.defaultValue;
    }
  }
  if (unloading) scan(document);
  // A truncated main response can stay in the loading state even after
  // Chromium stops the request. Sleep always requires complete. Explicit
  // Retry can inspect that document if every child was readable and ready.
  const complete = childrenComplete && document.readyState === 'complete';
  const rules = spec.unread?.dom;
  let count = null;
  if (rules) {
    const probes = rules.map(r => {
      const nodes = Array.from(document.querySelectorAll(r.selector)).slice(0,1000);
      return {anchored: r.anchor ? !!document.querySelector(r.anchor) : false,
        values: nodes.map(n => (r.read === 'attr' ? n.getAttribute(r.attr) : n.textContent)?.slice(0,60) ?? '')};
    });
    count = unreadFromDom(rules,probes);
  } else {count = unreadFromTitle(document.title,spec.unread);}
  const push = document.querySelector('meta[data-hangar-push]:not([data-hangar-reply])')?.dataset.hangarPush?.slice(0,512);
  const screenCapture = !!meeting && Array.from(document.querySelectorAll('video')).some(video =>
    video.srcObject instanceof MediaStream && video.srcObject.getVideoTracks().some(track =>
      track.readyState === 'live' && !track.muted && !!track.getSettings().displaySurface));
  // X can render the login dialog over /home without navigating. Only report
  // presence of a visible control on the exact origin. Never return its value.
  const visibleOnX = selector => location.origin === 'https://x.com' &&
    Array.from(document.querySelectorAll(selector)).some(node => node.getClientRects().length > 0);
  const xLogin = visibleOnX('input[autocomplete="username"], input[type="password"], [data-testid="loginButton"], a[href="/i/flow/login"]');
  const xError = !xLogin && visibleOnX('[data-testid="errorPage"], [data-testid="error-detail"]');
  let xVideo = null;
  if (spec.xVideo && !unloading) {
    // A site redesign must never prevent draft inspection or safe sleep.
    try { xVideo = xVideoControl(xLogin); } catch {}
  }
  return {xVideo, draft, complete, childrenComplete, frames, count, push, screenCapture, xLogin, xError, origin: location.origin, meeting: meeting && spec.meeting ? readMeeting(spec.meeting,meeting) : null,
    conversations: list && spec.conversations ? readConversations(spec.conversations,list) : []};
}
