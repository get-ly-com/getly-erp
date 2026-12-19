/* ErpJoy clickwrap (migration 8550). Put on any page:
 *   <div data-erpjoy-terms="cw_..."></div>
 *   <script src="https://app.erpjoy.com/clickwrap.js" async></script>
 * It shows "I agree to the <terms> (version N)" with a link to read them. When ticked it records the acceptance
 * with the email from the form field named by data-email-field (default: the first input[type=email] in the same
 * form) or data-external-id, and blocks the form's submit until the box is ticked.
 * Events: the div fires "erpjoy-terms-accepted" with detail {receipt, version, sha256}.
 */
(function () {
  var script = document.currentScript;
  var base = (script && script.src) ? new URL(script.src).origin : 'https://app.erpjoy.com';
  function api(body) {
    return fetch(base + '/api/docs/clickwrap', { method: 'POST', headers: { 'Content-Type': 'application/json' }, body: JSON.stringify(body) })
      .then(function (r) { return r.json().then(function (o) { if (!r.ok) throw new Error(o && o.error || 'Could not save'); return o; }); });
  }
  function mount(el) {
    if (el.getAttribute('data-erpjoy-ready')) return;
    el.setAttribute('data-erpjoy-ready', '1');
    var key = el.getAttribute('data-erpjoy-terms');
    api({ action: 'get', key: key }).then(function (t) {
      var id = 'erpjoy-terms-' + Math.random().toString(36).slice(2);
      var label = document.createElement('label');
      label.setAttribute('for', id);
      label.style.cssText = 'display:flex;gap:8px;align-items:flex-start;font:inherit';
      var box = document.createElement('input');
      box.type = 'checkbox'; box.id = id; box.required = true;
      var span = document.createElement('span');
      span.appendChild(document.createTextNode('I agree to the '));
      var a = document.createElement('a');
      a.href = base + '/t/' + encodeURIComponent(key); a.target = '_blank'; a.rel = 'noopener';
      a.textContent = t.name + ' (version ' + t.version + ')';
      span.appendChild(a);
      var msg = document.createElement('div');
      msg.setAttribute('role', 'alert'); msg.style.cssText = 'font-size:0.85em;color:#b00020';
      label.appendChild(box); label.appendChild(span);
      el.textContent = ''; el.appendChild(label); el.appendChild(msg);
      var form = el.closest('form');
      var saved = null;
      function who() {
        var ext = el.getAttribute('data-external-id');
        var field = el.getAttribute('data-email-field');
        var input = field ? document.querySelector('[name="' + field + '"]') : (form && form.querySelector('input[type=email]'));
        return { email: input && input.value || null, external_id: ext || null };
      }
      function save() {
        var w = who();
        if (!w.email && !w.external_id) { msg.textContent = 'Enter your email first.'; box.checked = false; return Promise.reject(); }
        msg.textContent = '';
        return api({ action: 'accept', key: key, version_id: t.version_id, email: w.email, external_id: w.external_id, page_url: location.href })
          .then(function (r) { saved = r; el.dispatchEvent(new CustomEvent('erpjoy-terms-accepted', { bubbles: true, detail: r })); return r; })
          .catch(function (e) { box.checked = false; msg.textContent = e && e.message || 'Could not save'; throw e; });
      }
      box.addEventListener('change', function () { if (box.checked && !form) save(); });
      if (form) {
        form.addEventListener('submit', function (ev) {
          if (saved) return;
          ev.preventDefault();
          if (!box.checked) { msg.textContent = 'Please tick the box to agree.'; return; }
          save().then(function () { if (form.requestSubmit) form.requestSubmit(); else form.submit(); }, function () {});
        });
      }
    }).catch(function (e) { el.textContent = (e && e.message) || 'Terms unavailable'; });
  }
  function scan() { document.querySelectorAll('[data-erpjoy-terms]').forEach(mount); }
  if (document.readyState === 'loading') document.addEventListener('DOMContentLoaded', scan); else scan();
})();
