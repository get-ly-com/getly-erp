import Head from 'next/head';
import Link from 'next/link';
import { useRouter } from 'next/router';
import { useEffect, useState } from 'react';
import Icon from '@/components/Icon';
import OrderTrack, { TrackedOrder } from '@/components/OrderTrack';
import Skeleton from '@/components/Skeleton';
import { getSupabase } from '@/lib/supabase';
import s from '@/styles/shop.module.css';
import { lookProps, useShopLook } from '@/lib/shopLook';

// Public: the order tracking link shown after checkout (/shop/track/<token>). The token is the only key and
// shows only that one order (commerce.shop_track_status).
export default function TrackByLink() {
  const router = useRouter();
  const token = typeof router.query.token === 'string' ? router.query.token : '';
  const look = useShopLook({ kind: 'track', token });
  const [order, setOrder] = useState<TrackedOrder | null>(null);
  const [missing, setMissing] = useState('');

  useEffect(() => {
    if (!router.isReady) return;
    if (!/^[0-9a-f]{32}$/.test(token)) { setMissing('This link isn’t valid'); return; }
    getSupabase().schema('commerce').rpc('shop_track_status', { p_token: token }).then(({ data, error }) => {
      if (error || !data) setMissing('We couldn’t find this order. Please check the link.');
      else setOrder(data as TrackedOrder);
    });
  }, [router.isReady, token]);

  const accent = order?.brand_color && /^#[0-9a-f]{6}$/i.test(order.brand_color) ? order.brand_color : null;

  return (
    <div className={s.store} {...lookProps(look)}>
      <Head><title>{order ? `Order #${order.number}` : 'Track my order'}</title><meta name="robots" content="noindex" /></Head>
      <header className={s.storeHead}>
        <div className={s.storeHeadIn}>
          <Link href={order?.slug ? `/shop/${order.slug}` : '/'} className={s.storeName} style={{ color: 'inherit', textDecoration: 'none' }}>
            {order?.logo_url
              ? <img src={order.logo_url} alt="" className={s.logo} style={{ objectFit: 'cover', padding: 0 }} />
              : <span className={s.logo} style={accent ? { background: accent, color: '#fff' } : undefined}>{(order?.shop || 'S').trim().charAt(0).toUpperCase()}</span>}
            <span>{order?.shop || <Skeleton width={140} />}</span>
          </Link>
        </div>
      </header>
      <main className={s.storeMain}>
        {missing ? (
          <div className={`card ${s.done}`}><Icon name="info" size={28} /><h1 style={{ margin: 0 }}>{missing}</h1></div>
        ) : order ? <OrderTrack order={order} /> : (
          <div className="card stack" style={{ maxWidth: 640, width: '100%', margin: '0 auto' }}><Skeleton width="50%" /><Skeleton width="80%" /><Skeleton width="70%" /></div>
        )}
      </main>
    </div>
  );
}
