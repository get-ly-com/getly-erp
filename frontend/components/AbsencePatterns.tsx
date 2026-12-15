import { useEffect, useState } from 'react';
import Link from 'next/link';
import { formatDate } from '@/lib/api';
import { rpc } from '@/lib/db';

// Absence patterns (migration 7090): short sick spells that often sit next to a weekend or public holiday.
// Owners, admins and HR managers only; for anyone else, or before 7090 is applied, nothing is drawn.

type Person = {
  employee_id: string; name: string; job_title: string | null; short_spells: number; near_break: number;
  near_weekend: number; near_holiday: number; days: number; pct: number; recent: string[] | null;
};
type Patterns = { expected_pct: number; short_spells: number; count: number; sentence: string; people: Person[] };

export default function AbsencePatterns({ tenant }: { tenant?: string }) {
  const [p, setP] = useState<Patterns | null>(null);

  useEffect(() => {
    let live = true;
    setP(null);
    rpc<Patterns>('hr', 'absence_patterns').then((d) => live && setP(d)).catch(() => live && setP(null));
    return () => { live = false; };
  }, [tenant]);

  if (!p || p.short_spells === 0) return null;

  return (
    <section className="card stack" id="absence-patterns" aria-label="Absence patterns">
      <h3 style={{ margin: 0 }}>Absence patterns</h3>
      <p style={{ margin: 0 }}>{p.sentence}</p>
      <p className="muted small" style={{ margin: 0 }}>
        Short sick spells (3 days or less) in the last 52 weeks that start the day after, or end the day before, a rest day or
        public holiday. This is a pattern to review, not a finding. Regular treatment, childcare, a disability or a long-term
        condition can all cause it, so start with a supportive conversation.
      </p>
      {p.people.length > 0 && (
        <div className="table-wrap">
          <table>
            <thead><tr><th>Person</th><th className="num">Next to a break</th><th className="num">Share</th><th>Latest</th></tr></thead>
            <tbody>
              {p.people.map((x) => (
                <tr key={x.employee_id}>
                  <td className="wrap">
                    <Link href={`/dashboard/hr/employee/${x.employee_id}`}>{x.name}</Link>
                    {x.job_title && <div className="muted small">{x.job_title}</div>}
                  </td>
                  <td className="num">
                    {x.near_break} of {x.short_spells}
                    <div className="muted small">
                      {[x.near_weekend ? `${x.near_weekend} weekend` : '', x.near_holiday ? `${x.near_holiday} holiday` : ''].filter(Boolean).join(', ')}
                    </div>
                  </td>
                  <td className="num">{Math.round(x.pct)}%</td>
                  <td className="muted small">{(x.recent || []).slice(0, 3).map((d) => formatDate(d)).join(', ')}</td>
                </tr>
              ))}
            </tbody>
          </table>
        </div>
      )}
    </section>
  );
}
