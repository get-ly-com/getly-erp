import Head from 'next/head';
import { useRouter } from 'next/router';
import { FormEvent, useCallback, useEffect, useMemo, useState } from 'react';
import { celebrate } from '@/components/Celebrate';
import Icon from '@/components/Icon';
import Skeleton from '@/components/Skeleton';
import { amount, cents } from '@/components/ShopNav';
import { getSupabase } from '@/lib/supabase';
import { store } from '@/lib/ui';
import useSubmit from '@/lib/useSubmit';
import s from '@/styles/shop.module.css';

const SLUG = /^[a-z0-9][a-z0-9-]{1,38}[a-z0-9]$/;

// Public: a shopper opens this from the company's link. No sign-in, and it never touches the company choice.
const call = async (name: string, args: Record<string, unknown>) => {
  const { data, error } = await getSupabase().schema('commerce').rpc(name, args);
  if (error) throw new Error(error.code === 'P0001' ? error.message : 'Something went wrong. Please try again.');
  return data as any;
};

type Product = { id: string; name: string; price: number; unit?: string; photo_url?: string; description?: string; available: number; tax_rate: number };
type CartLine = { id: string; quantity: number };
type Step = 'shop' | 'checkout' | 'done';

const PAY_LABEL: Record<string, [string, string]> = {
  card_online: ['Pay by card now', 'You go to a secure card payment page next'],
  bank_transfer: ['Bank transfer', 'We show the bank details after you order. We send it once the money arrives.'],
  pay_on_delivery: ['Pay on delivery', 'Pay when your order arrives']
};

