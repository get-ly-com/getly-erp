import { useEffect, useState } from 'react';
import { getSupabase } from '@/lib/supabase';
import s from '@/styles/shopSections.module.css';

// "Ways to pay" before checkout (commerce.shop_payment_methods, migration 1514). Shows only what is true: what the shop's
// own connected gateway takes (its catalogue entry: methods and countries), plus bank transfer and pay on delivery from
// Shop settings. When the shopper has picked a delivery country, local methods (wallets, mobile money, pay later) show
// only if the gateway works in that country. Rules only.

export type PayKind = { key: string; label: string; local?: boolean };
export type PayMethodsData = {
  card: { partner: { code: string; name: string } | null; methods: string[]; countries: string[]; kinds: PayKind[] } | null;
  card_off_reason?: string | null;
  bank_transfer: boolean;
  pay_on_delivery: boolean;
  shop_open?: boolean;
};

// One fetch per shop per page load, shared by the product page and checkout
const cache = new Map<string, Promise<PayMethodsData | null>>();
export function usePayMethods(slug: string) {
  const [data, setData] = useState<PayMethodsData | null>(null);
  useEffect(() => {
    if (!slug) return undefined;
    let live = true;
    if (!cache.has(slug)) {
      cache.set(slug, Promise.resolve(getSupabase().schema('commerce').rpc('shop_payment_methods', { p_slug: slug }))
        .then(({ data: d, error }) => (error ? null : (d as PayMethodsData)))
        .catch(() => null));
    }
    cache.get(slug)!.then((d) => { if (live) setData(d); });
    return () => { live = false; };
  }, [slug]);
  return data;
}

// The shop's delivery country picker may hold a code (PK) or a name (Pakistan); the catalogue uses ISO codes
const toCode = (country: string, codes: string[]) => {
  const c = (country || '').trim();
  if (!c) return '';
  if (/^[a-z]{2}$/i.test(c)) return c.toUpperCase();
  try {
    const names = new Intl.DisplayNames(['en'], { type: 'region' });
    const hit = codes.find((code) => (names.of(code) || '').toLowerCase() === c.toLowerCase());
    return hit || '?';
  } catch { return '?'; }
};

// What the card option can take for this shopper. Local methods are dropped when the shopper's country is known
// and the gateway doesn't work there; nothing is added that the gateway doesn't list.
export function cardKinds(data: PayMethodsData | null, country = ''): PayKind[] {
  if (!data?.card) return [];
  const code = toCode(country, data.card.countries);
  const covered = !code || data.card.countries.includes(code);
  return data.card.kinds.filter((k) => covered || !k.local);
}

export function payLabels(data: PayMethodsData | null, country = '', pickupOnly = false): string[] {
  if (!data) return [];
  return [
    ...cardKinds(data, country).map((k) => k.label),
    ...(data.bank_transfer ? ['Bank transfer'] : []),
    ...(data.pay_on_delivery ? [pickupOnly ? 'Pay when you collect' : 'Pay on delivery'] : [])
  ];
}

// The line under "Pay by card now" at checkout, e.g. "Card · Wallets, through Mollie"
export function CardPayNote({ slug, country, fallback }: { slug: string; country?: string; fallback: string }) {
  const data = usePayMethods(slug);
  const kinds = cardKinds(data, country || readCountry());
  if (!kinds.length) return <>{fallback}</>;
  const via = data?.card?.partner && kinds.some((k) => k.key === 'card' || k.key === 'wallet' || k.key === 'mobile_money' || k.key === 'online_bank')
    ? `, through ${data.card.partner.name}` : '';
  return <>{kinds.map((k) => k.label).join(' · ')}{via}. You go to a secure payment page next.</>;
}

const readCountry = () => { try { return localStorage.getItem('getly:ship-country') || ''; } catch { return ''; } };

// A row for the product page's delivery box
export default function PayMethods({ slug, country, pickupOnly }: { slug: string; country?: string; pickupOnly?: boolean }) {
  const data = usePayMethods(slug);
  const labels = payLabels(data, country, pickupOnly);
  if (!labels.length) return null;
  const kinds = cardKinds(data, country);
  const partner = data?.card?.partner;
  const showsCard = kinds.some((k) => k.key === 'card');
  return (
    <div className={s.promiseRow}>
      <span aria-hidden="true">💳</span>
      <div>
        <strong id={`pay-${slug}`}>Ways to pay</strong>
        <ul className={s.payBadges} aria-labelledby={`pay-${slug}`}>
          {labels.map((l) => <li key={l} className={s.payBadge}>{l}</li>)}
        </ul>
        {partner && showsCard && <small>Card payments go through {partner.name}, the shop’s own payment provider</small>}
      </div>
    </div>
  );
}

// Admin preview on Shop > Payments: the same rules, fed by commerce.shop_payment_preview
export function PayPreviewBadges({ data, country }: { data: PayMethodsData; country?: string }) {
  const labels = payLabels(data, country);
  if (!labels.length) return <p className="muted" style={{ margin: 0 }}>Shoppers see no way to pay yet, so they can’t check out.</p>;
  return <ul className={s.payBadges}>{labels.map((l) => <li key={l} className={s.payBadge}>{l}</li>)}</ul>;
}
