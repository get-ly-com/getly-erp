import NewTag from '@/components/NewTag';
import Link from 'next/link';
import { useEffect, useState } from 'react';
import { rpc } from '@/lib/db';
import { formatDate } from '@/lib/api';

// Probation end reminder (migration 6670): staff whose probation ends within 30 days, or ended with no confirm/extend decision.
// Owners and admins only; for anyone else, when nothing is due, or before 6670 is applied, nothing is drawn.

type Person = {
  employee_id: string; name: string; job_title: string | null; probation_end: string; days_left: number;
  status: 'ending_soon' | 'overdue'; basis: 'recorded' | 'hire_date_default';
};
type Reminder = { default_months: number; ending_soon: number; overdue: number; sentence: string; people: Person[] };

const when = (p: Person) => {
  const d = Math.abs(p.days_left);
  if (p.status === 'overdue') return `Ended ${d} day${d === 1 ? '' : 's'} ago`;
  return p.days_left === 0 ? 'Ends today' : `Ends in ${d} day${d === 1 ? '' : 's'}`;
};

export default function ProbationEndReminder({ tenant }: { tenant?: string }) {
  const [r, setR] = useState<Reminder | null>(null);

  useEffect(() => {
    let live = true;
    setR(null);
    rpc<Reminder>('hr', 'probation_end_reminder').then((d) => live && setR(d)).catch(() => live && setR(null));
    return () => { live = false; };
  }, [tenant]);

  if (!r || r.ending_soon + r.overdue === 0) return null;

  return (
    <section className="card stack" id="probation" aria-label="Probation end reminder">
      <span><NewTag /><span className="muted">Probation end reminder</span></span>
      <p style={{ margin: 0 }}>{r.sentence}</p>
      <table>
        <tbody>
          {r.people.map((p) => (
            <tr key={p.employee_id}>
              <td className={p.status === 'overdue' ? 'late' : ''} style={{ width: 150 }}>
                {when(p)}{p.status === 'overdue' && <span className="sr-only"> (needs a decision)</span>}
              </td>
              <td className="wrap">
                <Link href={`/dashboard/hr/employee/${p.employee_id}`}>{p.name}</Link>
                {p.job_title ? <span className="muted"> · {p.job_title}</span> : null}
              </td>
              <td className="muted">
                {formatDate(p.probation_end)}{p.basis === 'hire_date_default' ? ` (hire date + ${r.default_months} months)` : ''}
              </td>
            </tr>
          ))}
        </tbody>
      </table>
      <p className="muted" style={{ margin: 0 }}>
        To decide, open the person and use Change probation: clear the date to confirm them, or set a later date to extend.
      </p>
    </section>
  );
}