export default function Storefront() {
  const router = useRouter();
  const slug = typeof router.query.slug === 'string' ? router.query.slug.toLowerCase() : '';
  const [shop, setShop] = useState<any>(null);
  const [missing, setMissing] = useState('');
  const [cart, setCart] = useState<CartLine[]>([]);
  const [step, setStep] = useState<Step>('shop');
  const [form, setForm] = useState({ name: '', email: '', phone: '', address_line1: '', address_line2: '', city: '', postcode: '', country: '', note: '', website: '', payment_method: '' });
  const [error, setError] = useState('');
  const [done, setDone] = useState<any>(null);
  const { busy, run } = useSubmit();
  const cartKey = `shop-cart:${slug}`;

  const load = useCallback(async () => {
    try {
      const info = await call('shop_info', { p_slug: slug });
      setShop(info);
      setMissing('');
      const methods = ['card_online', 'bank_transfer', 'pay_on_delivery'].filter((m) => (m === 'card_online' ? info.payment.card : info.payment[m]));
      setForm((current) => ({ ...current, payment_method: methods.includes(current.payment_method) ? current.payment_method : methods[0] || '' }));
      return info;
    } catch (err: any) {
      setMissing(err.message || 'This shop is not open right now');
      return null;
    }
  }, [slug]);

  useEffect(() => {
    if (!router.isReady) return;
    if (!SLUG.test(slug)) {
      setMissing('This shop is not open right now');
      return;
    }
    setCart(store.get<CartLine[]>(cartKey, []).filter((l) => l && typeof l.id === 'string' && Number(l.quantity) > 0));
    load();
  }, [router.isReady, slug]);

  const saveCart = (next: CartLine[]) => {
    setCart(next);
    store.set(cartKey, next);
  };

  const products: Product[] = shop?.products || [];
  const byId = useMemo(() => new Map(products.map((p) => [p.id, p])), [products]);
  // Only lines for products still on sale, and never more than is in stock
  const lines = cart.map((l) => ({ line: l, product: byId.get(l.id) })).filter((x): x is { line: CartLine; product: Product } => !!x.product)
    .map(({ line, product }) => ({ product, quantity: Math.min(line.quantity, product.available) })).filter((x) => x.quantity > 0);

  const subtotal = cents(lines.reduce((sum, l) => sum + cents(l.quantity * Number(l.product.price)), 0));
  const tax = cents(lines.reduce((sum, l) => sum + cents(cents(l.quantity * Number(l.product.price)) * Number(l.product.tax_rate) / 100), 0));
  const shipping = !lines.length ? 0 : shop?.free_shipping_over && subtotal >= Number(shop.free_shipping_over) ? 0 : Number(shop?.shipping_fee || 0);
  const total = cents(subtotal + tax + shipping);
  const count = lines.reduce((sum, l) => sum + l.quantity, 0);
  const cur = shop?.currency;

  const add = (product: Product) => {
    const have = cart.find((l) => l.id === product.id)?.quantity || 0;
    if (have >= product.available) return;
    saveCart(have ? cart.map((l) => (l.id === product.id ? { ...l, quantity: l.quantity + 1 } : l)) : [...cart, { id: product.id, quantity: 1 }]);
  };
  const setQty = (id: string, quantity: number) => {
    const product = byId.get(id);
    const q = Math.max(0, Math.min(product?.available || 0, Math.round(quantity) || 0));
    saveCart(q ? cart.map((l) => (l.id === id ? { ...l, quantity: q } : l)) : cart.filter((l) => l.id !== id));
  };

  const set = (key: string, value: string) => setForm((current) => ({ ...current, [key]: value }));

  const submit = (event: FormEvent) => {
    event.preventDefault();
    return run(async () => {
      setError('');
      try {
        const result = await call('shop_checkout', {
          p_slug: slug,
          p_data: { ...form, expected_total: total, lines: lines.map((l) => ({ item_id: l.product.id, quantity: l.quantity, price: l.product.price })) }
        });
        saveCart([]);
        if (result.pay_token) {
          window.location.assign(`/pay/${result.pay_token}`);
          return;
        }
        setDone(result);
        setStep('done');
        celebrate({});
        window.scrollTo({ top: 0 });
      } catch (err: any) {
        setError(err.message);
        // Prices or stock may have changed: show the shop as it is now
        await load();
      }
    });
  };

  const title = shop ? shop.name : 'Shop';

  if (missing) {
    return (
      <div className={s.store}>
        <Head><title>Shop</title><meta name="robots" content="noindex" /></Head>
        <main className={s.storeMain}><div className={`card ${s.done}`}><Icon name="info" size={28} /><h1 style={{ margin: 0 }}>{missing}</h1><p className="muted">Please check the link, or try again later.</p></div></main>
      </div>
    );
  }

  return (
    <div className={s.store}>
      <Head><title>{title}</title>{shop?.about && <meta name="description" content={shop.about} />}</Head>
      <header className={s.storeHead}>
        <div className={s.storeHeadIn}>
          <button type="button" className={`ghost ${s.storeName}`} onClick={() => setStep('shop')} style={{ all: 'unset', cursor: 'pointer' }}>
            <span className={s.logo}>{(shop?.name || 'S').trim().charAt(0).toUpperCase()}</span>
            <span>{shop?.name || <Skeleton width={140} />}</span>
          </button>
          {step === 'shop' && shop && (
            <button type="button" className="primary" disabled={!count} onClick={() => { setStep('checkout'); window.scrollTo({ top: 0 }); }}>
              {count ? `Checkout · ${count} ${count === 1 ? 'item' : 'items'} · ${amount(total, cur)}` : 'Your cart is empty'}
            </button>
          )}
          {step === 'checkout' && <button type="button" onClick={() => setStep('shop')}>Keep shopping</button>}
        </div>
      </header>

      <main className={s.storeMain}>
        {shop?.demo && <p className="notice">This is a demo shop. No card is charged and nothing is shipped.</p>}

        {!shop ? (
          <div className={s.products}>{[0, 1, 2, 3].map((i) => <div key={i} className={s.product}><div className={s.photo} /><div className={s.productBody}><Skeleton width="70%" /><Skeleton width="40%" /></div></div>)}</div>
        ) : step === 'done' && done ? (
          <div className={`card ${s.done}`}>
            <Icon name="paid" size={32} />
            <h1 style={{ margin: 0 }}>Thank you, your order #{done.number} is in</h1>
            <p className="muted" style={{ margin: 0 }}>We have your order for {amount(done.total, done.currency)}. Keep the order number for any questions{shop.contact_email ? <>, or write to <a href={`mailto:${shop.contact_email}`}>{shop.contact_email}</a></> : ''}.</p>
            {done.payment_method === 'bank_transfer' && (
              <>
                <strong>Please pay {amount(done.total, done.currency)} by bank transfer</strong>
                <pre>{done.bank_details}{`\nReference: order ${done.number}`}</pre>
                <p className="muted small" style={{ margin: 0 }}>We send your order once the money arrives.</p>
              </>
            )}
            {done.payment_method === 'pay_on_delivery' && <p style={{ margin: 0 }}>You pay {amount(done.total, done.currency)} when it arrives.</p>}
            <button type="button" className="primary" onClick={() => { setDone(null); setStep('shop'); }}>Back to the shop</button>
          </div>
        ) : step === 'checkout' ? (
          <form className={s.checkoutGrid} onSubmit={submit}>
            <div className="stack">
              <section className="card">
                <h2 className={s.title}>Where should we send it?</h2>
                <div className="form-grid">
                  <label>Full name<input required maxLength={120} autoComplete="name" value={form.name} onChange={(e) => set('name', e.target.value)} /></label>
                  <label>Email<input required type="email" maxLength={254} autoComplete="email" value={form.email} onChange={(e) => set('email', e.target.value)} /></label>
                  <label>Phone<input type="tel" maxLength={40} autoComplete="tel" value={form.phone} onChange={(e) => set('phone', e.target.value)} placeholder="Optional" /></label>
                  <label style={{ gridColumn: '1 / -1' }}>Street address<input required maxLength={200} autoComplete="address-line1" value={form.address_line1} onChange={(e) => set('address_line1', e.target.value)} /></label>
                  <label style={{ gridColumn: '1 / -1' }}>Apartment, suite or floor<input maxLength={200} autoComplete="address-line2" value={form.address_line2} onChange={(e) => set('address_line2', e.target.value)} placeholder="Optional" /></label>
                  <label>Town or city<input required maxLength={100} autoComplete="address-level2" value={form.city} onChange={(e) => set('city', e.target.value)} /></label>
                  <label>Postcode<input maxLength={20} autoComplete="postal-code" value={form.postcode} onChange={(e) => set('postcode', e.target.value)} /></label>
                  <label>Country<input maxLength={60} autoComplete="country-name" value={form.country} onChange={(e) => set('country', e.target.value)} /></label>
                  <label style={{ gridColumn: '1 / -1' }}>Note for the shop<textarea rows={2} maxLength={500} value={form.note} onChange={(e) => set('note', e.target.value)} placeholder="Optional" /></label>
                  <label className={s.hp} aria-hidden="true">Website<input tabIndex={-1} autoComplete="off" value={form.website} onChange={(e) => set('website', e.target.value)} /></label>
                </div>
              </section>
              <section className="card">
                <h2 className={s.title}>How would you like to pay?</h2>
                <div className={s.payChoices}>
                  {(['card_online', 'bank_transfer', 'pay_on_delivery'] as const).filter((m) => (m === 'card_online' ? shop.payment.card : shop.payment[m])).map((m) => (
                    <label key={m} className={s.payChoice}>
                      <input type="radio" name="pay" value={m} checked={form.payment_method === m} onChange={() => set('payment_method', m)} />
                      <span><strong>{PAY_LABEL[m][0]}</strong><small>{PAY_LABEL[m][1]}</small></span>
                    </label>
                  ))}
                  {!shop.payment.card && !shop.payment.bank_transfer && !shop.payment.pay_on_delivery && <p className="error">This shop isn’t taking payments right now.</p>}
                </div>
              </section>
            </div>
            <aside className={`card ${s.summary}`}>
              <h2 className={s.title}>Your order</h2>
              {lines.length === 0 ? <p className="muted">Your cart is empty.</p> : (
                <ul className={s.rows}>
                  {lines.map((l) => (
                    <li key={l.product.id}>
                      <span>{l.quantity} x {l.product.name}</span>
                      <span className={s.num}>{amount(cents(l.quantity * Number(l.product.price)), cur)}</span>
                    </li>
                  ))}
                </ul>
              )}
              <div className={s.totals} style={{ marginTop: 12 }}>
                <div><span>Subtotal</span><span>{amount(subtotal, cur)}</span></div>
                <div><span>Shipping</span><span>{shipping ? amount(shipping, cur) : 'Free'}</span></div>
                <div><span>Tax</span><span>{amount(tax, cur)}</span></div>
                <div className={s.grand}><span>Total</span><span>{amount(total, cur)}</span></div>
              </div>
              {error && <p className="error">{error}</p>}
              <div className="form-actions">
                <button className="primary" disabled={busy || !lines.length || !form.payment_method}>
                  {form.payment_method === 'card_online' ? `Continue to pay ${amount(total, cur)}` : `Place order for ${amount(total, cur)}`}
                </button>
              </div>
              <p className="muted small">We check prices and stock again when you place the order.</p>
            </aside>
          </form>
        ) : (
          <>
            <div className={s.storeIntro}>
              <h1>{shop.name}</h1>
              {shop.about && <p>{shop.about}</p>}
              <p className="muted small">
                {Number(shop.shipping_fee) > 0 ? `Shipping ${amount(shop.shipping_fee, cur)}` : 'Free shipping'}
                {Number(shop.shipping_fee) > 0 && shop.free_shipping_over ? `, free over ${amount(shop.free_shipping_over, cur)}` : ''}
                {products.some((p) => Number(p.tax_rate) > 0) ? '. Prices are before tax.' : '.'}
              </p>
            </div>
            {error && <p className="error">{error}</p>}
            {products.length === 0 ? (
              <div className={`card ${s.done}`}><Icon name="item" size={28} /><h2 style={{ margin: 0 }}>Nothing for sale just yet</h2><p className="muted">Please come back soon.</p></div>
            ) : (
              <div className={s.products}>
                {products.map((p) => {
                  const have = lines.find((l) => l.product.id === p.id)?.quantity || 0;
                  return (
                    <article key={p.id} className={s.product}>
                      <div className={s.photo}>{p.photo_url ? <img src={p.photo_url} alt={p.name} loading="lazy" referrerPolicy="no-referrer" /> : <Icon name="item" size={32} />}</div>
                      <div className={s.productBody}>
                        <h2>{p.name}</h2>
                        {p.description && <p>{p.description}</p>}
                        {p.available <= 0 ? <span className={s.stockNote}>Sold out</span> : p.available <= 5 && <span className={s.stockNote}>Only {p.available} left</span>}
                        <div className={s.productFoot}>
                          <strong>{amount(p.price, cur)}</strong>
                          {have > 0 ? (
                            <span className={s.qty}>
                              <button type="button" aria-label={`One less ${p.name}`} onClick={() => setQty(p.id, have - 1)}>−</button>
                              <input type="number" min={0} max={p.available} value={have} onChange={(e) => setQty(p.id, Number(e.target.value))} aria-label={`Quantity of ${p.name}`} />
                              <button type="button" aria-label={`One more ${p.name}`} disabled={have >= p.available} onClick={() => setQty(p.id, have + 1)}>+</button>
                            </span>
                          ) : (
                            <button type="button" className="primary" disabled={p.available <= 0} onClick={() => add(p)}>Add to cart</button>
                          )}
                        </div>
                      </div>
                    </article>
                  );
                })}
              </div>
            )}
          </>
        )}
      </main>
    </div>
  );
}
