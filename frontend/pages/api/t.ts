import type { NextApiRequest, NextApiResponse } from 'next';
import { overLimit, shortHash } from '@/lib/serverDb';
import { serverRpc } from '@/lib/serverRpc';

// Public behaviour tracker for each company's own website or app.
//   GET  /api/t?k=<site key>   the JavaScript snippet (page views, clicks, identify, custom events)
//   POST /api/t                one event: { k, v (visitor), n (name), p (props), u (url), e (email), s (session) }
// Apps (iOS, Android, server) can POST the same JSON directly.

const SCRIPT = (key: string, origin: string) => `(function(w,d){
  if (w.getly && w.getly.loaded) return;
  var K=${JSON.stringify(key)}, U=${JSON.stringify(origin + '/api/t')}, q=(w.getly&&w.getly.q)||[];
  function id(n,days){try{var v=localStorage.getItem(n);if(!v){v=(crypto.randomUUID?crypto.randomUUID():String(Math.random()).slice(2)+Date.now()).replace(/[^A-Za-z0-9_-]/g,'');localStorage.setItem(n,v);}return v;}catch(e){return 'anon'+Date.now();}}
  var V=id('getly_vid'), S=(function(){try{var s=sessionStorage.getItem('getly_sid');if(!s){s=V.slice(0,8)+Date.now().toString(36);sessionStorage.setItem('getly_sid',s);}return s;}catch(e){return V;}})();
  var E=null; try{E=localStorage.getItem('getly_email');}catch(e){}
  function send(n,p){var b=JSON.stringify({k:K,v:V,n:n,p:p||{},u:location.href,e:E,s:S});
    if(navigator.sendBeacon){navigator.sendBeacon(U,new Blob([b],{type:'text/plain'}));}else{fetch(U,{method:'POST',body:b,keepalive:true,headers:{'Content-Type':'text/plain'}});}}
  function api(cmd,a,b){
    if(cmd==='track') send(String(a||'event'),b);
    else if(cmd==='identify'){E=String(a||'');try{localStorage.setItem('getly_email',E);}catch(e){} send('identify',b);}
    else if(cmd==='page') send('page_view',{title:d.title,referrer:d.referrer});
  }
  w.getly=function(){api.apply(null,arguments);}; w.getly.loaded=true; w.getly.visitor=V;
  for(var i=0;i<q.length;i++) api.apply(null,q[i]);
  // In-app messages and the matching in-app experience, shown as a small card
  function post(o,cb){fetch(U,{method:'POST',body:JSON.stringify(o),headers:{'Content-Type':'text/plain'}}).then(function(r){return r.status===200?r.json():null}).then(cb||function(){}).catch(function(){});}
  function esc(t){return String(t||'').replace(/[&<>"']/g,function(c){return {'&':'&amp;','<':'&lt;','>':'&gt;','"':'&quot;',"'":'&#39;'}[c];});}
  function card(m,isExp,fn){var el=d.createElement('div');el.setAttribute('role','dialog');
    el.style.cssText='position:fixed;right:16px;bottom:16px;max-width:340px;z-index:2147483000;background:#fff;color:#16140f;border-radius:14px;box-shadow:0 12px 40px rgba(0,0,0,.18);padding:16px 16px 14px;font:14px/1.45 system-ui,sans-serif';
    var title=String(m.headline||m.title||'').replace(/\{\{first_name\}\}/g,fn||'there'), body=String(m.text||m.body||'').replace(/\{\{first_name\}\}/g,fn||'there');
    el.innerHTML='<button aria-label="Close" style="position:absolute;top:6px;right:8px;border:0;background:none;font-size:18px;cursor:pointer;color:#777">&times;</button><strong style="display:block;margin:0 18px 4px 0">'+esc(title)+'</strong>'+(body?'<div style="color:#555">'+esc(body)+'</div>':'')+(m.button&&/^https?:\/\//i.test(String(m.url||''))?'<a href="'+esc(m.url)+'" style="display:inline-block;margin-top:10px;background:#16140f;color:#fff;padding:7px 14px;border-radius:999px;text-decoration:none">'+esc(m.button)+'</a>':'');
    el.querySelector('button').onclick=function(){el.remove();if(!isExp)post({k:K,v:V,a:'inapp',id:m.id,x:'dismiss'});};
    var a=el.querySelector('a');if(a)a.onclick=function(){post({k:K,v:V,a:'inapp',id:m.id,x:isExp?'experience_click':'click'});};
    d.body.appendChild(el);}
  function inbox(){post({k:K,v:V,a:'inbox'},function(r){if(!r)return;var m=r.messages&&r.messages[0];if(m)card(m,false,r.first_name);else if(r.experience)card(r.experience,true,r.first_name);});}
  if(d.readyState==='loading')d.addEventListener('DOMContentLoaded',function(){setTimeout(inbox,1200);});else setTimeout(inbox,1200);
  api('page');
  var last=location.href; setInterval(function(){if(location.href!==last){last=location.href;api('page');}},1000);
  d.addEventListener('click',function(ev){var el=ev.target&&ev.target.closest&&ev.target.closest('a,button,[data-getly]');if(!el)return;
    send(el.getAttribute('data-getly')||'click',{text:(el.innerText||'').trim().slice(0,80),href:el.getAttribute('href')||undefined});},true);
  w.addEventListener('pagehide',function(){send('page_leave',{});});
})(window,document);`;

