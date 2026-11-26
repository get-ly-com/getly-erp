import { useEffect, useState } from 'react';
import { amount } from '@/components/ShopNav';
import PayMethods from '@/components/PayMethods';
import { getSupabase } from '@/lib/supabase';
import s from '@/styles/shopSections.module.css';

// "To your door" on the product page (commerce.shop_promise, migrations 1508-1509). Answers the three questions that
// make shoppers leave before checkout: what will it cost to get here, when will it arrive, can I collect it today.
// Live stock and delivery rules come from the same books as the till, so the answer is the real one.

type Promise_ = {
  in_stock: number; pickup: boolean; pickup_note: string | null; delivery: boolean;
  flat_fee: number | null; free_over: number | null; zones: boolean;
  dispatch_days: number | null; transit_days_min: number | null; transit_days_max: number | null; cutoff_hour: number | null;
  options: { zone: string; countries: string[] | null; name: string; price: number; free_over: number | null; days_min: number | null; days_max: number | null; duties_by?: 'none' | 'shop' | 'shopper'; duty_pct?: number | null }[];
};

// Add working days (Monday to Friday)
const addWorking = (from: Date, days: number) => {
  const d = new Date(from);
  while (d.getDay() === 0 || d.getDay() === 6) d.setDate(d.getDate() + 1);
  let left = days;
  while (left > 0) {
    d.setDate(d.getDate() + 1);
    if (d.getDay() !== 0 && d.getDay() !== 6) left -= 1;
  }
  return d;
};
const day = (d: Date) => d.toLocaleDateString(undefined, { weekday: 'short', day: 'numeric', month: 'short' });

