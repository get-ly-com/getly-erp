import Head from 'next/head';
import Link from 'next/link';
import { useRouter } from 'next/router';
import { FormEvent, useCallback, useEffect, useState } from 'react';
import { getSupabase } from '@/lib/supabase';
import { amount } from '@/lib/shopMoney';
import { reorderKey, sessionKey } from '@/lib/shopAccount';
import useSubmit from '@/lib/useSubmit';
import s from '@/styles/shop.module.css';
import { lookProps, useShopLook } from '@/lib/shopLook';

// Public: the shopper's account. No password: they ask for a sign-in link by email (commerce.shop_account_request),
// the link swaps for a 30-day session kept in this browser (commerce.shop_account_login), and the account shows
// their orders, with Order again. Trade customers on a wholesale price list see their discount; the shop applies it.

type Line = { item_id: string | null; name: string; quantity: number; total: number };
type Order = { number: number; created_at: string; status: string; paid: boolean; total: number; currency: string; track: string; lines: Line[] };
type Account = {
  signed_in: boolean; email?: string; currency?: string;
  wholesale?: { name: string; percent: number; min_subtotal: number | null; code: string } | null;
  orders?: Order[];
};

const STATUS: Record<string, string> = { new: 'Placed', paid: 'Paid', packed: 'Packed', shipped: 'Shipped', cancelled: 'Cancelled', refunded: 'Refunded' };

const call = async (name: string, args: Record<string, unknown>) => {
  const { data, error } = await getSupabase().schema('commerce').rpc(name, args);
  if (error) throw new Error(error.code === 'P0001' ? error.message : 'Something went wrong. Please try again.');
  return data as any;
};

