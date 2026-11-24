import Head from 'next/head';
import Script from 'next/script';
import { createContext, CSSProperties, FormEvent, useContext, useEffect, useMemo, useRef, useState } from 'react';
import { getSupabase } from '@/lib/supabase';
import { store } from '@/lib/ui';
import g from '@/styles/shopGrowth.module.css';

// Web shop growth tools (Shop > Grow, migration 1550): chat and WhatsApp, welcome offer, spin the wheel,
// recent-sales popups, share buttons, Instagram posts, analytics tags, hreflang links, geo rules, search
// synonyms, "often bought together", colour swatches, variant pictures and personalisation fields.
// Everything here is switched on by the shop owner; with nothing set up, nothing shows.

export type Field = { label: string; kind?: 'text' | 'choice' | 'colour'; max?: number; required?: boolean; choices?: string[]; preview?: boolean };
export type ProductExtras = { swatches?: Record<string, Record<string, string>>; fields?: Field[]; variant_images?: Record<string, string> };
export type Growth = {
  country: string | null;
  chat?: { whatsapp?: string; whatsapp_message?: string; live_on: boolean; bot_on: boolean; greeting?: string; side?: string; questions: string[] } | null;
  welcome?: { headline: string; line?: string; delay: number; offer?: string | null } | null;
  wheel?: { title: string; trigger: string; delay: number; slices: string[] } | null;
  proof?: { delay: number } | null;
  share?: { networks: string[]; unlock: boolean; unlock_line?: string } | null;
  instagram?: { handle?: string; posts: string[] } | null;
  tracking?: { ga4?: string; gtm?: string; meta_pixel?: string; tiktok_pixel?: string } | null;
  hreflang: { lang: string; url: string }[];
  recs: { on: boolean; title: string };
  geo: { hide?: string[]; message?: string | null; redirect?: string | null };
  search: { synonyms: Record<string, string[]>; redirects: Record<string, string> };
  products: Record<string, ProductExtras>;
};

const call = async (name: string, args: Record<string, unknown>) => {
  const { data, error } = await getSupabase().schema('commerce').rpc(name, args);
  if (error) throw new Error(error.code === 'P0001' ? error.message : 'Something went wrong. Please try again.');
  return data as any;
};
const EMAIL = /^[^@\s]+@[^@\s]+\.[^@\s]+$/;
const reduceMotion = () => typeof window !== 'undefined' && window.matchMedia?.('(prefers-reduced-motion: reduce)').matches;

const GrowthContext = createContext<{ growth: Growth | null; slug: string }>({ growth: null, slug: '' });
export const GrowthProvider = GrowthContext.Provider;
export const useGrowth = () => useContext(GrowthContext);

// Loads the visitor's country, then the shop's growth settings for it
export function useGrowthData(slug: string, ready: boolean) {
  const [growth, setGrowth] = useState<Growth | null>(null);
  useEffect(() => {
    if (!ready || !slug) return;
    let live = true;
    (async () => {
      let country: string | null = null;
      try {
        const r = await fetch('/api/shop/geo', { cache: 'no-store' });
        if (r.ok) country = (await r.json())?.country || null;
      } catch { /* country stays unknown */ }
      try {
        const data = await call('shop_growth_public', { p_slug: slug, p_country: country });
        if (live && data) setGrowth(data);
      } catch { /* the shop works without these extras */ }
    })();
    return () => { live = false; };
  }, [slug, ready]);
  return growth;
}

// Words that mean the same (Shop > Search): "tee" also finds "t-shirt"
export function expandTerm(growth: Growth | null, term: string): string[] {
  const syn = growth?.search?.synonyms || {};
  const out = new Set([term]);
  for (const [key, list] of Object.entries(syn)) {
    const all = [key, ...(list || [])];
    if (all.includes(term)) all.forEach((w) => out.add(w));
  }
  return Array.from(out);
}
export const searchRedirect = (growth: Growth | null, query: string) => growth?.search?.redirects?.[query.trim().toLowerCase()] || null;

// Sends one shop event to whichever analytics tags the shop has set up
export function track(event: 'view_item' | 'add_to_cart' | 'begin_checkout' | 'purchase' | 'search', data: Record<string, any>) {
  if (typeof window === 'undefined') return;
  const w = window as any;
  try {
    if (typeof w.gtag === 'function') w.gtag('event', event, data);
    if (Array.isArray(w.dataLayer)) w.dataLayer.push({ event, ecommerce: data });
    const meta: Record<string, string> = { view_item: 'ViewContent', add_to_cart: 'AddToCart', begin_checkout: 'InitiateCheckout', purchase: 'Purchase', search: 'Search' };
    if (typeof w.fbq === 'function') w.fbq('track', meta[event], { value: data.value, currency: data.currency, content_ids: (data.items || []).map((x: any) => x.item_id), search_string: data.search_term });
    const tt: Record<string, string> = { view_item: 'ViewContent', add_to_cart: 'AddToCart', begin_checkout: 'InitiateCheckout', purchase: 'CompletePayment', search: 'Search' };
    if (w.ttq?.track) w.ttq.track(tt[event], { value: data.value, currency: data.currency });
  } catch { /* a blocked tag never breaks the shop */ }
}

