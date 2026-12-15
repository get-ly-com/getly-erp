import { useEffect, useState } from 'react';
import { rpc } from '@/lib/db';
import { compactMoney } from '@/lib/format';

// Overtime spike (migration 6840): staff and departments whose overtime in the last 4 weeks jumped well above their own normal
// (the 12 weeks before), with the extra cost. Payroll people only (it shows pay); hides until 6840 is applied, when the caller
// isn't allowed to see it, or when nothing has spiked.

type Person = {
  employee_id: string; name: string; job_title: string | null; department: string;
  recent_hours_week: number; normal_hours_week: number; times_normal: number | null; extra_cost_4w: number; estimated: boolean;
};
type Dept = {
  key: string; department: string; people: number; people_spiking: number;
  recent_hours_week: number; normal_hours_week: number; times_normal: number | null; extra_cost_4w: number; sentence: string;
};
type Result = {
  currency: string; people: Person[]; departments: Dept[];
  rule: { ratio: number; min_recent_hours_week: number; min_extra_hours_week: number; min_history_weeks: number };
  summary: { people_checked: number; too_new: number; people_spiking: number; departments_spiking: number; extra_cost_4w: number };
};

const SHOWN = 8;

export default function OvertimeSpike() {
  const [v, setV] = useState<Result | null>(null);
  const [all, setAll] = useState(false);
  useEffect(() => {
    let live = true;
    rpc<Result>('hr', 'ot6840_overtime_spike').then((d) => live && setV(d)).catch(() => live && setV(null));
    return () => { live = false; };
  }, []);
  if (!v || (v.summary.people_spiking === 0 && v.summary.departments_spiking === 0)) return null;

  const s = v.summary;
  const m = (x: number) => compactMoney(Number(x) || 0, v.currency);
  const times = (t: number | null) => (t == null ? 'none before' : `${t}x`);
  const people = all ? v.people : v.people.slice(0, SHOWN);

  return (
    <section className="card stack" id="overtime-spike" aria-labelledby="overtime-spike-title">
      <h3 id="overtime-spike-title" style={{ marginTop: 0 }}>Overtime spike</h3>
      <p style={{ margin: 0 }}>
        {s.people_spiking} {s.people_spiking === 1 ? 'person' : 'people'}
        {s.departments_spiking > 0 ? ` and ${s.departments_spiking} ${s.departments_spiking === 1 ? 'department' : 'departments'}` : ''}
        {' '}worked far more overtime in the last 4 weeks than their own normal. Extra cost about <strong>{m(s.extra_cost_4w)}</strong>.
      </p>
      {v.departments.length > 0 && (
        <ul style={{ margin: 0, paddingLeft: 18 }}>
          {v.departments.map((d) => <li key={d.key}>{d.sentence}</li>)}
        </ul>
      )}
      {v.people.length > 0 && (
        <div className="table-wrap">
          <table>
            <thead>
              <tr><th scope="col">Person</th><th scope="col">Department</th><th scope="col">Hours a week, last 4 weeks</th>
                <th scope="col">Normal</th><th scope="col">Jump</th><th scope="col">Extra cost</th></tr>
            </thead>
            <tbody>
              {people.map((p) => (
                <tr key={p.employee_id}>
                  <td>{p.name}{p.job_title ? <span className="muted"> · {p.job_title}</span> : null}</td>
                  <td>{p.department}</td>
                  <td>{p.recent_hours_week}{p.estimated ? <span className="muted" title="Partly estimated from clock hours or overtime requests"> (est.)</span> : null}</td>
                  <td>{p.normal_hours_week}</td>
                  <td>{times(p.times_normal)}</td>
                  <td>{m(p.extra_cost_4w)}</td>
                </tr>
              ))}
            </tbody>
          </table>
        </div>
      )}
      {v.people.length > SHOWN && (
        <button type="button" className="link" onClick={() => setAll(!all)}>{all ? 'Show fewer' : `Show all ${v.people.length}`}</button>
      )}
      <p className="muted" style={{ margin: 0 }}>
        Normal is each person&apos;s own average over the 12 weeks before. A spike is at least {v.rule.min_recent_hours_week} hours a week,
        {' '}{v.rule.ratio} times normal and {v.rule.min_extra_hours_week} hours above it. {s.too_new > 0 ? `${s.too_new} with under ${v.rule.min_history_weeks} weeks of history not checked.` : ''}
      </p>
    </section>
  );
}
