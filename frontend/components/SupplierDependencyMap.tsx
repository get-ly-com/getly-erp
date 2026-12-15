import NewTag from '@/components/NewTag';
import Link from 'next/link';
import { useEffect, useState } from 'react';
import { formatDate, money } from '@/lib/api';
import { rpc } from '@/lib/db';

// Supplier dependency map (migration 6360): items bought from only one supplier in the last 12 months with the sales value that
// rides on them, each supplier's share of spend next to its Supplier Performance risk colour, and spend by country and city.
// Scores and spend come from the supplier scorecard, prices from the purchase history; this only lays them side by side.
// Owners, admins and accountants only; for anyone else, or before 6360 is applied, nothing is drawn.

type Item = {
  item_id: string; item: string; sku: string | null; vendor_id: string; supplier: string | null; score: number | null;
  risk: string | null; purchases: number; spend: number; last_bought: string; units_sold: number; sales_value: number;
};
type Supplier = {
  vendor_id: string; name: string; score: number | null; risk: string | null; spend: number; share_pct: number | null;
  over_limit: boolean; country: string | null; city: string | null; single_items: number; single_sales: number;
};
type Place = { place: string; suppliers: number; spend: number; share_pct: number | null; red_suppliers: number; top: string[] };
type Dependency = {
  currency: string; warnings: string[]; items: Item[]; suppliers: Supplier[]; countries: Place[]; cities: Place[];
  summary: {
    suppliers: number; spend: number; items_bought: number; single_items: number; single_pct: number | null;
    single_spend: number; sales_total: number; sales_at_risk: number; sales_at_risk_pct: number | null;
    red_items: number; red_sales: number; unscored_items: number; country_known_pct: number | null; city_known_pct: number | null;
  };
};

const TONE: Record<string, string> = { red: 'failed', yellow: 'pending', green: 'paid' };
const RISK_LABEL: Record<string, string> = { red: 'High risk', yellow: 'Watch', green: 'Low risk' };
const FIRST_SHOWN = 8;

function PlaceTable({ title, rows, currency, known }: { title: string; rows: Place[]; currency: string; known: number | null }) {
  if (rows.length === 0) return null;
  return (
    <div>
      <h4 style={{ margin: '0 0 4px' }}><NewTag />{title}</h4>
      <div className="table-wrap"><table>
        <thead><tr><th>Place</th><th className="num">Suppliers</th><th className="num">Spend</th><th className="num">Share</th></tr></thead>
        <tbody>{rows.map((p) => (
          <tr key={p.place}>
            <td>{p.place}<div className="muted small">{p.top.join(', ')}</div></td>
            <td className="num">{p.suppliers}{p.red_suppliers > 0 && <div className="small text-danger">{p.red_suppliers} high risk</div>}</td>
            <td className="num">{money(p.spend, currency)}</td>
            <td className="num">{p.share_pct == null ? '—' : `${p.share_pct}%`}</td>
          </tr>))}</tbody>
      </table></div>
      {known != null && known < 100 && (
        <p className="muted small" style={{ margin: '4px 0 0' }}>{known}% of spend has this on file; the rest is not counted in any place.</p>
      )}
    </div>
  );
}