// ------------------------------------------------------------------------------------------------ the layer

export function GrowthLayer({ slug, accentStyle }: { slug: string; accentStyle?: CSSProperties }) {
  const { growth } = useGrowth();
  if (!growth) return null;
  return (
    <>
      <Tags growth={growth} />
      {growth.hreflang?.length > 0 && (
        <Head>{growth.hreflang.map((h) => <link key={h.lang} rel="alternate" hrefLang={h.lang} href={h.url} />)}</Head>
      )}
      <GeoNotice growth={growth} />
      {growth.proof && <RecentSales slug={slug} delay={growth.proof.delay} />}
      <Popups slug={slug} growth={growth} accentStyle={accentStyle} />
      {growth.chat && (growth.chat.whatsapp || growth.chat.live_on || growth.chat.bot_on) && <ChatWidget slug={slug} chat={growth.chat} accentStyle={accentStyle} />}
    </>
  );
}

function Tags({ growth }: { growth: Growth }) {
  const t = growth.tracking || {};
  return (
    <>
      {t.ga4 && <>
        <Script id="gl-ga4-src" src={`https://www.googletagmanager.com/gtag/js?id=${t.ga4}`} strategy="afterInteractive" />
        <Script id="gl-ga4" strategy="afterInteractive">{`window.dataLayer=window.dataLayer||[];function gtag(){dataLayer.push(arguments);}window.gtag=gtag;gtag('js',new Date());gtag('config','${t.ga4}');`}</Script>
      </>}
      {t.gtm && <Script id="gl-gtm" strategy="afterInteractive">{`(function(w,d,s,l,i){w[l]=w[l]||[];w[l].push({'gtm.start':new Date().getTime(),event:'gtm.js'});var f=d.getElementsByTagName(s)[0],j=d.createElement(s),dl=l!='dataLayer'?'&l='+l:'';j.async=true;j.src='https://www.googletagmanager.com/gtm.js?id='+i+dl;f.parentNode.insertBefore(j,f);})(window,document,'script','dataLayer','${t.gtm}');`}</Script>}
      {t.meta_pixel && <Script id="gl-meta" strategy="afterInteractive">{`!function(f,b,e,v,n,t,s){if(f.fbq)return;n=f.fbq=function(){n.callMethod?n.callMethod.apply(n,arguments):n.queue.push(arguments)};if(!f._fbq)f._fbq=n;n.push=n;n.loaded=!0;n.version='2.0';n.queue=[];t=b.createElement(e);t.async=!0;t.src=v;s=b.getElementsByTagName(e)[0];s.parentNode.insertBefore(t,s)}(window,document,'script','https://connect.facebook.net/en_US/fbevents.js');fbq('init','${t.meta_pixel}');fbq('track','PageView');`}</Script>}
      {t.tiktok_pixel && <Script id="gl-tiktok" strategy="afterInteractive">{`!function(w,d,t){w.TiktokAnalyticsObject=t;var ttq=w[t]=w[t]||[];ttq.methods=["page","track","identify","instances","debug","on","off","once","ready","alias","group","enableCookie","disableCookie"];ttq.setAndDefer=function(t,e){t[e]=function(){t.push([e].concat(Array.prototype.slice.call(arguments,0)))}};for(var i=0;i<ttq.methods.length;i++)ttq.setAndDefer(ttq,ttq.methods[i]);ttq.load=function(e){var i="https://analytics.tiktok.com/i18n/pixel/events.js";ttq._i=ttq._i||{};ttq._i[e]=[];ttq._i[e]._u=i;var o=d.createElement("script");o.type="text/javascript";o.async=!0;o.src=i+"?sdkid="+e+"&lib="+t;var a=d.getElementsByTagName("script")[0];a.parentNode.insertBefore(o,a)};ttq.load('${t.tiktok_pixel}');ttq.page();}(window,document,'ttq');`}</Script>}
    </>
  );
}

function GeoNotice({ growth }: { growth: Growth }) {
  const [shut, setShut] = useState(false);
  const geo = growth.geo || {};
  useEffect(() => {
    if (!geo.redirect) return;
    // Only once per visit, so a shopper who comes back from the other site can still look around
    const key = `shop-geo-sent:${geo.redirect}`;
    try {
      if (sessionStorage.getItem(key)) return;
      sessionStorage.setItem(key, '1');
    } catch { /* storage blocked: still send */ }
    window.location.assign(geo.redirect);
  }, [geo.redirect]);
  if (!geo.message || shut) return null;
  return (
    <div className={g.geoBar} role="status">
      <span>{geo.message}</span>
      <button type="button" className={g.linkBtn} onClick={() => setShut(true)} aria-label="Close this message">Close</button>
    </div>
  );
}

