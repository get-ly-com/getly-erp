import Head from 'next/head';
import Link from 'next/link';
import { useRouter } from 'next/router';
import { FormEvent, useEffect, useState } from 'react';
import { amount } from '@/components/ShopNav';
import { themeAttrs, themeStyle } from '@/lib/shopTheme';
import { getSupabase } from '@/lib/supabase';
import useSubmit from '@/lib/useSubmit';
import s from '@/styles/shop.module.css';

// Public: "Return an item" (commerce.shop_return_lookup / shop_request_return, migrations 1510-1511).
// The shopper types the order number and the email they used, picks what to send back and how,
// and gets a return code. The shop sees it on its Returns desk and refunds in one step. Tries are counted per email.
const call = async (name: string, args: Record<string, unknown>) => {
  const { data, error } = await getSupabase().schema('commerce').rpc(name, args);
  if (error) throw new Error(error.code === 'P0001' ? error.message : 'Something went wrong. Please try again.');
  return data as any;
};

export default function ReturnPage() {
  const router = useRouter();
  const slug = typeof router.query.slug === 'string' ? router.query.slug.toLowerCase() : '';
  const home = typeof window !== 'undefined' && window.location.pathname.startsWith('/store/') ? `/store/${slug}` : `/shop/${slug}`;
  const [number, setNumber] = useState('');
  const [email, setEmail] = useState('');
  const [order, setOrder] = useState<any>(null);
  const [qty, setQty] = useState<Record<string, number>>({});
  const [reason, setReason] = useState('');
  const [how, setHow] = useState<'store' | 'post'>('post');
  const [done, setDone] = useState<any>(null);
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  // The shop's own look: logo, colours and font (commerce.shop_brand), so the page feels like the shop
  const [brand, setBrand] = useState<any>(null);
  const [shopName, setShopName] = useState('');
  useEffect(() => {
    if (!slug) return;
    call('shop_brand', { p_slug: slug }).then(setBrand).catch(() => undefined);
    call('shop_info', { p_slug: slug }).then((i) => setShopName(i?.name || '')).catch(() => undefined);
  }, [slug]);
  const name = order?.shop || shopName;

  const find = (e: FormEvent) => {
    e.preventDefault();
    return run(async () => {
      setError('');
      try {
        const r = await call('shop_return_lookup', { p_slug: slug, p_number: number, p_email: email });
        if (!r?.found) { setOrder(null); setError(r?.message || 'We couldn’t find that order.'); return; }
        setOrder(r);
        setQty({});
        setHow(r.pickup ? 'store' : 'post');
      } catch (err: any) { setError(err.message); }
    });
  };
  const send = (e: FormEvent) => {
    e.preventDefault();
    return run(async () => {
      setError('');
      try {
        const r = await call('shop_request_return', { p_slug: slug, p_data: { number, email, reason, how, lines: Object.entries(qty).filter(([, q]) => q > 0).map(([line_id, quantity]) => ({ line_id, quantity })) } });
        if (!r?.ok) { setError(r?.message || 'This order can’t be returned online.'); return; }
        setDone(r);
      } catch (err: any) { setError(err.message); }
    });
  };
  const chosen = Object.values(qty).reduce((n, q) => n + q, 0);
  const value = order ? order.lines.reduce((sum: number, l: any) => sum + (qty[l.line_id] || 0) * Number(l.unit), 0) : 0;

  return (
    <div className={s.store} style={themeStyle(brand?.theme, brand?.brand_color)} {...themeAttrs(brand?.theme)}>
      <a href="#shop-main" className={s.skip}>Skip to content</a>
      <Head><title>{name ? `Return an item | ${name}` : 'Return an item'}</title><meta name="robots" content="noindex" /></Head>
      <header className={s.storeHead}>
        <div className={s.storeHeadIn}>
          <Link href={slug ? home : '/'} className={s.storeName} style={{ color: 'inherit', textDecoration: 'none' }} aria-label={name ? `Back to ${name}` : 'Back to the shop'}>
            {brand?.logo_url ? <img src={brand.logo_url} alt="" className={s.logo} style={{ objectFit: 'cover', padding: 0 }} /> : <span className={s.logo}>{(name || 'S').trim().charAt(0).toUpperCase()}</span>}
            <span>{name || 'Back to the shop'}</span>
          </Link>
        </div>
      </header>
      <main className={s.storeMain} id="shop-main" tabIndex={-1}>
        <div className="card stack" style={{ maxWidth: 560, width: '100%', margin: '0 auto' }}>
          {done ? (
            <div className="stack" role="status" aria-live="polite">
              <h1 style={{ margin: 0 }}>Return requested</h1>
              <p style={{ margin: 0 }}>Your return code is <strong style={{ fontFamily: 'var(--font-mono)', fontSize: 20 }}>{done.code}</strong>. Write it on a note inside the parcel{done.how === 'store' ? ' or show it at the counter' : ''}.</p>
              {done.how === 'store'
                ? <p style={{ margin: 0 }}>Bring the items to the shop{done.pickup_note ? `: ${done.pickup_note}` : ''}. We refund you on the spot.</p>
                : <p style={{ margin: 0 }}>The shop will email you where to send it. You get your money back as soon as it arrives.</p>}
              <Link href={home} className="button">Back to the shop</Link>
            </div>
          ) : !order ? (
            <form className="stack" onSubmit={find}>
              <h1 style={{ margin: 0 }}>Return an item</h1>
              <p className="muted" style={{ margin: 0 }}>Returns are open for 30 days after you order. Enter your order number and the email you used.</p>
              <label>Order number<input required inputMode="numeric" value={number} onChange={(e) => setNumber(e.target.value)} placeholder="e.g. 1042" autoComplete="off" /></label>
              <label>Email<input required type="email" value={email} onChange={(e) => setEmail(e.target.value)} autoComplete="email" /></label>
              {error && <p className="error" role="alert">{error}</p>}
              <button className="primary" disabled={busy}>{busy ? 'Finding…' : 'Find my order'}</button>
            </form>
          ) : order.open_request ? (
            <div className="stack">
              <h1 style={{ margin: 0 }}>Return already requested</h1>
              <p style={{ margin: 0 }}>Your return code is <strong>{order.open_request}</strong>. The shop will be in touch.</p>
              <Link href={home} className="button">Back to the shop</Link>
            </div>
          ) : (
            <form className="stack" onSubmit={send}>
              <h1 style={{ margin: 0 }}>Order #{order.number}</h1>
              <p className="muted" style={{ margin: 0 }}>Choose what you are sending back.</p>
              {order.lines.map((l: any) => (
                <div key={l.line_id} className={s.cartLine} style={{ alignItems: 'center' }}>
                  <strong>{l.name}<span className="muted small" style={{ fontWeight: 400, display: 'block' }}>{amount(l.unit, order.currency)} each</span></strong>
                  <select value={qty[l.line_id] || 0} onChange={(e) => setQty({ ...qty, [l.line_id]: Number(e.target.value) })} aria-label={`How many ${l.name} to return`}>
                    {Array.from({ length: l.quantity + 1 }, (_, n) => <option key={n} value={n}>{n === 0 ? 'Keep' : `Return ${n}`}</option>)}
                  </select>
                </div>
              ))}
              <label>Why are you returning it?
                <select required value={reason} onChange={(e) => setReason(e.target.value)}>
                  <option value="">Choose a reason</option>
                  <option>Arrived damaged</option>
                  <option>Wrong item sent</option>
                  <option>Not as described</option>
                  <option>Doesn’t fit or doesn’t suit</option>
                  <option>Changed my mind</option>
                  <option>Something else</option>
                </select>
              </label>
              {order.pickup && (
                <fieldset className="stack" style={{ border: 0, padding: 0, margin: 0, gap: 6 }}>
                  <legend style={{ fontWeight: 600, marginBottom: 6 }}>How will you send it back?</legend>
                  <label className={s.payChoice}><input type="radio" name="how" checked={how === 'store'} onChange={() => setHow('store')} /><span><strong>Bring it to the shop</strong><small>Refunded on the spot{order.pickup_note ? `. ${order.pickup_note}` : ''}</small></span></label>
                  <label className={s.payChoice}><input type="radio" name="how" checked={how === 'post'} onChange={() => setHow('post')} /><span><strong>Post it back</strong><small>Refunded when it arrives</small></span></label>
                </fieldset>
              )}
              {chosen > 0 && <p style={{ margin: 0 }} role="status">Refund about <strong>{amount(value, order.currency)}</strong>, the same way you paid.</p>}
              {error && <p className="error" role="alert">{error}</p>}
              <div style={{ display: 'flex', gap: 8, flexWrap: 'wrap' }}>
                <button className="primary" disabled={busy || chosen === 0 || !reason}>{busy ? 'Sending…' : 'Request the return'}</button>
                <button type="button" onClick={() => { setOrder(null); setError(''); }}>Back</button>
              </div>
            </form>
          )}
        </div>
      </main>
    </div>
  );
}
