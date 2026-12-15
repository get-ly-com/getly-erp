import { useCallback, useEffect, useState } from 'react';
import { Card } from '@/components/PlanningKit';
import { toast } from '@/components/Toast';
import { formatDate } from '@/lib/api';
import { rpc } from '@/lib/db';
import { money } from '@/lib/planning';

// One-order customers (6980): new customers who bought once and never came back, with when to ask for the second order.
// Owners, admins and accountants (same as the CEO view). Hides itself until 6980 is applied, or when the list is empty.

type Stage = 'soon' | 'now' | 'cold';
type Row = {
  customer_id: string; name: string; email: string | null; phone: string | null; first_order: string; order_value: number;
  days_since: number; follow_up_on: string; stage: Stage; owed: number; mark: 'contacted' | null; mark_on: string | null; action: string;
};
type Stats = { wait: number; wait_from: 'yours' | 'default'; cohort: number; came_back: number; repeat_rate: number | null };
type View = { base: string; stats: Stats; total: number; value: number; by_stage: Record<Stage, number>; customers: Row[] };

const STAGE: Record<Stage, { label: string; color: string }> = {
  soon: { label: 'Not yet', color: 'var(--muted)' },
  now: { label: 'Follow up now', color: 'var(--warn)' },
  cold: { label: 'Going cold', color: 'var(--bad)' }
};
const SHOWN = 8;

export default function OneOrderCustomers() {
  const [v, setV] = useState<View | null>(null);
  const [all, setAll] = useState(false);
  const [busy, setBusy] = useState<string | null>(null);

  const load = useCallback(() => {
    rpc<View>('analytics', 'one_order_customers', { p_limit: 100 }).then(setV).catch(() => setV(null));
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
    run(c.customer_id, () => rpc<View>('analytics', 'fo6980_mark', { p_customer: c.customer_id, p_state: state, p_days: state === 'snoozed' ? 30 : null }), ok);
  const task = (c: Row) =>
    run(c.customer_id, () => rpc<View>('analytics', 'fo6980_task', { p_customer: c.customer_id }),
      'Follow-up task added to your activities');

  const s = v.stats;
  const rows = all ? v.customers : v.customers.slice(0, SHOWN);
  return (
    <div id="one-order">
      <Card title="One-order customers" aside={<span className="muted small">
        {v.total} {v.total === 1 ? 'customer' : 'customers'}
        {s.repeat_rate != null ? ` · ${s.repeat_rate}% come back` : ''}
      </span>}>
        <p className="muted" style={{ marginTop: 0 }}>
          New customers who bought once and have not ordered again. Follow up {s.wait} days after the first order
          {s.wait_from === 'yours' ? ' (your customers who came back usually did by then)' : ' (a standard wait until more of your customers come back)'}.
          {' '}{v.by_stage.now} to follow up now, {v.by_stage.cold} going cold, {v.by_stage.soon} not yet due.
          {s.cohort > 0 ? ` Of ${s.cohort} new customers in the last year, ${s.came_back} came back.` : ''}
        </p>
        <div className="table-wrap"><table>
          <thead><tr><th>Customer</th><th>First order</th><th>Follow up</th><th>What to do</th><th /></tr></thead>
          <tbody>{rows.map((c) => (
            <tr key={c.customer_id}>
              <td><b>{c.name}</b>
                <div className="small muted">{c.phone || c.email || ''}</div></td>
              <td className="small"><b>{money(c.order_value, v.base)}</b>
                <div className="muted">{formatDate(c.first_order)}, {c.days_since} days ago</div></td>
              <td className="small"><b style={{ color: STAGE[c.stage].color }}>{STAGE[c.stage].label}</b>
                <div className="muted">from {formatDate(c.follow_up_on)}</div></td>
              <td className="small">{c.action}{c.mark === 'contacted' && c.mark_on ? <div className="muted">Contacted {formatDate(c.mark_on)}</div> : null}</td>
              <td><span style={{ display: 'flex', gap: 6, flexWrap: 'wrap' }}>
                <button type="button" className="button small" disabled={busy === c.customer_id} onClick={() => task(c)}>Add task</button>
                {c.mark !== 'contacted' && <button type="button" className="button small ghost" disabled={busy === c.customer_id}
                  onClick={() => mark(c, 'contacted', 'Marked as contacted')}>Contacted</button>}
                <button type="button" className="button small ghost" disabled={busy === c.customer_id}
                  onClick={() => mark(c, 'snoozed', 'Hidden for 30 days')}>Snooze 30 days</button>
                <button type="button" className="button small ghost" disabled={busy === c.customer_id}
                  onClick={() => mark(c, 'ignore', 'Won’t be listed again')}>Never list</button>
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
