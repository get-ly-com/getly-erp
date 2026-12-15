import { useEffect, useState } from 'react';
import { rpc } from '@/lib/db';
import { money } from '@/lib/api';

// Staff advances (migration 6950): are salary advances and staff loans actually coming back through payroll?
// HR managers only; for anyone else, or before 6950 is applied, nothing is drawn.

type Flag = 'not_recovered' | 'leaver' | 'no_schedule' | 'heavy' | 'stacked' | 'skipped';
type Loan = {
  loan_id: string; loan_number: number; kind: string; employee: string | null; outstanding: number; overdue: number;
  overdue_count: number; left_on: string | null; recover_from_final_pay: boolean; flags: Flag[];
};
type Advances = {
  currency: string; sentence: string;
  totals: { active: number; outstanding: number; advances_outstanding: number; loans_outstanding: number;
    not_recovered: number; not_recovered_amount: number; leavers: number; leavers_amount: number };
  recovery: { due: number; recovered: number; rate_pct: number | null };
  loans: Loan[];
};

const FLAG: Record<Flag, string> = {
  not_recovered: 'Missed by payroll',
  leaver: 'Has left',
  no_schedule: 'No repayment plan',
  heavy: 'Over half of pay',
  stacked: 'Several at once',
  skipped: 'Pushed back twice or more',
};

export default function StaffAdvances() {
  const [a, setA] = useState<Advances | null>(null);

  useEffect(() => {
    let live = true;
    rpc<Advances>('hr', 'sa6950_staff_advances').then((d) => live && setA(d)).catch(() => live && setA(null));
    return () => { live = false; };
  }, []);

  if (!a || !a.totals.active) return null;
  const t = a.totals;
  const flagged = a.loans.filter((l) => l.flags.length > 0).slice(0, 5);
  const rate = a.recovery.rate_pct;
  const bad = t.not_recovered > 0 || t.leavers > 0;

  return (
    <section className="card stack" id="advances" aria-label="Staff advances">
      <span className="muted">Is payroll getting it back?</span>
      <strong style={{ fontSize: 28, color: bad ? 'var(--danger, #b42318)' : undefined }}>
        {rate != null ? `${rate}% recovered` : money(t.outstanding, a.currency)}
      </strong>
      <p style={{ margin: 0 }}>{a.sentence}</p>
      <p className="muted" style={{ margin: 0 }}>
        Salary advances {money(t.advances_outstanding, a.currency)} · Loans {money(t.loans_outstanding, a.currency)}
        {rate != null ? ` · Last 3 months: ${money(a.recovery.recovered, a.currency)} of ${money(a.recovery.due, a.currency)} came back` : ''}
      </p>
      {!!flagged.length && (
        <ul style={{ margin: 0, paddingLeft: 18 }}>
          {flagged.map((l) => (
            <li key={l.loan_id}>
              {l.employee || 'Unknown employee'} (#{l.loan_number}): {money(l.outstanding, a.currency)} owed
              {l.overdue > 0 ? `, ${money(l.overdue, a.currency)} missed` : ''} · {l.flags.map((f) => FLAG[f]).join(', ')}
              {l.flags.includes('leaver') && l.recover_from_final_pay ? ' · set to come off final pay' : ''}
            </li>
          ))}
        </ul>
      )}
    </section>
  );
}