// ------------------------------------------------------------------------------------------------ recent sales

function ago(at: string) {
  const m = Math.max(1, Math.round((Date.now() - new Date(at).getTime()) / 60000));
  if (m < 60) return `${m} ${m === 1 ? 'minute' : 'minutes'} ago`;
  const h = Math.round(m / 60);
  if (h < 24) return `${h} ${h === 1 ? 'hour' : 'hours'} ago`;
  const d = Math.round(h / 24);
  return `${d} ${d === 1 ? 'day' : 'days'} ago`;
}

function RecentSales({ slug, delay }: { slug: string; delay: number }) {
  const [list, setList] = useState<{ product: string; city: string | null; at: string }[]>([]);
  const [n, setN] = useState(-1);
  useEffect(() => { call('shop_recent_sales', { p_slug: slug }).then((x) => setList(Array.isArray(x) ? x : [])).catch(() => undefined); }, [slug]);
  useEffect(() => {
    if (!list.length) return undefined;
    let i = 0;
    const show = () => { setN(i % list.length); i += 1; window.setTimeout(() => setN(-1), 6000); };
    const first = window.setTimeout(show, Math.max(3, delay) * 1000);
    const every = window.setInterval(show, Math.max(3, delay) * 1000 + 14000);
    return () => { window.clearTimeout(first); window.clearInterval(every); };
  }, [list, delay]);
  const sale = n >= 0 ? list[n] : null;
  return (
    <div className={g.proofWrap} aria-live="polite">
      {sale && (
        <div className={g.proof}>
          <strong>{sale.product}</strong>
          <span>Bought {sale.city ? `in ${sale.city} ` : ''}{ago(sale.at)}</span>
        </div>
      )}
    </div>
  );
}

// ------------------------------------------------------------------------------------------------ popups

function Popups({ slug, growth, accentStyle }: { slug: string; growth: Growth; accentStyle?: CSSProperties }) {
  const [open, setOpen] = useState<'' | 'welcome' | 'wheel'>('');
  const seenKey = `shop-popup-seen:${slug}`;
  useEffect(() => {
    const kind = growth.wheel ? 'wheel' : growth.welcome ? 'welcome' : '';
    if (!kind || store.get<string>(seenKey, '')) return undefined;
    const delay = kind === 'wheel' ? growth.wheel!.delay : growth.welcome!.delay;
    const trigger = kind === 'wheel' ? growth.wheel!.trigger : 'delay';
    const fire = () => { if (!store.get<string>(seenKey, '')) setOpen(kind); };
    if (trigger === 'exit') {
      const onLeave = (e: MouseEvent) => { if (e.clientY <= 0) fire(); };
      document.addEventListener('mouseout', onLeave);
      // Phones have no mouse to leave with, so fall back to the delay
      const t = window.setTimeout(fire, Math.max(delay, 20) * 1000);
      return () => { document.removeEventListener('mouseout', onLeave); window.clearTimeout(t); };
    }
    const t = window.setTimeout(fire, Math.max(0, delay) * 1000);
    return () => window.clearTimeout(t);
  }, [growth.wheel, growth.welcome, seenKey]);
  const close = () => { store.set(seenKey, new Date().toISOString()); setOpen(''); };
  if (!open) return null;
  return (
    <div className={g.backdrop} role="presentation" onClick={(e) => { if (e.target === e.currentTarget) close(); }}>
      <div className={g.dialog} role="dialog" aria-modal="true" aria-labelledby="gl-popup-title">
        <button type="button" className={g.x} onClick={close} aria-label="Close">×</button>
        {open === 'wheel' && growth.wheel ? <Wheel slug={slug} wheel={growth.wheel} accentStyle={accentStyle} onDone={() => store.set(seenKey, new Date().toISOString())} />
          : growth.welcome ? <Welcome slug={slug} welcome={growth.welcome} accentStyle={accentStyle} onDone={() => store.set(seenKey, new Date().toISOString())} /> : null}
      </div>
    </div>
  );
}

function CodeReveal({ code, line }: { code: string; line?: string }) {
  const [copied, setCopied] = useState(false);
  return (
    <div className={g.reveal}>
      <span className={g.code}>{code}</span>
      <button type="button" onClick={() => { navigator.clipboard?.writeText(code).then(() => setCopied(true)).catch(() => undefined); }}>{copied ? 'Copied' : 'Copy code'}</button>
      <p className={g.small}>{line || 'Type this code at checkout.'}</p>
    </div>
  );
}

