import NewTag from '@/components/NewTag';
import { useCallback, useEffect, useState } from 'react';
import { Card } from '@/components/PlanningKit';
import { toast } from '@/components/Toast';
import { formatDate } from '@/lib/api';
import { rpc } from '@/lib/db';
import { money } from '@/lib/planning';

// Relationship gaps (6120): the biggest customers by 12-month revenue that nobody has called, emailed, met or written a
// note about for a while, who owns the relationship, and a one-tap follow-up task. Contact-based; the churn radar is
// order-based. Owners, admins and accountants (same as the CEO view). Hides itself until 6120 is applied, or when
// every top customer has been contacted recently.

type Row = {
  customer_id: string; name: string; email: string | null; phone: string | null; rank: number; tier: 'top' | 'key';
  yearly_value: number; last_touch: string | null; last_touch_kind: string | null; days_since: number | null;
  limit_days: number; owner_id: string | null; owner_name: string | null; owner_source: string | null;
  planned: boolean; planned_on: string | null; action: string;
};
type View = { base: string; total: number; exposed: number; never: number; unowned: number; days: number; by_tier: { top: number; key: number }; customers: Row[] };

const SHOWN = 8;
const CHOICES: { label: string; days: number | null }[] = [
  { label: 'By customer size (30 / 60 days)', days: null }, { label: '30 days', days: 30 },
  { label: '60 days', days: 60 }, { label: '90 days', days: 90 }
];

export default function ContactGaps() {
  const [v, setV] = useState<View | null>(null);
  const [days, setDays] = useState<number | null>(null);
  const [all, setAll] = useState(false);
  const [busy, setBusy] = useState<string | null>(null);

  const load = useCallback(() => {
    rpc<View>('analytics', 'contact_gaps', { p_limit: 100, p_days: days }).then(setV).catch(() => setV(null));
  }, [days]);
  useEffect(load, [load]);
  // Nothing to show: keep the card only while the day filter is in use, so it can be switched back
  if (!v || (v.total === 0 && days === null)) return null;

  const run = async (id: string, fn: () => Promise<View>, ok: string) => {
    setBusy(id);
    try { setV(await fn()); toast.success(ok); }
    catch (err: any) { toast.error('That didn’t work', { detail: err.message }); }
    finally { setBusy(null); }
  };
  const task = (c: Row) => run(c.customer_id,
    () => rpc<View>('analytics', 'contact_gap_task', { p_customer: c.customer_id, p_view_days: days }),
    c.owner_name ? `Task added for ${c.owner_name}` : 'Task added to your activities');
  const snooze = (c: Row) => run(c.customer_id,
    () => rpc<View>('analytics', 'contact_gap_snooze', { p_customer: c.customer_id, p_days: 30, p_view_days: days }),
    'Hidden for 30 days');

  const rows = all ? v.customers : v.customers.slice(0, SHOWN);
  return (
    <div id="relationship-gaps">
      <Card title={<><NewTag />Relationship gaps</>} aside={<span className="muted small">
        {v.total} {v.total === 1 ? 'customer' : 'customers'} · {money(v.exposed, v.base)} a year with no recent contact
      </span>}>
        <p className="muted" style={{ marginTop: 0 }}>
          Your biggest customers (top 20% by the last 12 months of sales) that nobody has called, emailed, met or written a note about.
          {' '}{v.never > 0 && <>{v.never} with no contact on record. </>}{v.unowned > 0 && <>{v.unowned} with no owner. </>}
          Messages sent automatically (invoices, order updates) do not count.
        </p>
        <label className="small" style={{ display: 'inline-flex', gap: 6, alignItems: 'center', marginBottom: 8 }}>
          No contact in
          <select value={days === null ? '' : String(days)} onChange={(e) => setDays(e.target.value === '' ? null : Number(e.target.value))}>
            {CHOICES.map((o) => <option key={o.label} value={o.days === null ? '' : String(o.days)}>{o.label}</option>)}
          </select>
        </label>
        <div className="table-wrap"><table>
          <thead><tr><th>Customer</th><th>Last contact</th><th>Worth a year</th><th>Owner</th><th>What to do</th><th /></tr></thead>
          <tbody>{rows.map((c) => (
            <tr key={c.customer_id}>
              <td><b>{c.name}</b>
                <div className="small muted">{c.tier === 'top' ? 'Top customer' : 'Key customer'} · {c.phone || c.email || ''}</div></td>
              <td className="small">{c.last_touch
                ? <><b style={{ color: 'var(--bad)' }}>{c.days_since} days</b><div className="muted">{c.last_touch_kind} on {formatDate(c.last_touch)}</div></>
                : <b style={{ color: 'var(--bad)' }}>Never</b>}</td>
              <td><b>{money(c.yearly_value, v.base)}</b></td>
              <td className="small">{c.owner_name ?? <span className="muted">Nobody</span>}
                {c.owner_source === 'most active' && <div className="muted">most active</div>}</td>
              <td className="small">{c.action}</td>
              <td><span style={{ display: 'flex', gap: 6, flexWrap: 'wrap' }}>
                {c.planned
                  ? <span className="small muted">Follow-up planned{c.planned_on ? ` for ${formatDate(c.planned_on)}` : ''}</span>
                  : <button type="button" className="button small" disabled={busy === c.customer_id} onClick={() => task(c)}>Add follow-up task</button>}
                <button type="button" className="button small ghost" disabled={busy === c.customer_id} onClick={() => snooze(c)}>Snooze 30 days</button>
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
