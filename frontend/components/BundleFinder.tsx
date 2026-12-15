import NewTag from '@/components/NewTag';
import Link from 'next/link';
import { useEffect, useState } from 'react';
import { amount } from '@/components/ShopNav';
import { rpc } from '@/lib/db';
import s from '@/styles/shop.module.css';

// Bundle Finder (migration 6070): products bought together on invoices and Shop orders over the last year, with how strong
// each pair is (support, confidence, lift against named minimums), what a kit would earn, and the current attach rate of
// the second product. Rules only, no AI. Owners, admins and accountants only; for anyone else, before 6070 is applied,
// or while there are too few sales to say anything, nothing is drawn.

type Pair = {
  a_id: string; a_name: string; b_id: string; b_name: string; main_id: string; second_id: string;
  together: number; baskets_a: number; baskets_b: number;
  support_pct: number; confidence_a_to_b_pct: number; confidence_b_to_a_pct: number; lift: number;
  price_a: number; price_b: number; cost_known: boolean; list_price: number; kit_price: number; kit_discount_pct: number;
  margin_list: number | null; margin_list_pct: number | null; margin_kit: number | null; margin_kit_pct: number | null;
  pair_margin_window: number | null;
  attach_rate_pct: number; attach_rate_recent_pct: number | null; attach_rate_before_pct: number | null;
};
type Finder = {
  currency: string; status: 'ok' | 'none_found' | 'too_few_baskets'; baskets: number; bundles: Pair[]; already_kits_skipped: number;
  rules: { window_days: number; recent_days: number; min_baskets: number; min_together: number; min_support_pct: number;
    min_confidence_pct: number; min_lift: number; kit_discount_pct: number; min_main_baskets_for_rate: number };
};

const SHOWN = 5;

export default function BundleFinder() {
  const [d, setD] = useState<Finder | null>(null);
  const [all, setAll] = useState(false);

  useEffect(() => {
    let live = true;
    rpc<Finder>('analytics', 'bundle_finder').then((r) => live && setD(r)).catch(() => live && setD(null));
    return () => { live = false; };
  }, []);

  if (!d || d.status !== 'ok' || !Array.isArray(d.bundles) || d.bundles.length === 0) return null;
  const rows = all ? d.bundles : d.bundles.slice(0, SHOWN);
  const r = d.rules;
  const money = (v: number | null | undefined) => (v == null ? 'cost unknown' : amount(v, d.currency));
  const pct = (v: number | null | undefined) => (v == null ? 'not enough sales yet' : `${v}%`);

  return (
    <section className="card" id="bundle-finder" aria-labelledby="bundle-finder-h">
      <h2 id="bundle-finder-h" className={s.title}><NewTag />
        Bundle finder
        <span className="muted small">{d.baskets} sales looked at, last {r.window_days} days</span>
      </h2>
      <p className="muted small" style={{ marginTop: 0 }}>
        Products that sell together more often than chance. A pair is shown when it was bought together at least {r.min_together} times,
        in at least {r.min_support_pct}% of sales, with a lift of {r.min_lift} or more and at least {r.min_confidence_pct}% of
        sales of one product also holding the other.
      </p>
      <div className="table-wrap">
        <table>
          <caption className="sr-only">Products often bought together</caption>
          <thead>
            <tr>
              <th scope="col">Pair</th>
              <th scope="col">Bought together</th>
              <th scope="col">Lift</th>
              <th scope="col">Kit price</th>
              <th scope="col">Margin of a kit</th>
              <th scope="col">Second item attach rate</th>
            </tr>
          </thead>
          <tbody>
            {rows.map((p) => {
              const second = p.second_id === p.a_id ? p.a_name : p.b_name;
              const main = p.main_id === p.a_id ? p.a_name : p.b_name;
              return (
                <tr key={`${p.a_id}-${p.b_id}`}>
                  <th scope="row">{p.a_name} + {p.b_name}</th>
                  <td>{p.together} times<br /><span className="muted small">{p.support_pct}% of sales</span></td>
                  <td>{p.lift}x<br /><span className="muted small">{Math.round(Math.max(p.confidence_a_to_b_pct, p.confidence_b_to_a_pct))}% one way</span></td>
                  <td>{amount(p.kit_price, d.currency)}<br /><span className="muted small">{p.kit_discount_pct}% under {amount(p.list_price, d.currency)}</span></td>
                  <td>{money(p.margin_kit)}<br /><span className="muted small">{p.margin_kit_pct == null ? '' : `${p.margin_kit_pct}% of the kit price`}</span></td>
                  <td>
                    {p.attach_rate_pct}% over the year<br />
                    <span className="muted small">
                      {second} with {main}: last {r.recent_days} days {pct(p.attach_rate_recent_pct)}
                      {p.attach_rate_before_pct != null ? `, before that ${p.attach_rate_before_pct}%` : ''}
                    </span>
                  </td>
                </tr>
              );
            })}
          </tbody>
        </table>
      </div>
      <p className="small" style={{ marginBottom: 0 }}>
        {d.bundles.length > SHOWN && (
          <button type="button" className="link small" onClick={() => setAll((v) => !v)}>{all ? 'Show fewer' : `Show all ${d.bundles.length}`}</button>
        )}
        {d.bundles.length > SHOWN && ' · '}
        <Link href="/dashboard/shop/bundles">Make a kit in Shop &rarr; Bundles</Link>
        {d.already_kits_skipped > 0 && <span className="muted"> · {d.already_kits_skipped} pair{d.already_kits_skipped === 1 ? '' : 's'} already sold as a kit left out</span>}
      </p>
    </section>
  );
}
