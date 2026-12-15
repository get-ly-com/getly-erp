import { useEffect, useState } from 'react';
import { money } from '@/lib/api';
import { rpc } from '@/lib/db';

// Payables ageing shift (migration 7440): overdue owed to each supplier today against 30, 60 and 90 days ago, and the
// active suppliers at risk of stopping supply. Rules only, no AI. Owners, admins and accountants only. Hides itself
// until 7440 is applied, when the person may not see it, or when nothing has been overdue in the last 90 days.

type Status = 'at_risk' | 'worse' | 'old_debt' | 'better' | 'steady';
type Supplier = {
  id: string; name: string; open: number; overdue: number; overdue_30: number; overdue_60: number; overdue_90: number;
  oldest_days: number | null; last_paid: string | null; last_bill: string | null; active: boolean;
  points: number; reasons: string[]; status: Status;
};
type Shift = {
  base: string;
  trend: { days_ago: number; overdue: number }[];
  totals: { open: number; overdue: number; overdue_30: number; suppliers_overdue: number; at_risk: number;
            at_risk_overdue: number; worse: number; better: number };
  suppliers: Supplier[];
};

const SHOWN = 8;
const LABEL: Record<Status, string> = {
  at_risk: 'May stop supply', worse: 'Getting worse', old_debt: 'Old debt', better: 'Getting better', steady: 'Steady',
};
const COLOR: Record<Status, string> = {
  at_risk: 'var(--bad)', worse: 'var(--warn)', old_debt: 'var(--warn)', better: 'var(--good)', steady: 'inherit',
};

export default function PayablesAgeingShift() {
  const [s, setS] = useState<Shift | null>(null);
  const [all, setAll] = useState(false);
  useEffect(() => {
    rpc<Shift>('analytics', 'payables_ageing_shift', { p_limit: 100 }).then(setS).catch(() => setS(null));
  }, []);
  if (!s || s.suppliers.length === 0) return null;

  const t = s.totals;
  const rows = all ? s.suppliers : s.suppliers.slice(0, SHOWN);
  const change = t.overdue - t.overdue_30;
  return (
    <section className="card" id="ap-shift" aria-labelledby="ap-shift-title">
      <h2 id="ap-shift-title" style={{ marginTop: 0 }}>Overdue to suppliers: which way it is moving</h2>
      <p className="muted" style={{ marginTop: 0 }}>
        Overdue balance rebuilt from bills and dated payments.{' '}
        {change === 0 ? 'No change in 30 days.' : `${change > 0 ? 'Up' : 'Down'} ${money(Math.abs(change), s.base)} in 30 days.`}{' '}
        {t.at_risk > 0 && <b style={{ color: 'var(--bad)' }}>{t.at_risk} active supplier{t.at_risk === 1 ? '' : 's'} may stop supply ({money(t.at_risk_overdue, s.base)} overdue).</b>}
      </p>
      <div style={{ display: 'flex', gap: '1.5rem', flexWrap: 'wrap', marginBottom: '0.75rem' }}>
        {s.trend.map((p) => (
          <div key={p.days_ago}>
            <div className="small muted">{p.days_ago === 0 ? 'Today' : `${p.days_ago} days ago`}</div>
            <b>{money(p.overdue, s.base)}</b>
          </div>
        ))}
      </div>
      <div className="table-wrap"><table>
        <thead><tr><th>Supplier</th><th>Overdue now</th><th>30 / 60 / 90 days ago</th><th>Why</th><th>Status</th></tr></thead>
        <tbody>{rows.map((r) => (
          <tr key={r.id}>
            <td><b>{r.name}</b><div className="small muted">Owed {money(r.open, s.base)}{r.active ? '' : ', no bills in 120 days'}</div></td>
            <td><b>{money(r.overdue, s.base)}</b>{r.oldest_days !== null && <div className="small muted">oldest {r.oldest_days} days</div>}</td>
            <td className="small">{money(r.overdue_30, s.base)} / {money(r.overdue_60, s.base)} / {money(r.overdue_90, s.base)}</td>
            <td className="small">{r.reasons.length ? r.reasons.join('; ') : <span className="muted">-</span>}</td>
            <td className="small"><b style={{ color: COLOR[r.status] }}>{LABEL[r.status]}</b></td>
          </tr>
        ))}</tbody>
      </table></div>
      {s.suppliers.length > SHOWN && (
        <button type="button" className="ghost small" onClick={() => setAll(!all)}>
          {all ? 'Show fewer' : `Show all ${s.suppliers.length}`}
        </button>
      )}
    </section>
  );
}
