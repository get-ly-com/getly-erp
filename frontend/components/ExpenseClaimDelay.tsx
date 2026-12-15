import NewTag from '@/components/NewTag';
import { useEffect, useState } from 'react';
import { rpc } from '@/lib/db';
import { compactMoney } from '@/lib/format';

// Expense claim delay (migration 6720): staff claims waiting too long for approval or repayment, by approver and by employee.
// Owners, admins and accountants only; for anyone else, when nothing is waiting, or before 6720 is applied, nothing is drawn.

type Stage = { count?: number; amount?: number; late_count?: number; late_amount?: number; very_late_count?: number; oldest_days?: number; limit_days?: number };
type Delay = {
  currency: string; sentence: string; late_count: number; late_amount: number; owed_to_staff: number; owed_late: number;
  limits: { approval_days: number; repayment_days: number };
  approval: Stage; repayment: Stage;
  by_approver: { approver: string; stage: 'approval' | 'repayment'; count: number; amount: number; oldest_days: number; very_late: number }[];
  by_employee: { employee: string; count: number; amount: number; oldest_days: number }[];
  worst: { claim_number: number; employee: string; approver: string; stage: 'approval' | 'repayment'; amount: number; waiting_days: number; level: string }[];
};

export default function ExpenseClaimDelay({ tenant }: { tenant: string }) {
  const [d, setD] = useState<Delay | null>(null);

  useEffect(() => {
    let live = true;
    setD(null);
    rpc<Delay>('analytics', 'expense_claim_delay').then((v) => live && setD(v)).catch(() => live && setD(null));
    return () => { live = false; };
  }, [tenant]);

  if (!d || (d.late_count === 0 && !d.owed_to_staff)) return null;
  const m = (v: number) => compactMoney(Number(v) || 0, d.currency);
  const late = d.late_count > 0;
  const stageName = (s: string) => (s === 'approval' ? 'to approve' : 'to repay');

  return (
    <section className="card stack" id="claim-delay" aria-label="Expense claim delay">
      <span><NewTag /><span className="muted">Claims waiting too long</span></span>
      <strong style={{ fontSize: 28, color: late ? 'var(--danger, #b42318)' : undefined }}>{late ? `${d.late_count} late` : 'On time'}</strong>
      <p style={{ margin: 0 }}>{d.sentence}</p>
      <p className="muted" style={{ margin: 0 }}>
        Limits: {d.limits.approval_days} days to approve, {d.limits.repayment_days} days to pay back once approved.
        {' '}Owed to staff now {m(d.owed_to_staff)}{d.owed_late > 0 ? `, ${m(d.owed_late)} of it late` : ''}.
      </p>
      {!!d.by_approver.length && (
        <div>
          <span className="muted">By approver</span>
          <ul className="small" style={{ margin: 0, paddingLeft: 18 }}>
            {d.by_approver.slice(0, 5).map((a) => (
              <li key={`${a.approver}-${a.stage}`}>{a.approver}: {a.count} {stageName(a.stage)}, {m(a.amount)}, oldest {a.oldest_days} days</li>
            ))}
          </ul>
        </div>
      )}
      {!!d.by_employee.length && (
        <div>
          <span className="muted">By employee</span>
          <ul className="small" style={{ margin: 0, paddingLeft: 18 }}>
            {d.by_employee.slice(0, 5).map((e) => (
              <li key={e.employee}>{e.employee}: {e.count} {e.count === 1 ? 'claim' : 'claims'}, {m(e.amount)}, oldest {e.oldest_days} days</li>
            ))}
          </ul>
        </div>
      )}
    </section>
  );
}
