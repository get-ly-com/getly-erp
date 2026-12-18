import Head from 'next/head';
import Link from 'next/link';
import { useRouter } from 'next/router';
import { CSSProperties, FormEvent, ReactNode, RefObject, useCallback, useEffect, useMemo, useRef, useState } from 'react';
import { celebrate } from '@/components/Celebrate';
import Icon from '@/components/Icon';
import Skeleton from '@/components/Skeleton';
import ClickCollectPicker, { CollectOptions, slotLabel } from '@/components/ClickCollectPicker';
import { amount, cents } from '@/lib/shopMoney';
import { reorderKey, sessionKey } from '@/lib/shopAccount';
import { getSupabase } from '@/lib/supabase';
import type { StorefrontProps } from '@/lib/shopServer';
import { store } from '@/lib/ui';
import { onColor, themeAttrs, themeStyle } from '@/lib/shopTheme';
import { useShopBase } from '@/lib/shopUrl';
import ShopSections, { ShopSection } from '@/components/ShopSections';
import DeliveryPromise from '@/components/DeliveryPromise';
import { CardPayNote } from '@/components/PayMethods';
import useSubmit from '@/lib/useSubmit';
import ProductQuestions from '@/components/ProductQuestions';
import { BagDrawer, Facet, FilterBar, Gallery, HeartIcon, Mini, RatingLine, Related, ReviewsBlock, StickyBuy, StoreFooter, StoreHeader, ReviewRow } from '@/components/StoreChrome';
import { AddressInput, GrowthLayer, GrowthProvider, useGrowth as useGrowthCtx, InstagramGrid, PersonalFields, ShareBar, SwatchPicker, attachPersonal, expandTerm, logSearch, missingPersonal, readPersonal, searchRedirect, track, useExtras, useGrowthData, useRecommend } from '@/components/ShopGrowth';
import WalletButton, { type WalletAddress } from '@/components/WalletButton';
import s from '@/styles/shop.module.css';
import f from '@/styles/storefront.module.css';
import c from '@/styles/storeChrome.module.css';

// Public web shop: /shop/<shop>, /shop/<shop>/c/<collection> and /shop/<shop>/p/<product>.
// All three routes render this one component, so the cart and the loaded shop carry over as a shopper moves between
// them. A shopper opens it from the company's link. No sign-in, and it never touches the company choice.

const SLUG = /^[a-z0-9][a-z0-9-]{1,38}[a-z0-9]$/;

const call = async (name: string, args: Record<string, unknown>) => {
  const { data, error } = await getSupabase().schema('commerce').rpc(name, args);
  if (error) throw new Error(error.code === 'P0001' ? error.message : 'Something went wrong. Please try again.');
  return data as any;
};

// Sale and pre-order facts from commerce.sf_offer (913): was = list price while a sale is on
type SubOffer = { discount: number; price: number; options: { key: string; label: string }[] };
type Offer = { was: number | null; sale_ends: string | null; preorder: { ships_on: string | null; note: string | null } | null; in_stock: number; subscribe?: SubOffer | null } | null;
type Variant = { id: string; title: string; option1: string | null; option2: string | null; option3: string | null; price: number; available: number; offer?: Offer };
type Product = {
  id: string; key?: string; name: string; sku?: string; price: number; unit?: string; photo_url?: string; images?: string[]; description?: string;
  available: number; tax_rate: number; options?: { name: string; values: string[] }[] | null; variants?: Variant[] | null; offer?: Offer;
  collections?: string[]; bundle?: { value: number; items: { name: string; quantity: number }[] } | null;
  // A subscribe-and-save line in the bag (1540): item = the real item id, every = 'month:1'
  item?: string; every?: string; every_label?: string;
};
type Collection = { id: string; slug: string; name: string; description: string | null; image_url: string | null };
type Applied = { code: string; subtotal: number; discount: number; tax: number; shipping: number; shipping_saved: number; total: number; kind?: string };
type Rate = { id: string; name: string; price: number; free_over: number | null; days_min: number | null; days_max: number | null };
type Quote = { zones_on: boolean; matched?: boolean; rates: Rate[] };
type CartLine = { id: string; quantity: number };
type Step = 'shop' | 'checkout' | 'done' | 'saved';
type ShopReview = { id: string; item_id: string; rating: number; title: string | null; body: string | null; author: string; verified: boolean; reply: string | null; created_at: string; helpful?: number };
type Reviews = { summary: Record<string, { average: number; count: number }>; reviews: ShopReview[] };
type Lines = { product: Product; quantity: number }[];
const EMAIL = /^[^@\s]+@[^@\s]+\.[^@\s]+$/;

const PAY_LABEL: Record<string, [string, string]> = {
  card_online: ['Pay by card now', 'You go to a secure card payment page next'],
  bank_transfer: ['Bank transfer', 'We show the bank details after you order. We send it once the money arrives.'],
  pay_on_delivery: ['Pay on delivery', 'Pay when your order arrives']
};

// Photo alt text the shop wrote (commerce.shop_photo_alts, 1513): item id -> photo link -> words. Falls back to the name.
type Alts = Record<string, Record<string, string>>;
const altOf = (alts: Alts | null, p: Product, src: string, fallback?: string) => (alts?.[p.id]?.[src] || '').trim() || fallback || p.name;
const reduceMotion = () => typeof window !== 'undefined' && !!window.matchMedia?.('(prefers-reduced-motion: reduce)').matches;

const keyOf = (p: Product) => (p.key || p.id).toLowerCase();
const subId = (id: string, every: string) => `${id}~${every}`;
// What the server gets for one bag line (subscribe lines send the real item and the repeat)
const wire = (l: { product: Product; quantity: number }) => ({ item_id: l.product.item || l.product.id, quantity: l.quantity, price: l.product.price, ...(l.product.every ? { subscribe: l.product.every } : {}) });
const photosOf = (p: Product) => [p.photo_url, ...(p.images || [])].filter((x, n, all): x is string => !!x && all.indexOf(x) === n);
const BagMini = () => <svg width="16" height="16" viewBox="0 0 24 24" fill="none" stroke="currentColor" strokeWidth="1.8" strokeLinecap="round" strokeLinejoin="round" aria-hidden="true"><path d="M5 8h14l-1.2 11.1a2 2 0 0 1-2 1.9H8.2a2 2 0 0 1-2-1.9L5 8Z" /><path d="M9 10V6.5a3 3 0 0 1 6 0V10" /></svg>;
const words = (text: string) => text.toLowerCase().split(/\s+/).filter(Boolean);

