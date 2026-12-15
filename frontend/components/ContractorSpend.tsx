import { useEffect, useState } from 'react';
import { rpc } from '@/lib/db';
import { compactMoney } from '@/lib/format';

// Contractor spend (7150): freelancers, consultants and subcontractors paid through bills and expenses, outside
// payroll. Last 12 months by month and department, top payees, and the share of people cost. Owners, admins and
// accountants (same as the CEO view). Nothing is drawn before 7150 is applied or when there is no contractor spend.

type Payee = { payee: string; source: string; how: string; amount: number; months_paid: number; last_paid: string; also_staff: boolean };
type View = {
  currency: string; total_12m: number; this_month: number; last_month: number; avg_3m: number;
  last_month_change_pct: number | null; payroll_12m: number; share_of_people_cost_pct: number | null;
  payee_count: number; also_staff_count: number;
  months: { month: string; amount: number }[];
  departments: { department: string; amount: number; share_pct: number | null }[];
  payees: Payee[];
};

export default function ContractorSpend() {
  const [v, setV] = useState<View | null>(null);

  useEffect(() => {
    let live = true;
    rpc<View>('analytics', 'contractor_spend').then((d) => live && setV(d)).catch(() => live && setV(null));
    return () => { live = false; };
  }, []);

  if (!v || !(Number(v.total_12m) > 0)) return null;
  const m = (x: number) => compactMoney(Number(x) || 0, v.currency);
  const peak = Math.max(...v.months.map((x) => Number(x.amount) || 0), 1);
  const up = v.last_month_change_pct;

  return (
    <section className="card stack" id="contractor-spend" aria-label="Contractor spend">
      <span className="muted">Contractor spend, last 12 months</span>
      <strong style={{ fontSize: 28 }}>{m(v.total_12m)}</strong>
      <p className="muted" style={{ margin: 0 }}>
        {v.payee_count} freelancer{v.payee_count === 1 ? '' : 's'} and contractor{v.payee_count === 1 ? '' : 's'} paid outside payroll
        {v.share_of_people_cost_pct != null ? ` · ${v.share_of_people_cost_pct}% of people cost (payroll ${m(v.payroll_12m)})` : ''}
      </p>
      <p style={{ margin: 0 }}>
        Last month {m(v.last_month)}
        {up != null ? (
          <span style={{ color: up >= 25 ? 'var(--danger, #b42318)' : undefined }}>
            {` (${up > 0 ? '+' : ''}${up}% on the 3 months before)`}
          </span>
        ) : ''}
        {` · This month so far ${m(v.this_month)}`}
      </p>
      <div aria-label="Contractor spend by month" style={{ display: 'flex', alignItems: 'flex-end', gap: 3, height: 48 }}>
        {v.months.map((x) => (
          <div key={x.month} title={`${x.month.slice(0, 7)}: ${m(x.amount)}`}
            style={{ flex: 1, height: `${Math.max(2, (100 * (Number(x.amount) || 0)) / peak)}%`, background: 'var(--accent, #3b5bdb)', borderRadius: 2 }} />
        ))}
      </div>
      {!!v.departments.length && (
        <p className="muted" style={{ margin: 0 }}>
          By department: {v.departments.slice(0, 5).map((d) => `${d.department} ${m(d.amount)}`).join(', ')}
        </p>
      )}
      <table className="table">
        <thead><tr><th>Paid to</th><th>Found by</th><th>Months</th><th>Last paid</th><th style={{ textAlign: 'right' }}>12 months</th></tr></thead>
        <tbody>
          {v.payees.slice(0, 8).map((p) => (
            <tr key={`${p.source}:${p.payee}`}>
              <td>{p.payee}{p.also_staff ? <span style={{ color: 'var(--warn, #b54708)' }}> · also on staff</span> : null}</td>
              <td className="muted">{p.how}</td>
              <td>{p.months_paid}</td>
              <td>{p.last_paid}</td>
              <td style={{ textAlign: 'right' }}>{m(p.amount)}</td>
            </tr>
          ))}
        </tbody>
      </table>
    </section>
  );
}