export default async function handler(req: NextApiRequest, res: NextApiResponse) {
  res.setHeader('Access-Control-Allow-Origin', '*');
  res.setHeader('Access-Control-Allow-Methods', 'GET, POST, OPTIONS');
  res.setHeader('Access-Control-Allow-Headers', 'Content-Type');
  if (req.method === 'OPTIONS') return res.status(204).end();

  if (req.method === 'GET') {
    const key = String(req.query.k || '');
    if (!/^[A-Za-z0-9_-]{8,64}$/.test(key)) return res.status(400).send('// missing site key');
    // Never build the script's address from a request header: a cached copy must not point anywhere else (security review 2026-11-25)
    const origin = (process.env.APP_ORIGIN || 'https://app.get-ly.com').replace(/\/+$/, '');
    res.setHeader('Content-Type', 'application/javascript; charset=utf-8');
    res.setHeader('Cache-Control', 'public, max-age=3600');
    return res.status(200).send(SCRIPT(key, origin));
  }

  if (req.method !== 'POST') return res.status(405).end();
  let body: any = req.body;
  if (typeof body === 'string') { try { body = JSON.parse(body); } catch { body = null; } }
  if (!body || typeof body !== 'object') return res.status(400).json({ error: 'Send JSON' });
  res.setHeader('Cache-Control', 'no-store');
  // Generous: a busy page sends many events, a flood sends far more
  if (await overLimit(req, res, `track:${shortHash(String(body.k || ''))}`, 600)) return;
  if (body.a === 'inbox') {
    const r = await serverRpc('inapp_fetch', { p_site: String(body.k || ''), p_visitor: String(body.v || '') });
    return r.ok && r.data ? res.status(200).json(r.data) : res.status(204).end();
  }
  if (body.a === 'inapp') {
    if (!/^[0-9a-f-]{36}$/.test(String(body.id || ''))) return res.status(400).end();
    await serverRpc('inapp_action', { p_site: String(body.k || ''), p_visitor: String(body.v || ''), p_id: String(body.id), p_action: String(body.x || 'dismiss') });
    return res.status(204).end();
  }
  const r = await serverRpc('track_event', {
    p_site: String(body.k || ''), p_visitor: String(body.v || ''), p_name: String(body.n || ''),
    p_props: body.p && typeof body.p === 'object' ? body.p : {}, p_url: body.u ? String(body.u) : null,
    p_email: body.e ? String(body.e) : null, p_session: body.s ? String(body.s) : null
  });
  res.setHeader('Cache-Control', 'no-store');
  return res.status(r.ok ? 204 : 400).end();
}
