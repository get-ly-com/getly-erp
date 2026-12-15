import NewTag from '@/components/NewTag';
import { useEffect, useState } from 'react';
import { money } from '@/lib/api';
import { rpc } from '@/lib/db';
import { toast } from '@/components/Toast';

// Customer profitability after service (6210): per customer over 12 months, margin at list price minus what it costs to look
// after them (discounts, returns, support tickets, delivery, waiting for payment, written-off debt). Lists the customers who
// lose money. Rules only, no AI. Owners, admins and accountants only; hides until 6210 is applied or when the person may not see it.

type Tier = 'champion' | 'core' | 'regular' | 'light';
type Cust = {
  id: string | null; name: string; invoices: number; sales: number; cogs: number; list_margin: number;
  discounts: number; returns: number; tickets: number; ticket_cost: number; delivery: number; waiting: number; writeoffs: number;
  serve_cost: number; profit: number; margin_pct: number | null; serve_pct: number | null; cost_known_pct: number | null;
  hidden: boolean; tier: Tier | null;
};
type Result = {
  base: string; as_of: string; customers: Cust[];
  settings: { cost_per_ticket: number; waiting_rate: number; custom: boolean };
  totals: {
    customers: number; sales: number; list_margin: number; discounts: number; returns: number; tickets: number; ticket_cost: number;
    delivery: number; waiting: number; writeoffs: number; serve_cost: number; profit: number; losing: number; losing_amount: number; hidden: number;
  };
};

const SHOWN = 10;
const TIER_LABEL: Record<Tier, string> = { champion: 'Champion', core: 'Core', regular: 'Regular', light: 'Light' };

export default function ServeCostCard() {
  const [r, setR] = useState<Result | null>(null);
  const [all, setAll] = useState(false);
  const [edit, setEdit] = useState(false);
  const [ticket, setTicket] = useState('');
  const [rate, setRate] = useState('');
  const [saving, setSaving] = useState(false);
  const load = () => rpc<Result>('analytics', 'serve_cost').then(setR).catch(() => setR(null));
  useEffect(() => { load(); }, []);
  if (!r || r.totals.customers === 0) return null;

  const t = r.totals;
  const cur = (v: number) => money(v, r.base);
  const losers = r.customers.filter((c) => c.profit < 0);
  const rows = all ? r.customers : losers.slice(0, SHOWN);
  const startEdit = () => { setTicket(String(r.settings.cost_per_ticket)); setRate(String(r.settings.waiting_rate)); setEdit(true); };
  const save = async () => {
    setSaving(true);
    try {
      await rpc('analytics', 'serve_cost_set', { p_cost_per_ticket: Number(ticket), p_waiting_rate: Number(rate) });
      setEdit(false);
      await load();
    } catch (e: any) {
      toast.error(e?.message || 'Could not save');
    } finally { setSaving(false); }
  };

  return (
    <section className="card" id="serve-cost" aria-labelledby="serve-cost-title">
      <h2 id="serve-cost-title" style={{ marginTop: 0 }}><NewTag />What each customer earns after service</h2>
      <p className="muted" style={{ marginTop: 0 }}>
        Last 12 months. Margin at list price, minus discounts, returns, support tickets, delivery, waiting for payment and written-off
        debt. Shared overheads are not split across customers here.
      </p>
      <p className="small">
        <b>{t.losing}</b> of {t.customers} customers lose money after service ({cur(t.losing_amount)} lost)
        {t.hidden > 0 && <> · <b className="text-danger">{t.hidden}</b> looked profitable until service costs were counted</>}
        {' '}· looking after customers cost <b>{cur(t.serve_cost)}</b> in total
      </p>
      <p className="muted small">
        Cost to serve in total: discounts {cur(t.discounts)} · returns {cur(t.returns)} · {t.tickets} support tickets {cur(t.ticket_cost)} ·
        delivery {cur(t.delivery)} · waiting for payment {cur(t.waiting)} · written off {cur(t.writeoffs)}
      </p>

      {rows.length === 0 ? <p>No customer loses money after service costs.</p> : (
        <div className="table-wrap"><table>
          <thead><tr>
            <th>Customer</th><th className="num">Sales</th><th className="num">Margin at list price</th><th className="num">Discounts</th>
            <th className="num">Returns</th><th className="num">Tickets</th><th className="num">Delivery</th><th className="num">Waiting + written off</th>
            <th className="num">Profit after service</th>
          </tr></thead>
          <tbody>{rows.map((c) => (
            <tr key={`${c.id ?? 'n'}-${c.name}`}>
              <td>
                <b>{c.name}</b>
                <div className="muted small">
                  {c.tier ? `${TIER_LABEL[c.tier]} customer` : `${c.invoices} invoice${c.invoices === 1 ? '' : 's'}`}
                  {c.hidden && <> · <span className="badge pending">Looked profitable</span></>}
                </div>
              </td>
              <td className="num">{cur(c.sales)}</td>
              <td className="num" title={(c.cost_known_pct ?? 100) < 50 ? 'Most of this customer\u2019s sales have no stock cost yet, so this margin is rough' : undefined}>
                {cur(c.list_margin)}{(c.cost_known_pct ?? 100) < 50 ? '*' : ''}
              </td>
              <td className="num">{cur(c.discounts)}</td>
              <td className="num">{cur(c.returns)}</td>
              <td className="num">{c.tickets} ({cur(c.ticket_cost)})</td>
              <td className="num">{cur(c.delivery)}</td>
              <td className="num">{cur(c.waiting + c.writeoffs)}</td>
              <td className={`num ${c.profit < 0 ? 'text-danger' : ''}`}><b>{cur(c.profit)}</b></td>
            </tr>
          ))}</tbody>
        </table></div>
      )}
      {(losers.length > SHOWN || r.customers.length > losers.length) && (
        <p className="small"><button type="button" className="btn" onClick={() => setAll(!all)}>
          {all ? 'Show only customers who lose money' : `Show all ${r.customers.length} customers`}
        </button></p>
      )}

      <p className="muted small">
        A support ticket is counted at {cur(r.settings.cost_per_ticket)} and waiting for payment at {r.settings.waiting_rate}% a year
        {r.settings.custom ? '' : ' (standard figures, set your own)'}.{' '}
        {!edit && <button type="button" className="btn" onClick={startEdit}>Change</button>}
      </p>
      {edit && (
        <form className="small" onSubmit={(e) => { e.preventDefault(); save(); }}>
          <label>Cost of one ticket ({r.base}) <input type="number" min={0} max={10000} step="0.01" value={ticket} onChange={(e) => setTicket(e.target.value)} required /></label>{' '}
          <label>Waiting rate (% a year) <input type="number" min={0} max={100} step="0.1" value={rate} onChange={(e) => setRate(e.target.value)} required /></label>{' '}
          <button type="submit" className="btn" disabled={saving}>{saving ? 'Saving' : 'Save'}</button>{' '}
          <button type="button" className="btn" onClick={() => setEdit(false)}>Cancel</button>
        </form>
      )}
      <p className="muted small">
        Sales are already net of discounts, so a discount is added back to the margin at list price and counted once as a cost. Returns are
        credit notes less the stock put back. A ticket belongs to a customer through its contact or an email that matches one customer.
        * Most of this customer&apos;s sales have no stock cost yet, so the margin is rough.
      </p>
    </section>
  );
}
