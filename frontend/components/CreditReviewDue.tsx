import { useCallback, useEffect, useState } from 'react';
import { Card } from '@/components/PlanningKit';
import { toast } from '@/components/Toast';
import { formatDate } from '@/lib/api';
import { rpc } from '@/lib/db';
import { money } from '@/lib/planning';

// Credit review due (7490): customers whose credit limit has not been reviewed in 12 months but who still trade or
// owe money. Shows the owed amount, how much of the limit is used, and whether the limit was ever recorded.
// "Reviewed, keep it" only leaves a note; the limit itself is never changed here. Owners, admins and accountants.
// Hides itself until 7490 is applied, or when no limit is due for review.

type Priority = 'high' | 'normal';
type Row = {
  id: string; name: string; current_limit: number; last_review: string; source: 'created' | 'limit changed' | 'reviewed';
  days_since: number; owed: number; used_pct: number; oldest_overdue_days: number; suggested_limit: number | null;
  pay_shift: string | null; priority: Priority;
};
type Totals = { with_limit: number; due: number; high: number; never_recorded: number; owed_due: number; limits_due: number };
type View = { base: string; as_of: string; totals: Totals; customers: Row[] };

const SOURCE_TEXT: Record<Row['source'], string> = {
  created: 'Never recorded, limit set when the customer was added',
  'limit changed': 'Limit changed',
  reviewed: 'Reviewed'
};
const SHOWN = 8;

export default function CreditReviewDue() {
  const [view, setView] = useState<View | null>(null);
  const [all, setAll] = useState(false);
  const [busy, setBusy] = useState<string | null>(null);

  const load = useCallback(() => {
    rpc<View>('analytics', 'cr7490_credit_review', { p_limit: 200 }).then(setView).catch(() => setView(null));
  }, []);
  useEffect(load, [load]);
  if (!view || view.totals.due === 0) return null;

  const keepLimit = async (row: Row) => {
    setBusy(row.id);
    try {
      await rpc('analytics', 'cr7490_mark_reviewed', { p_customer: row.id, p_note: null });
      toast.success(`${row.name}: limit reviewed and kept`);
      load();
    } catch (err: any) {
      toast.error('That didn’t work', { detail: err.message });
    } finally {
      setBusy(null);
    }
  };

  const { totals, base } = view;
  const rows = all ? view.customers : view.customers.slice(0, SHOWN);
  return (
    <div id="credit-review">
      <Card title="Credit limits due for review" aside={<span className="muted small">
        {totals.due} {totals.due === 1 ? 'limit' : 'limits'} · {money(totals.owed_due, base)} owed against them
      </span>}>
        <p className="muted" style={{ marginTop: 0 }}>
          Credit limits nobody has looked at in 12 months, for customers who still trade or owe money.
          {' '}{totals.high} high priority, {totals.never_recorded} never recorded.
        </p>
        <div className="table-wrap"><table>
          <thead><tr><th>Customer</th><th>Limit</th><th>Owes now</th><th>Last review</th><th>Suggestion</th><th /></tr></thead>
          <tbody>{rows.map((c) => (
            <tr key={c.id}>
              <td><b>{c.name}</b>
                {c.priority === 'high' && <div className="small" style={{ color: 'var(--bad)' }}>High priority</div>}
                {c.pay_shift && <div className="small muted">Paying much slower than usual</div>}</td>
              <td>{money(c.current_limit, base)}</td>
              <td>{money(c.owed, base)}
                <div className="small muted">{c.used_pct}% of limit{c.oldest_overdue_days > 0 ? `, oldest ${c.oldest_overdue_days} days late` : ''}</div></td>
              <td className="small">{formatDate(c.last_review)}
                <div className="muted">{c.days_since} days ago. {SOURCE_TEXT[c.source]}</div></td>
              <td className="small">{c.suggested_limit != null ? money(c.suggested_limit, base) : <span className="muted">None</span>}</td>
              <td><span style={{ display: 'flex', gap: 6, flexWrap: 'wrap' }}>
                <button type="button" className="button small ghost" disabled={busy === c.id}
                  onClick={() => keepLimit(c)}>Reviewed, keep it</button>
              </span></td>
            </tr>
          ))}</tbody>
        </table></div>
        {view.customers.length > SHOWN && (
          <button type="button" className="ghost small" onClick={() => setAll(!all)}>
            {all ? 'Show fewer' : `Show all ${view.customers.length}`}
          </button>
        )}
      </Card>
    </div>
  );
}
