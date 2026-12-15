import NewTag from '@/components/NewTag';
import Link from 'next/link';
import { useEffect, useState } from 'react';
import { rpc } from '@/lib/db';

// Staff load balancer (5620): who is carrying too much (hours, days in a row, overtime, no leave) and who could take
// some of it. Rules on attendance, rota, overtime and leave already in HR. Owners and admins only; hides until 5620 is
// applied or when the caller isn't allowed to see it.

type Candidate = { id: string; name: string; job_title: string | null; spare_hours: number; same_title: boolean };
type Person = {
  id: string; name: string; job_title: string | null; score: number; level: 'overloaded' | 'stretched' | 'fine';
  week_hours: number; next_week_planned: number; norm_hours: number; streak_days: number; overtime_28d: number;
  reasons: string[]; suggest: { move_hours: number; candidates: Candidate[] } | null;
};
type Load = { as_of: string; people: Person[]; summary: { scored: number; overloaded: number; stretched: number; no_cover: number } };

const LEVEL_LABEL = { overloaded: 'Overloaded', stretched: 'Stretched', fine: 'Fine' } as const;
const LEVEL_CLASS = { overloaded: 'text-danger', stretched: '', fine: 'muted' } as const;

export default function StaffLoad() {
  const [v, setV] = useState<Load | null>(null);
  const [all, setAll] = useState(false);
  useEffect(() => { rpc<Load>('hr', 'staff_load').then(setV).catch(() => setV(null)); }, []);
  if (!v || v.summary.scored === 0) return null;

  const s = v.summary;
  const rows = all ? v.people : v.people.filter((p) => p.level !== 'fine');

  return (
    <section className="card" id="staff-load">
      <h3 style={{ marginTop: 0 }}><NewTag />Staff load</h3>
      <p className="muted" style={{ marginTop: 0 }}>
        Hours, days in a row, overtime and leave over the last two weeks. A high score means burnout risk; below it we say who has room to help.
      </p>
      <p className="small">
        <b className={s.overloaded > 0 ? 'text-danger' : ''}>{s.overloaded}</b> overloaded · <b>{s.stretched}</b> stretched · {s.scored} people checked
        {s.no_cover > 0 && <> · <b className="text-danger">{s.no_cover}</b> with nobody to cover</>}
      </p>
      {rows.length === 0 ? (
        <p className="muted">Nobody is overloaded or stretched right now.</p>
      ) : (
        <div className="table-wrap"><table>
          <thead><tr><th>Person</th><th>Load</th><th className="num">Hours a week</th><th>Why</th><th>Could take work</th></tr></thead>
          <tbody>{rows.map((p) => (
            <tr key={p.id}>
              <td className="wrap"><Link href={`/dashboard/hr/employee/${p.id}`}>{p.name}</Link>{p.job_title && <span className="muted small"> · {p.job_title}</span>}</td>
              <td><b className={LEVEL_CLASS[p.level]}>{LEVEL_LABEL[p.level]}</b> <span className="muted small">{p.score}</span></td>
              <td className="num">{Math.round(Math.max(p.week_hours, p.next_week_planned))} <span className="muted small">of {p.norm_hours}</span></td>
              <td className="wrap small">{p.reasons.length ? p.reasons.join(' · ') : '—'}</td>
              <td className="wrap small">
                {p.suggest == null ? <span className="muted">—</span>
                  : p.suggest.candidates.length === 0 ? <span className="text-danger">Nobody has spare hours</span>
                  : p.suggest.candidates.map((c) => `${c.name} (${Math.round(c.spare_hours)}h spare${c.same_title ? ', same role' : ''})`).join(', ')}
                {p.suggest && p.suggest.move_hours > 0 && <div className="muted">Move about {Math.round(p.suggest.move_hours)} hours a week</div>}
              </td>
            </tr>
          ))}</tbody>
        </table></div>
      )}
      <p><button type="button" className="button ghost" onClick={() => setAll(!all)}>{all ? 'Show only people at risk' : `Show everyone (${s.scored})`}</button></p>
    </section>
  );
}