function Welcome({ slug, welcome, accentStyle, onDone }: { slug: string; welcome: NonNullable<Growth['welcome']>; accentStyle?: CSSProperties; onDone: () => void }) {
  const [email, setEmail] = useState('');
  const [website, setWebsite] = useState('');
  const [code, setCode] = useState('');
  const [error, setError] = useState('');
  const [busy, setBusy] = useState(false);
  const submit = async (e: FormEvent) => {
    e.preventDefault();
    if (!EMAIL.test(email.trim())) { setError('Please enter a valid email'); return; }
    setBusy(true); setError('');
    try {
      const r = await call('shop_claim_welcome', { p_slug: slug, p_data: { email: email.trim(), website } });
      setCode(r.code); onDone();
    } catch (err: any) { setError(err.message); } finally { setBusy(false); }
  };
  return (
    <div className={g.popBody}>
      {welcome.offer && <span className={g.badge}>{welcome.offer}</span>}
      <h2 id="gl-popup-title">{welcome.headline}</h2>
      {welcome.line && <p>{welcome.line}</p>}
      {code ? <CodeReveal code={code} /> : (
        <form onSubmit={submit} className={g.form}>
          <label className={g.sr} htmlFor="gl-welcome-email">Your email</label>
          <input id="gl-welcome-email" type="email" autoComplete="email" placeholder="Your email" value={email} onChange={(e) => setEmail(e.target.value)} required />
          <input className={g.hp} tabIndex={-1} autoComplete="off" aria-hidden="true" value={website} onChange={(e) => setWebsite(e.target.value)} name="website" />
          <button type="submit" className="primary" style={accentStyle} disabled={busy}>{busy ? 'One moment...' : 'Get my code'}</button>
          {error && <p className={g.err} role="alert">{error}</p>}
          <p className={g.small}>For your first order. We only use your email to send the code and news from this shop.</p>
        </form>
      )}
    </div>
  );
}

const SLICE_TONES = ['var(--accent, #222)', 'var(--sunken, #eee)'];

function Wheel({ slug, wheel, accentStyle, onDone }: { slug: string; wheel: NonNullable<Growth['wheel']>; accentStyle?: CSSProperties; onDone: () => void }) {
  const [email, setEmail] = useState('');
  const [website, setWebsite] = useState('');
  const [turn, setTurn] = useState(0);
  const [result, setResult] = useState<{ prize: string; code: string | null } | null>(null);
  const [error, setError] = useState('');
  const [busy, setBusy] = useState(false);
  const n = wheel.slices.length;
  const step = 360 / n;
  const spin = async (e: FormEvent) => {
    e.preventDefault();
    if (!EMAIL.test(email.trim())) { setError('Please enter a valid email'); return; }
    setBusy(true); setError('');
    try {
      const r = await call('shop_spin_wheel', { p_slug: slug, p_data: { email: email.trim(), website } });
      const slice = Number(r.slice ?? 0);
      // Land the chosen slice under the pointer at the top
      const target = 360 * (reduceMotion() ? 0 : 6) + (360 - (slice * step + step / 2));
      setTurn(target);
      window.setTimeout(() => { setResult({ prize: r.prize, code: r.code }); onDone(); }, reduceMotion() ? 50 : 4200);
    } catch (err: any) { setError(err.message); setBusy(false); }
  };
  const paths = wheel.slices.map((label, i) => {
    const a0 = (i * step - 90) * Math.PI / 180;
    const a1 = ((i + 1) * step - 90) * Math.PI / 180;
    const mid = ((i + 0.5) * step - 90) * Math.PI / 180;
    const large = step > 180 ? 1 : 0;
    return {
      d: `M100 100 L${100 + 96 * Math.cos(a0)} ${100 + 96 * Math.sin(a0)} A96 96 0 ${large} 1 ${100 + 96 * Math.cos(a1)} ${100 + 96 * Math.sin(a1)} Z`,
      tx: 100 + 60 * Math.cos(mid), ty: 100 + 60 * Math.sin(mid), rot: (i + 0.5) * step, label, dark: i % 2 === 0
    };
  });
  return (
    <div className={g.popBody}>
      <h2 id="gl-popup-title">{wheel.title}</h2>
      <div className={g.wheelBox}>
        <span className={g.pointer} aria-hidden="true" />
        <svg viewBox="0 0 200 200" className={g.wheel} style={{ transform: `rotate(${turn}deg)` }} role="img" aria-label={`Prize wheel with ${n} slices: ${wheel.slices.join(', ')}`}>
          {paths.map((p, i) => (
            <g key={i}>
              <path d={p.d} fill={SLICE_TONES[i % 2]} stroke="var(--surface, #fff)" strokeWidth="1.5" />
              <text x={p.tx} y={p.ty} transform={`rotate(${p.rot} ${p.tx} ${p.ty})`} textAnchor="middle" dominantBaseline="middle"
                className={p.dark ? g.sliceTextOn : g.sliceText}>{p.label.length > 14 ? `${p.label.slice(0, 13)}…` : p.label}</text>
            </g>
          ))}
          <circle cx="100" cy="100" r="10" fill="var(--surface, #fff)" />
        </svg>
      </div>
      {result ? (
        result.code ? <><p className={g.win}>You won: <strong>{result.prize}</strong></p><CodeReveal code={result.code} /></>
          : <p className={g.win}>{result.prize}. Thanks for playing!</p>
      ) : (
        <form onSubmit={spin} className={g.form}>
          <label className={g.sr} htmlFor="gl-wheel-email">Your email</label>
          <input id="gl-wheel-email" type="email" autoComplete="email" placeholder="Your email to spin" value={email} onChange={(e) => setEmail(e.target.value)} required />
          <input className={g.hp} tabIndex={-1} autoComplete="off" aria-hidden="true" value={website} onChange={(e) => setWebsite(e.target.value)} name="website" />
          <button type="submit" className="primary" style={accentStyle} disabled={busy}>{busy ? 'Spinning...' : 'Spin'}</button>
          {error && <p className={g.err} role="alert">{error}</p>}
          <p className={g.small}>One spin per email.</p>
        </form>
      )}
    </div>
  );
}

