// Evaluated by Chromium at the configured top-level service origin.
(() => {
  if (window.top !== window || !window.PushManager || window.__hangarPushInstalled) return;
  const proto = PushManager.prototype;
  const subscribe = proto.subscribe, get = proto.getSubscription;
  const encode = bytes => btoa(String.fromCharCode(...bytes)).replaceAll('+','-').replaceAll('/','_').replace(/=+$/, '');
  const decode = text => Uint8Array.from(atob(text.replaceAll('-','+').replaceAll('_','/')), c => c.charCodeAt(0)).buffer;
  function request(operation, vapid = '') {
    if (!document.documentElement || document.querySelector('meta[data-hangar-push]')) return Promise.resolve(null);
    return new Promise(resolve => {
      const node = document.createElement('meta');
      const id = crypto.randomUUID();
      node.dataset.hangarPush = JSON.stringify({id, operation, vapid});
      function finish(value) { clearTimeout(timer); observer.disconnect(); node.remove(); resolve(value); }
      const observer = new MutationObserver(() => {
        try { finish(JSON.parse(node.dataset.hangarReply)); } catch { finish(null); }
      });
      const timer = setTimeout(() => finish(null), 60000);
      observer.observe(node, {attributes:true, attributeFilter:['data-hangar-reply']});
      document.documentElement.appendChild(node);
    });
  }
  function wrap(value, options) {
    if (!value?.endpoint || !value.p256dh || !value.auth) return null;
    return {endpoint:value.endpoint,expirationTime:null,options,
      getKey: name => ['p256dh','auth'].includes(name) ? decode(value[name]) : null,
      toJSON: () => ({endpoint:value.endpoint,expirationTime:null,keys:{p256dh:value.p256dh,auth:value.auth}}),
      unsubscribe: async () => (await request('unsubscribe')) !== null};
  }
  proto.subscribe = async function(options) {
    if (Notification.permission === 'granted' && options?.applicationServerKey) {
      const key = options.applicationServerKey;
      const bytes = typeof key === 'string' ? null : ArrayBuffer.isView(key)
        ? new Uint8Array(key.buffer,key.byteOffset,key.byteLength) : new Uint8Array(key);
      if (bytes?.length === 65 || typeof key === 'string' && key.length <= 96) {
        const local = wrap(await request('subscribe',bytes ? encode(bytes) : key),options);
        if (local) return local;
      }
    }
    return subscribe.call(this,options);
  };
  proto.getSubscription = async function() {
    return (Notification.permission === 'granted' && wrap(await request('get'),{})) || get.call(this);
  };
  Object.defineProperty(window,'__hangarPushInstalled',{value:true});
})();
