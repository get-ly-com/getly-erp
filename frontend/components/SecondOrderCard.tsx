import NewTag from '@/components/NewTag';
import { useCallback, useEffect, useState } from 'react';
import { Card } from '@/components/PlanningKit';
import { toast } from '@/components/Toast';
import { formatDate } from '@/lib/api';
import { rpc } from '@/lib/db';
import { money } from '@/lib/planning';

// First-time customer second order (6280): of the customers who made their first order in the last 12 months, how many
// came back, by month, channel and first product; and today's list of those who are past the company's usual wait.
// Owners, admins and accountants (same as the CEO view). Hides itself until 6280 is applied, or with no new customers.

type Level = 'due' | 'overdue';
type Rate = { label: string; new: number; measured: number; came_back: number; rate: number | null };
type Waiting = {
  customer_id: string; name: string; email: string | null; phone: string | null; first_on: string; days_since: number;
  first_value: number; channel: string; first_product: string | null; owed_late: number; usual_wait: number;
  level: Level; mark: 'contacted' | null; mark_on: string | null; action: string;
};
type View = {
  base: string; new_customers: number; measured: number; came_back: number; rate: number | null; mature_days: number;
  repeaters: number; usual_wait: number | null; min_repeaters: number;
  by_month: Rate[]; by_channel: Rate[]; by_product: Rate[];
  waiting_total: number; waiting_value: number; waiting: Waiting[];
};
type Split = 'by_month' | 'by_channel' | 'by_product';

const SPLITS: { key: Split; label: string; head: string }[] = [
  { key: 'by_month', label: 'By month', head: 'First order in' },
  { key: 'by_channel', label: 'By channel', head: 'Came in through' },
  { key: 'by_product', label: 'By first product', head: 'First bought' }
];
const SHOWN = 8;

const monthLabel = (m: string) => new Date(`${m}-01T00:00:00`).toLocaleDateString(undefined, { month: 'short', year: 'numeric' });

export default function SecondOrderCard() {
  const [v, setV] = useState<View | null>(null);
  const [split, setSplit] = useState<Split>('by_month');
  const [all, setAll] = useState(false);
  const [busy, setBusy] = useState<string | null>(null);

  const load = useCallback(() => {
    rpc<View>('analytics', 'second_order_view', { p_limit: 100 }).then(setV).catch(() => setV(null));
  }, []);
  useEffect(load, [load]);
  if (!v || v.new_customers === 0) return null;

  const run = async (id: string, fn: () => Promise<View>, ok: string) => {
    setBusy(id);
    try { setV(await fn()); toast.success(ok); }
    catch (err: any) { toast.error('That didn’t work', { detail: err.message }); }
    finally { setBusy(null); }
  };
  const mark = (c: Waiting, state: 'contacted' | 'snoozed' | 'ignore', ok: string) =>
    run(c.customer_id, () => rpc<View>('analytics', 'second_order_mark',
      { p_customer: c.customer_id, p_state: state, p_days: state === 'snoozed' ? 30 : null }), ok);
  const task = (c: Waiting) =>
    run(c.customer_id, () => rpc<View>('analytics', 'second_order_task', { p_customer: c.customer_id }),
      'Task added to your activities for tomorrow');

  const rows = all ? v.waiting : v.waiting.slice(0, SHOWN);
  const current = SPLITS.find((s) => s.key === split)!;
  return (
    <div id="second-order">
      <Card title={<><NewTag />Second orders</>} aside={<span className="muted small">
        {v.new_customers} new {v.new_customers === 1 ? 'customer' : 'customers'} in 12 months
        {v.rate !== null ? ` · ${Math.round(v.rate)}% came back` : ''}
      </span>}>
        <p className="muted" style={{ marginTop: 0 }}>
          {v.rate !== null
            ? `Of the ${v.measured} new customers whose first order is at least ${v.mature_days} days old, ${v.came_back} placed a second order. `
            : `Not enough new customers are ${v.mature_days} days old yet to give a fair rate. `}
          {v.usual_wait !== null
            ? `When they do come back, it is usually within about ${Math.round(v.usual_wait)} days.`
            : `The usual wait needs at least ${v.min_repeaters} second orders to work out (you have ${v.repeaters}).`}
        </p>

        <div style={{ display: 'flex', gap: 6, flexWrap: 'wrap', marginBottom: 8 }} role="tablist">
          {SPLITS.map((s) => (
            <button key={s.key} type="button" role="tab" aria-selected={split === s.key}
              className={`button small${split === s.key ? '' : ' ghost'}`} onClick={() => setSplit(s.key)}>{s.label}</button>
          ))}
        </div>
        <div className="table-wrap"><table>
          <thead><tr><th>{current.head}</th><th>New customers</th><th>Old enough to judge</th><th>Came back</th><th>Rate</th></tr></thead>
          <tbody>{v[split].map((r) => (
            <tr key={r.label}>
              <td><b>{split === 'by_month' ? monthLabel(r.label) : r.label}</b></td>
              <td>{r.new}</td><td>{r.measured}</td><td>{r.came_back}</td>
              <td>{r.rate !== null ? <b>{Math.round(r.rate)}%</b> : <span className="muted small">too few</span>}</td>
            </tr>
          ))}</tbody>
        </table></div>
        {split === 'by_product' && <p className="muted small">A customer who bought several things first counts under each of them.</p>}

        <h3 style={{ marginBottom: 4 }}>Today’s list</h3>
        {v.usual_wait === null ? (
          <p className="muted small">The list appears once there are enough second orders to know the usual wait.</p>
        ) : v.waiting_total === 0 ? (
          <p className="muted small">Nobody new is past the usual wait of {Math.round(v.usual_wait)} days without a second order.</p>
        ) : (
          <>
            <p className="muted small" style={{ marginTop: 0 }}>
              {v.waiting_total} new {v.waiting_total === 1 ? 'customer is' : 'customers are'} past the usual wait of {Math.round(v.usual_wait)} days
              and {v.waiting_total === 1 ? 'hasn’t' : 'haven’t'} ordered again. Their first orders came to {money(v.waiting_value, v.base)}.
            </p>
            <div className="table-wrap"><table>
              <thead><tr><th>Customer</th><th>First order</th><th>Waiting</th><th>What to do</th><th /></tr></thead>
              <tbody>{rows.map((c) => (
                <tr key={c.customer_id}>
                  <td><b>{c.name}</b><div className="small muted">{c.phone || c.email || ''}</div></td>
                  <td className="small"><b>{money(c.first_value, v.base)}</b>
                    <div className="muted">{c.first_product ? `${c.first_product} · ` : ''}{c.channel}</div>
                    <div className="muted">{formatDate(c.first_on)}</div></td>
                  <td className="small"><b style={{ color: c.level === 'overdue' ? 'var(--bad)' : 'var(--warn)' }}>
                    {c.level === 'overdue' ? 'Well past' : 'Past'}</b>
                    <div className="muted">{c.days_since} days</div></td>
                  <td className="small">{c.action}
                    {c.mark === 'contacted' && c.mark_on ? <div className="muted">Contacted {formatDate(c.mark_on)}</div> : null}</td>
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
            {v.waiting.length > SHOWN && (
              <button type="button" className="ghost small" onClick={() => setAll(!all)}>
                {all ? 'Show fewer' : `Show all ${v.waiting.length}`}
              </button>
            )}
          </>
        )}
      </Card>
    </div>
  );
}