export default function Storefront({ meta, url }: Partial<StorefrontProps>) {
  const router = useRouter();
  const slug = typeof router.query.slug === 'string' ? router.query.slug.toLowerCase() : '';
  const { base, home: homeHref } = useShopBase(slug);
  const productKey = typeof router.query.product === 'string' ? router.query.product.toLowerCase() : '';
  const collectionSlug = typeof router.query.collection === 'string' ? router.query.collection.toLowerCase() : '';
  const [shop, setShop] = useState<any>(null);
  const [missing, setMissing] = useState('');
  const [cart, setCart] = useState<CartLine[]>([]);
  const [step, setStep] = useState<Step>('shop');
  const [form, setForm] = useState({ name: '', email: '', phone: '', address_line1: '', address_line2: '', city: '', postcode: '', country: '', note: '', website: '', payment_method: '', fulfilment: 'delivery', collect_store: '', collect_slot: '', shipping_rate_id: '' });
  const [collect, setCollect] = useState<CollectOptions | null>(null);
  const [brand, setBrand] = useState<{ logo_url: string | null; brand_color: string | null; delivery_enabled: boolean; pickup_enabled: boolean; pickup_note: string | null; theme?: any } | null>(null);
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
  const [query, setQuery] = useState('');
  // Delivery options for the address (Shop > Shipping rates), when the shop has zones
  const [quote, setQuote] = useState<Quote | null>(null);
  const [quoting, setQuoting] = useState(false);
  // Wishlist: kept in the browser; an anonymous copy (token only) lets it be shared by link
  const wishKey = `shop-wish:${slug}`;
  const wishTokenKey = `shop-wish-token:${slug}`;
  const [wish, setWish] = useState<string[]>([]);
  const [wishReady, setWishReady] = useState(false);
  const [wishToken, setWishToken] = useState('');
  const [shared, setShared] = useState<string[] | null>(null);
  const [alts, setAlts] = useState<Alts | null>(null);
  // Said out loud by screen readers when the cart count or total changes
  const [cartNews, setCartNews] = useState('');
  const lastCart = useRef('');
  // The bag drawer opens when something is added; filters and sort for the product grid
  const [bagOpen, setBagOpen] = useState(false);
  const [justAdded, setJustAdded] = useState('');
  const [sort, setSort] = useState('featured');
  const [facets, setFacets] = useState<string[]>([]);
  useEffect(() => { if (typeof router.query.q === 'string') setQuery(router.query.q.slice(0, 80)); }, [router.query.q]);
  // Shop > Grow: chat, popups, share, geo rules, search words, swatches, personalisation
  const growth = useGrowthData(slug, router.isReady && SLUG.test(slug));

  const load = useCallback(async () => {
    try {
      const info = await call('shop_info', { p_slug: slug });
      setShop(info);
      setMissing('');
      // Apple Pay / Google Pay through the company's own Stripe account (migration 6978)
      if (info?.payment?.card) call('shop_wallet', { p_slug: slug }).then((w) => setWallet(w || null)).catch(() => setWallet(null));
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
    if (typeof router.query.q === 'string') setQuery(router.query.q.slice(0, 80));
    setCart(store.get<CartLine[]>(cartKey, []).filter((l) => l && typeof l.id === 'string' && Number(l.quantity) > 0));
    const savedToken = store.get<string>(tokenKey, '');
    if (savedToken) { setCartToken(savedToken); setRemind(true); }
    setWish(store.get<string[]>(wishKey, []).filter((id) => typeof id === 'string').slice(0, 100));
    setWishToken(store.get<string>(wishTokenKey, ''));
    setWishReady(true);
    load().then((info) => {
      if (!info) return;
      call('shop_reviews', { p_slug: slug }).then(setReviews).catch(() => setReviews(null));
      call('shop_photo_alts', { p_slug: slug }).then((a) => setAlts(a && typeof a === 'object' ? a : null)).catch(() => setAlts(null));
      // A shared wishlist link: /shop/<shop>?wishlist=<token>
      const sharedLink = typeof router.query.wishlist === 'string' ? router.query.wishlist : '';
      if (/^[0-9a-f]{32}$/.test(sharedLink)) {
        call('shop_wishlist', { p_slug: slug, p_token: sharedLink }).then((list) => {
          if (list?.items?.length) { setShared(list.items.map(String)); setStep('saved'); }
        }).catch(() => undefined).finally(() => { router.replace(homeHref, undefined, { shallow: true }); });
      }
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
        }).catch(() => undefined).finally(() => { router.replace(homeHref, undefined, { shallow: true }); });
      }
    });
  }, [router.isReady, slug]);

  // Moving to another product or collection page always shows the catalog, not the checkout
  useEffect(() => {
    if (step !== 'checkout' && step !== 'saved') return;
    setStep('shop');
  }, [productKey, collectionSlug]);

  const saveCart = (next: CartLine[]) => {
    setCart(next);
    store.set(cartKey, next);
  };

  const hiddenHere = useMemo(() => new Set(growth?.geo?.hide || []), [growth]);
  const products: Product[] = useMemo(() => (shop?.products || []).filter((p: Product) => !hiddenHere.has(p.id)), [shop, hiddenHere]);
  const collections: Collection[] = shop?.collections || [];
  // A variant is bought as its own item, so the cart holds variant ids next to plain product ids
  const byId = useMemo(() => {
    const map = new Map<string, Product>();
    for (const p of products) {
      if (p.variants?.length) {
        for (const v of p.variants) map.set(v.id, { ...p, id: v.id, name: `${p.name} - ${v.title}`, price: v.price, available: v.available, offer: v.offer ?? null, options: null, variants: null });
      } else {
        map.set(p.id, p);
      }
    }
    // Each subscribe repeat is its own bag line: "<id>~month:1" at the subscribe price
    for (const base of Array.from(map.values())) {
      const sub = base.offer?.subscribe;
      if (!sub?.options?.length) continue;
      for (const o of sub.options) {
        map.set(subId(base.id, o.key), { ...base, id: subId(base.id, o.key), item: base.id, every: o.key, every_label: o.label,
          name: `${base.name} (${o.label})`, price: Number(sub.price), offer: base.offer ? { ...base.offer, was: null, subscribe: null } : null });
      }
    }
    return map;
  }, [products]);
  // Only lines for products still on sale, and never more than is in stock
  const lines: Lines = cart.map((l) => ({ line: l, product: byId.get(l.id) })).filter((x): x is { line: CartLine; product: Product } => !!x.product)
    .map(({ line, product }) => ({ product, quantity: Math.min(line.quantity, product.available) })).filter((x) => x.quantity > 0);

  // Same sums as the server (commerce.wholesale_line_prices): a trade price is a line discount, tax on gross minus tax on discount
  const lineMoney = (l: { product: Product; quantity: number }) => {
    const gross = cents(l.quantity * Number(l.product.price));
    const tp = tradeFor(tradePrices, l.product);
    const disc = tp != null && !l.product.every ? cents(l.quantity * (Number(l.product.price) - tp)) : 0;
    const rate = Number(l.product.tax_rate) || 0;
    return { net: cents(gross - disc), tax: cents(cents(gross * rate / 100) - cents(disc * rate / 100)) };
  };
  const subtotal = cents(lines.reduce((sum, l) => sum + lineMoney(l).net, 0));
  const tax = cents(lines.reduce((sum, l) => sum + lineMoney(l).tax, 0));
  const pickup = form.fulfilment === 'pickup';
  // With shipping zones the price comes from the chosen option; without, the flat fee from Settings
  const zones = !!shop?.zones;
  const rate = zones ? quote?.rates.find((r) => r.id === form.shipping_rate_id) || null : null;
  const freeCode = applied?.kind === 'free_shipping';
  const shipping = !lines.length || pickup ? 0
    : zones ? (rate && !freeCode ? Number(rate.price) : 0)
    : shop?.free_shipping_over && subtotal >= Number(shop.free_shipping_over) ? 0 : Number(shop?.shipping_fee || 0);
  const plainTotal = cents(subtotal + tax + shipping);
  const total = zones
    ? cents((applied ? Number(applied.total) - Number(applied.shipping) : subtotal + tax) + shipping)
    : applied ? cents(Number(applied.total) - (pickup ? Number(applied.shipping) : 0)) : plainTotal;
  const shownShipping = zones ? shipping : applied ? Number(applied.shipping) : shipping;
  const needsRate = zones && !pickup && lines.length > 0 && !rate;
  const accent = brand?.brand_color && /^#[0-9a-f]{6}$/i.test(brand.brand_color) ? brand.brand_color : null;
  const accentStyle = accent ? { background: accent, borderColor: accent, color: onColor(accent) } : undefined;
  const count = lines.reduce((sum, l) => sum + l.quantity, 0);
  const cur = shop?.currency;
  useEffect(() => {
    if (!shop) return;
    const now = `${count}|${total}`;
    if (lastCart.current && lastCart.current !== now) setCartNews(count ? `Cart: ${count} ${count === 1 ? 'item' : 'items'}, total ${amount(total, cur)}` : 'Your cart is empty');
    lastCart.current = now;
  }, [count, total, !!shop]);

  const add = (product: Product, quantity = 1) => {
    const have = cart.find((l) => l.id === product.id)?.quantity || 0;
    if (have >= product.available) return;
    const next = Math.min(product.available, have + Math.max(1, quantity));
    saveCart(have ? cart.map((l) => (l.id === product.id ? { ...l, quantity: next } : l)) : [...cart, { id: product.id, quantity: next }]);
    setJustAdded(product.name);
    setBagOpen(true);
    track('add_to_cart', { currency: shop?.currency, value: Number(product.price) * Math.max(1, quantity), items: [{ item_id: product.id, item_name: product.name, price: Number(product.price), quantity: Math.max(1, quantity) }] });
  };
  // "Order again" from the shopper's account: put those items in the bag once the shop has loaded
  useEffect(() => {
    if (!shop || !products.length) return;
    let wanted: { item_id: string; quantity: number }[] = [];
    try { const raw = JSON.parse(localStorage.getItem(reorderKey(slug)) || '[]'); if (Array.isArray(raw)) wanted = raw; } catch { wanted = []; }
    if (!wanted.length) return;
    localStorage.removeItem(reorderKey(slug));
    let next = [...cart];
    let added = 0;
    for (const w of wanted.slice(0, 50)) {
      const product = byId.get(String(w.item_id));
      if (!product || product.available <= 0) continue;
      const have = next.find((l) => l.id === product.id)?.quantity || 0;
      const q = Math.min(product.available, have + Math.max(1, Math.round(Number(w.quantity) || 1)));
      next = have ? next.map((l) => (l.id === product.id ? { ...l, quantity: q } : l)) : [...next, { id: product.id, quantity: q }];
      added += 1;
    }
    if (added) { saveCart(next); setJustAdded(added === 1 ? '1 item from your last order' : `${added} items from your last order`); setBagOpen(true); }
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [!!shop, products.length]);
  // Signed-in shoppers: fill in their details, and trade customers get their wholesale code at checkout
  const [trade, setTrade] = useState<{ code: string; name: string; percent: number } | null>(null);
  const [wallet, setWallet] = useState<{ publishable_key: string; currency: string; country: string | null } | null>(null);
  // Signed-in trade customers: their price per product (item id -> price), only where below the shop price
  const [tradePrices, setTradePrices] = useState<Record<string, number>>({});
  useEffect(() => {
    if (!shop) return;
    const session = typeof window === 'undefined' ? '' : localStorage.getItem(sessionKey(slug)) || '';
    if (!session) return;
    call('shop_account', { p_slug: slug, p_session: session }).then((a) => {
      if (!a?.signed_in) { localStorage.removeItem(sessionKey(slug)); return; }
      const p = a.profile || {};
      setForm((f) => ({ ...f, email: f.email || a.email || '', name: f.name || p.name || '', phone: f.phone || p.phone || '',
        address_line1: f.address_line1 || p.address_line1 || '', address_line2: f.address_line2 || p.address_line2 || '',
        city: f.city || p.city || '', postcode: f.postcode || p.postcode || '', country: f.country || p.country || '' }));
      if (a.wholesale?.code) setTrade(a.wholesale);
      call('shop_trade_prices', { p_slug: slug, p_session: session }).then((m) => setTradePrices(m && typeof m === 'object' ? m : {})).catch(() => undefined);
    }).catch(() => undefined);
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [!!shop, slug]);
  useEffect(() => {
    if (step === 'checkout' && trade && !applied && !codeInput && lines.length && form.email) checkCode(trade.code);
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [step, !!trade, lines.length]);
  const setQty = (id: string, quantity: number) => {
    const product = byId.get(id);
    const q = Math.max(0, Math.min(product?.available || 0, Math.round(quantity) || 0));
    saveCart(q ? cart.map((l) => (l.id === id ? { ...l, quantity: q } : l)) : cart.filter((l) => l.id !== id));
  };

  // Variants are bought by their own id; suggestions and personalisation work on the product
  // Products with required personalisation are bought from their own page, where the fields are
  const needsPersonal = (id: string) => !!growth?.products?.[id]?.fields?.some((x) => x.required);
  const parentOf = (id: string) => products.find((p) => p.id === id || p.variants?.some((v) => v.id === id))?.id || id;
  const bagRecs = useRecommend(slug, Array.from(new Set(lines.map((l) => parentOf(l.product.id)))));
  const cartSig = lines.map((l) => `${l.product.id}:${l.quantity}:${l.product.price}`).join('|');
  // Trade prices need the signed-in shop session (see commerce.wholesale_list_for)
  const shopSession = () => { try { return localStorage.getItem(sessionKey(slug)) || null; } catch { return null; } };
  const checkCode = async (code: string) => {
    if (!code.trim()) return;
    setChecking(true);
    setCodeError('');
    try {
      const result = await call('shop_check_discount', {
        p_slug: slug,
        p_data: { code: code.trim(), email: form.email, session: shopSession(), lines: lines.map(wire) }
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
        p_data: { token: cartToken || null, email, name: form.name, consent: remind, lines: lines.filter((l) => !l.product.every).map((l) => ({ item_id: l.product.id, quantity: l.quantity })) }
      }).then((saved) => {
        const next = saved?.token || '';
        setCartToken(next);
        store.set(tokenKey, next);
      }).catch(() => undefined);
    }, 1200);
    return () => clearTimeout(timer);
  }, [step, remind, form.email, form.name, lineSig]);

  // Delivery options for this address and cart (only when the shop has shipping zones)
  useEffect(() => {
    if (step !== 'checkout' || !zones || pickup || !lines.length || !slug) return undefined;
    const timer = setTimeout(() => {
      setQuoting(true);
      call('shop_shipping_quote', { p_slug: slug, p_data: { country: form.country, postcode: form.postcode, lines: lines.map((l) => ({ item_id: l.product.item || l.product.id, quantity: l.quantity })) } })
        .then((q: Quote) => {
          setQuote(q);
          setForm((current) => ({ ...current, shipping_rate_id: q?.rates?.some((r) => r.id === current.shipping_rate_id) ? current.shipping_rate_id : q?.rates?.[0]?.id || '' }));
        })
        .catch(() => setQuote(null))
        .finally(() => setQuoting(false));
    }, 600);
    return () => clearTimeout(timer);
  }, [step, zones, pickup, form.country, form.postcode, lineSig]);

  // Wishlist: kept in the browser, plus an anonymous copy so it can be shared by link
  useEffect(() => {
    if (!wishReady || !slug) return undefined;
    store.set(wishKey, wish);
    if (!wish.length && !wishToken) return undefined;
    const timer = setTimeout(() => {
      call('shop_save_wishlist', { p_slug: slug, p_data: { token: wishToken || null, items: wish } })
        .then((saved) => { if (saved?.token && saved.token !== wishToken) { setWishToken(saved.token); store.set(wishTokenKey, saved.token); } })
        .catch(() => undefined);
    }, 1500);
    return () => clearTimeout(timer);
  }, [wish, wishReady]);
  const toggleWish = (id: string) => setWish((current) => (current.includes(id) ? current.filter((x) => x !== id) : [id, ...current].slice(0, 100)));

  const set = (key: string, value: string) => setForm((current) => ({ ...current, [key]: value }));

  // After any placed order (form or wallet): affiliate credit, personalisation, analytics, empty the cart
  const afterOrder = (result: any, email: string) => {
    if (result?.number) {
      fetch('/api/affiliate/attach', { method: 'POST', headers: { 'Content-Type': 'application/json' }, body: JSON.stringify({ slug, number: result.number, email }) }).catch(() => undefined);
      attachPersonal(slug, result.number, email, lines.map((l) => ({ item_id: l.product.id, product_id: parentOf(l.product.id), name: l.product.name })));
      track('purchase', { transaction_id: String(result.number), currency: result.currency || shop?.currency, value: Number(result.total ?? total),
        items: lines.map((l) => ({ item_id: l.product.id, item_name: l.product.name, price: Number(l.product.price), quantity: l.quantity })) });
    }
    saveCart([]);
    setCartToken('');
    store.set(tokenKey, '');
    setApplied(null);
    setCodeInput('');
  };

  // Wallet checkout: the sheet's details become the order; card payment is confirmed on the order's pay link
  const walletGoods = cents(applied ? Number(applied.total) - Number(applied.shipping) : subtotal + tax);
  const walletRates = async (country: string, postcode: string) => {
    if (!zones) {
      const flat = applied ? Number(applied.shipping) : shop?.free_shipping_over && subtotal >= Number(shop.free_shipping_over) ? 0 : Number(shop?.shipping_fee || 0);
      return { rates: [{ id: '', label: 'Delivery', amount: flat }], country };
    }
    const names = [country];
    try { const n = new Intl.DisplayNames(['en'], { type: 'region' }).of(country); if (n && n !== country) names.push(n); } catch { /* old browser */ }
    for (const name of names) {
      const q: Quote = await call('shop_shipping_quote', { p_slug: slug, p_data: { country: name, postcode, lines: lines.map((l) => ({ item_id: l.product.item || l.product.id, quantity: l.quantity })) } });
      if (q?.rates?.length) return { rates: q.rates.map((r) => ({ id: r.id, label: r.name, amount: freeCode ? 0 : Number(r.price) })), country: name };
    }
    return { rates: [], country };
  };
  const walletOrder = async (a: WalletAddress, rateId: string, expected: number) => {
    setError('');
    const data = { ...form, name: a.name, email: a.email, phone: a.phone || form.phone, address_line1: a.line1, address_line2: a.line2, city: a.city,
      postcode: a.postcode, country: a.country, fulfilment: 'delivery', shipping_rate_id: rateId, payment_method: 'card_online' };
    const result = await call('shop_checkout', {
      p_slug: slug,
      p_data: { ...data, discount_code: applied?.code || null, session: shopSession(), expected_total: expected, lines: lines.map(wire) }
    });
    if (!result?.pay_token) throw new Error('Your order was placed, but card payment isn’t available. Check your email for how to pay.');
    afterOrder(result, a.email);
    return String(result.pay_token);
  };

  const submit = (event: FormEvent) => {
    event.preventDefault();
    return run(async () => {
      setError('');
      try {
        const result = await call('shop_checkout', {
          p_slug: slug,
          p_data: { ...form, discount_code: applied?.code || null, session: shopSession(), expected_total: total, lines: lines.map(wire) }
        });
        afterOrder(result, form.email);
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

  // What the catalog shows: one product, one collection, or everything, narrowed by the search box
  const product = productKey ? products.find((p) => keyOf(p) === productKey || p.id === productKey) || null : null;
  const collection = collectionSlug ? collections.find((c) => c.slug === collectionSlug) || null : null;
  const terms = words(query);
  const matched = useMemo(() => products.filter((p) =>
    (!collection || (p.collections || []).includes(collection.id))
    && (!terms.length || terms.every((t) => { const text = `${p.name} ${p.description || ''} ${p.sku || ''} ${(p.variants || []).map((v) => v.title).join(' ')}`.toLowerCase(); return expandTerm(growth, t).some((w) => text.includes(w)); }))),
  [products, collection, query, growth]);
  // What shoppers search for, and what finds nothing (Shop > Search)
  useEffect(() => {
    const q = query.trim();
    if (q.length < 2 || !slug) return undefined;
    const t = window.setTimeout(() => { logSearch(slug, q, matched.length); track('search', { search_term: q }); }, 1500);
    return () => window.clearTimeout(t);
  }, [query, slug]);
  // Price bands from the shop's own prices: thirds, rounded to a tidy number
  const bands = useMemo(() => {
    const prices = Array.from(new Set(products.map((p) => Number(p.price)))).sort((a, b) => a - b);
    if (prices.length < 4) return [] as { key: string; label: string; lo: number; hi: number }[];
    const tidy = (n: number) => (n < 20 ? Math.round(n) : n < 100 ? Math.round(n / 5) * 5 : Math.round(n / 10) * 10);
    const a = tidy(prices[Math.floor(prices.length / 3)]);
    const b = tidy(prices[Math.floor((prices.length * 2) / 3)]);
    if (!(a > 0 && b > a)) return [];
    const m = (n: number) => amount(n, shop?.currency).replace(/\.00$/, '');
    return [
      { key: 'band:0', label: `Under ${m(a)}`, lo: -Infinity, hi: a },
      { key: 'band:1', label: `${m(a)} to ${m(b)}`, lo: a, hi: b },
      { key: 'band:2', label: `${m(b)} and over`, lo: b, hi: Infinity }
    ];
  }, [products, shop?.currency]);
  const avail = (p: Product) => (p.variants?.length ? p.variants.some((v) => v.available > 0) : p.available > 0);
  const onSale = (p: Product) => !!(p.offer?.was && Number(p.offer.was) > Number(p.price)) || !!p.variants?.some((v) => v.offer?.was && Number(v.offer.was) > Number(v.price));
  const shown = useMemo(() => {
    const picked = bands.filter((x) => facets.includes(x.key));
    const list = matched.filter((p) => (!facets.includes('stock') || avail(p))
      && (!facets.includes('sale') || onSale(p))
      && (!picked.length || picked.some((x) => Number(p.price) >= x.lo && Number(p.price) < x.hi)));
    const rate = (p: Product) => reviews?.summary[p.id]?.average || 0;
    if (sort === 'price_asc') list.sort((x, y) => Number(x.price) - Number(y.price));
    if (sort === 'price_desc') list.sort((x, y) => Number(y.price) - Number(x.price));
    if (sort === 'name') list.sort((x, y) => x.name.localeCompare(y.name));
    if (sort === 'rating') list.sort((x, y) => rate(y) - rate(x));
    return list;
  }, [matched, facets, sort, bands, reviews]);
  const toggleFacet = (key: string) => setFacets((cur) => (cur.includes(key) ? cur.filter((k) => k !== key) : [...cur, key]));
  const liveCollections = collections.filter((c) => products.some((p) => (p.collections || []).includes(c.id)));
  const productPath = (p: Product) => `${base}/p/${keyOf(p)}`;
  const home = () => {
    setStep('shop');
    if (productKey || collectionSlug) router.push(homeHref);
  };

  // Search engine and link preview tags. The server sends them for the first load; later pages use the loaded shop.
  const shopName = shop?.name || meta?.shop?.name || 'Shop';
  const seo = (() => {
    if (meta && meta.kind === 'product' && meta.key === productKey) return { title: `${meta.title} | ${meta.shop.name}`, description: meta.description, image: meta.image };
    if (meta && meta.kind === 'collection' && meta.key === collectionSlug) return { title: `${meta.title} | ${meta.shop.name}`, description: meta.description, image: meta.image };
    if (product) return { title: `${product.name} | ${shopName}`, description: product.description || shop?.about, image: photosOf(product)[0] };
    if (collection) return { title: `${collection.name} | ${shopName}`, description: collection.description || shop?.about, image: collection.image_url };
    return { title: shopName, description: meta?.kind === 'shop' ? meta.description : shop?.about, image: meta?.image || null };
  })();
  const description = seo.description ? String(seo.description).slice(0, 300) : '';
  const jsonLd = meta && meta.kind === 'product' && meta.key === productKey ? {
    '@context': 'https://schema.org', '@type': 'Product', name: meta.name, sku: meta.sku || undefined, description: description || undefined,
    image: meta.image || undefined, url: url || undefined,
    offers: { '@type': 'Offer', price: Number(meta.price || 0).toFixed(2), priceCurrency: meta.shop.currency,
      availability: meta.available ? 'https://schema.org/InStock' : 'https://schema.org/OutOfStock', url: url || undefined }
  } : null;

  if (missing) {
    return (
      <div className={s.store}>
        <Head><title>Shop</title><meta name="robots" content="noindex" /></Head>
        <main className={s.storeMain}><div className={`card ${s.done}`}><Icon name="info" size={28} /><h1 style={{ margin: 0 }}>{missing}</h1><p className="muted">Please check the link, or try again later.</p></div></main>
      </div>
    );
  }

  const homeSections: ShopSection[] | null = Array.isArray(brand?.theme?.sections) && brand.theme.sections.length ? brand.theme.sections : null;
  const facetGroups: { title: string; facets: Facet[] }[] = [
    { title: 'Availability', facets: [{ key: 'stock', label: 'In stock', on: facets.includes('stock'), count: matched.filter(avail).length }] },
    { title: 'Offers', facets: matched.some(onSale) ? [{ key: 'sale', label: 'On sale', on: facets.includes('sale'), count: matched.filter(onSale).length }] : [] },
    { title: 'Price', facets: bands.map((x) => ({ key: x.key, label: x.label, on: facets.includes(x.key), count: matched.filter((p) => Number(p.price) >= x.lo && Number(p.price) < x.hi).length })) }
  ];
  const renderProducts = () => (
    <>
            {liveCollections.length > 0 && (
              <nav className={`${f.chips} ${c.phoneChips}`} aria-label="Collections">
                <Link href={homeHref} className={`${f.chip} ${!collection ? f.chipOn : ''}`} aria-current={!collection ? 'page' : undefined}>All</Link>
                {liveCollections.map((x) => (
                  <Link key={x.id} href={`${base}/c/${x.slug}`} className={`${f.chip} ${collection?.id === x.id ? f.chipOn : ''}`} aria-current={collection?.id === x.id ? 'page' : undefined}>{x.name}</Link>
                ))}
              </nav>
            )}
            {query.trim() && (
              <p className={c.searchNote}>Results for <strong>“{query.trim()}”</strong> <button type="button" className={c.linkBtn} onClick={() => setQuery('')}>Clear the search</button></p>
            )}
            {products.length > 0 && (
              <FilterBar count={shown.length} sort={sort} onSort={setSort} groups={facetGroups} onToggle={toggleFacet}
                onClear={() => { setFacets([]); setSort('featured'); }} ratings={!!reviews && Object.keys(reviews.summary || {}).length > 0} />
            )}
            {products.length === 0 ? (
              <div className={`card ${s.done}`}><Icon name="item" size={28} /><h2 style={{ margin: 0 }}>Nothing for sale just yet</h2><p className="muted">Please come back soon.</p></div>
            ) : shown.length === 0 ? (
              <div className={`card ${f.empty}`}>
                <h2 style={{ margin: '0 0 6px' }}>{query ? `Nothing matches “${query.trim()}”` : facets.length ? 'Nothing matches these filters' : 'Nothing in this collection right now'}</h2>
                <p style={{ margin: 0 }}>{query ? 'Try fewer or different words.' : facets.length ? 'Take a filter off to see more.' : 'Please come back soon.'}</p>
                {(query || facets.length > 0) && <button type="button" style={{ marginTop: 12 }} onClick={() => { setQuery(''); setFacets([]); }}>Show everything</button>}
              </div>
            ) : (
              <div className={s.products}>
                {shown.map((p) => {
                  const href = productPath(p);
                  const pics = photosOf(p);
                  const options = !!p.variants?.length;
                  const have = options ? 0 : lines.find((l) => l.product.id === p.id)?.quantity || 0;
                  const inStock = avail(p);
                  const prices = options ? p.variants.map((v) => Number(v.price)) : [Number(p.price)];
                  const was = !options && p.offer?.was && Number(p.offer.was) > Number(p.price) ? Number(p.offer.was) : 0;
                  const low = !options && p.available > 0 && p.available <= 5 && !p.offer?.preorder;
                  const badge = !inStock ? ['Sold out', c.badgeOut] : was ? [`${Math.round((1 - Number(p.price) / was) * 100)}% off`, c.badgeSale]
                    : p.offer?.preorder ? ['Pre-order', ''] : p.bundle ? [`Kit of ${p.bundle.items.reduce((n, x) => n + Number(x.quantity), 0)}`, ''] : null;
                  const addLabel = options ? 'Choose options' : buyLabel(p.offer, have);
                  return (
                    <article key={p.id} className={`${s.product} ${c.card}`}>
                      <div className={c.media}>
                        <Link href={href} className={f.cardLink} tabIndex={-1} aria-hidden="true">
                          <div className={s.photo}>
                            {pics[0] ? <img src={pics[0]} alt={altOf(alts, p, pics[0])} loading="lazy" referrerPolicy="no-referrer" /> : <Icon name="item" size={32} />}
                            {pics[1] && <img src={pics[1]} alt="" loading="lazy" referrerPolicy="no-referrer" className={c.altPhoto} />}
                          </div>
                        </Link>
                        {badge && <span className={`${c.badge} ${badge[1]}`}>{badge[0]}</span>}
                        <button type="button" className={c.wishOver} onClick={() => toggleWish(p.id)} aria-pressed={wish.includes(p.id)}
                          aria-label={wish.includes(p.id) ? `Remove ${p.name} from your saved items` : `Save ${p.name} for later`}><HeartIcon on={wish.includes(p.id)} size={18} /></button>
                        {inStock && have === 0 && (
                          options || needsPersonal(p.id)
                            ? <Link href={href} className={c.quick}>{options ? 'Choose options' : 'Personalise'}</Link>
                            : <button type="button" className={c.quick} onClick={() => add(p)}><BagMini />{addLabel}<span className="sr-only">: {p.name}</span></button>
                        )}
                      </div>
                      <div className={`${s.productBody} ${c.cardBody}`}>
                        <div className={c.cardTop}>
                          <Link href={href} className={f.cardLink}><h2 className={c.cardName}>{p.name}</h2></Link>
                          <span className={c.cardPrice}>
                            {options && Math.min(...prices) !== Math.max(...prices) ? `From ${amount(Math.min(...prices), cur)}` : amount(prices[0], cur)}
                            {was ? <s><span className="sr-only">Was </span>{amount(was, cur)}</s> : null}
                          </span>
                        </div>
                        <TradeNote price={tradeFor(tradePrices, p)} currency={cur} />
                        <RatingLine summary={reviews?.summary[p.id]} href={`${href}#reviews`} />
                        {p.offer?.subscribe && <span className={c.cardSub}>Subscribe and save{Number(p.offer.subscribe.discount) > 0 ? ` ${Number(p.offer.subscribe.discount)}%` : ''}</span>}
                        {low && <span className={c.cardLow}>Only {p.available} left</span>}
                        <div className={`${c.cardFoot} ${have === 0 && inStock ? c.hoverAdd : ''}`}>
                          {have > 0 ? <Qty name={p.name} have={have} max={p.available} onQty={(q) => setQty(p.id, q)} />
                            : options || needsPersonal(p.id) ? <Link href={href} className="button" style={{ width: '100%', justifyContent: 'center', borderRadius: 999 }}>{options ? 'Choose options' : 'Personalise'}</Link>
                            : <button type="button" className="primary" disabled={!inStock} onClick={() => add(p)}>{inStock ? addLabel : 'Sold out'}<span className="sr-only">: {p.name}</span></button>}
                        </div>
                        {!options && p.available <= 0 && <NotifyMe slug={slug} itemId={p.id} name={p.name} />}
                      </div>
                    </article>
                  );
                })}
              </div>
            )}
    </>
  );
  const look = themeStyle(brand?.theme, brand?.brand_color);
  const announce = typeof brand?.theme?.announcement === 'string' ? brand.theme.announcement.trim() : '';
  return (
    <GrowthProvider value={{ growth, slug }}>
    <div className={s.store} style={look} {...themeAttrs(brand?.theme)}>
      <a href="#shop-main" className={s.skip}>Skip to content</a>
      <p className="sr-only" role="status" aria-live="polite" aria-atomic="true">{cartNews}</p>
      {announce && <div className={s.announce} role="note">{announce}</div>}
      <Head>
        <title>{seo.title}</title>
        {description && <meta name="description" content={description} />}
        {url && <link rel="canonical" href={url} />}
        <meta property="og:type" content={jsonLd ? 'product' : 'website'} />
        <meta property="og:title" content={seo.title} />
        {description && <meta property="og:description" content={description} />}
        {seo.image && <meta property="og:image" content={seo.image} />}
        {url && <meta property="og:url" content={url} />}
        <meta property="og:site_name" content={shopName} />
        <meta name="twitter:card" content={seo.image ? 'summary_large_image' : 'summary'} />
        <meta name="twitter:title" content={seo.title} />
        {description && <meta name="twitter:description" content={description} />}
        {seo.image && <meta name="twitter:image" content={seo.image} />}
        {jsonLd && <meta property="product:price:amount" content={jsonLd.offers.price} />}
        {jsonLd && <meta property="product:price:currency" content={jsonLd.offers.priceCurrency} />}
        {jsonLd && <script type="application/ld+json" dangerouslySetInnerHTML={{ __html: JSON.stringify(jsonLd).replace(/</g, '\\u003c') }} />}
      </Head>
      {shop && (
        <StoreHeader
          name={shop.name || 'Shop'}
          logo={brand?.logo_url
            ? <img src={brand.logo_url} alt="" className={c.logoImg} />
            : <span className={c.logoMark} style={accent ? { background: accent, color: onColor(accent) } : undefined}>{(shop.name || 'S').trim().charAt(0).toUpperCase()}</span>}
          home={homeHref}
          nav={[{ label: 'All products', href: homeHref, on: !collection && !product }, ...liveCollections.map((x) => ({ label: x.name, href: `${base}/c/${x.slug}`, on: collection?.id === x.id }))]}
          help={[{ label: 'My account', href: `${base}/account` }, { label: 'Track my order', href: `${base}/track` }, { label: 'Returns', href: `${base}/return` }]}
          query={query} onQuery={setQuery}
          onSearch={() => { const to = searchRedirect(growth, query); if (to) { window.location.assign(to); return; } if (step !== 'shop') setStep('shop'); if (productKey || collectionSlug) router.push({ pathname: homeHref, query: query.trim() ? { q: query.trim() } : {} }); else document.getElementById('all-products')?.scrollIntoView({ behavior: reduceMotion() ? 'auto' : 'smooth', block: 'start' }); }}
          suggest={products.filter((p) => { const t = query.trim().toLowerCase(); return !!t && `${p.name} ${p.sku || ''}`.toLowerCase().includes(t); }).map((p) => ({ id: p.id, name: p.name, price: Number(p.price), photo: photosOf(p)[0] || null, href: productPath(p), available: p.available })) as Mini[]}
          money={(n) => amount(n, cur)}
          savedCount={wish.length} savedOn={step === 'saved'}
          onSaved={() => { setShared(null); setStep(step === 'saved' ? 'shop' : 'saved'); window.scrollTo({ top: 0 }); }}
          bagCount={count} bagLabel={count ? `Your bag, ${count} ${count === 1 ? 'item' : 'items'}` : 'Your bag is empty'}
          onBag={() => setBagOpen(true)}
          checkout={step === 'checkout'} onKeepShopping={() => setStep('shop')}
        />
      )}
      {shop && (
        <BagDrawer open={bagOpen} onClose={() => { setBagOpen(false); setJustAdded(''); }} money={(n) => amount(n, cur)} subtotal={subtotal}
          freeOver={!zones && shop.free_shipping_over ? Number(shop.free_shipping_over) : null}
          lines={lines.map((l) => ({ id: l.product.id, name: l.product.name, photo: photosOf(l.product)[0] || null, price: Number(l.product.price), quantity: l.quantity, max: l.product.available, href: productPath(l.product), note: l.product.every ? `Repeats ${l.product.every_label}` : l.product.offer?.preorder && l.quantity > Number(l.product.offer.in_stock) ? 'Pre-order' : undefined }))}
          onQty={setQty} justAdded={justAdded}
          onCheckout={() => { setBagOpen(false); setStep('checkout'); window.scrollTo({ top: 0 }); }}
          extras={[...bagRecs.map((id) => products.find((p) => p.id === id)).filter((p): p is Product => !!p), ...products].filter((p, n, all) => all.indexOf(p) === n && !lines.some((l) => l.product.id === p.id) && p.available > 0 && !p.variants?.length).slice(0, 3).map((p) => ({ id: p.id, name: p.name, price: Number(p.price), photo: photosOf(p)[0] || null, href: productPath(p) }))}
          onAdd={(id) => { const hit = products.find((x) => x.id === id); if (hit) add(hit); }}
          accentStyle={accentStyle} />
      )}

      <main className={s.storeMain} id="shop-main" tabIndex={-1}>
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
            {Array.isArray(done.preorders) && done.preorders.length > 0 && (
              <p style={{ margin: 0 }}>
                On pre-order: {done.preorders.map((x: any) => `${x.quantity} x ${x.name}${x.ships_on ? `, ships about ${fmtDate(x.ships_on)}` : ''}`).join('; ')}. We send {done.preorders.length === 1 ? 'it as soon as it arrives' : 'these as soon as they arrive'}.
              </p>
            )}
            {Array.isArray(done.subscriptions) && done.subscriptions.map((x: any) => (
              <p key={x.portal} className={c.subDone}>
                <strong>Repeat delivery {x.every}</strong>: {(x.items || []).join(', ')}. The next one comes around {fmtDate(x.next)}.{' '}
                <a href={`/billing/${x.portal}`}>See or cancel your subscription</a>
              </p>
            ))}
            {done.shipping_method && <p className="muted" style={{ margin: 0 }}>Delivery: {done.shipping_method}</p>}
            {done.track_token && <p style={{ margin: 0 }}><a href={`/shop/track/${done.track_token}`}>Track your order</a>. Keep this link to see where your order is.</p>}
            <button type="button" className="primary" onClick={() => { setDone(null); home(); }}>Back to the shop</button>
          </div>
        ) : step === 'saved' ? (
          <SavedList slug={slug} alts={alts} products={products} ids={shared || wish} shared={!!shared} token={wishToken} currency={cur} lines={lines}
            wish={wish} onWish={toggleWish} onKeep={() => { setWish((current) => Array.from(new Set([...(shared || []), ...current])).slice(0, 100)); setShared(null); }}
            onAdd={(id) => { const v = byId.get(id); if (v) add(v); }} onQty={setQty} onBack={home} />
        ) : step === 'checkout' ? (
          <form className={s.checkoutGrid} onSubmit={submit} aria-labelledby="checkout-title">
            <h1 id="checkout-title" className="sr-only">Checkout</h1>
            <div className="stack">
              {wallet && !pickup && lines.length > 0 && (
                <WalletButton slug={slug} publishableKey={wallet.publishable_key} currency={cur || wallet.currency} country={wallet.country}
                  label={shopName} goods={walletGoods} delivery ratesFor={walletRates} placeOrder={walletOrder} onError={setError} />
              )}
              <section className="card">
                <h2 className={s.title}>{pickup ? 'Your details' : 'Where should we send it?'}</h2>
                {brand?.pickup_enabled && (
                  <div className={s.payChoices} style={{ marginBottom: 12 }} role="radiogroup" aria-label="Delivery or pickup">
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
                  <label style={{ gridColumn: '1 / -1' }}>Street address<AddressInput slug={slug} value={form.address_line1} country={form.country} onChange={(v) => set('address_line1', v)}
                    onPick={(a) => setForm((cur) => ({ ...cur, address_line1: a.line1 || cur.address_line1, address_line2: a.line2 || cur.address_line2, city: a.city || cur.city, postcode: a.postcode || cur.postcode, country: a.country || cur.country }))} /></label>
                  <label style={{ gridColumn: '1 / -1' }}>Apartment, suite or floor<input maxLength={200} autoComplete="address-line2" value={form.address_line2} onChange={(e) => set('address_line2', e.target.value)} placeholder="Optional" /></label>
                  <label>Town or city<input required maxLength={100} autoComplete="address-level2" value={form.city} onChange={(e) => set('city', e.target.value)} /></label>
                  <label>Postcode<input maxLength={20} autoComplete="postal-code" value={form.postcode} onChange={(e) => set('postcode', e.target.value)} /></label>
                  <label>Country<input maxLength={60} autoComplete="country-name" value={form.country} onChange={(e) => set('country', e.target.value)} /></label>
                  </>)}
                  {!pickup && zones && lines.length > 0 && (
                    <fieldset style={{ gridColumn: '1 / -1', border: 0, padding: 0, margin: 0 }}>
                      <legend style={{ fontWeight: 600, marginBottom: 6 }}>Delivery option</legend>
                      {quoting && !quote ? <p className="muted small" style={{ margin: 0 }}>Finding delivery options...</p>
                        : quote && quote.rates.length === 0 ? (
                          <p className="error small" style={{ margin: 0 }}>
                            {form.country.trim() ? `We do not deliver to this address yet. Check the country and postcode${brand?.pickup_enabled ? ', or choose pickup' : ''}.` : 'Enter your country to see the delivery options.'}
                          </p>
                        ) : (
                          <div className={s.payChoices}>
                            {(quote?.rates || []).map((r) => (
                              <label key={r.id} className={s.payChoice}>
                                <input type="radio" name="shipping_rate" value={r.id} checked={form.shipping_rate_id === r.id} onChange={() => set('shipping_rate_id', r.id)} />
                                <span>
                                  <strong>{r.name} · {Number(r.price) > 0 && !freeCode ? amount(r.price, cur) : 'Free'}</strong>
                                  <small>{[daysText(r), r.free_over && Number(r.price) > 0 ? `Free over ${amount(r.free_over, cur)}` : ''].filter(Boolean).join('. ') || 'Delivered to your address'}</small>
                                </span>
                              </label>
                            ))}
                          </div>
                        )}
                    </fieldset>
                  )}
                  <label style={{ gridColumn: '1 / -1' }}>Note for the shop<textarea rows={2} maxLength={500} value={form.note} onChange={(e) => set('note', e.target.value)} placeholder="Optional" /></label>
                  <label className={s.hp} aria-hidden="true">Website<input tabIndex={-1} autoComplete="off" value={form.website} onChange={(e) => set('website', e.target.value)} /></label>
                </div>
              </section>
              <section className="card">
                <h2 className={s.title} id="pay-title">How would you like to pay?</h2>
                <div className={s.payChoices} role="radiogroup" aria-labelledby="pay-title">
                  {(['card_online', 'bank_transfer', 'pay_on_delivery'] as const).filter((m) => (m === 'card_online' ? shop.payment.card : shop.payment[m])).map((m) => (
                    <label key={m} className={s.payChoice}>
                      <input type="radio" name="pay" value={m} checked={form.payment_method === m} onChange={() => set('payment_method', m)} />
                      <span><strong>{pickup && m === 'pay_on_delivery' ? 'Pay when you collect' : PAY_LABEL[m][0]}</strong><small>{pickup && m === 'pay_on_delivery' ? 'Pay at the shop when you pick up your order' : m === 'card_online' ? <CardPayNote slug={slug} country={form.country} fallback={PAY_LABEL[m][1]} /> : PAY_LABEL[m][1]}</small></span>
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
                      <span>{l.quantity} x {l.product.name}{l.product.offer?.preorder && l.quantity > Number(l.product.offer.in_stock) ? ' (pre-order)' : ''}</span>
                      <span className={s.num}>{amount(lineMoney(l).net, cur)}</span>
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
                <div><span>{pickup ? 'Pickup' : rate ? `Shipping (${rate.name})` : 'Shipping'}</span><span>{pickup ? 'No charge' : needsRate ? 'Choose an option' : shownShipping ? amount(shownShipping, cur) : 'Free'}</span></div>
                <div><span>Tax</span><span>{amount(applied ? applied.tax : tax, cur)}</span></div>
                <div className={s.grand}><span>Total</span><span>{amount(total, cur)}</span></div>
              </div>
              {error && <p className="error">{error}</p>}
              <div className="form-actions">
                <button className="primary" style={accentStyle} disabled={busy || !lines.length || !form.payment_method || needsRate}>
                  {form.payment_method === 'card_online' ? `Continue to pay ${amount(total, cur)}` : `Place order for ${amount(total, cur)}`}
                </button>
              </div>
              <p className="muted small">We check prices and stock again when you place the order.</p>
            </aside>
          </form>
        ) : productKey ? (
          product ? (
            <ProductDetail tradePrice={tradeFor(tradePrices, product)} product={product} alts={alts} slug={slug} currency={cur} lines={lines} collections={collections} products={products} accentStyle={accentStyle}
              wished={wish.includes(product.id)} onWish={() => toggleWish(product.id)}
              summary={reviews?.summary[product.id]} reviewsList={(reviews?.reviews || []).filter((r) => r.item_id === product.id)} onReviews={() => setReviewsFor(product)}
              picked={picked[product.id]} onPick={(values) => setPicked((current) => ({ ...current, [product.id]: values }))}
              onAdd={(id, q) => { const v = byId.get(id); if (v) add(v, q); }} onQty={setQty} />
          ) : (
            <div className={`card ${s.done}`}><Icon name="item" size={28} /><h1 style={{ margin: 0 }}>This product isn’t on sale right now</h1><p className="muted">It may be sold out or no longer sold here.</p><button type="button" onClick={home}>See everything in the shop</button></div>
          )
        ) : collectionSlug && !collection ? (
          <div className={`card ${s.done}`}><Icon name="item" size={28} /><h1 style={{ margin: 0 }}>We couldn’t find that collection</h1><button type="button" onClick={home}>See everything in the shop</button></div>
        ) : (
          <>
            {(collection || !homeSections) && <div className={s.storeIntro}>
              {collection ? (
                <>
                  <ul className={f.crumbs}><li><Link href={homeHref}>{shop.name}</Link></li><li>{collection.name}</li></ul>
                  <h1>{collection.name}</h1>
                  {collection.description && <p>{collection.description}</p>}
                </>
              ) : (
                <>
                  <h1>{shop.name}</h1>
                  {shop.about && <p>{shop.about}</p>}
                </>
              )}
              <p className="muted small">
                {zones ? 'Delivery options and prices are shown at checkout' : Number(shop.shipping_fee) > 0 ? `Shipping ${amount(shop.shipping_fee, cur)}` : 'Free shipping'}
                {!zones && Number(shop.shipping_fee) > 0 && shop.free_shipping_over ? `, free over ${amount(shop.free_shipping_over, cur)}` : ''}
                {products.some((p) => Number(p.tax_rate) > 0) ? '. Prices are before tax.' : '.'}
              </p>
            </div>}
            {error && <p className="error">{error}</p>}
            {collection || !homeSections ? renderProducts() : (
              <ShopSections sections={homeSections} pageTitle={shop.name} money={(n) => amount(n, cur)} productsBlock={renderProducts()}
                onShop={() => document.getElementById('all-products')?.scrollIntoView({ behavior: reduceMotion() ? 'auto' : 'smooth', block: 'start' })}
                onAdd={(id) => { const hit = products.find((x) => x.id === id); if (!hit) return; if (hit.variants?.length) router.push(productPath(hit)); else add(hit); }}
                products={products.map((x) => ({ id: x.id, name: x.name, price: Number(x.price), photo: photosOf(x)[0] || null, photo2: photosOf(x)[1] || null, href: productPath(x), was: x.offer?.was ?? null, available: x.available }))}
                collections={liveCollections.map((c) => {
                  const inside = products.filter((x) => (x.collections || []).includes(c.id));
                  return { id: c.id, name: c.name, href: `${base}/c/${c.slug}`, photo: inside.map((x) => photosOf(x)[0]).find(Boolean) || null, count: inside.length };
                })} />
            )}
          </>
        )}
        {shop && step === 'shop' && !product && !collection && <InstagramGrid />}
      </main>
      {shop && (
        <StoreFooter
          name={shop.name}
          about={shop.about}
          email={shop.contact_email}
          pays={[shop.payment?.card && 'Card', shop.payment?.bank_transfer && 'Bank transfer', shop.payment?.pay_on_delivery && 'Pay on delivery'].filter(Boolean) as string[]}
          shop={[{ label: 'All products', href: homeHref }, ...liveCollections.map((x) => ({ label: x.name, href: `${base}/c/${x.slug}` }))]}
          help={[{ label: 'My account', href: `${base}/account` }, { label: 'Track my order', href: `${base}/track` }, { label: 'Return an item', href: `${base}/return` }]}
          social={shop.footer?.social}
          columns={shop.footer?.columns}
          copyright={shop.footer?.copyright}
        />
      )}
      {reviewsFor && <ReviewsPanel product={reviewsFor} summary={reviews?.summary[reviewsFor.id]} list={(reviews?.reviews || []).filter((r) => r.item_id === reviewsFor.id)} onClose={() => setReviewsFor(null)} />}
      {shop && <GrowthLayer slug={slug} accentStyle={accentStyle} />}
    </div>
    </GrowthProvider>
  );
}

function Qty({ name, have, max, onQty }: { name: string; have: number; max: number; onQty: (quantity: number) => void }) {
  return (
    <span className={s.qty}>
      <button type="button" aria-label={`One less ${name}`} onClick={() => onQty(have - 1)}>−</button>
      <input type="number" min={0} max={max} value={have} onChange={(e) => onQty(Number(e.target.value))} aria-label={`Quantity of ${name}`} />
      <button type="button" aria-label={`One more ${name}`} disabled={have >= max} onClick={() => onQty(have + 1)}>+</button>
    </span>
  );
}

const StarRow = ({ value }: { value: number }) => (
  <span aria-hidden="true" style={{ color: '#d99a00', letterSpacing: 1 }}>{'★★★★★'.slice(0, Math.round(value))}<span style={{ color: '#c9c9cf' }}>{'★★★★★'.slice(Math.round(value))}</span></span>
);

// Average stars under a product name; opens the reviews
function Rating({ summary, onOpen }: { summary?: { average: number; count: number }; onOpen: () => void }) {
  if (!summary?.count) return null;
  return (
    <button type="button" className={s.tap} onClick={onOpen} style={{ all: 'unset', cursor: 'pointer', display: 'inline-flex', gap: 6, alignItems: 'center', fontSize: 13 }}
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

// The option picks for a product with variants, and the variant they point at
function useVariant(product: Product, picked?: string[]) {
  const options = product.options || [];
  const variants = product.variants || [];
  // Start on the first variant that is in stock
  const first = variants.find((v) => v.available > 0) || variants[0];
  const chosen = picked || [first?.option1, first?.option2, first?.option3].slice(0, options.length).map((v) => v || '');
  const match = variants.find((v) => options.every((_, i) => ([v.option1, v.option2, v.option3][i] || '') === chosen[i]));
  const prices = variants.map((v) => Number(v.price));
  const from = prices.length > 0 && Math.min(...prices) !== Math.max(...prices);
  return { options, variants, chosen, match, from };
}

function OptionSelects({ product, picked, onPick }: { product: Product; picked?: string[]; onPick: (values: string[]) => void }) {
  const { options, variants, chosen } = useVariant(product, picked);
  const swatches = useExtras(product.id).swatches || {};
  const soldOut = (i: number) => (value: string) => !variants.some((v) => ([v.option1, v.option2, v.option3][i] || '') === value
    && options.every((_, n) => n === i || ([v.option1, v.option2, v.option3][n] || '') === chosen[n]) && v.available > 0);
  return (
    <>
      {options.map((o, i) => swatches[o.name] ? (
        <SwatchPicker key={o.name} itemId={product.id} name={o.name} values={o.values} chosen={chosen[i] || ''} soldOut={soldOut(i)}
          onPick={(value) => onPick(chosen.map((c, n) => (n === i ? value : c)))} />
      ) : (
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
    </>
  );
}

// A product with options: pick each option, then add that exact variant
function VariantCard({ product, alts, href, currency, picked, lines, rating, slug, wished, onWish, onPick, onAdd, onQty }: {
  product: Product; alts: Alts | null; href: string; currency?: string; picked?: string[]; lines: Lines; rating?: ReactNode;
  slug: string; wished: boolean; onWish: () => void;
  onPick: (values: string[]) => void; onAdd: (id: string) => void; onQty: (id: string, quantity: number) => void;
}) {
  const { chosen, match, from } = useVariant(product, picked);
  const have = match ? lines.find((l) => l.product.id === match.id)?.quantity || 0 : 0;
  const photo = photosOf(product)[0];

  return (
    <article className={s.product}>
      <Link href={href} className={f.cardLink} aria-label={photo ? undefined : product.name} tabIndex={-1}>
        <div className={s.photo}>{photo ? <img src={photo} alt={altOf(alts, product, photo)} loading="lazy" referrerPolicy="no-referrer" /> : <Icon name="item" size={32} />}</div>
      </Link>
      <div className={s.productBody}>
        <div style={{ display: 'flex', justifyContent: 'space-between', gap: 8, alignItems: 'flex-start' }}>
          <Link href={href} className={f.cardLink}><h2>{product.name}</h2></Link>
          <WishButton on={wished} name={product.name} onToggle={onWish} />
        </div>
        {rating}
        {product.description && <p>{product.description.length > 140 ? `${product.description.slice(0, 137)}...` : product.description}</p>}
        <OptionSelects product={product} picked={chosen} onPick={onPick} />
        {!match ? <span className={s.stockNote}>This mix isn’t available</span> : <StockNote available={match.available} offer={match.offer} />}
        <div className={s.productFoot}>
          {match ? <PriceTag price={match.price} offer={match.offer} currency={currency} />
            : <strong>{`${from ? 'From ' : ''}${amount(product.price, currency)}`}</strong>}
          {match && have > 0 ? (
            <Qty name={product.name} have={have} max={match.available} onQty={(q) => onQty(match.id, q)} />
          ) : (
            <button type="button" className="primary" disabled={!match || match.available <= 0} onClick={() => match && onAdd(match.id)}>{buyLabel(match?.offer, have)}</button>
          )}
        </div>
        {match && match.available <= 0 && <NotifyMe slug={slug} itemId={match.id} name={`${product.name} - ${match.title}`} />}
      </div>
    </article>
  );
}

// One product on its own page: photos, full description, options, what is in a kit, and add to cart
function ProductDetail({ tradePrice, product, alts, slug, currency, lines, collections, products, accentStyle, wished, onWish, summary, reviewsList, onReviews, picked, onPick, onAdd, onQty }: {
  tradePrice?: number | null;
  product: Product; alts: Alts | null; slug: string; currency?: string; lines: Lines; collections: Collection[]; products: Product[]; accentStyle?: CSSProperties;
  wished: boolean; onWish: () => void;
  summary?: { average: number; count: number; stars?: Record<string, number> }; reviewsList: ShopReview[]; onReviews: () => void; picked?: string[]; onPick: (values: string[]) => void;
  onAdd: (id: string, quantity: number) => void; onQty: (id: string, quantity: number) => void;
}) {
  const { base, home: allHref } = useShopBase(slug);
  const extras = useExtras(product.id);
  const [personalNote, setPersonalNote] = useState('');
  const recIds = useRecommend(slug, [product.id]);
  const { growth } = useGrowthCtx();
  useEffect(() => { track('view_item', { currency, value: Number(product.price), items: [{ item_id: product.id, item_name: product.name, price: Number(product.price) }] }); }, [product.id]);
  const [shown, setShown] = useState(0);
  const [want, setWant] = useState(1);
  useEffect(() => { setShown(0); setWant(1); }, [product.id]);
  // Recently viewed: kept only in this browser, newest first, this shop only
  const [seen, setSeen] = useState<string[]>([]);
  useEffect(() => {
    const key = `erpjoy-seen:${slug}`;
    let before: string[] = [];
    try { const raw = JSON.parse(localStorage.getItem(key) || '[]'); if (Array.isArray(raw)) before = raw.filter((x) => typeof x === 'string').slice(0, 12); } catch { before = []; }
    setSeen(before.filter((x) => x !== product.id));
    try { localStorage.setItem(key, JSON.stringify([product.id, ...before.filter((x) => x !== product.id)].slice(0, 12))); } catch { /* private mode: nothing to keep */ }
  }, [slug, product.id]);
  const hasVariants = !!product.variants?.length;
  const { chosen, match, from } = useVariant(product, picked);
  const buyId = hasVariants ? match?.id : product.id;
  // A picture set for the chosen variant (Shop > Product extras) shows first
  const variantPhoto = match ? extras.variant_images?.[match.id] : undefined;
  const photos = variantPhoto ? [variantPhoto, ...photosOf(product).filter((x) => x !== variantPhoto)] : photosOf(product);
  const addChecked = (id: string, quantity: number) => {
    const missing = missingPersonal(extras.fields, readPersonal(slug)[product.id]);
    if (missing.length) { setPersonalNote(`Please fill in: ${missing.join(', ')}`); return; }
    setPersonalNote('');
    onAdd(id, quantity);
  };
  const available = hasVariants ? match?.available ?? 0 : product.available;
  const price = hasVariants ? (match ? Number(match.price) : Number(product.price)) : Number(product.price);
  const offer = hasVariants ? match?.offer ?? null : product.offer ?? null;
  // How to buy (1540): once, or subscribe and save on a repeat. Subscribe is picked first, like the top shops do.
  const sub = offer?.subscribe?.options?.length ? offer.subscribe : null;
  const [mode, setMode] = useState<string>('');
  useEffect(() => { setMode(sub ? sub.options[0].key : 'once'); }, [product.id, buyId, !!sub]);
  const every = sub && mode && mode !== 'once' && sub.options.some((o) => o.key === mode) ? mode : '';
  const lineId = buyId ? (every ? subId(buyId, every) : buyId) : undefined;
  const have = lineId ? lines.find((l) => l.product.id === lineId)?.quantity || 0 : 0;
  const shownPrice = every && sub ? Number(sub.price) : price;
  const home = collections.find((c) => (product.collections || []).includes(c.id));
  const kitValue = product.bundle ? Number(product.bundle.value) : 0;
  const saving = product.bundle && kitValue > price ? cents(kitValue - price) : 0;

  const buyBox = useRef<HTMLDivElement>(null);
  const altFor = (src: string, n: number) => (alts?.[product.id]?.[src] || '').trim() || (photos.length > 1 ? `${product.name}, photo ${n + 1} of ${photos.length}` : product.name);
  const others = (() => {
    const same = home ? products.filter((x) => x.id !== product.id && (x.collections || []).includes(home.id)) : [];
    return same.length ? same : [];
  })();
  return (
    <article className="stack">
      <ul className={f.crumbs}>
        <li><Link href={allHref}>All products</Link></li>
        {home && <li><Link href={`${base}/c/${home.slug}`}>{home.name}</Link></li>}
        <li aria-current="page">{product.name}</li>
      </ul>
      <div className={`${f.detail} ${c.pdp}`}>
        <Gallery photos={photos} alt={(src, n) => altFor(src, n)} empty={<Icon name="item" size={48} />} />
        <div className={f.info} ref={buyBox}>
          <div className={c.pdpTitle}>
            <h1>{product.name}</h1>
            <WishButton on={wished} name={product.name} onToggle={onWish} withLabel />
          </div>
          <RatingLine summary={summary} href="#reviews" />
          <div className={f.price}>{hasVariants && !match && from ? `From ${amount(product.price, currency)}` : <PriceTag price={price} offer={offer} currency={currency} />}</div>
          <TradeNote price={tradePrice} currency={currency} />
          {product.bundle && (
            <section className={f.kit} aria-label="What is in this kit">
              <h2>What’s in this kit</h2>
              <ul>{product.bundle.items.map((x) => <li key={x.name}>{x.quantity} x {x.name}</li>)}</ul>
              {saving > 0 && <span className={f.save}>Worth {amount(kitValue, currency)} bought on their own. You save {amount(saving, currency)}.</span>}
            </section>
          )}
          {hasVariants && <OptionSelects product={product} picked={chosen} onPick={onPick} />}
          {hasVariants && !match ? <span className={s.stockNote}>This mix isn’t available</span> : <StockNote available={available} offer={offer} detail />}
          {sub && buyId && available > 0 && (
            <BuyModes sub={sub} price={price} currency={currency} mode={every || 'once'} onMode={setMode} />
          )}
          <PersonalFields slug={slug} itemId={product.id} photo={photos[0] || null} onChange={() => setPersonalNote('')} />
          {personalNote && <p className={s.stockNote} role="alert">{personalNote}</p>}
          <div className={f.buy}>
            {have > 0 && lineId ? (
              <>
                <Qty name={product.name} have={have} max={available} onQty={(q) => onQty(lineId, q)} />
                <span className="muted small">In your bag</span>
              </>
            ) : (
              <>
                {available > 1 && (
                  <select id="buy-qty" value={want} onChange={(e) => setWant(Number(e.target.value))} aria-label="Quantity">
                    {Array.from({ length: Math.min(available, 20) }, (_, n) => n + 1).map((n) => <option key={n} value={n}>{n}</option>)}
                  </select>
                )}
                <button type="button" className={`primary ${c.addBig}`} style={accentStyle} disabled={!lineId || available <= 0} onClick={() => lineId && addChecked(lineId, Math.min(want, available))}>{every ? 'Subscribe' : buyLabel(offer, have + want - 1)}</button>
              </>
            )}
          </div>
          {buyId && available <= 0 && <NotifyMe slug={slug} itemId={buyId} name={hasVariants && match ? `${product.name} - ${match.title}` : product.name} />}
          <DeliveryPromise slug={slug} itemId={product.id} price={price} currency={currency} quantity={have > 0 ? have : want} />
          {product.description && <p className={f.desc}>{product.description}</p>}
          {product.sku && !hasVariants && <p className="muted small" style={{ margin: 0 }}>SKU {product.sku}</p>}
          <ShareBar slug={slug} url={typeof window !== 'undefined' ? window.location.href.split('?')[0] : ''} name={product.name} />
        </div>
      </div>
      <ReviewsBlock summary={summary} list={reviewsList}
        onHelpful={async (id, voter) => Number((await call('shop_review_helpful', { p_slug: slug, p_review: id, p_voter: voter }))?.helpful || 0)} />
      <ProductQuestions slug={slug} itemId={product.id} name={product.name} call={call} />
      {growth?.recs?.on !== false && (
        <Related title={growth?.recs?.title || 'Often bought together'} money={(n) => amount(n, currency)}
          items={recIds.map((id) => products.find((x) => x.id === id)).filter((x): x is Product => !!x).slice(0, 4)
            .map((x) => ({ id: x.id, name: x.name, price: Number(x.price), photo: photosOf(x)[0] || null, href: `${base}/p/${keyOf(x)}`, was: x.offer?.was ?? null }))} />
      )}
      <Related title="You may also like" money={(n) => amount(n, currency)}
        items={others.map((x) => ({ id: x.id, name: x.name, price: Number(x.price), photo: photosOf(x)[0] || null, href: `${base}/p/${keyOf(x)}`, was: x.offer?.was ?? null }))} />
      <Related title="Recently viewed" money={(n) => amount(n, currency)}
        items={seen.map((id) => products.find((x) => x.id === id)).filter((x): x is Product => !!x).slice(0, 4)
          .map((x) => ({ id: x.id, name: x.name, price: Number(x.price), photo: photosOf(x)[0] || null, href: `${base}/p/${keyOf(x)}`, was: x.offer?.was ?? null }))} />
      <StickyBuy watch={buyBox as RefObject<HTMLElement>} name={product.name} photo={photos[0] || null} price={amount(shownPrice, currency)}
        label={have > 0 ? 'In your bag' : every ? 'Subscribe' : buyLabel(offer, have)} disabled={!lineId || available <= 0}
        onBuy={() => lineId && addChecked(lineId, Math.min(want, available))} accentStyle={accentStyle} />
    </article>
  );
}

// ---------------------------------------------------------------- sale prices, pre-orders, stock alerts, wishlist (913)

const fmtDate = (d: string) => new Date(d.length === 10 ? `${d}T12:00:00` : d).toLocaleDateString(undefined, { day: 'numeric', month: 'short', year: 'numeric' });
const daysText = (r: Rate) => {
  const lo = r.days_min ?? r.days_max;
  const hi = r.days_max ?? r.days_min;
  if (lo == null || hi == null) return '';
  if (lo === hi) return lo === 0 ? 'Same day' : `${lo} ${lo === 1 ? 'day' : 'days'}`;
  return `${lo} to ${hi} days`;
};
// The next unit goes on pre-order once the stock that is free is used up
const buyLabel = (offer: Offer | undefined, have: number) => (offer?.preorder && have + 1 > Number(offer.in_stock) ? 'Pre-order' : 'Add to cart');

// One-time or subscribe and save (1540): two radio cards in the buy box, the saving next to a struck price,
// the repeat in a select, and the terms in one small line (the pattern the top shops on Mobbin share)
function BuyModes({ sub, price, currency, mode, onMode }: { sub: SubOffer; price: number; currency?: string; mode: string; onMode: (m: string) => void }) {
  const subscribing = mode !== 'once';
  const pct = Number(sub.discount);
  return (
    <div className={c.modes} role="radiogroup" aria-label="How do you want to buy it?">
      <div className={`${c.mode} ${subscribing ? c.modeOn : ''}`}>
        <label className={c.modeMain}>
          <input type="radio" name="buy-mode" checked={subscribing} onChange={() => onMode(sub.options[0].key)} />
          <strong>Subscribe and save{pct > 0 ? <span className={c.modeSave}>Save {pct}%</span> : null}</strong>
          <span className={c.modePrice}>{amount(sub.price, currency)}{pct > 0 && <s><span className="sr-only">Was </span>{amount(price, currency)}</s>}</span>
        </label>
        {subscribing && (
          <div className={c.modeMore}>
            <label className="small">Deliver
              <select value={mode} onChange={(e) => onMode(e.target.value)}>
                {sub.options.map((o) => <option key={o.key} value={o.key}>{o.label}</option>)}
              </select>
            </label>
            <small className="muted">Cancel any time from the link on your order confirmation.</small>
          </div>
        )}
      </div>
      <div className={`${c.mode} ${!subscribing ? c.modeOn : ''}`}>
        <label className={c.modeMain}>
          <input type="radio" name="buy-mode" checked={!subscribing} onChange={() => onMode('once')} />
          <strong>One-time purchase</strong><span className={c.modePrice}>{amount(price, currency)}</span>
        </label>
      </div>
    </div>
  );
}

// Now price, the was price struck through while a sale is on, and when the sale ends
function PriceTag({ price, offer, currency }: { price: number; offer?: Offer; currency?: string }) {
  const was = offer?.was && Number(offer.was) > Number(price) ? Number(offer.was) : 0;
  if (!was) return <strong>{amount(price, currency)}</strong>;
  return (
    <span style={{ display: 'inline-flex', flexWrap: 'wrap', gap: '2px 8px', alignItems: 'baseline' }}>
      <strong>{amount(price, currency)}</strong>
      <s className="muted small"><span className="sr-only">Was </span>{amount(was, currency)}</s>
      <span className="badge">{Math.round((1 - Number(price) / was) * 100)}% off</span>
      {offer?.sale_ends && <small className="muted" style={{ flexBasis: '100%', fontWeight: 400 }}>Sale ends {fmtDate(offer.sale_ends)}</small>}
    </span>
  );
}

function StockNote({ available, offer, detail }: { available: number; offer?: Offer; detail?: boolean }) {
  if (offer?.preorder) {
    const ships = offer.preorder.ships_on ? `Ships about ${fmtDate(offer.preorder.ships_on)}` : 'Ships when it arrives';
    if (Number(offer.in_stock) <= 0) {
      if (available <= 0) return <span className={s.stockNote}>Sold out. Pre-orders are full.</span>;
      return <span className={s.stockNote}>Pre-order. {ships}.{detail && offer.preorder.note ? ` ${offer.preorder.note}` : ''}</span>;
    }
    if (Number(offer.in_stock) <= 5) return <span className={s.stockNote}>Only {offer.in_stock} in stock, then pre-order</span>;
    return null;
  }
  if (available <= 0) return <span className={s.stockNote}>Sold out</span>;
  if (available <= 5) return <span className={s.stockNote}>Only {available} left</span>;
  return null;
}

function WishButton({ on, name, onToggle, withLabel }: { on: boolean; name: string; onToggle: () => void; withLabel?: boolean }) {
  return (
    <button type="button" className="ghost small" onClick={onToggle} aria-pressed={on}
      aria-label={on ? `Remove ${name} from your saved items` : `Save ${name} for later`} title={on ? 'Saved' : 'Save for later'}
      style={{ flexShrink: 0, color: on ? '#c62a52' : undefined, fontSize: withLabel ? undefined : 18, lineHeight: 1, padding: withLabel ? undefined : '4px 6px' }}>
      <span aria-hidden="true">{on ? '♥' : '♡'}</span>{withLabel ? ` ${on ? 'Saved' : 'Save'}` : ''}
    </button>
  );
}

// "Email me when it is back": one email when the item has stock again (commerce.stock_alert_tick)
function NotifyMe({ slug, itemId, name }: { slug: string; itemId: string; name: string }) {
  const [open, setOpen] = useState(false);
  const [email, setEmail] = useState('');
  const [website, setWebsite] = useState('');
  const [state, setState] = useState<'idle' | 'busy' | 'done'>('idle');
  const [problem, setProblem] = useState('');
  useEffect(() => { setOpen(false); setState('idle'); setProblem(''); }, [itemId]);
  if (state === 'done') return <p className="small" role="status" style={{ margin: 0 }}>Thanks. We will email you when it is back.</p>;
  if (!open) return <button type="button" className="small" style={{ alignSelf: 'flex-start' }} onClick={() => setOpen(true)}>Email me when it is back</button>;
  const send = async (event: FormEvent) => {
    event.preventDefault();
    if (!EMAIL.test(email.trim())) { setProblem('Enter a valid email address'); return; }
    setState('busy');
    setProblem('');
    try {
      await call('shop_notify_stock', { p_slug: slug, p_data: { item_id: itemId, email: email.trim(), website } });
      setState('done');
    } catch (err: any) {
      setProblem(err.message);
      setState('idle');
    }
  };
  return (
    <form onSubmit={send} style={{ display: 'flex', gap: 6, flexWrap: 'wrap', alignItems: 'center' }}>
      <input type="email" required maxLength={254} autoComplete="email" placeholder="Your email" value={email} onChange={(e) => setEmail(e.target.value)}
        aria-label={`Your email, to hear when ${name} is back`} style={{ flex: '1 1 160px', minWidth: 0 }} />
      <label className={s.hp} aria-hidden="true">Website<input tabIndex={-1} autoComplete="off" value={website} onChange={(e) => setWebsite(e.target.value)} /></label>
      <button type="submit" disabled={state === 'busy'}>Notify me</button>
      <span className="muted small" style={{ flexBasis: '100%' }}>One email when it is back in stock. Nothing else.</span>
      {problem && <span className="error small" style={{ flexBasis: '100%' }}>{problem}</span>}
    </form>
  );
}

// Saved items (the wishlist), or a list someone shared by link
function SavedList({ slug, alts, products, ids, shared, token, currency, lines, wish, onWish, onKeep, onAdd, onQty, onBack }: {
  slug: string; alts: Alts | null; products: Product[]; ids: string[]; shared: boolean; token: string; currency?: string; lines: Lines; wish: string[];
  onWish: (id: string) => void; onKeep: () => void; onAdd: (id: string) => void; onQty: (id: string, quantity: number) => void; onBack: () => void;
}) {
  const { base, home } = useShopBase(slug);
  const [copied, setCopied] = useState(false);
  const list = ids.map((id) => products.find((p) => p.id === id)).filter((p): p is Product => !!p);
  const link = token && typeof window !== 'undefined' ? `${window.location.origin}${home}?wishlist=${token}` : '';
  const copy = async () => {
    try {
      await navigator.clipboard.writeText(link);
      setCopied(true);
      setTimeout(() => setCopied(false), 2500);
    } catch {
      setCopied(false);
    }
  };
  return (
    <section className="stack" aria-label="Saved items">
      <div className={s.storeIntro}>
        <h1>{shared ? 'A list someone shared with you' : 'Saved for later'}</h1>
        <p>{shared ? 'These are the items on the shared list that are still on sale.' : 'Tap the heart on any product to save it here. Your list stays on this device.'}</p>
        {shared && list.length > 0 && <button type="button" onClick={onKeep}>Add these to my saved items</button>}
        {!shared && list.length > 0 && link && (
          <p className="small" style={{ display: 'flex', gap: 8, flexWrap: 'wrap', alignItems: 'center' }}>
            <span>Share your list:</span>
            <input readOnly value={link} aria-label="Link to your saved items" onFocus={(e) => e.currentTarget.select()} style={{ flex: '1 1 220px', minWidth: 0 }} />
            <button type="button" onClick={copy}>{copied ? 'Copied' : 'Copy link'}</button>
          </p>
        )}
      </div>
      {list.length === 0 ? (
        <div className={`card ${s.done}`}>
          <Icon name="star" size={28} />
          <h2 style={{ margin: 0 }}>{shared ? 'Nothing on this list is on sale right now' : 'Nothing saved yet'}</h2>
          <button type="button" onClick={onBack}>See everything in the shop</button>
        </div>
      ) : (
        <div className={s.products}>
          {list.map((p) => {
            const have = lines.find((l) => l.product.id === p.id)?.quantity || 0;
            const options = !!p.variants?.length;
            const href = `${base}/p/${keyOf(p)}`;
            return (
              <article key={p.id} className={s.product}>
                <Link href={href} className={f.cardLink} aria-label={photosOf(p)[0] ? undefined : p.name} tabIndex={-1}>
                  <div className={s.photo}>{photosOf(p)[0] ? <img src={photosOf(p)[0]} alt={altOf(alts, p, photosOf(p)[0])} loading="lazy" referrerPolicy="no-referrer" /> : <Icon name="item" size={32} />}</div>
                </Link>
                <div className={s.productBody}>
                  <div style={{ display: 'flex', justifyContent: 'space-between', gap: 8, alignItems: 'flex-start' }}>
                    <Link href={href} className={f.cardLink}><h2>{p.name}</h2></Link>
                    <WishButton on={wish.includes(p.id)} name={p.name} onToggle={() => onWish(p.id)} />
                  </div>
                  {!options && <StockNote available={p.available} offer={p.offer} />}
                  <div className={s.productFoot}>
                    {options ? <strong>{`From ${amount(p.price, currency)}`}</strong> : <PriceTag price={p.price} offer={p.offer} currency={currency} />}
                    {options ? <Link href={href} className="button">Choose options</Link>
                      : have > 0 ? <Qty name={p.name} have={have} max={p.available} onQty={(q) => onQty(p.id, q)} />
                      : <button type="button" className="primary" disabled={p.available <= 0} onClick={() => onAdd(p.id)}>{buyLabel(p.offer, have)}</button>}
                  </div>
                  {!options && p.available <= 0 && <NotifyMe slug={slug} itemId={p.id} name={p.name} />}
                </div>
              </article>
            );
          })}
        </div>
      )}
    </section>
  );
}

// A signed-in trade customer's price for a product (by its own item or its parent), if below the shop price
function tradeFor(map: Record<string, number>, p: Product): number | null {
  const v = map[p.item || p.id] ?? map[p.id];
  return v != null && Number(v) < Number(p.price) ? Number(v) : null;
}

function TradeNote({ price, currency }: { price?: number | null; currency?: string }) {
  if (price == null) return null;
  return <span className="badge" style={{ display: 'inline-block', marginTop: 4 }}>Your trade price {amount(price, currency)}</span>;
}
