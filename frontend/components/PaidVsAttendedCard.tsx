import { useEffect, useState } from 'react';
import { rpc } from '@/lib/db';
import { compactMoney } from '@/lib/format';

// Paid vs Attended (migration 6890): working days paid in the latest pay run against attendance, and the money paid for
// days with no attendance and no approved leave. People who can run payroll only; for anyone else, or before 6890 is applied,
// nothing is drawn.

type Person = {
  employee_id: string; name: string; pay_type: string; day_rate: number | null; paid_days: number; attended: number;
  paid_leave: number; unpaid_leave: number; missing: number; missing_pay: number; missing_dates: string[]; flagged: boolean;
};
type Result = {
  currency: string; tracked: boolean; sentence: string; flagged: number; money: number; days: number; no_attendance: number;
  checked: number; min_days: number;
  run: { id: string; run_number: number; period_start: string; period_end: string; status: string; judged_to: string } | null;
  people: Person[];
};

const SHOWN = 8;

export default function PaidVsAttendedCard() {
  const [r, setR] = useState<Result | null>(null);

  useEffect(() => {
    let live = true;
    rpc<Result>('hr', 'pa6890_paid_vs_attended').then((d) => live && setR(d)).catch(() => live && setR(null));
    return () => { live = false; };
  }, []);

  if (!r || !r.run || !r.tracked) return null;
  const m = (v: number) => compactMoney(Number(v) || 0, r.currency);
  const day = (d: string) => new Date(`${d}T00:00:00`).toLocaleDateString(undefined, { day: 'numeric', month: 'short' });

  return (
    <section className="card stack" id="paid-vs-attended" aria-label="Paid vs attended">
      <span className="muted">Paid vs attended · pay run {r.run.run_number} ({day(r.run.period_start)} to {day(r.run.period_end)})</span>
      <strong style={{ fontSize: 28, color: r.flagged ? 'var(--danger, #b42318)' : undefined }}>
        {r.flagged ? m(r.money) : 'All matched'}
      </strong>
      <p style={{ margin: 0 }}>{r.sentence}</p>
      {!!r.people.length && (
        <table className="table">
          <thead>
            <tr><th>Person</th><th>Paid days</th><th>Attended</th><th>Paid leave</th><th>Not attended</th><th>Paid for those</th></tr>
          </thead>
          <tbody>
            {r.people.slice(0, SHOWN).map((p) => (
              <tr key={p.employee_id}>
                <td>{p.name}</td>
                <td>{p.paid_days}</td>
                <td>{p.attended}</td>
                <td>{p.paid_leave}</td>
                <td title={p.missing_dates.map(day).join(', ')} style={{ color: p.flagged ? 'var(--danger, #b42318)' : undefined }}>
                  {p.missing}
                </td>
                <td>{m(p.missing_pay)}</td>
              </tr>
            ))}
          </tbody>
        </table>
      )}
      <p className="muted" style={{ margin: 0 }}>
        Working days up to {day(r.run.judged_to)}, weekends and holidays left out. Flagged from {r.min_days} days; one missed
        clock-in is shown but not flagged.{r.people.length > SHOWN ? ` ${r.people.length - SHOWN} more not shown.` : ''}
      </p>
    </section>
  );
}
