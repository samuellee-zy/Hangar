// Runs in a WKContentWorld isolated from the site's JavaScript, once per frame.
(() => {
  const previous = new WeakMap();
  let muted = false;
  function apply(element) {
    if (!(element instanceof HTMLMediaElement)) return;
    if (muted) {
      if (!previous.has(element)) previous.set(element, element.muted);
      if (!element.muted) element.muted = true;
    } else if (previous.has(element)) {
      element.muted = previous.get(element);
      previous.delete(element);
    }
  }
  function scan(node) {
    apply(node);
    node.querySelectorAll?.('audio, video').forEach(apply);
  }
  globalThis.setHangarMute = (value) => {
    if (muted === value) return;
    muted = value;
    scan(document);
  };
  document.addEventListener('play', event => apply(event.target), true);
  document.addEventListener('volumechange', event => apply(event.target), true);
  new MutationObserver(records => {
    if (!muted) return;
    for (const record of records) for (const node of record.addedNodes) scan(node);
  }).observe(document, { subtree: true, childList: true });
  window.webkit.messageHandlers.hangarPlayback.postMessage('ready');
})();
