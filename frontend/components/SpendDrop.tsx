import { useCallback, useEffect, useState } from 'react';
import { Card } from '@/components/PlanningKit';
import { toast } from '@/components/Toast';
import { formatDate } from '@/lib/api';
import { rpc } from '@/lib/db';
import { money } from '@/lib/planning';

// Spend drop (7310): customers who still order but spend much less in the last 90 days than in the same 90 days a
// year ago. Owners, admins and accountants (same as the CEO view). Hides itself until 7310 is applied, or when nobody
// has dropped.

type Row = {
  customer_id: string; name: string; email: string | null; phone: string | null; last_order: string;
  now_spend: number; last_year_spend: number; lost: number; drop_pct: number; now_orders: number;
  last_year_orders: number; level: 'big' | 'down'; mark: 'contacted' | null; mark_on: string | null; action: string;
};
type View = { base: string; total: number; lost: number; big: number; customers: Row[] };

const SHOWN = 8;
const LEVEL: Record<Row['level'], { label: string; color: string }> = {
  big: { label: 'Down most', color: 'var(--bad)' },
  down: { label: 'Down', color: 'var(--warn)' }
};

export default function SpendDrop() {
  const [v, setV] = useState<View | null>(null);
  const [all, setAll] = useState(false);
  const [busy, setBusy] = useState<string | null>(null);

  const load = useCallback(() => {
    rpc<View>('analytics', 'sd7310_view', { p_limit: 100 }).then(setV).catch(() => setV(null));
  }, []);
  useEffect(load, [load]);
  if (!v || v.total === 0) return null;

  const run = async (id: string, fn: () => Promise<View>, ok: string) => {
    setBusy(id);
    try { setV(await fn()); toast.success(ok); }
    catch (err: any) { toast.error('That didn’t work', { detail: err.message }); }
    finally { setBusy(null); }
  };
  const mark = (c: Row, state: 'contacted' | 'snoozed' | 'ignore', ok: string) =>
    run(c.customer_id, () => rpc<View>('analytics', 'sd7310_mark', { p_customer: c.customer_id, p_state: state, p_days: state === 'snoozed' ? 30 : null }), ok);
  const task = (c: Row) =>
    run(c.customer_id, () => rpc<View>('analytics', 'sd7310_task', { p_customer: c.customer_id }),
      'Task added to your activities for tomorrow');

  const rows = all ? v.customers : v.customers.slice(0, SHOWN);
  return (
    <div id="spend-drop">
      <Card title="Spend drop" aside={<span className="muted small">
        {v.total} {v.total === 1 ? 'customer' : 'customers'} · {money(v.lost, v.base)} less than last year
      </span>}>
        <p className="muted" style={{ marginTop: 0 }}>
          Customers who still order but spend much less than in the same 90 days last year. “Less” is last year minus this year.
          {' '}{v.big} down by 70% or more.
        </p>
        <div className="table-wrap"><table>
          <thead><tr><th>Customer</th><th>Last 90 days</th><th>Same days last year</th><th>What to do</th><th /></tr></thead>
          <tbody>{rows.map((c) => (
            <tr key={c.customer_id}>
              <td><b>{c.name}</b>
                <div className="small muted">{c.phone || c.email || ''}</div>
                <div className="small muted">last order {formatDate(c.last_order)}</div></td>
              <td><b style={{ color: LEVEL[c.level].color }}>{money(c.now_spend, v.base)}</b>
                <div className="small muted">{c.now_orders} {c.now_orders === 1 ? 'order' : 'orders'}, down {Math.round(c.drop_pct)}%</div></td>
              <td>{money(c.last_year_spend, v.base)}
                <div className="small muted">{c.last_year_orders} {c.last_year_orders === 1 ? 'order' : 'orders'}</div></td>
              <td className="small">{c.action}{c.mark === 'contacted' && c.mark_on ? <div className="muted">Contacted {formatDate(c.mark_on)}</div> : null}</td>
              <td><span style={{ display: 'flex', gap: 6, flexWrap: 'wrap' }}>
                <button type="button" className="button small" disabled={busy === c.customer_id} onClick={() => task(c)}>Add task</button>
                {c.mark !== 'contacted' && <button type="button" className="button small ghost" disabled={busy === c.customer_id}
                  onClick={() => mark(c, 'contacted', 'Marked as contacted')}>Contacted</button>}
                <button type="button" className="button small ghost" disabled={busy === c.customer_id}
                  onClick={() => mark(c, 'snoozed', 'Hidden for 30 days')}>Snooze 30 days</button>
                <button type="button" className="button small ghost" disabled={busy === c.customer_id}
                  onClick={() => mark(c, 'ignore', 'Won’t be flagged again')}>Never flag</button>
              </span></td>
            </tr>
          ))}</tbody>
        </table></div>
        {v.customers.length > SHOWN && (
          <button type="button" className="ghost small" onClick={() => setAll(!all)}>
            {all ? 'Show fewer' : `Show all ${v.customers.length}`}
          </button>
        )}
      </Card>
    </div>
  );
}
