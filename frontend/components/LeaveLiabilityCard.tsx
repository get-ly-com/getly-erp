import NewTag from '@/components/NewTag';
import { useEffect, useState } from 'react';
import { rpc } from '@/lib/db';
import { compactMoney } from '@/lib/format';

// Leave liability (migration 6030): untaken paid leave as money owed, by department, with the people to look at.
// Owners and admins (and accountants when payroll is open to them); for anyone else, or before 6030 is applied, nothing is drawn.

type Person = { employee_id: string; name: string; department: string; days: number; value: number | null; year_end?: string };
type Liability = {
  currency: string; sentence: string; people: number; total_days: number; total_value: number; total_oncost: number;
  total_with_oncost: number; no_pay_rate: number; change: number; change_pct: number | null; end_of_service: number;
  last_month: { basis: 'saved' | 'estimate'; value: number };
  departments: { name: string; people: number; days: number; value: number; last_month_value: number }[];
  threshold_days: number; over_threshold_count: number; over_threshold: Person[];
  carry_over_at_risk: { people: number; days: number; value: number; list: Person[] };
};

export default function LeaveLiabilityCard({ tenant }: { tenant: string }) {
  const [d, setD] = useState<Liability | null>(null);

  useEffect(() => {
    let live = true;
    setD(null);
    rpc<Liability>('hr', 'leave_liability').then((x) => live && setD(x)).catch(() => live && setD(null));
    return () => { live = false; };
  }, [tenant]);

  if (!d || d.people === 0) return null;
  const m = (v: number | null) => compactMoney(Number(v) || 0, d.currency);
  const up = d.change > 0;
  const risk = d.carry_over_at_risk;

  return (
    <section className="card stack" id="leave-liability" aria-label="Leave liability">
      <span><NewTag /><span className="muted">Leave liability</span></span>
      <strong style={{ fontSize: 28 }}>{m(d.total_value)}</strong>
      <span className="muted" style={{ margin: 0 }}>
        {Number(d.total_days)} unused paid days across {d.people} {d.people === 1 ? 'person' : 'people'}
        {d.total_oncost > 0 ? ` · ${m(d.total_with_oncost)} with employer contributions` : ''}
      </span>
      <p style={{ margin: 0, color: up ? 'var(--warn, #b54708)' : undefined }}>
        {d.change === 0 ? 'No change' : `${up ? 'Up' : 'Down'} ${m(Math.abs(d.change))}${d.change_pct != null ? ` (${Math.abs(d.change_pct)}%)` : ''}`} since the end of last month
        {d.last_month.basis === 'estimate' ? ' (estimated, no saved figure yet)' : ''}
      </p>
      {!!d.departments.length && (
        <ul style={{ margin: 0, paddingLeft: 18 }}>
          {d.departments.slice(0, 5).map((x) => (
            <li key={x.name}>{x.name}: {m(x.value)} ({Number(x.days)} days{x.value !== x.last_month_value ? `, ${x.value > x.last_month_value ? 'up' : 'down'} ${m(Math.abs(x.value - x.last_month_value))}` : ''})</li>
          ))}
        </ul>
      )}
      {d.over_threshold_count > 0 && (
        <p style={{ margin: 0 }}>
          {d.over_threshold_count} {d.over_threshold_count === 1 ? 'person holds' : 'people hold'} more than {Number(d.threshold_days)} days:{' '}
          {d.over_threshold.slice(0, 3).map((p) => `${p.name} (${Number(p.days)} days)`).join(', ')}
        </p>
      )}
      {risk.people > 0 && (
        <p style={{ margin: 0, color: 'var(--danger, #b42318)' }}>
          {risk.people} {risk.people === 1 ? 'person is' : 'people are'} about to lose {Number(risk.days)} days ({m(risk.value)}) at year end:{' '}
          {risk.list.slice(0, 3).map((p) => `${p.name} (${Number(p.days)})`).join(', ')}
        </p>
      )}
      {d.no_pay_rate > 0 && <p className="muted" style={{ margin: 0 }}>{d.no_pay_rate} {d.no_pay_rate === 1 ? 'person has' : 'people have'} no pay on file and {d.no_pay_rate === 1 ? 'is' : 'are'} not valued.</p>}
      {d.end_of_service > 0 && <p className="muted" style={{ margin: 0 }}>End of service built up so far (separate): {m(d.end_of_service)}</p>}
    </section>
  );
}
