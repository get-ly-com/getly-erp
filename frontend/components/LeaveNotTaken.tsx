import { useEffect, useState } from 'react';
import { rpc } from '@/lib/db';
import { formatDate } from '@/lib/api';

// Leave not taken (migration 7250): staff with no leave for 6+ months, a burnout and control risk.
// Owners and admins only; for anyone else, or before 7250 is applied, nothing is drawn.

type Person = {
  id: string; name: string; job_title: string | null; department: string; level: 'high' | 'watch';
  last_leave: string | null; days_without_leave: number | null; control_role: boolean; booked_from: string | null; reasons: string[];
};
type Result = { people: Person[]; summary: { flagged: number; high: number; control: number; over_year: number; booked: number } };

export default function LeaveNotTaken({ tenant }: { tenant: string }) {
  const [d, setD] = useState<Result | null>(null);

  useEffect(() => {
    let live = true;
    setD(null);
    rpc<Result>('hr', 'lnt7250_leave_not_taken').then((x) => live && setD(x)).catch(() => live && setD(null));
    return () => { live = false; };
  }, [tenant]);

  if (!d || !d.summary || d.summary.flagged === 0) return null;
  const s = d.summary;

  return (
    <section className="card stack" id="leave-not-taken" aria-label="Leave not taken">
      <span className="muted">Leave not taken</span>
      <strong style={{ fontSize: 28 }}>{s.flagged} {s.flagged === 1 ? 'person' : 'people'}</strong>
      <span className="muted" style={{ margin: 0 }}>
        No leave in 6 months or more · {s.over_year} over a year · {s.control} in roles that handle money or stock · {s.booked} with leave booked
      </span>
      {s.high > 0 && (
        <p style={{ margin: 0, color: 'var(--danger, #b42318)' }}>
          {s.high} need a break or cover soon. Someone who never takes leave is never covered, so their work is never checked by anyone else.
        </p>
      )}
      <ul style={{ margin: 0, paddingLeft: 18 }}>
        {d.people.slice(0, 6).map((p) => (
          <li key={p.id}>
            <strong>{p.name || 'Unnamed'}</strong>{p.job_title ? `, ${p.job_title}` : ''} ({p.department})
            {p.level === 'high' ? ' · high' : ''}: {p.reasons.join('; ')}
            {p.last_leave ? ` (last leave ended ${formatDate(p.last_leave)})` : ''}
          </li>
        ))}
      </ul>
    </section>
  );
}
