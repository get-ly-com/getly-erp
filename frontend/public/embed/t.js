/* ErpJoy website visitor tracking (migration 8453). No dependencies.
   <script async src="https://APP/embed/t.js" data-site="ejs_..." data-require-consent></script>
   - Does nothing when Do Not Track or Global Privacy Control is on (unless the site turned that off in ErpJoy).
   - With data-require-consent it waits for window.erpjoy.consent(true); consent(false) stops it and forgets the id.
   - Sends only: page address (no query string unless the site allows it), title, referrer host, utm tags. */
(function (w, d) {
  'use strict';
  if (w.erpjoy && w.erpjoy.trackLoaded) return;
  var me = d.currentScript || d.querySelector('script[data-site][src*="/embed/t.js"]');
  if (!me) return;
  var KEY = me.getAttribute('data-site') || '';
  if (!/^ejs_[0-9a-f]{24}$/.test(KEY)) return;
  var URL_ = new URL('/api/track/' + KEY, me.src).href;
  var needConsent = me.hasAttribute('data-require-consent');
  var dnt = navigator.doNotTrack === '1' || w.doNotTrack === '1' || navigator.globalPrivacyControl === true;
  var NAME = 'ej_vid', DAYS = 395;
  var granted = !needConsent, vid = null, last = '';

  function newId() {
    var a = new Uint8Array(16);
    (w.crypto || w.msCrypto).getRandomValues(a);
    var s = '';
    for (var i = 0; i < a.length; i++) s += ('0' + a[i].toString(16)).slice(-2);
    return s;
  }
  function readCookie() {
    var m = d.cookie.match(/(?:^|;\s*)ej_vid=([A-Za-z0-9_-]{16,64})/);
    return m ? m[1] : null;
  }
  function store(v) {
    try { localStorage.setItem(NAME, v); } catch (e) { /* storage blocked */ }
    d.cookie = NAME + '=' + v + ';path=/;max-age=' + DAYS * 86400 + ';SameSite=Lax' + (location.protocol === 'https:' ? ';Secure' : '');
  }
  function forget() {
    try { localStorage.removeItem(NAME); } catch (e) { /* storage blocked */ }
    d.cookie = NAME + '=;path=/;max-age=0';
    vid = null;
  }
  function visitor() {
    if (vid) return vid;
    var v = null;
    try { v = localStorage.getItem(NAME); } catch (e) { /* storage blocked */ }
    if (!v || !/^[A-Za-z0-9_-]{16,64}$/.test(v)) v = readCookie() || newId();
    store(v);
    vid = v;
    return v;
  }
  function refHost() {
    try { var h = new URL(d.referrer).hostname; return h && h !== location.hostname ? h : ''; } catch (e) { return ''; }
  }
  function send() {
    if (!granted || location.href === last) return;
    last = location.href;
    var q = new URLSearchParams(location.search);
    var body = JSON.stringify({
      v: visitor(), u: location.href, t: (d.title || '').slice(0, 300), r: refHost(), dnt: dnt,
      us: q.get('utm_source') || '', um: q.get('utm_medium') || '', uc: q.get('utm_campaign') || ''
    });
    try {
      if (navigator.sendBeacon && navigator.sendBeacon(URL_, new Blob([body], { type: 'text/plain' }))) return;
      fetch(URL_, { method: 'POST', body: body, keepalive: true, mode: 'cors', credentials: 'omit', headers: { 'Content-Type': 'text/plain' } });
    } catch (e) { /* never break the host page */ }
  }
  function hook(name) {
    var orig = history[name];
    if (typeof orig !== 'function') return;
    history[name] = function () {
      var out = orig.apply(this, arguments);
      setTimeout(send, 0);
      return out;
    };
  }

  w.erpjoy = w.erpjoy || {};
  w.erpjoy.trackLoaded = true;
  w.erpjoy.consent = function (yes) {
    if (yes) { granted = true; last = ''; send(); } else { granted = false; forget(); }
  };
  w.erpjoy.visitorId = function () { return granted ? visitor() : null; };

  // The site decides in ErpJoy whether to honour DNT/GPC; the server drops these views when it does. When the browser
  // asks not to be tracked we also never create an id here, unless the site has said it does not honour it.
  if (dnt && me.getAttribute('data-ignore-dnt') !== 'true') return;
  hook('pushState');
  hook('replaceState');
  w.addEventListener('popstate', send);
  if (d.readyState === 'loading') d.addEventListener('DOMContentLoaded', send); else send();
})(window, document);
