/* ErpJoy lead form for your own website. Paste:
 *   <script src="https://YOUR-ERPJOY-ADDRESS/embed/form.js" data-form="FORM-KEY" async></script>
 * Optional: data-target="#some-element-id" to draw the form inside that element instead of after the script tag.
 * Draws inside a shadow root (styles never leak in or out). Every text is set with textContent; no innerHTML. */
(function () {
  'use strict';
  var scripts = [];
  if (document.currentScript) scripts.push(document.currentScript);
  var all = document.querySelectorAll('script[data-form]');
  for (var i = 0; i < all.length; i++) if (scripts.indexOf(all[i]) < 0) scripts.push(all[i]);

  var CSS = ':host{all:initial;display:block}' +
    '.f{font:15px/1.45 system-ui,-apple-system,"Segoe UI",Roboto,sans-serif;color:#1f2933;max-width:520px;box-sizing:border-box}' +
    '.f *{box-sizing:border-box}.row{margin:0 0 12px}.lab{display:block;font-weight:600;margin:0 0 4px}' +
    '.req{color:#c0392b;margin-left:2px}' +
    'input[type=text],input[type=email],input[type=tel],textarea,select{width:100%;padding:9px 10px;border:1px solid #cbd2d9;border-radius:6px;font:inherit;color:inherit;background:#fff}' +
    'textarea{min-height:96px;resize:vertical}input:focus,textarea:focus,select:focus{outline:2px solid #2563eb;outline-offset:1px}' +
    '.chk{display:flex;gap:8px;align-items:flex-start;font-weight:400}.chk input{margin-top:3px}' +
    'button{background:#2563eb;color:#fff;border:0;border-radius:6px;padding:10px 18px;font:inherit;font-weight:600;cursor:pointer}' +
    'button[disabled]{opacity:.6;cursor:default}.err{color:#c0392b;margin:0 0 12px}.ok{padding:14px;border-radius:8px;background:#ecfdf5;color:#065f46}' +
    '.hp{position:absolute!important;left:-10000px!important;width:1px;height:1px;overflow:hidden}';

  function el(tag, attrs, text) {
    var n = document.createElement(tag);
    if (attrs) for (var k in attrs) if (Object.prototype.hasOwnProperty.call(attrs, k)) n.setAttribute(k, attrs[k]);
    if (text != null) n.textContent = String(text);
    return n;
  }

  function visitorId() {
    var v = '';
    try { v = window.localStorage.getItem('ej_vid') || ''; } catch (e) { /* storage blocked */ }
    if (!v) {
      var m = document.cookie.match(/(?:^|;\s*)ej_vid=([^;]+)/);
      if (m) { try { v = decodeURIComponent(m[1]); } catch (e) { v = ''; } }
    }
    return /^[A-Za-z0-9_-]{8,64}$/.test(v) ? v : '';
  }

  function safeRedirect(url) {
    try { var u = new URL(url); return u.protocol === 'https:' ? u.href : ''; } catch (e) { return ''; }
  }

  function render(root, api, def, uid) {
    var wrap = el('form', { 'class': 'f', novalidate: 'novalidate' });
    var err = el('p', { 'class': 'err', role: 'alert', hidden: 'hidden' });
    wrap.appendChild(err);
    var inputs = {};
    (def.fields || []).forEach(function (f, idx) {
      var id = 'ej' + uid + '_' + idx;
      var row = el('div', { 'class': 'row' });
      var input;
      if (f.kind === 'checkbox') {
        var lab = el('label', { 'class': 'chk', 'for': id });
        input = el('input', { type: 'checkbox', id: id, name: f.key });
        lab.appendChild(input);
        lab.appendChild(el('span', null, f.label));
        if (f.required) lab.appendChild(el('span', { 'class': 'req', 'aria-hidden': 'true' }, '*'));
        row.appendChild(lab);
      } else {
        var l = el('label', { 'class': 'lab', 'for': id }, f.label);
        if (f.required) l.appendChild(el('span', { 'class': 'req', 'aria-hidden': 'true' }, '*'));
        row.appendChild(l);
        if (f.kind === 'textarea') input = el('textarea', { id: id, name: f.key, maxlength: '5000' });
        else if (f.kind === 'select') {
          input = el('select', { id: id, name: f.key });
          input.appendChild(el('option', { value: '' }, 'Choose…'));
          (f.options || []).forEach(function (o) { input.appendChild(el('option', { value: o }, o)); });
        } else {
          var type = f.kind === 'email' ? 'email' : f.kind === 'phone' ? 'tel' : 'text';
          input = el('input', { type: type, id: id, name: f.key, maxlength: f.kind === 'email' ? '254' : '500',
            autocomplete: f.key === 'name' ? 'name' : f.key === 'email' ? 'email' : f.key === 'phone' ? 'tel' : f.key === 'company' ? 'organization' : 'off' });
        }
        if (f.placeholder) input.setAttribute('placeholder', f.placeholder);
        row.appendChild(input);
      }
      if (f.required) input.setAttribute('aria-required', 'true');
      inputs[f.key] = { field: f, input: input };
      wrap.appendChild(row);
    });
    // Honeypot: hidden from people, filled by bots
    var hp = el('div', { 'class': 'hp', 'aria-hidden': 'true' });
    var hpi = el('input', { type: 'text', name: 'website', tabindex: '-1', autocomplete: 'off' });
    hp.appendChild(hpi);
    wrap.appendChild(hp);
    var btn = el('button', { type: 'submit' }, def.submit_label || 'Send');
    wrap.appendChild(btn);

    function fail(msg) { err.textContent = msg; err.removeAttribute('hidden'); btn.removeAttribute('disabled'); btn.textContent = def.submit_label || 'Send'; }

    wrap.addEventListener('submit', function (ev) {
      ev.preventDefault();
      err.setAttribute('hidden', 'hidden');
      var data = {};
      for (var k in inputs) {
        var it = inputs[k];
        var val = it.field.kind === 'checkbox' ? it.input.checked : String(it.input.value || '').trim();
        if (it.field.required && !val) { it.input.focus(); return fail(it.field.label + ' is required'); }
        if (val) data[k] = val;
      }
      btn.setAttribute('disabled', 'disabled');
      btn.textContent = 'Sending…';
      var body = { data: data, website: hpi.value, page_url: String(location.href).slice(0, 500) };
      var vid = visitorId();
      if (vid) body.visitor_id = vid;
      fetch(api, { method: 'POST', headers: { 'Content-Type': 'application/json' }, body: JSON.stringify(body), credentials: 'omit' })
        .then(function (r) { return r.json().catch(function () { return {}; }).then(function (j) { return { ok: r.ok, j: j }; }); })
        .then(function (res) {
          if (!res.ok) return fail((res.j && res.j.error) || 'That didn’t send. Please try again.');
          var go = res.j.redirect_url ? safeRedirect(res.j.redirect_url) : '';
          if (go) { window.location.href = go; return; }
          var done = el('div', { 'class': 'f' });
          done.appendChild(el('p', { 'class': 'ok', role: 'status' }, res.j.thanks_message || def.thanks_message || 'Thank you.'));
          root.replaceChild(done, wrap);
        })
        .catch(function () { fail('That didn’t send. Check your connection and try again.'); });
    });
    root.appendChild(wrap);
  }

  scripts.forEach(function (s, n) {
    if (s.getAttribute('data-ej-done')) return;
    s.setAttribute('data-ej-done', '1');
    var key = s.getAttribute('data-form') || '';
    if (!/^[0-9a-f]{32}$/.test(key)) return;
    var base;
    try { base = new URL(s.src).origin; } catch (e) { return; }
    var api = base + '/api/forms/' + key;
    var host = el('div', { 'data-erpjoy-form': key });
    var target = s.getAttribute('data-target');
    var into = target ? document.querySelector(target) : null;
    if (into) into.appendChild(host); else if (s.parentNode) s.parentNode.insertBefore(host, s.nextSibling);
    var root = host.attachShadow ? host.attachShadow({ mode: 'closed' }) : host;
    var style = document.createElement('style');
    style.textContent = CSS;
    root.appendChild(style);
    fetch(api, { credentials: 'omit' })
      .then(function (r) { return r.ok ? r.json() : null; })
      .then(function (def) { if (def && def.fields) render(root, api, def, n); })
      .catch(function () { /* stay quiet on the host page */ });
  });
})();