export default function DeliveryPromise({ slug, itemId, price, currency, quantity = 1 }: { slug: string; itemId: string; price: number; currency?: string; quantity?: number }) {
  const [p, setP] = useState<Promise_ | null>(null);
  const [now, setNow] = useState(() => new Date());
  // Shops with delivery zones: the shopper picks where it goes (remembered on this device)
  const [country, setCountry] = useState('');
  useEffect(() => { try { setCountry(localStorage.getItem('getly:ship-country') || ''); } catch { /* private mode */ } }, []);
  const pickCountry = (c: string) => { setCountry(c); try { localStorage.setItem('getly:ship-country', c); } catch { /* private mode */ } };
  useEffect(() => {
    let live = true;
    getSupabase().schema('commerce').rpc('shop_promise', { p_slug: slug, p_item: itemId })
      .then(({ data }) => { if (live) setP((data as Promise_) || null); });
    return () => { live = false; };
  }, [slug, itemId]);
  // The countdown to the cut-off moves once a minute
  useEffect(() => { const t = setInterval(() => setNow(new Date()), 60_000); return () => clearInterval(t); }, []);
  if (!p) return null;

  const subtotal = price * quantity;
  const fmt = (n: number) => amount(n, currency);
  const weekday = now.getDay() !== 0 && now.getDay() !== 6;
  const beforeCutoff = p.cutoff_hour != null && weekday && now.getHours() < p.cutoff_hour;
  const start = p.cutoff_hour != null && !beforeCutoff ? addWorking(now, 1) : now;

  let fee: number | null = null;
  let window = '';
  let chosen: Promise_['options'][number] | null = null;
  let noDelivery = false;
  // Countries the zones name, for the picker
  const countries = Array.from(new Set(p.options.flatMap((o) => o.countries || []).map((c) => c.trim()).filter(Boolean)))
    .sort((a, b) => a.localeCompare(b));

  if (p.delivery && !p.zones) {
    fee = p.free_over != null && subtotal >= Number(p.free_over) ? 0 : Number(p.flat_fee || 0);
    if (p.transit_days_min != null) {
      const send = p.dispatch_days || 0;
      const a = addWorking(start, send + p.transit_days_min);
      const b = addWorking(start, send + (p.transit_days_max ?? p.transit_days_min));
      window = a.toDateString() === b.toDateString() ? day(a) : `${day(a)} to ${day(b)}`;
    }
  } else if (p.delivery && p.options.length) {
    const named = p.options.filter((o) => (o.countries || []).length);
    const forCountry = country ? named.filter((o) => (o.countries || []).some((c) => c.toLowerCase() === country.toLowerCase())) : [];
    const pool = forCountry.length ? forCountry : p.options.filter((o) => !(o.countries || []).length);
    const list = pool.length ? pool : (country ? [] : p.options);
    if (list.length) {
      const cheapest = list.reduce((m, o) => (Number(o.price) < Number(m.price) ? o : m), list[0]);
      chosen = cheapest;
      fee = cheapest.free_over != null && subtotal >= Number(cheapest.free_over) ? 0 : Number(cheapest.price);
      if (cheapest.days_min != null) window = `${cheapest.days_min}${cheapest.days_max && cheapest.days_max !== cheapest.days_min ? `-${cheapest.days_max}` : ''} working days`;
    } else noDelivery = true;
  }
  const left = beforeCutoff && (p.dispatch_days || 0) === 0 ? (() => {
    const cut = new Date(now); cut.setHours(p.cutoff_hour!, 0, 0, 0);
    const mins = Math.max(0, Math.round((cut.getTime() - now.getTime()) / 60000));
    return `${Math.floor(mins / 60)}h ${mins % 60}m`;
  })() : '';
  const toFree = p.free_over != null && !p.zones && fee && fee > 0 ? Number(p.free_over) - subtotal : 0;
  const where = (p.pickup_note || '').split(/[.\n]/)[0].replace(/^collect (it )?from /i, '');

  const dutyLine = !chosen || !chosen.duties_by || chosen.duties_by === 'none' ? ''
    : chosen.duties_by === 'shop' ? 'Duties and import taxes included, nothing more to pay on arrival'
    : chosen.duty_pct != null ? `About ${fmt(Math.round(subtotal * Number(chosen.duty_pct)) / 100)} import duty and tax, paid on arrival (estimate)`
    : 'Import duties and taxes may be due on arrival';

  return (
    <section className={s.promise} aria-label="Delivery, pickup and payment">
      {p.zones && countries.length > 0 && (
        <div className={s.promiseRow}>
          <span aria-hidden="true">📍</span>
          <label style={{ display: 'grid', gap: 4 }}><strong>Delivering to</strong>
            <select value={country} onChange={(e) => pickCountry(e.target.value)}>
              <option value="">Choose your country</option>
              {countries.map((c) => <option key={c} value={c}>{c}</option>)}
            </select>
          </label>
        </div>
      )}
      {noDelivery && <div className={s.promiseRow}><span aria-hidden="true">!</span><div><strong>We don’t deliver to {country} yet</strong>{p.pickup && <small>You can still collect from the shop.</small>}</div></div>}
      {p.delivery && fee !== null && (
        <div className={s.promiseRow}>
          <span aria-hidden="true">🚚</span>
          <div>
            <strong>{fee === 0 ? 'Free delivery' : `Delivery ${fmt(fee)}`}{window && <> · arrives {p.zones ? `in ${window}` : window}</>}</strong>
            {left && <small className={s.promiseHot}>Order in the next {left} and we send it today</small>}
            {toFree > 0 && <small>Add {fmt(toFree)} more for free delivery</small>}
            {dutyLine && <small>{dutyLine}</small>}
            <small>Total to your door: <b>{fmt(subtotal + fee + (chosen?.duties_by === 'shopper' && chosen.duty_pct != null ? Math.round(subtotal * Number(chosen.duty_pct)) / 100 : 0))}</b>{p.zones ? ' (cheapest option)' : ''}</small>
          </div>
        </div>
      )}
      {p.pickup && (
        <div className={s.promiseRow}>
          <span aria-hidden="true">🏬</span>
          <div>
            <strong>{p.in_stock > 0 ? `Collect ${beforeCutoff || p.cutoff_hour == null ? 'today' : 'next working day'}, free` : 'Collect when back in stock'}</strong>
            {where && <small>{where}</small>}
          </div>
        </div>
      )}
      <div className={s.promiseRow}>
        <span aria-hidden="true">{p.in_stock > 0 ? '✓' : '!'}</span>
        <div><strong>{p.in_stock > 5 ? 'In stock' : p.in_stock > 0 ? `Only ${p.in_stock} left` : 'Out of stock'}</strong><small>Live from the shop's own stock, updated with every sale</small></div>
      </div>
      <PayMethods slug={slug} country={country} pickupOnly={!p.delivery && p.pickup} />
    </section>
  );
}