// ------------------------------------------------------------------------------------------------ chat

type Msg = { id: number; sender: 'shopper' | 'staff' | 'bot'; body: string; at: string };

function ChatWidget({ slug, chat, accentStyle }: { slug: string; chat: NonNullable<Growth['chat']>; accentStyle?: CSSProperties }) {
  const tokenKey = `shop-chat:${slug}`;
  const [open, setOpen] = useState(false);
  const [token, setToken] = useState('');
  const [msgs, setMsgs] = useState<Msg[]>([]);
  const [text, setText] = useState('');
  const [email, setEmail] = useState('');
  const [error, setError] = useState('');
  const [busy, setBusy] = useState(false);
  const list = useRef<HTMLDivElement>(null);
  const canChat = chat.live_on || chat.bot_on;
  const wa = chat.whatsapp ? `https://wa.me/${chat.whatsapp}${chat.whatsapp_message ? `?text=${encodeURIComponent(chat.whatsapp_message)}` : ''}` : '';

  useEffect(() => { setToken(store.get<string>(tokenKey, '')); }, [tokenKey]);
  useEffect(() => {
    if (!open || !token) return undefined;
    let live = true;
    const poll = () => call('shop_chat_poll', { p_slug: slug, p_token: token }).then((r) => { if (live && r?.messages) setMsgs(r.messages); }).catch(() => undefined);
    poll();
    const t = window.setInterval(poll, 6000);
    return () => { live = false; window.clearInterval(t); };
  }, [open, token, slug]);
  useEffect(() => { list.current?.scrollTo({ top: list.current.scrollHeight }); }, [msgs, open]);

  const send = async (body: string) => {
    if (!body.trim()) return;
    setBusy(true); setError('');
    try {
      const r = await call('shop_chat_send', { p_slug: slug, p_data: { token: token || null, body: body.trim(), email: email.trim() || null, page: window.location.pathname } });
      if (r?.token && r.token !== token) { setToken(r.token); store.set(tokenKey, r.token); }
      setMsgs(r?.messages || []);
      setText('');
    } catch (err: any) { setError(err.message); } finally { setBusy(false); }
  };

  if (!canChat && wa) {
    return (
      <a className={`${g.fab} ${chat.side === 'left' ? g.left : ''} ${g.wa}`} href={wa} target="_blank" rel="noreferrer" aria-label="Chat with us on WhatsApp">
        <WaIcon /> <span>WhatsApp</span>
      </a>
    );
  }
  return (
    <>
      {open && (
        <section className={`${g.chat} ${chat.side === 'left' ? g.left : ''}`} aria-label="Chat with the shop">
          <header className={g.chatHead}>
            <strong>Chat with us</strong>
            <button type="button" className={g.linkBtn} onClick={() => setOpen(false)} aria-label="Close chat">Close</button>
          </header>
          <div className={g.msgs} ref={list} aria-live="polite">
            <p className={`${g.msg} ${g.them}`}>{chat.greeting || 'Hi! How can we help?'}</p>
            {msgs.map((m) => <p key={m.id} className={`${g.msg} ${m.sender === 'shopper' ? g.me : g.them}`}>{m.body}</p>)}
            {!msgs.length && chat.questions.length > 0 && (
              <div className={g.chips}>
                {chat.questions.slice(0, 6).map((q) => <button key={q} type="button" onClick={() => send(q)} disabled={busy}>{q}</button>)}
              </div>
            )}
          </div>
          {error && <p className={g.err} role="alert">{error}</p>}
          <form className={g.chatForm} onSubmit={(e) => { e.preventDefault(); send(text); }}>
            {!token && chat.live_on && (
              <input type="email" autoComplete="email" placeholder="Your email, so we can reply (optional)" value={email} onChange={(e) => setEmail(e.target.value)} aria-label="Your email" />
            )}
            <div className={g.row}>
              <input value={text} onChange={(e) => setText(e.target.value)} placeholder="Write a message" aria-label="Message" maxLength={1000} />
              <button type="submit" className="primary" style={accentStyle} disabled={busy || !text.trim()}>Send</button>
            </div>
            {wa && <a className={g.small} href={wa} target="_blank" rel="noreferrer">Or message us on WhatsApp</a>}
          </form>
        </section>
      )}
      <button type="button" className={`${g.fab} ${chat.side === 'left' ? g.left : ''}`} style={accentStyle} onClick={() => setOpen((x) => !x)} aria-expanded={open} aria-label={open ? 'Close chat' : 'Chat with us'}>
        <ChatIcon /> <span>{open ? 'Close' : 'Chat'}</span>
      </button>
    </>
  );
}