export default function ShopAccountPage() {
  const router = useRouter();
  const slug = typeof router.query.slug === 'string' ? router.query.slug.toLowerCase() : '';
  const look = useShopLook({ slug });
  const [account, setAccount] = useState<Account | null>(null);
  const [email, setEmail] = useState('');
  const [website, setWebsite] = useState('');
  const [note, setNote] = useState('');
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();

  const load = useCallback(async () => {
    const session = localStorage.getItem(sessionKey(slug)) || '';
    if (!session) { setAccount({ signed_in: false }); return; }
    try {
      const data: Account = await call('shop_account', { p_slug: slug, p_session: session });
      if (!data.signed_in) localStorage.removeItem(sessionKey(slug));
      setAccount(data);
    } catch (err: any) {
      setError(err.message);
      setAccount({ signed_in: false });
    }
  }, [slug]);

  // A sign-in link lands here with ?t=; swap it for a session, then drop it from the address bar
  useEffect(() => {
    if (!router.isReady || !slug) return;
    const token = typeof router.query.t === 'string' ? router.query.t : '';
    if (!token) { load(); return; }
    router.replace({ pathname: router.pathname, query: { slug } }, undefined, { shallow: true });
    call('shop_account_login', { p_slug: slug, p_token: token })
      .then((r) => { localStorage.setItem(sessionKey(slug), r.session); return load(); })
      .catch((err) => { setError(err.message); setAccount({ signed_in: false }); });
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [router.isReady, slug]);

  const request = (event: FormEvent) => {
    event.preventDefault();
    return run(async () => {
      setError('');
      try {
        const r = await call('shop_account_request', { p_slug: slug, p_data: { email, website } });
        setNote(r.message);
      } catch (err: any) {
        setError(err.message);
      }
    });
  };
  const signOut = () => run(async () => {
    const session = localStorage.getItem(sessionKey(slug)) || '';
    localStorage.removeItem(sessionKey(slug));
    try { await call('shop_account_logout', { p_slug: slug, p_session: session }); } catch { /* signed out here either way */ }
    setAccount({ signed_in: false });
  });
  const orderAgain = (o: Order) => {
    const lines = o.lines.filter((l) => l.item_id).map((l) => ({ item_id: l.item_id, quantity: l.quantity }));
    try { localStorage.setItem(reorderKey(slug), JSON.stringify(lines)); } catch { /* no storage: the shop just opens */ }
    router.push(`/shop/${slug}`);
  };

  const home = slug ? `/shop/${slug}` : '/';
  return (
    <div className={s.store} {...lookProps(look)}>
      <Head><title>My account</title><meta name="robots" content="noindex" /></Head>
      <header className={s.storeHead}>
        <div className={s.storeHeadIn}>
          <Link href={home} className={s.storeName} style={{ color: 'inherit', textDecoration: 'none' }}>Back to the shop</Link>
          {account?.signed_in && <button type="button" className="small" onClick={signOut} disabled={busy}>Sign out</button>}
        </div>
      </header>
      <main className={s.storeMain}>
        {!account ? <p className="muted" style={{ textAlign: 'center' }}>Loading…</p> : !account.signed_in ? (
          <form className="card stack" onSubmit={request} style={{ maxWidth: 460, width: '100%', margin: '0 auto' }}>
            <div>
              <h1 style={{ margin: 0, fontSize: 'var(--text-2xl)' }}>My account</h1>
              <p className="muted" style={{ margin: '6px 0 0' }}>Enter the email you order with. We will send you a link to sign in. No password needed.</p>
            </div>
            {note ? <p role="status" style={{ margin: 0 }}>{note}</p> : (
              <>
                <label>Email<input required type="email" autoComplete="email" maxLength={254} value={email} onChange={(e) => setEmail(e.target.value)} /></label>
                <input tabIndex={-1} autoComplete="off" aria-hidden="true" value={website} onChange={(e) => setWebsite(e.target.value)}
                  style={{ position: 'absolute', left: '-9999px', width: 1, height: 1 }} name="website" />
              </>
            )}
            {error && <p className="error" role="alert" style={{ margin: 0 }}>{error}</p>}
            {!note && <div className="form-actions"><button className="primary" disabled={busy || !slug}>Email me a sign-in link</button></div>}
            <p className="muted small" style={{ margin: 0 }}>Just want to check one order? <Link href={`/shop/${slug}/track`}>Track an order</Link></p>
          </form>
        ) : (
          <div className="stack" style={{ maxWidth: 760, width: '100%', margin: '0 auto' }}>
            <div>
              <h1 style={{ margin: 0, fontSize: 'var(--text-2xl)' }}>My account</h1>
              <p className="muted" style={{ margin: '6px 0 0' }}>Signed in as {account.email}</p>
            </div>
            {account.wholesale && (
              <div className="card" role="note">
                <strong>Trade prices: {Number(account.wholesale.percent)}% off</strong> ({account.wholesale.name})
                <div className="muted small">Applied for you at checkout{account.wholesale.min_subtotal ? ` on orders of ${amount(account.wholesale.min_subtotal, account.currency)} or more` : ''}. Use this email when you check out.</div>
              </div>
            )}
            {error && <p className="error" role="alert">{error}</p>}
            <section className="card">
              <h2 style={{ marginTop: 0, fontSize: 'var(--text-lg)' }}>Your orders</h2>
              {!account.orders?.length ? <p className="muted">No orders yet. <Link href={home}>Start shopping</Link></p> : (
                <ul className="stack" style={{ listStyle: 'none', padding: 0, margin: 0 }}>
                  {account.orders.map((o) => (
                    <li key={o.number} style={{ borderTop: '1px solid var(--border)', paddingTop: 12 }}>
                      <div style={{ display: 'flex', justifyContent: 'space-between', gap: 12, flexWrap: 'wrap' }}>
                        <div>
                          <strong>Order #{o.number}</strong> · {new Date(o.created_at).toLocaleDateString()}
                          <span className="badge" style={{ marginLeft: 8 }}>{STATUS[o.status] || o.status}</span>
                          <div className="muted small">{o.lines.map((l) => `${l.quantity} × ${l.name}`).join(', ')}</div>
                        </div>
                        <div style={{ textAlign: 'right' }}>
                          <strong>{amount(o.total, o.currency)}</strong>
                          <div className="row-actions" style={{ justifyContent: 'flex-end' }}>
                            <Link className="small" href={`/shop/track/${o.track}`}>Track</Link>
                            {o.lines.some((l) => l.item_id) && <button type="button" className="small" onClick={() => orderAgain(o)}>Order again</button>}
                          </div>
                        </div>
                      </div>
                    </li>
                  ))}
                </ul>
              )}
            </section>
          </div>
        )}
      </main>
    </div>
  );
}
