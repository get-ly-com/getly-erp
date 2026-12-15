import NewTag from '@/components/NewTag';
import { useCallback, useEffect, useState } from 'react';
import { Card } from '@/components/PlanningKit';
import { toast } from '@/components/Toast';
import { formatDate } from '@/lib/api';
import { rpc } from '@/lib/db';
import { money } from '@/lib/planning';

// Churn radar (5600): customers who buy much less often than their own usual rhythm, what they were worth in the
// year before they went quiet, and a plain win-back action. Owners, admins and accountants (same as the CEO view).
// Hides itself until 5600 is applied, or when there is nobody slipping.

type Level = 'slipping' | 'late' | 'quiet';
type Row = {
  customer_id: string; name: string; email: string | null; phone: string | null; orders: number; usual_gap: number;
  last_order: string; days_quiet: number; ratio: number; level: Level; usual_order: number; yearly_value: number;
  owed: number; owed_late: number; mark: 'contacted' | null; mark_on: string | null; action: string;
};
type View = { base: string; total: number; at_risk: number; by_level: Record<Level, number>; customers: Row[] };

const LEVEL: Record<Level, { label: string; color: string }> = {
  slipping: { label: 'Slipping', color: 'var(--warn)' },
  late: { label: 'Late', color: 'var(--warn)' },
  quiet: { label: 'Gone quiet', color: 'var(--bad)' }
};
const SHOWN = 8;

export default function ChurnRadar() {
  const [v, setV] = useState<View | null>(null);
  const [all, setAll] = useState(false);
  const [busy, setBusy] = useState<string | null>(null);

  const load = useCallback(() => {
    rpc<View>('analytics', 'churn_radar', { p_limit: 100 }).then(setV).catch(() => setV(null));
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
    run(c.customer_id, () => rpc<View>('analytics', 'churn_mark', { p_customer: c.customer_id, p_state: state, p_days: state === 'snoozed' ? 30 : null }), ok);
  const task = (c: Row) =>
    run(c.customer_id, () => rpc<View>('analytics', 'churn_task', { p_customer: c.customer_id }),
      'Task added to your activities for tomorrow');

  const rows = all ? v.customers : v.customers.slice(0, SHOWN);
  return (
    <div id="churn">
      <Card title={<><NewTag />Churn radar</>} aside={<span className="muted small">
        {v.total} {v.total === 1 ? 'customer' : 'customers'} · {money(v.at_risk, v.base)} a year at risk
      </span>}>
        <p className="muted" style={{ marginTop: 0 }}>
          Customers who are buying much less often than they normally do. “At risk” is what they bought in the year before they went quiet.
          {' '}{v.by_level.quiet} gone quiet, {v.by_level.late} late, {v.by_level.slipping} slipping.
        </p>
        <div className="table-wrap"><table>
          <thead><tr><th>Customer</th><th>Usual rhythm</th><th>Quiet for</th><th>At risk</th><th>What to do</th><th /></tr></thead>
          <tbody>{rows.map((c) => (
            <tr key={c.customer_id}>
              <td><b>{c.name}</b>
                <div className="small muted">{c.phone || c.email || ''}</div></td>
              <td className="small">Every {Math.round(c.usual_gap)} days<div className="muted">about {money(c.usual_order, v.base)} an order</div></td>
              <td className="small"><b style={{ color: LEVEL[c.level].color }}>{LEVEL[c.level].label}</b>
                <div className="muted">{c.days_quiet} days, last {formatDate(c.last_order)}</div></td>
              <td><b>{money(c.yearly_value, v.base)}</b>
                {c.owed_late > 0 && <div className="small muted">owes {money(c.owed_late, v.base)} late</div>}</td>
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