export default function SupplierDependencyMap() {
  const [d, setD] = useState<Dependency | null>(null);
  const [all, setAll] = useState(false);

  useEffect(() => {
    let live = true;
    rpc<Dependency>('analytics', 'supplier_dependency', {}).then((r) => live && setD(r)).catch(() => live && setD(null));
    return () => { live = false; };
  }, []);

  if (!d || !d.summary || d.summary.suppliers === 0) return null;
  const s = d.summary;
  const shown = all ? d.items : d.items.slice(0, FIRST_SHOWN);

  return (
    <section className="card stack" id="dependency" aria-label="Supplier dependency map">
      <h3 style={{ margin: 0 }}>What depends on one supplier or one place</h3>
      <p className="muted" style={{ margin: 0 }}>
        Last 12 months, in {d.currency}. An item counts as single-source when it was bought from one supplier only, on at least 2 purchases.
        Sales value is units that left stock at the item’s current price. Risk colours are the Supplier Performance ones above.
      </p>
      {d.warnings.length > 0 && (
        <ul style={{ margin: 0, paddingLeft: 18 }}>{d.warnings.map((w) => <li key={w} className="text-danger">{w}</li>)}</ul>
      )}
      <p className="small" style={{ margin: 0 }}>
        <b>{s.single_items}</b> of {s.items_bought} bought items have one supplier
        {s.sales_at_risk_pct != null && <> · <b>{money(s.sales_at_risk, d.currency)}</b> of sales ({s.sales_at_risk_pct}% of sales value) ride on them</>}
        {s.red_items > 0 && <> · <b className="text-danger">{s.red_items}</b> of them with a high-risk supplier ({money(s.red_sales, d.currency)} of sales)</>}
        {s.unscored_items > 0 && <> · {s.unscored_items} with a supplier that has no score yet</>}
      </p>

      {d.items.length > 0 && (
        <>
          <div className="table-wrap"><table>
            <thead><tr><th>Item</th><th>Only supplier</th><th className="num">Sales value</th><th className="num">Bought</th><th>Last bought</th></tr></thead>
            <tbody>{shown.map((it) => (
              <tr key={it.item_id}>
                <td><Link href={`/dashboard/inventory?item=${it.item_id}`}>{it.item}</Link>{it.sku && <div className="muted small">{it.sku}</div>}</td>
                <td>{it.supplier ?? 'Unknown supplier'}{' '}
                  {it.risk ? <span className={`badge ${TONE[it.risk] ?? ''}`}>{RISK_LABEL[it.risk] ?? it.risk}</span>
                    : <span className="muted small">no score</span>}</td>
                <td className="num">{money(it.sales_value, d.currency)}<div className="muted small">{it.units_sold} sold</div></td>
                <td className="num">{money(it.spend, d.currency)}<div className="muted small">{it.purchases} purchases</div></td>
                <td>{formatDate(it.last_bought)}</td>
              </tr>))}</tbody>
          </table></div>
          {d.items.length > FIRST_SHOWN && (
            <button type="button" className="btn" onClick={() => setAll(!all)}>
              {all ? 'Show fewer' : `Show all ${d.items.length} items`}
            </button>
          )}
        </>
      )}

      <div className="table-wrap"><table>
        <thead><tr><th>Supplier</th><th className="num">Share of spend</th><th>Risk</th><th>Country</th><th>City</th><th className="num">Single-source items</th></tr></thead>
        <tbody>{d.suppliers.map((v) => (
          <tr key={v.vendor_id}>
            <td><Link href="/dashboard/accounting/vendors">{v.name}</Link></td>
            <td className="num">{v.share_pct == null ? '—' : <span className={v.over_limit ? 'text-danger' : ''}>{v.share_pct}%</span>}
              <div className="muted small">{money(v.spend, d.currency)}</div></td>
            <td>{v.risk ? <span className={`badge ${TONE[v.risk] ?? ''}`}>{v.score != null ? Math.round(v.score) : RISK_LABEL[v.risk]}</span>
              : <span className="muted small">no score</span>}</td>
            <td>{v.country ?? <span className="muted">—</span>}</td>
            <td>{v.city ?? <span className="muted">—</span>}</td>
            <td className="num">{v.single_items > 0
              ? <>{v.single_items}<div className="muted small">{money(v.single_sales, d.currency)} of sales</div></> : <span className="muted">—</span>}</td>
          </tr>))}</tbody>
      </table></div>

      <PlaceTable title="Spend by country" rows={d.countries} currency={d.currency} known={s.country_known_pct} />
      <PlaceTable title="Spend by city" rows={d.cities} currency={d.currency} known={s.city_known_pct} />
      <p className="muted small" style={{ margin: 0 }}>
        Country is the one on the supplier’s tax profile. City is read from the supplier’s address (the part after the street).
        Suppliers over 40% of spend are marked in red; the Concentration alarm on the CEO view warns about that.
        You get a message once a month only when something new appears: sales on a high-risk supplier, or one-supplier items passing 25% of sales.
      </p>
    </section>
  );
}
