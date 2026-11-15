import type { NextApiRequest, NextApiResponse } from 'next';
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
    const origin = `https://${req.headers['x-forwarded-host'] || req.headers.host}`;
    res.setHeader('Content-Type', 'application/javascript; charset=utf-8');
    res.setHeader('Cache-Control', 'public, max-age=3600');
    return res.status(200).send(SCRIPT(key, origin));
  }

  if (req.method !== 'POST') return res.status(405).end();
  let body: any = req.body;
  if (typeof body === 'string') { try { body = JSON.parse(body); } catch { body = null; } }
  if (!body || typeof body !== 'object') return res.status(400).json({ error: 'Send JSON' });
  const r = await serverRpc('track_event', {
    p_site: String(body.k || ''), p_visitor: String(body.v || ''), p_name: String(body.n || ''),
    p_props: body.p && typeof body.p === 'object' ? body.p : {}, p_url: body.u ? String(body.u) : null,
    p_email: body.e ? String(body.e) : null, p_session: body.s ? String(body.s) : null
  });
  res.setHeader('Cache-Control', 'no-store');
  return res.status(r.ok ? 204 : 400).end();
}