const ChatIcon = () => <svg width="18" height="18" viewBox="0 0 24 24" fill="none" stroke="currentColor" strokeWidth="2" strokeLinecap="round" strokeLinejoin="round" aria-hidden="true"><path d="M21 12a8 8 0 0 1-11.6 7.1L4 20l1-4.6A8 8 0 1 1 21 12Z" /></svg>;
const WaIcon = () => <svg width="18" height="18" viewBox="0 0 24 24" fill="currentColor" aria-hidden="true"><path d="M12 2a10 10 0 0 0-8.6 15.1L2 22l5-1.3A10 10 0 1 0 12 2Zm5.2 14.2c-.2.6-1.3 1.2-1.8 1.2-.5.1-1 .1-3.3-.8-2.8-1.1-4.5-3.9-4.7-4.1-.1-.2-1.1-1.5-1.1-2.9s.7-2 1-2.3c.2-.3.5-.3.7-.3h.5c.2 0 .4 0 .6.5l.8 2c.1.2.1.3 0 .5l-.4.6-.4.4c-.1.1-.3.3-.1.6.2.3.7 1.2 1.6 2 1.1 1 2 1.3 2.3 1.4.3.1.4.1.6-.1l.8-1c.2-.2.4-.2.6-.1l1.9.9c.3.1.4.2.5.3.1.2.1.7-.1 1.2Z" /></svg>;

// ------------------------------------------------------------------------------------------------ product page pieces

export function ShareBar({ slug, url, name }: { slug: string; url: string; name: string }) {
  const { growth } = useGrowth();
  const [unlocked, setUnlocked] = useState('');
  const [copied, setCopied] = useState(false);
  const share = growth?.share;
  if (!share) return null;
  const u = encodeURIComponent(url);
  const t = encodeURIComponent(name);
  const links: Record<string, [string, string]> = {
    whatsapp: ['WhatsApp', `https://wa.me/?text=${t}%20${u}`],
    facebook: ['Facebook', `https://www.facebook.com/sharer/sharer.php?u=${u}`],
    x: ['X', `https://twitter.com/intent/tweet?url=${u}&text=${t}`],
    pinterest: ['Pinterest', `https://pinterest.com/pin/create/button/?url=${u}&description=${t}`],
    linkedin: ['LinkedIn', `https://www.linkedin.com/sharing/share-offsite/?url=${u}`],
    telegram: ['Telegram', `https://t.me/share/url?url=${u}&text=${t}`],
    email: ['Email', `mailto:?subject=${t}&body=${u}`]
  };
  const shared = () => {
    if (!share.unlock || unlocked) return;
    call('shop_share_unlock', { p_slug: slug }).then((r) => { if (r?.code) setUnlocked(r.code); }).catch(() => undefined);
  };
  return (
    <section className={g.share} aria-label="Share">
      {share.unlock && !unlocked && <p className={g.small}>{share.unlock_line || 'Share this with a friend and get a discount code.'}</p>}
      <div className={g.shareRow}>
        {share.networks.filter((n) => links[n]).map((n) => (
          <a key={n} href={links[n][1]} target="_blank" rel="noreferrer" onClick={shared}>{links[n][0]}</a>
        ))}
        {share.networks.includes('copy') && (
          <button type="button" onClick={() => { navigator.clipboard?.writeText(url).then(() => { setCopied(true); shared(); }).catch(() => undefined); }}>{copied ? 'Link copied' : 'Copy link'}</button>
        )}
      </div>
      {unlocked && <CodeReveal code={unlocked} line="Thanks for sharing! Type this code at checkout." />}
    </section>
  );
}

