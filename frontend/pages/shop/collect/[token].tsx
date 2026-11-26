import Head from 'next/head';
import { useRouter } from 'next/router';
import { useEffect, useMemo, useState } from 'react';
import { hoursText, slotLabel } from '@/components/ClickCollectPicker';
import Icon from '@/components/Icon';
import { amount } from '@/components/ShopNav';
import Skeleton from '@/components/Skeleton';
import { qrSvgPath } from '@/lib/qr';
import { getSupabase } from '@/lib/supabase';
import s from '@/styles/shop.module.css';
import { lookProps, useShopLook } from '@/lib/shopLook';

// Public: a shopper opens this from the "ready to collect" message. The token in the link is the only key,
// and it only shows that one collection order. The pickup code and its QR code appear once the order is ready.
type Status = {
  shop: string; slug: string | null; logo_url: string | null; brand_color: string | null; number: number;
  status: 'to_pick' | 'ready' | 'collected' | 'not_collected'; code: string | null; store: string | null; address: string | null;
  phone: string | null; hours: Record<string, { open: string; close: string } | null> | null; timezone: string | null; pickup_note: string | null;
  slot_start: string | null; slot_end: string | null; ready_at: string | null; to_pay: number; currency: string;
  items: { name: string; quantity: number }[];
};

const LABEL: Record<Status['status'], string> = {
  to_pick: 'We are getting your order ready',
  ready: 'Your order is ready to collect',
  collected: 'You have collected this order',
  not_collected: 'This order is closed'
};

export default function CollectPage() {
  const router = useRouter();
  const token = typeof router.query.token === 'string' ? router.query.token : '';
  const [data, setData] = useState<Status | null>(null);
  const [missing, setMissing] = useState('');
  const look = useShopLook({ slug: data?.slug });

  useEffect(() => {
    if (!router.isReady) return;
    if (!/^[0-9a-f]{32}$/.test(token)) { setMissing('This link isn’t valid'); return; }
    getSupabase().schema('commerce').rpc('shop_collect_status', { p_token: token }).then(({ data: d, error }) => {
      if (error || !d) setMissing('We couldn’t find this order. Please check the link.');
      else setData(d as Status);
    });
  }, [router.isReady, token]);

  const qr = useMemo(() => { try { return data?.code ? qrSvgPath(data.code) : null; } catch { return null; } }, [data?.code]);
  const accent = data?.brand_color && /^#[0-9a-f]{6}$/i.test(data.brand_color) ? data.brand_color : null;

  if (missing) {
    return (
      <div className={s.store} {...lookProps(look)}>
        <Head><title>Collect your order</title><meta name="robots" content="noindex" /></Head>
        <main className={s.storeMain}><div className={`card ${s.done}`}><Icon name="info" size={28} /><h1 style={{ margin: 0 }}>{missing}</h1></div></main>
      </div>
    );
  }

  return (
    <div className={s.store} {...lookProps(look)}>
      <Head><title>{data ? `Order #${data.number}` : 'Collect your order'}</title><meta name="robots" content="noindex" /></Head>
      <header className={s.storeHead}>
        <div className={s.storeHeadIn}>
          <span className={s.storeName}>
            {data?.logo_url
              ? <img src={data.logo_url} alt="" className={s.logo} style={{ objectFit: 'cover', padding: 0 }} />
              : <span className={s.logo} style={accent ? { background: accent, color: '#fff' } : undefined}>{(data?.shop || 'S').trim().charAt(0).toUpperCase()}</span>}
            <span>{data?.shop || <Skeleton width={140} />}</span>
          </span>
        </div>
      </header>
      <main className={s.storeMain}>
        {!data ? <div className="card"><Skeleton width="60%" /><Skeleton width="40%" /></div> : (
          <div className={`card ${s.done}`} style={{ textAlign: 'center' }}>
            <h1 style={{ margin: 0 }}>{LABEL[data.status]}</h1>
            <p className="muted" style={{ margin: 0 }}>Order #{data.number}</p>
            {data.status === 'ready' && data.code && (
              <>
                <p style={{ margin: '8px 0 0' }}>Show this code at the counter</p>
                <p style={{ margin: 0, fontSize: 40, fontWeight: 700, letterSpacing: 8 }} aria-label={`Pickup code ${data.code.split('').join(' ')}`}>{data.code}</p>
                {qr && (
                  <svg viewBox={`0 0 ${qr.size} ${qr.size}`} width={200} height={200} role="img" aria-label="QR code with your pickup code"
                    style={{ background: '#fff', borderRadius: 8, margin: '0 auto' }} shapeRendering="crispEdges">
                    <path d={qr.path} fill="#000" />
                  </svg>
                )}
              </>
            )}
            {data.status === 'to_pick' && <p style={{ margin: 0 }}>We send you a message with your pickup code as soon as it is ready.</p>}
            {(data.status === 'to_pick' || data.status === 'ready') && (
              <div style={{ textAlign: 'left' }} className="stack">
                <p style={{ margin: 0 }}><strong>{data.store || data.shop}</strong>{data.address ? `, ${data.address}` : ''}</p>
                {data.hours && hoursText(data.hours) && <p className="muted small" style={{ margin: 0 }}>Open {hoursText(data.hours)}</p>}
                {!data.store && data.pickup_note && <p className="muted small" style={{ margin: 0 }}>{data.pickup_note}</p>}
                {data.slot_start && <p style={{ margin: 0 }}>Your collection time: {slotLabel(data.slot_start, data.slot_end, data.timezone || undefined)}</p>}
                {Number(data.to_pay) > 0 && <p style={{ margin: 0 }}>Please pay {amount(data.to_pay, data.currency)} when you collect.</p>}
                {data.phone && <p className="muted small" style={{ margin: 0 }}>Questions? Call <a href={`tel:${data.phone}`}>{data.phone}</a></p>}
              </div>
            )}
            {data.items.length > 0 && (
              <ul className={s.rows} style={{ textAlign: 'left' }}>
                {data.items.map((i, n) => <li key={n}><span>{i.quantity} × {i.name}</span></li>)}
              </ul>
            )}
            {data.slug && <a className="button" href={`/shop/${data.slug}`}>Back to the shop</a>}
          </div>
        )}
      </main>
    </div>
  );
}
