import NewTag from '@/components/NewTag';
import { useCallback, useEffect, useState } from 'react';
import { Card } from '@/components/PlanningKit';
import { toast } from '@/components/Toast';
import { formatDate } from '@/lib/api';
import { rpc } from '@/lib/db';
import { money } from '@/lib/planning';

// Customer reorder due (6600): customers whose silence has reached their own usual reorder gap, with the expected
// order value waiting on a call. Owners, admins and accountants (same as the CEO view). Hides itself until 6600 is
// applied, or when nobody is due.

type Level = 'due' | 'overdue';
type Row = {
  customer_id: string; name: string; email: string | null; phone: string | null; orders: number; usual_gap: number;
  last_order: string; expected_on: string; days_over: number; days_quiet: number; ratio: number; level: Level;
  rhythm: 'steady' | 'varies'; expected_value: number; mark: 'contacted' | null; mark_on: string | null; action: string;
};
type View = { base: string; total: number; at_risk: number; by_level: Record<Level, number>; customers: Row[] };

const LEVEL: Record<Level, { label: string; color: string }> = {
  due: { label: 'Due', color: 'var(--warn)' },
  overdue: { label: 'Overdue', color: 'var(--bad)' }
};
const SHOWN = 8;

export default function ReorderDue() {
  const [v, setV] = useState<View | null>(null);
  const [all, setAll] = useState(false);
  const [busy, setBusy] = useState<string | null>(null);

  const load = useCallback(() => {
    rpc<View>('analytics', 'customer_reorder_due', { p_limit: 100 }).then(setV).catch(() => setV(null));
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
    run(c.customer_id, () => rpc<View>('analytics', 'rod_mark', { p_customer: c.customer_id, p_state: state, p_days: state === 'snoozed' ? 14 : null }), ok);
  const task = (c: Row) =>
    run(c.customer_id, () => rpc<View>('analytics', 'rod_task', { p_customer: c.customer_id }),
      'Task added to your activities for tomorrow');

  const rows = all ? v.customers : v.customers.slice(0, SHOWN);
  return (
    <div id="reorder-due">
      <Card title={<><NewTag />Customers due to reorder</>} aside={<span className="muted small">
        {v.total} {v.total === 1 ? 'customer' : 'customers'} · about {money(v.at_risk, v.base)} waiting
      </span>}>
        <p className="muted" style={{ marginTop: 0 }}>
          Customers who have gone as long as they usually do between orders. “Expected order” is the middle of their last five orders.
          {' '}{v.by_level.overdue} overdue, {v.by_level.due} due. Customers gone much longer are on the churn radar.
        </p>
        <div className="table-wrap"><table>
          <thead><tr><th>Customer</th><th>Usual rhythm</th><th>Expected</th><th>Expected order</th><th>What to do</th><th /></tr></thead>
          <tbody>{rows.map((c) => (
            <tr key={c.customer_id}>
              <td><b>{c.name}</b>
                <div className="small muted">{c.phone || c.email || ''}</div></td>
              <td className="small">Every {Math.round(c.usual_gap)} days
                <div className="muted">{c.rhythm === 'varies' ? 'varies a lot' : `${c.orders} orders`}</div></td>
              <td className="small"><b style={{ color: LEVEL[c.level].color }}>{LEVEL[c.level].label}</b>
                <div className="muted">{c.days_over > 0 ? `${c.days_over} days past ${formatDate(c.expected_on)}` : formatDate(c.expected_on)}</div></td>
              <td><b>{money(c.expected_value, v.base)}</b></td>
              <td className="small">{c.action}{c.mark === 'contacted' && c.mark_on ? <div className="muted">Contacted {formatDate(c.mark_on)}</div> : null}</td>
              <td><span style={{ display: 'flex', gap: 6, flexWrap: 'wrap' }}>
                <button type="button" className="button small" disabled={busy === c.customer_id} onClick={() => task(c)}>Add task</button>
                {c.mark !== 'contacted' && <button type="button" className="button small ghost" disabled={busy === c.customer_id}
                  onClick={() => mark(c, 'contacted', 'Marked as contacted')}>Contacted</button>}
                <button type="button" className="button small ghost" disabled={busy === c.customer_id}
                  onClick={() => mark(c, 'snoozed', 'Hidden for 14 days')}>Snooze 14 days</button>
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