export function InstagramGrid() {
  const { growth } = useGrowth();
  const ig = growth?.instagram;
  if (!ig || !ig.posts.length) return null;
  const handle = (ig.handle || '').replace(/^@/, '');
  return (
    <section className={g.insta} aria-label="Instagram">
      <h2>{handle ? <a href={`https://www.instagram.com/${handle}/`} target="_blank" rel="noreferrer">@{handle} on Instagram</a> : 'On Instagram'}</h2>
      <div className={g.instaGrid}>
        {ig.posts.map((p) => {
          const embed = `${p.replace(/\/?$/, '/')}embed`;
          return <iframe key={p} src={embed} title="Instagram post" loading="lazy" className={g.instaPost} />;
        })}
      </div>
    </section>
  );
}

export function useExtras(itemId: string): ProductExtras {
  const { growth } = useGrowth();
  return growth?.products?.[itemId] || {};
}

// Colour or picture swatches in place of a dropdown, when the shop has set them (Shop > Product extras)
export function SwatchPicker({ itemId, name, values, chosen, soldOut, onPick }: {
  itemId: string; name: string; values: string[]; chosen: string; soldOut: (value: string) => boolean; onPick: (value: string) => void;
}) {
  const sw = useExtras(itemId).swatches?.[name];
  if (!sw) return null;
  return (
    <fieldset className={g.swatches}>
      <legend className="small">{name}: <strong>{chosen}</strong></legend>
      <div className={g.swatchRow}>
        {values.map((v) => {
          const look = sw[v];
          const out = soldOut(v);
          return (
            <button key={v} type="button" className={`${g.swatch} ${chosen === v ? g.swatchOn : ''} ${out ? g.swatchOut : ''}`} onClick={() => onPick(v)}
              aria-pressed={chosen === v} aria-label={`${v}${out ? ', sold out' : ''}`} title={v}
              style={look ? (look.startsWith('#') ? { background: look } : { backgroundImage: `url(${look})` }) : undefined}>
              {!look && <span>{v}</span>}
            </button>
          );
        })}
      </div>
    </fieldset>
  );
}

// Personalisation: the shopper's text, choice or colour per product, kept in the browser until the order is placed
const personalKey = (slug: string) => `shop-personal:${slug}`;
export const readPersonal = (slug: string) => store.get<Record<string, Record<string, string>>>(personalKey(slug), {});
export const clearPersonal = (slug: string) => store.set(personalKey(slug), {});
export function missingPersonal(fields: Field[] | undefined, values: Record<string, string> | undefined) {
  return (fields || []).filter((f) => f.required && !(values?.[f.label] || '').trim()).map((f) => f.label);
}

export function PersonalFields({ slug, itemId, photo, onChange }: { slug: string; itemId: string; photo?: string | null; onChange?: (values: Record<string, string>) => void }) {
  const fields = useExtras(itemId).fields;
  const [values, setValues] = useState<Record<string, string>>({});
  useEffect(() => { setValues(readPersonal(slug)[itemId] || {}); }, [slug, itemId]);
  if (!fields?.length) return null;
  const set = (label: string, value: string) => {
    const next = { ...values, [label]: value };
    setValues(next);
    const all = readPersonal(slug);
    store.set(personalKey(slug), { ...all, [itemId]: next });
    onChange?.(next);
  };
  const previewText = fields.filter((f) => f.preview !== false && (f.kind || 'text') === 'text').map((f) => values[f.label]).filter(Boolean).join(' ');
  const colour = fields.find((f) => f.kind === 'colour');
  return (
    <section className={g.personal} aria-label="Personalise it">
      <h2>Personalise it</h2>
      {fields.map((f) => {
        const id = `gl-pf-${f.label.replace(/[^a-z0-9]/gi, '-')}`;
        return (
          <label key={f.label} htmlFor={id} className="small">{f.label}{f.required ? ' (needed)' : ''}
            {f.kind === 'choice' ? (
              <select id={id} value={values[f.label] || ''} onChange={(e) => set(f.label, e.target.value)}>
                <option value="">Choose</option>
                {(f.choices || []).map((c) => <option key={c} value={c}>{c}</option>)}
              </select>
            ) : f.kind === 'colour' ? (
              <input id={id} type="color" value={values[f.label] || '#222222'} onChange={(e) => set(f.label, e.target.value)} />
            ) : (
              <input id={id} value={values[f.label] || ''} maxLength={f.max || 40} onChange={(e) => set(f.label, e.target.value)} />
            )}
          </label>
        );
      })}
      {previewText && (
        <div className={g.preview} aria-label="Preview">
          {photo ? <img src={photo} alt="" referrerPolicy="no-referrer" /> : <div className={g.previewBlank} />}
          <span style={{ color: colour ? values[colour.label] || '#222' : undefined }}>{previewText}</span>
        </div>
      )}
    </section>
  );
}

