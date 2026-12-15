import { useEffect, useState } from 'react';
import { money } from '@/lib/api';
import { rpc } from '@/lib/db';

// Cost to serve (7160): per customer, support tickets, unbilled field visits and returns over the last 12 months, priced
// with three simple rates, against the profit the customer brought (Profit by customer numbers). Rules only, no AI.
// Owners, admins and accountants only; hides until 7160 is applied or when the person may not see it.

type Flag = 'eats_profit' | 'heavy' | 'loss' | 'no_sales' | 'ok';
type Row = {
  id: string; name: string; tickets: number; visits: number; visit_hours: number; returns: number; serve_cost: number;
  sales: number | null; profit: number | null; net: number | null; serve_pct: number | null; flag: Flag;
};
type Costs = { ticket: number; hour: number; return: number };
type Result = {
  base: string; as_of: string; costs: Costs; customers: Row[];
  totals: { customers: number; serve_cost: number; tickets: number; visits: number; returns: number; eats_profit: number; heavy: number; loss: number; no_sales: number };
};

const FLAG_LABEL: Record<Flag, string> = {
  eats_profit: 'Serving wipes out the profit', heavy: 'Serving takes half the profit or more',
  loss: 'Already losing money', no_sales: 'No sales in 12 months', ok: 'Fine'
};
const FLAG_BADGE: Record<Flag, string> = { eats_profit: 'failed', heavy: 'pending', loss: 'failed', no_sales: 'pending', ok: '' };
const DEFAULT_COSTS: Costs = { ticket: 15, hour: 40, return: 10 };
const SHOWN = 10;
const MAX_COST = 100000;

export default function ServiceCostCard() {
  const [d, setD] = useState<Result | null>(null);
  const [costs, setCosts] = useState<Costs>(DEFAULT_COSTS);
  const [all, setAll] = useState(false);

  useEffect(() => {
    rpc<Result>('analytics', 'service_cost_map', { p_ticket_cost: costs.ticket, p_hour_cost: costs.hour, p_return_fee: costs.return })
      .then(setD).catch(() => setD(null));
  }, [costs]);
  if (!d || d.totals.customers === 0) return null;

  const cur = (v: number | null) => (v === null ? '-' : money(v, d.base));
  const rows = all ? d.customers : d.customers.slice(0, SHOWN);
  const t = d.totals;
  const setCost = (k: keyof Costs, v: string) => {
    const n = Number(v);
    if (Number.isFinite(n) && n >= 0 && n <= MAX_COST) setCosts({ ...costs, [k]: n });
  };

  return (
    <section className="card" id="service-cost" aria-labelledby="service-cost-title">
      <h2 id="service-cost-title" style={{ marginTop: 0 }}>Cost to serve</h2>
      <p className="muted" style={{ marginTop: 0 }}>
        Support tickets, unbilled visits and returns per customer over the last 12 months, against the profit they brought.
      </p>
      <p className="small">
        <b>{t.customers}</b> customers needed help · {t.tickets} tickets, {t.visits} visits, {t.returns} returns ·
        about <b>{cur(t.serve_cost)}</b> to serve ·{' '}
        <b className={t.eats_profit > 0 ? 'text-danger' : ''}>{t.eats_profit}</b> cost more to serve than they bring
      </p>
      <p className="small no-print">
        <label>Per ticket <input type="number" min={0} max={MAX_COST} style={{ width: 80 }} defaultValue={costs.ticket} onBlur={(e) => setCost('ticket', e.target.value)} /></label>{' '}
        <label>Per visit hour <input type="number" min={0} max={MAX_COST} style={{ width: 80 }} defaultValue={costs.hour} onBlur={(e) => setCost('hour', e.target.value)} /></label>{' '}
        <label>Per return <input type="number" min={0} max={MAX_COST} style={{ width: 80 }} defaultValue={costs.return} onBlur={(e) => setCost('return', e.target.value)} /></label>
      </p>
      <div className="table-wrap"><table>
        <thead><tr>
          <th>Customer</th><th className="num">Tickets</th><th className="num">Visits</th><th className="num">Returns</th>
          <th className="num">Cost to serve</th><th className="num">Profit</th><th className="num">After serving</th><th>Verdict</th>
        </tr></thead>
        <tbody>{rows.map((r) => (
          <tr key={r.id}>
            <td><b>{r.name}</b></td>
            <td className="num">{r.tickets}</td>
            <td className="num">{r.visits}{r.visits > 0 && <span className="muted small"> ({r.visit_hours} h)</span>}</td>
            <td className="num">{r.returns}</td>
            <td className="num">{cur(r.serve_cost)}{r.serve_pct !== null && <div className="muted small">{r.serve_pct}% of profit</div>}</td>
            <td className="num">{cur(r.profit)}</td>
            <td className="num" style={{ fontWeight: 600, color: (r.net ?? 0) < 0 ? 'var(--bad)' : undefined }}>{cur(r.net)}</td>
            <td>{r.flag === 'ok' ? <span className="muted">{FLAG_LABEL.ok}</span> : <span className={`badge ${FLAG_BADGE[r.flag]}`}>{FLAG_LABEL[r.flag]}</span>}</td>
          </tr>
        ))}</tbody>
      </table></div>
      {d.customers.length > SHOWN && (
        <p className="small"><button type="button" className="btn" onClick={() => setAll(!all)}>{all ? 'Show the first 10' : `Show all ${d.customers.length}`}</button></p>
      )}
      <p className="muted small">
        Tickets are linked through the customer&apos;s CRM contact or e-mail. Visits are completed field jobs that were not invoiced.
        Returns count a handling fee only, because the credit is already taken off profit above. Profit is from this page, so part of
        your payroll may already sit in its shared cost: treat this as the support load you can see per customer.
      </p>
    </section>
  );
}
