/* ErpJoy visitor blocking for your own website (migration 8800). No dependencies, no cookies.
   <script src="https://APP/embed/shield.js" data-site="ejw_..."></script>   (in the <head>, on every page)
   Asks ErpJoy once whether this visitor is blocked and remembers a "no" for 5 minutes in this tab. If ErpJoy can't
   be reached the page opens as normal. It runs in the visitor's browser, so a visitor with scripts off is not stopped. */
(function (w, d) {
  'use strict';
  if (w.erpjoyShield) return;
  w.erpjoyShield = true;
  var me = d.currentScript || d.querySelector('script[data-site][src*="/embed/shield.js"]');
  var key = (me && me.getAttribute('data-site')) || '';
  if (!/^ejw_[0-9a-f]{24}$/.test(key)) return;
  var NAME = 'ej_shield_ok', KEEP = 5 * 60 * 1000;
  var outside = '';
  try { outside = d.referrer && new URL(d.referrer).hostname !== location.hostname ? d.referrer : ''; } catch (e) { /* no referrer */ }
  // A visitor arriving from another site is always asked about, because the site they came from may be blocked
  try { if (!outside && Date.now() - Number(sessionStorage.getItem(NAME)) < KEEP) return; } catch (e) { /* storage blocked */ }

  function samePage(target) {
    try { var u = new URL(target); return u.hostname === location.hostname && u.pathname.replace(/\/+$/, '') === location.pathname.replace(/\/+$/, ''); } catch (e) { return true; }
  }
  function stop(a) {
    if (a.redirect && /^https:\/\//i.test(a.redirect)) { if (!samePage(a.redirect)) location.replace(a.redirect); return; }
    try { w.stop(); } catch (e) { /* old browser */ }
    var box = d.createElement('div'), h = d.createElement('h1'), p = d.createElement('p');
    h.textContent = a.title; p.textContent = a.message;
    h.style.cssText = 'margin:0 0 12px;font-size:22px;line-height:1.3';
    p.style.cssText = 'margin:0;white-space:pre-line';
    box.style.cssText = 'max-width:460px;margin:15vh auto;padding:24px;font:16px/1.6 system-ui,sans-serif;color:#1b1b1b;background:#fff';
    box.appendChild(h); box.appendChild(p);
    var body = d.createElement('body');
    body.appendChild(box);
    if (d.body) d.documentElement.replaceChild(body, d.body); else d.documentElement.appendChild(body);
    d.title = a.title;
  }
  var ctl = w.AbortController ? new AbortController() : null;
  if (ctl) setTimeout(function () { ctl.abort(); }, 4000);
  fetch(new URL('/api/shield/' + key, me.src).href + '?r=' + encodeURIComponent(outside.slice(0, 500)) + '&p=' + encodeURIComponent(location.pathname.slice(0, 150)),
    { credentials: 'omit', signal: ctl ? ctl.signal : undefined })
    .then(function (r) { return r.ok ? r.json() : null; })
    .then(function (a) {
      if (a && a.blocked) return stop(a);
      if (a) try { sessionStorage.setItem(NAME, String(Date.now())); } catch (e) { /* storage blocked */ }
    })
    .catch(function () { /* never break the page */ });
})(window, document);