// "Often bought together", from the shop's real orders
export function useRecommend(slug: string, ids: string[]) {
  const { growth } = useGrowth();
  const [list, setList] = useState<string[]>([]);
  const sig = ids.slice().sort().join(',');
  useEffect(() => {
    if (!slug || !ids.length || growth?.recs?.on === false) { setList([]); return; }
    let live = true;
    call('shop_recommend', { p_slug: slug, p_items: ids.slice(0, 30) })
      .then((r) => { if (live) setList(Array.isArray(r) ? r.map((x: any) => String(x.id)) : []); })
      .catch(() => { if (live) setList([]); });
    return () => { live = false; };
  }, [slug, sig, growth?.recs?.on]);
  return useMemo(() => list, [list]);
}

export const logSearch = (slug: string, term: string, results: number) => {
  call('shop_log_search', { p_slug: slug, p_term: term, p_results: results }).catch(() => undefined);
};

// Lines carry the bought id (a variant's own id) and the product id the personalisation was typed on
export const attachPersonal = (slug: string, number: number | string, email: string, lines: { item_id: string; product_id: string; name: string }[]) => {
  const all = readPersonal(slug);
  const picked = lines.map((l) => ({ item_id: l.item_id, name: l.name, values: all[l.product_id] })).filter((l) => l.values && Object.values(l.values).some((v) => String(v || '').trim()));
  if (!picked.length) return;
  call('shop_attach_personal', { p_slug: slug, p_data: { number: String(number), email, lines: picked } }).then(() => clearPersonal(slug)).catch(() => undefined);
};

// ------------------------------------------------------------------------------------------------ address suggestions

export type PickedAddress = { line1: string; line2: string; city: string; postcode: string; country: string; country_code: string };
type Suggestion = { id: string; label: string; address?: PickedAddress };

// Street address with suggestions as the shopper types (Shop > Grow > Checkout). With suggestions off, or when a
// lookup fails, it is a plain input. Picking one fills street, town, postcode and country.
export function AddressInput({ slug, value, country, onChange, onPick }: {
  slug: string; value: string; country?: string; onChange: (v: string) => void; onPick: (a: PickedAddress) => void;
}) {
  const { growth } = useGrowth();
  const [items, setItems] = useState<Suggestion[]>([]);
  const [open, setOpen] = useState(false);
  const [active, setActive] = useState(-1);
  const [on, setOn] = useState(true);
  const typed = useRef(false);
  const code = /^[A-Za-z]{2}$/.test(country || '') ? String(country).toUpperCase() : growth?.country || '';
  useEffect(() => {
    if (!on || !typed.current || value.trim().length < 3) { setItems([]); return undefined; }
    const ctl = new AbortController();
    const t = window.setTimeout(() => {
      fetch(`/api/shop/address?slug=${encodeURIComponent(slug)}&q=${encodeURIComponent(value.trim())}${code ? `&country=${code}` : ''}`, { signal: ctl.signal })
        .then((r) => r.json()).then((d) => { if (d.on === false) setOn(false); setItems(Array.isArray(d.items) ? d.items : []); setOpen(true); setActive(-1); })
        .catch(() => undefined);
    }, 300);
    return () => { window.clearTimeout(t); ctl.abort(); };
  }, [value, slug, code, on]);

  const pick = async (s: Suggestion) => {
    setOpen(false); setItems([]); typed.current = false;
    if (s.address) { onPick(s.address); return; }
    try {
      const d = await fetch(`/api/shop/address?slug=${encodeURIComponent(slug)}&id=${encodeURIComponent(s.id)}`).then((r) => r.json());
      if (d.address) onPick(d.address); else onChange(s.label);
    } catch { onChange(s.label); }
  };
  const show = open && items.length > 0;
  return (
    <span className={g.addrWrap}>
      <input required maxLength={200} autoComplete="address-line1" value={value} role="combobox" aria-expanded={show} aria-controls="gl-addr-list" aria-autocomplete="list"
        aria-activedescendant={show && active >= 0 ? `gl-addr-${active}` : undefined}
        onChange={(e) => { typed.current = true; onChange(e.target.value); }}
        onBlur={() => window.setTimeout(() => setOpen(false), 150)}
        onKeyDown={(e) => {
          if (!show) return;
          if (e.key === 'ArrowDown') { e.preventDefault(); setActive((a) => Math.min(items.length - 1, a + 1)); }
          else if (e.key === 'ArrowUp') { e.preventDefault(); setActive((a) => Math.max(0, a - 1)); }
          else if (e.key === 'Enter' && active >= 0) { e.preventDefault(); pick(items[active]); }
          else if (e.key === 'Escape') setOpen(false);
        }} />
      {show && (
        <ul id="gl-addr-list" role="listbox" className={g.addrList}>
          {items.map((s, n) => (
            <li key={s.id} id={`gl-addr-${n}`} role="option" aria-selected={n === active} className={n === active ? g.addrOn : ''}
              onMouseDown={(e) => { e.preventDefault(); pick(s); }}>{s.label}</li>
          ))}
          <li role="presentation" className={g.addrNote}>Not here? Keep typing your address.</li>
        </ul>
      )}
    </span>
  );
}
