import Head from 'next/head';
import { useRouter } from 'next/router';
import { FormEvent, ReactNode, useCallback, useEffect, useMemo, useState } from 'react';
import { celebrate } from '@/components/Celebrate';
import Icon from '@/components/Icon';
import Skeleton from '@/components/Skeleton';
import ClickCollectPicker, { CollectOptions, slotLabel } from '@/components/ClickCollectPicker';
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

type Variant = { id: string; title: string; option1: string | null; option2: string | null; option3: string | null; price: number; available: number };
type Product = {
  id: string; name: string; price: number; unit?: string; photo_url?: string; description?: string; available: number; tax_rate: number;
  options?: { name: string; values: string[] }[] | null; variants?: Variant[] | null;
};
type Applied = { code: string; subtotal: number; discount: number; tax: number; shipping: number; shipping_saved: number; total: number };
type CartLine = { id: string; quantity: number };
type Step = 'shop' | 'checkout' | 'done';
type ShopReview = { id: string; item_id: string; rating: number; title: string | null; body: string | null; author: string; verified: boolean; reply: string | null; created_at: string };
type Reviews = { summary: Record<string, { average: number; count: number }>; reviews: ShopReview[] };
const EMAIL = /^[^@\s]+@[^@\s]+\.[^@\s]+$/;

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
  const [form, setForm] = useState({ name: '', email: '', phone: '', address_line1: '', address_line2: '', city: '', postcode: '', country: '', note: '', website: '', payment_method: '', fulfilment: 'delivery', collect_store: '', collect_slot: '' });
  const [collect, setCollect] = useState<CollectOptions | null>(null);
  const [brand, setBrand] = useState<{ logo_url: string | null; brand_color: string | null; delivery_enabled: boolean; pickup_enabled: boolean; pickup_note: string | null } | null>(null);
  const [error, setError] = useState('');
  const [done, setDone] = useState<any>(null);
  const { busy, run } = useSubmit();
  const [codeInput, setCodeInput] = useState('');
  const [applied, setApplied] = useState<Applied | null>(null);
  const [codeError, setCodeError] = useState('');
  const [checking, setChecking] = useState(false);
  const [picked, setPicked] = useState<Record<string, string[]>>({});
  const cartKey = `shop-cart:${slug}`;
  const tokenKey = `shop-cart-token:${slug}`;
  const [remind, setRemind] = useState(false);
  const [cartToken, setCartToken] = useState('');
  const [reviews, setReviews] = useState<Reviews | null>(null);
  const [reviewsFor, setReviewsFor] = useState<Product | null>(null);

  const load = useCallback(async () => {
    try {
      const info = await call('shop_info', { p_slug: slug });
      setShop(info);
      setMissing('');
      const methods = ['card_online', 'bank_transfer', 'pay_on_delivery'].filter((m) => (m === 'card_online' ? info.payment.card : info.payment[m]));
      setForm((current) => ({ ...current, payment_method: methods.includes(current.payment_method) ? current.payment_method : methods[0] || '' }));
      // Logo, colour and pickup come from Shop > Settings > Look and pickup
      call('shop_brand', { p_slug: slug }).then((b) => {
        if (!b) return;
        setBrand(b);
        setForm((current) => ({ ...current, fulfilment: b.delivery_enabled === false ? 'pickup' : (current.fulfilment === 'pickup' && !b.pickup_enabled ? 'delivery' : current.fulfilment) }));
      }).catch(() => undefined);
      // Click and collect: the stores and collection times (Shop > Click and collect)
      call('shop_collect_options', { p_slug: slug }).then((c) => setCollect(c?.enabled ? c : null)).catch(() => setCollect(null));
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
    const savedToken = store.get<string>(tokenKey, '');
    if (savedToken) { setCartToken(savedToken); setRemind(true); }
    load().then((info) => {
      if (!info) return;
      call('shop_reviews', { p_slug: slug }).then(setReviews).catch(() => setReviews(null));
      // The link in a cart reminder email puts the saved cart back
      const link = typeof router.query.cart === 'string' ? router.query.cart : '';
      if (/^[0-9a-f]{32}$/.test(link)) {
        call('shop_restore_cart', { p_slug: slug, p_token: link }).then((saved) => {
          if (saved?.lines?.length) {
            saveCart(saved.lines.map((l: any) => ({ id: String(l.item_id), quantity: Number(l.quantity) })));
            setForm((current) => ({ ...current, email: current.email || saved.email || '', name: current.name || saved.name || '' }));
            setCartToken(saved.token);
            store.set(tokenKey, saved.token);
            setRemind(true);
            setStep('checkout');
          }
        }).catch(() => undefined).finally(() => { router.replace(`/shop/${slug}`, undefined, { shallow: true }); });
      }
    });
  }, [router.isReady, slug]);

  const saveCart = (next: CartLine[]) => {
    setCart(next);
    store.set(cartKey, next);
  };

  const products: Product[] = shop?.products || [];
  // A variant is bought as its own item, so the cart holds variant ids next to plain product ids
  const byId = useMemo(() => {
    const map = new Map<string, Product>();
    for (const p of products) {
      if (p.variants?.length) {
        for (const v of p.variants) map.set(v.id, { ...p, id: v.id, name: `${p.name} - ${v.title}`, price: v.price, available: v.available, options: null, variants: null });
      } else {
        map.set(p.id, p);
      }
    }
    return map;
  }, [products]);
  // Only lines for products still on sale, and never more than is in stock
  const lines = cart.map((l) => ({ line: l, product: byId.get(l.id) })).filter((x): x is { line: CartLine; product: Product } => !!x.product)
    .map(({ line, product }) => ({ product, quantity: Math.min(line.quantity, product.available) })).filter((x) => x.quantity > 0);

  const subtotal = cents(lines.reduce((sum, l) => sum + cents(l.quantity * Number(l.product.price)), 0));
  const tax = cents(lines.reduce((sum, l) => sum + cents(cents(l.quantity * Number(l.product.price)) * Number(l.product.tax_rate) / 100), 0));
  const pickup = form.fulfilment === 'pickup';
  const shipping = !lines.length || pickup ? 0 : shop?.free_shipping_over && subtotal >= Number(shop.free_shipping_over) ? 0 : Number(shop?.shipping_fee || 0);
  const plainTotal = cents(subtotal + tax + shipping);
  const total = applied ? cents(Number(applied.total) - (pickup ? Number(applied.shipping) : 0)) : plainTotal;
  const accent = brand?.brand_color && /^#[0-9a-f]{6}$/i.test(brand.brand_color) ? brand.brand_color : null;
  const accentStyle = accent ? { background: accent, borderColor: accent, color: '#fff' } : undefined;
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

  const cartSig = lines.map((l) => `${l.product.id}:${l.quantity}:${l.product.price}`).join('|');
  const checkCode = async (code: string) => {
    if (!code.trim()) return;
    setChecking(true);
    setCodeError('');
    try {
      const result = await call('shop_check_discount', {
        p_slug: slug,
        p_data: { code: code.trim(), email: form.email, lines: lines.map((l) => ({ item_id: l.product.id, quantity: l.quantity, price: l.product.price })) }
      });
      setApplied(result);
    } catch (err: any) {
      setApplied(null);
      setCodeError(err.message);
    } finally {
      setChecking(false);
    }
  };
  useEffect(() => {
    if (applied && lines.length) checkCode(applied.code);
    if (!lines.length) setApplied(null);
  }, [cartSig]);

  // With the shopper's OK, keep a copy of the cart so we can email them a link back to it
  const lineSig = lines.map((l) => `${l.product.id}:${l.quantity}`).join('|');
  useEffect(() => {
    if (step !== 'checkout' || !slug) return undefined;
    const email = form.email.trim();
    if (remind && (!EMAIL.test(email) || !lines.length)) return undefined;
    if (!remind && !cartToken) return undefined;
    const timer = setTimeout(() => {
      call('shop_save_cart', {
        p_slug: slug,
        p_data: { token: cartToken || null, email, name: form.name, consent: remind, lines: lines.map((l) => ({ item_id: l.product.id, quantity: l.quantity })) }
      }).then((saved) => {
        const next = saved?.token || '';
        setCartToken(next);
        store.set(tokenKey, next);
      }).catch(() => undefined);
    }, 1200);
    return () => clearTimeout(timer);
  }, [step, remind, form.email, form.name, lineSig]);

  const set = (key: string, value: string) => setForm((current) => ({ ...current, [key]: value }));

  const submit = (event: FormEvent) => {
    event.preventDefault();
    return run(async () => {
      setError('');
      try {
        const result = await call('shop_checkout', {
          p_slug: slug,
          p_data: { ...form, discount_code: applied?.code || null, expected_total: total, lines: lines.map((l) => ({ item_id: l.product.id, quantity: l.quantity, price: l.product.price })) }
        });
        saveCart([]);
        setCartToken('');
        store.set(tokenKey, '');
        setApplied(null);
        setCodeInput('');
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
        // Prices, stock or the code may have changed: show the shop as it is now
        setApplied(null);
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
            {brand?.logo_url
              ? <img src={brand.logo_url} alt="" className={s.logo} style={{ objectFit: 'cover', padding: 0 }} />
              : <span className={s.logo} style={accent ? { background: accent, color: '#fff' } : undefined}>{(shop?.name || 'S').trim().charAt(0).toUpperCase()}</span>}
            <span>{shop?.name || <Skeleton width={140} />}</span>
          </button>
          {step === 'shop' && shop && (
            <button type="button" className="primary" style={accentStyle} disabled={!count} onClick={() => { setStep('checkout'); window.scrollTo({ top: 0 }); }}>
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
            <p className="muted" style={{ margin: 0 }}>We have your order for {amount(done.total, done.currency)}{done.discount_code && Number(done.discount) > 0 ? `, with ${amount(done.discount, done.currency)} off from ${done.discount_code}` : ''}. Keep the order number for any questions{shop.contact_email ? <>, or write to <a href={`mailto:${shop.contact_email}`}>{shop.contact_email}</a></> : ''}.</p>
            {done.payment_method === 'bank_transfer' && (
              <>
                <strong>Please pay {amount(done.total, done.currency)} by bank transfer</strong>
                <pre>{done.bank_details}{`\nReference: order ${done.number}`}</pre>
                <p className="muted small" style={{ margin: 0 }}>We send your order once the money arrives.</p>
              </>
            )}
            {done.payment_method === 'pay_on_delivery' && <p style={{ margin: 0 }}>You pay {amount(done.total, done.currency)} {pickup ? 'when you collect it' : 'when it arrives'}.</p>}
            {done.collect && (
              <p style={{ margin: 0 }}>
                {done.collect.store ? <>Collect from <strong>{done.collect.store}</strong>{done.collect.address ? `, ${done.collect.address}` : ''}</> : 'Collect from the shop'}
                {done.collect.slot_start ? ` on ${slotLabel(done.collect.slot_start, done.collect.slot_end)}` : ''}. We send you a pickup code when it is ready.{' '}
                <a href={`/shop/collect/${done.collect.token}`}>Check your order</a>
              </p>
            )}
            <button type="button" className="primary" onClick={() => { setDone(null); setStep('shop'); }}>Back to the shop</button>
          </div>
        ) : step === 'checkout' ? (
          <form className={s.checkoutGrid} onSubmit={submit}>
            <div className="stack">
              <section className="card">
                <h2 className={s.title}>{pickup ? 'Your details' : 'Where should we send it?'}</h2>
                {brand?.pickup_enabled && (
                  <div className={s.payChoices} style={{ marginBottom: 12 }}>
                    {brand.delivery_enabled !== false && (
                      <label className={s.payChoice}>
                        <input type="radio" name="fulfilment" value="delivery" checked={!pickup} onChange={() => set('fulfilment', 'delivery')} />
                        <span><strong>Delivery</strong><small>We send it to your address</small></span>
                      </label>
                    )}
                    <label className={s.payChoice}>
                      <input type="radio" name="fulfilment" value="pickup" checked={pickup} onChange={() => set('fulfilment', 'pickup')} />
                      <span><strong>{collect ? 'Collect in store' : 'Pickup'}</strong><small>{brand.pickup_note || 'Collect it from the shop. No delivery charge.'}</small></span>
                    </label>
                  </div>
                )}
                {pickup && collect && (
                  <ClickCollectPicker options={collect} store={form.collect_store} slot={form.collect_slot}
                    onChange={(store, slot) => setForm((current) => ({ ...current, collect_store: store, collect_slot: slot }))} />
                )}
                <div className="form-grid">
                  <label>Full name<input required maxLength={120} autoComplete="name" value={form.name} onChange={(e) => set('name', e.target.value)} /></label>
                  <label>Email<input required type="email" maxLength={254} autoComplete="email" value={form.email} onChange={(e) => set('email', e.target.value)} />
                    <span style={{ display: 'flex', gap: 6, alignItems: 'flex-start', fontWeight: 400 }} className="small muted">
                      <input type="checkbox" checked={remind} onChange={(e) => setRemind(e.target.checked)} style={{ width: 'auto', marginTop: 2 }} aria-label="Email me a link to my cart if I don’t finish" />
                      Email me a link to my cart if I don’t finish
                    </span>
                  </label>
                  <label>Phone<input type="tel" maxLength={40} autoComplete="tel" value={form.phone} onChange={(e) => set('phone', e.target.value)} placeholder="Optional" /></label>
                  {!pickup && (<>
                  <label style={{ gridColumn: '1 / -1' }}>Street address<input required maxLength={200} autoComplete="address-line1" value={form.address_line1} onChange={(e) => set('address_line1', e.target.value)} /></label>
                  <label style={{ gridColumn: '1 / -1' }}>Apartment, suite or floor<input maxLength={200} autoComplete="address-line2" value={form.address_line2} onChange={(e) => set('address_line2', e.target.value)} placeholder="Optional" /></label>
                  <label>Town or city<input required maxLength={100} autoComplete="address-level2" value={form.city} onChange={(e) => set('city', e.target.value)} /></label>
                  <label>Postcode<input maxLength={20} autoComplete="postal-code" value={form.postcode} onChange={(e) => set('postcode', e.target.value)} /></label>
                  <label>Country<input maxLength={60} autoComplete="country-name" value={form.country} onChange={(e) => set('country', e.target.value)} /></label>
                  </>)}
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
                      <span><strong>{pickup && m === 'pay_on_delivery' ? 'Pay when you collect' : PAY_LABEL[m][0]}</strong><small>{pickup && m === 'pay_on_delivery' ? 'Pay at the shop when you pick up your order' : PAY_LABEL[m][1]}</small></span>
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
              {(shop.has_codes || applied) && lines.length > 0 && (
                <div style={{ marginTop: 12 }}>
                  {applied ? (
                    <p className="small" style={{ margin: 0, display: 'flex', justifyContent: 'space-between', gap: 8, alignItems: 'center' }}>
                      <span>Code <strong>{applied.code}</strong> is on</span>
                      <button type="button" className="small" onClick={() => { setApplied(null); setCodeInput(''); }}>Remove</button>
                    </p>
                  ) : (
                    <div style={{ display: 'flex', gap: 8 }}>
                      <input aria-label="Discount code" placeholder="Discount code" maxLength={32} value={codeInput}
                        onChange={(e) => { setCodeInput(e.target.value.toUpperCase()); setCodeError(''); }}
                        onKeyDown={(e) => { if (e.key === 'Enter') { e.preventDefault(); checkCode(codeInput); } }} style={{ flex: 1, minWidth: 0 }} />
                      <button type="button" disabled={checking || !codeInput.trim()} onClick={() => checkCode(codeInput)}>Apply</button>
                    </div>
                  )}
                  {codeError && <p className="error small" style={{ margin: '6px 0 0' }}>{codeError}</p>}
                </div>
              )}
              <div className={s.totals} style={{ marginTop: 12 }}>
                <div><span>Subtotal</span><span>{amount(subtotal, cur)}</span></div>
                {applied && Number(applied.discount) > 0 && <div><span>Discount ({applied.code})</span><span>-{amount(applied.discount, cur)}</span></div>}
                <div><span>{pickup ? 'Pickup' : 'Shipping'}</span><span>{pickup ? 'No charge' : (applied ? Number(applied.shipping) : shipping) ? amount(applied ? applied.shipping : shipping, cur) : 'Free'}</span></div>
                <div><span>Tax</span><span>{amount(applied ? applied.tax : tax, cur)}</span></div>
                <div className={s.grand}><span>Total</span><span>{amount(total, cur)}</span></div>
              </div>
              {error && <p className="error">{error}</p>}
              <div className="form-actions">
                <button className="primary" style={accentStyle} disabled={busy || !lines.length || !form.payment_method}>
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
                  if (p.variants?.length) return <VariantCard key={p.id} product={p} currency={cur} picked={picked[p.id]} lines={lines}
                    rating={<Rating summary={reviews?.summary[p.id]} onOpen={() => setReviewsFor(p)} />}
                    onPick={(values) => setPicked((current) => ({ ...current, [p.id]: values }))}
                    onAdd={(id) => { const v = byId.get(id); if (v) add(v); }} onQty={setQty} />;
                  const have = lines.find((l) => l.product.id === p.id)?.quantity || 0;
                  return (
                    <article key={p.id} className={s.product}>
                      <div className={s.photo}>{p.photo_url ? <img src={p.photo_url} alt={p.name} loading="lazy" referrerPolicy="no-referrer" /> : <Icon name="item" size={32} />}</div>
                      <div className={s.productBody}>
                        <h2>{p.name}</h2>
                        <Rating summary={reviews?.summary[p.id]} onOpen={() => setReviewsFor(p)} />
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
      {reviewsFor && <ReviewsPanel product={reviewsFor} summary={reviews?.summary[reviewsFor.id]} list={(reviews?.reviews || []).filter((r) => r.item_id === reviewsFor.id)} onClose={() => setReviewsFor(null)} />}
    </div>
  );
}

const StarRow = ({ value }: { value: number }) => (
  <span aria-hidden="true" style={{ color: '#d99a00', letterSpacing: 1 }}>{'★★★★★'.slice(0, Math.round(value))}<span style={{ color: '#c9c9cf' }}>{'★★★★★'.slice(Math.round(value))}</span></span>
);

// Average stars under a product name; opens the reviews
function Rating({ summary, onOpen }: { summary?: { average: number; count: number }; onOpen: () => void }) {
  if (!summary?.count) return null;
  return (
    <button type="button" onClick={onOpen} style={{ all: 'unset', cursor: 'pointer', display: 'inline-flex', gap: 6, alignItems: 'center', fontSize: 13 }}
      aria-label={`Rated ${summary.average} out of 5 from ${summary.count} ${summary.count === 1 ? 'review' : 'reviews'}. Read the reviews`}>
      <StarRow value={summary.average} /> <span className="muted">{Number(summary.average).toFixed(1)} ({summary.count})</span>
    </button>
  );
}

function ReviewsPanel({ product, summary, list, onClose }: { product: Product; summary?: { average: number; count: number }; list: ShopReview[]; onClose: () => void }) {
  useEffect(() => {
    const onKey = (e: KeyboardEvent) => { if (e.key === 'Escape') onClose(); };
    window.addEventListener('keydown', onKey);
    return () => window.removeEventListener('keydown', onKey);
  }, [onClose]);
  return (
    <div role="dialog" aria-modal="true" aria-label={`Reviews of ${product.name}`} onClick={onClose}
      style={{ position: 'fixed', inset: 0, background: 'rgba(0,0,0,.45)', display: 'flex', alignItems: 'flex-start', justifyContent: 'center', padding: '6vh 16px', zIndex: 50, overflow: 'auto' }}>
      <div className="card" onClick={(e) => e.stopPropagation()} style={{ maxWidth: 560, width: '100%' }}>
        <div style={{ display: 'flex', justifyContent: 'space-between', gap: 12, alignItems: 'flex-start' }}>
          <div>
            <h2 style={{ margin: 0 }}>{product.name}</h2>
            {summary && <p style={{ margin: '4px 0 0' }}><StarRow value={summary.average} /> {Number(summary.average).toFixed(1)} out of 5 · {summary.count} {summary.count === 1 ? 'review' : 'reviews'}</p>}
          </div>
          <button type="button" onClick={onClose}>Close</button>
        </div>
        <ul style={{ listStyle: 'none', padding: 0, margin: '16px 0 0', display: 'grid', gap: 16 }}>
          {list.map((r) => (
            <li key={r.id} style={{ borderTop: '1px solid var(--border, #e4e4e8)', paddingTop: 12 }}>
              <StarRow value={r.rating} />{r.title && <strong> {r.title}</strong>}
              {r.body && <p style={{ margin: '6px 0', whiteSpace: 'pre-line' }}>{r.body}</p>}
              <p className="muted small" style={{ margin: 0 }}>{r.author}{r.verified ? ' · Verified buyer' : ''} · {new Date(r.created_at).toLocaleDateString()}</p>
              {r.reply && <p className="small" style={{ margin: '6px 0 0', paddingLeft: 10, borderLeft: '3px solid var(--border, #e4e4e8)' }}><strong>Reply from the shop:</strong> {r.reply}</p>}
            </li>
          ))}
        </ul>
      </div>
    </div>
  );
}

// A product with options: pick each option, then add that exact variant
function VariantCard({ product, currency, picked, lines, rating, onPick, onAdd, onQty }: {
  product: Product; currency?: string; picked?: string[]; lines: { product: Product; quantity: number }[]; rating?: ReactNode;
  onPick: (values: string[]) => void; onAdd: (id: string) => void; onQty: (id: string, quantity: number) => void;
}) {
  const options = product.options || [];
  const variants = product.variants || [];
  // Start on the first variant that is in stock
  const first = variants.find((v) => v.available > 0) || variants[0];
  const chosen = picked || [first?.option1, first?.option2, first?.option3].slice(0, options.length).map((v) => v || '');
  const match = variants.find((v) => options.every((_, i) => ([v.option1, v.option2, v.option3][i] || '') === chosen[i]));
  const have = match ? lines.find((l) => l.product.id === match.id)?.quantity || 0 : 0;
  const prices = variants.map((v) => Number(v.price));
  const from = Math.min(...prices) !== Math.max(...prices);

  return (
    <article className={s.product}>
      <div className={s.photo}>{product.photo_url ? <img src={product.photo_url} alt={product.name} loading="lazy" referrerPolicy="no-referrer" /> : <Icon name="item" size={32} />}</div>
      <div className={s.productBody}>
        <h2>{product.name}</h2>
        {rating}
        {product.description && <p>{product.description}</p>}
        {options.map((o, i) => (
          <label key={o.name} className="small">{o.name}
            <select value={chosen[i] || ''} onChange={(e) => onPick(chosen.map((c, n) => (n === i ? e.target.value : c)))}>
              {o.values.map((value) => {
                const any = variants.some((v) => ([v.option1, v.option2, v.option3][i] || '') === value
                  && options.every((_, n) => n === i || ([v.option1, v.option2, v.option3][n] || '') === chosen[n]) && v.available > 0);
                return <option key={value} value={value}>{value}{any ? '' : ' (sold out)'}</option>;
              })}
            </select>
          </label>
        ))}
        {!match ? <span className={s.stockNote}>This mix isn’t available</span>
          : match.available <= 0 ? <span className={s.stockNote}>Sold out</span>
          : match.available <= 5 && <span className={s.stockNote}>Only {match.available} left</span>}
        <div className={s.productFoot}>
          <strong>{match ? amount(match.price, currency) : `${from ? 'From ' : ''}${amount(product.price, currency)}`}</strong>
          {match && have > 0 ? (
            <span className={s.qty}>
              <button type="button" aria-label={`One less ${product.name}`} onClick={() => onQty(match.id, have - 1)}>−</button>
              <input type="number" min={0} max={match.available} value={have} onChange={(e) => onQty(match.id, Number(e.target.value))} aria-label={`Quantity of ${product.name}`} />
              <button type="button" aria-label={`One more ${product.name}`} disabled={have >= match.available} onClick={() => onQty(match.id, have + 1)}>+</button>
            </span>
          ) : (
            <button type="button" className="primary" disabled={!match || match.available <= 0} onClick={() => match && onAdd(match.id)}>Add to cart</button>
          )}
        </div>
      </div>
    </article>
  );
}
