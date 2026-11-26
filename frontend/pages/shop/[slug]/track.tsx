import Head from 'next/head';
import Link from 'next/link';
import { useRouter } from 'next/router';
import { FormEvent, useState } from 'react';
import OrderTrack, { TrackedOrder } from '@/components/OrderTrack';
import { getSupabase } from '@/lib/supabase';
import useSubmit from '@/lib/useSubmit';
import s from '@/styles/shop.module.css';
import { lookProps, useShopLook } from '@/lib/shopLook';

// Public: "Track my order". The shopper types the order number and the email they used (commerce.shop_track_order).
// Tries are counted per email, so the page can't be used to guess orders.
export default function TrackOrderPage() {
  const router = useRouter();
  const slug = typeof router.query.slug === 'string' ? router.query.slug.toLowerCase() : '';
  const look = useShopLook({ slug });
  const [number, setNumber] = useState('');
  const [email, setEmail] = useState('');
  const [order, setOrder] = useState<TrackedOrder | null>(null);
  const [token, setToken] = useState('');
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();

  const submit = (event: FormEvent) => {
    event.preventDefault();
    return run(async () => {
      setError('');
      const { data, error: failed } = await getSupabase().schema('commerce').rpc('shop_track_order', { p_slug: slug, p_number: number, p_email: email });
      if (failed) { setError(failed.code === 'P0001' ? failed.message : 'Something went wrong. Please try again.'); return; }
      const result = data as { found: boolean; token?: string; order?: TrackedOrder };
      if (!result?.found || !result.order) {
        setOrder(null);
        setError('We couldn’t find an order with that number and email. Check both and try again.');
        return;
      }
      setOrder(result.order);
      setToken(result.token || '');
    });
  };

  return (
    <div className={s.store} {...lookProps(look)}>
      <Head><title>Track my order</title><meta name="robots" content="noindex" /></Head>
      <header className={s.storeHead}>
        <div className={s.storeHeadIn}>
          <Link href={slug ? `/shop/${slug}` : '/'} className={s.storeName} style={{ color: 'inherit', textDecoration: 'none' }}>
            <span className={s.logo}>{(order?.shop || 'S').trim().charAt(0).toUpperCase()}</span>
            <span>{order?.shop || 'Back to the shop'}</span>
          </Link>
        </div>
      </header>
      <main className={s.storeMain}>
        {order ? (
          <>
            <OrderTrack order={order} />
            <p className="muted small" style={{ textAlign: 'center', margin: 0 }}>
              {token && <>Save this page to check again later: <Link href={`/shop/track/${token}`}>link to this order</Link>. </>}
              <button type="button" className="small" onClick={() => { setOrder(null); setNumber(''); }}>Track another order</button>
            </p>
          </>
        ) : (
          <form className="card stack" onSubmit={submit} style={{ maxWidth: 460, width: '100%', margin: '0 auto' }}>
            <div>
              <h1 style={{ margin: 0, fontSize: 'var(--text-2xl)' }}>Track my order</h1>
              <p className="muted" style={{ margin: '6px 0 0' }}>Enter the order number from your confirmation and the email you used.</p>
            </div>
            <label>Order number<input required inputMode="numeric" autoComplete="off" maxLength={12} value={number} onChange={(e) => setNumber(e.target.value)} placeholder="1042" /></label>
            <label>Email<input required type="email" autoComplete="email" maxLength={254} value={email} onChange={(e) => setEmail(e.target.value)} /></label>
            {error && <p className="error" role="alert" style={{ margin: 0 }}>{error}</p>}
            <div className="form-actions"><button className="primary" disabled={busy || !slug}>Find my order</button></div>
          </form>
        )}
      </main>
    </div>
  );
}
