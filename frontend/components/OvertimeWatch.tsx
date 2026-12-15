import NewTag from '@/components/NewTag';
import Link from 'next/link';
import { useEffect, useState } from 'react';
import { rpc } from '@/lib/db';
import { compactMoney } from '@/lib/format';

// Overtime cost watch (migration 6230): overtime pay by team and week against the cost of one more person, and the people
// who worked over the legal weekly hours limit. Owners and admins only (it shows pay); hides until 6230 is applied, when the
// caller isn't allowed to see it, or when there is no overtime to show.

type Verdict = 'hire_cheaper' | 'watch' | 'ok' | 'no_data';
type Week = { week_start: string; cost: number; hours: number; people: number; estimated: boolean };
type Team = {
  key: string; department: string; headcount: number; verdict: Verdict; weeks: Week[];
  last4_cost: number; avg_week_cost: number; month_equivalent: number; hire_cost_month: number | null; hire_cost_week: number | null;
  cost_basis: 'team_payroll' | 'pay_rates' | 'company_payroll' | null; weeks_over_hire: number; pct_of_hire: number | null;
  unpriced_hours: number; estimated: boolean; sentence: string;
};
type Person = {
  employee_id: string; name: string; department: string; weeks_over: number; max_week_hours: number; latest_week: string | null;
  overtime_hours_4w: number; over_monthly_cap: boolean;
};
type Result = {
  currency: string; teams: Team[]; over_cap: Person[];
  cap: { weekly_hours: number; monthly_overtime_hours: number | null; source: 'country_pack' | 'default'; country: string | null };
  summary: { teams_with_overtime: number; hire_cheaper: number; watch: number; last4_cost: number; people_over_cap: number; people_over_cap_repeat: number };
};

const LABEL: Record<Verdict, string> = { hire_cheaper: 'A hire is cheaper', watch: 'Watch', ok: 'Fine', no_data: 'No pay data' };
const BASIS = { team_payroll: 'team payroll', pay_rates: 'pay rates', company_payroll: 'company average' } as const;

function Bars({ weeks, hireWeek, label }: { weeks: Week[]; hireWeek: number | null; label: string }) {
  const top = Math.max(1, hireWeek ?? 0, ...weeks.map((w) => w.cost));
  const h = 36;
  return (
    <svg width={weeks.length * 12} height={h} role="img" aria-label={label} style={{ display: 'block' }}>
      {weeks.map((w, i) => {
        const bar = Math.max(w.cost > 0 ? 1 : 0, Math.round((w.cost / top) * h));
        return <rect key={w.week_start} x={i * 12} y={h - bar} width={9} height={bar} rx={1}
          fill={hireWeek != null && w.cost >= hireWeek ? 'var(--danger, #b42318)' : 'var(--muted, #667085)'} opacity={w.estimated ? 0.55 : 1} />;
      })}
      {hireWeek != null && <line x1={0} x2={weeks.length * 12} y1={h - Math.round((hireWeek / top) * h)} y2={h - Math.round((hireWeek / top) * h)}
        stroke="var(--ok, #067647)" strokeDasharray="3 2" />}
    </svg>
  );
}

export default function OvertimeWatch() {
  const [v, setV] = useState<Result | null>(null);
  const [all, setAll] = useState(false);
  useEffect(() => { rpc<Result>('hr', 'overtime_watch').then(setV).catch(() => setV(null)); }, []);
  if (!v || (v.summary.teams_with_overtime === 0 && v.over_cap.length === 0)) return null;

  const s = v.summary;
  const m = (x: number | null) => compactMoney(Number(x) || 0, v.currency);
  const rows = all ? v.teams : v.teams.filter((t) => t.verdict !== 'ok');
  const day = (d: string) => new Date(`${d}T00:00:00`).toLocaleDateString(undefined, { day: 'numeric', month: 'short' });

  return (
    <section className="card" id="overtime-watch">
      <h3 style={{ marginTop: 0 }}><NewTag />Overtime cost watch</h3>
      <p className="muted" style={{ marginTop: 0 }}>
        Overtime pay by team over the last 8 weeks, against the cost of one more person at the team&apos;s average pay.
        Bars are weeks (oldest first); the dashed line is one week of a new hire; lighter bars are estimated from the clock, not yet paid through payroll.
      </p>
      <p className="small">
        <b className={s.hire_cheaper > 0 ? 'text-danger' : ''}>{s.hire_cheaper}</b> where a hire is cheaper · <b>{s.watch}</b> to watch ·{' '}
        {m(s.last4_cost)} overtime in the last 4 weeks · <b className={s.people_over_cap > 0 ? 'text-danger' : ''}>{s.people_over_cap}</b> over the weekly hours limit
      </p>
      {rows.length === 0 ? (
        <p className="muted">No team&apos;s overtime is close to the cost of a hire right now.</p>
      ) : (
        <div className="table-wrap"><table>
          <thead><tr><th>Team</th><th>Weeks</th><th className="num">Overtime a week</th><th className="num">One more person</th><th>Verdict</th></tr></thead>
          <tbody>{rows.map((t) => (
            <tr key={t.key}>
              <td className="wrap">{t.department}<span className="muted small"> · {t.headcount} {t.headcount === 1 ? 'person' : 'people'}</span></td>
              <td><Bars weeks={t.weeks} hireWeek={t.hire_cost_week} label={`Weekly overtime pay for ${t.department}, last 8 weeks`} /></td>
              <td className="num">{m(t.avg_week_cost)}<div className="muted small">{m(t.month_equivalent)} a month{t.estimated ? ', partly estimated' : ''}</div></td>
              <td className="num">{t.hire_cost_month != null ? m(t.hire_cost_month) : '—'}<span className="muted small"> a month</span>
                {t.cost_basis && <div className="muted small">{BASIS[t.cost_basis]}</div>}</td>
              <td className="wrap small"><b className={t.verdict === 'hire_cheaper' ? 'text-danger' : ''}>{LABEL[t.verdict]}</b>
                <div className="muted">{t.sentence}</div>
                {t.unpriced_hours > 0 && <div className="muted">{Math.round(t.unpriced_hours)} overtime hours have no pay rate set and are not priced.</div>}</td>
            </tr>
          ))}</tbody>
        </table></div>
      )}
      {s.teams_with_overtime > rows.length && (
        <p><button type="button" className="button ghost" onClick={() => setAll(!all)}>{all ? 'Show only teams to act on' : `Show every team with overtime (${s.teams_with_overtime})`}</button></p>
      )}
      <h4 style={{ marginBottom: 4 }}>Over the weekly hours limit</h4>
      <p className="muted small" style={{ marginTop: 0 }}>
        Limit used: {v.cap.weekly_hours} hours a week
        {v.cap.source === 'country_pack' ? ` (from the ${v.cap.country} country pack)` : ' (default, the country pack has no overtime limit for this company)'}
        {v.cap.monthly_overtime_hours != null ? `, and ${v.cap.monthly_overtime_hours} overtime hours in 4 weeks` : ''}. Last 4 weeks.
      </p>
      {v.over_cap.length === 0 ? (
        <p className="muted">Nobody worked over the limit in the last 4 weeks.</p>
      ) : (
        <div className="table-wrap"><table>
          <thead><tr><th>Person</th><th>Team</th><th className="num">Weeks over</th><th className="num">Longest week</th><th className="num">Overtime, 4 weeks</th></tr></thead>
          <tbody>{v.over_cap.slice(0, 10).map((p) => (
            <tr key={p.employee_id}>
              <td className="wrap"><Link href={`/dashboard/hr/employee/${p.employee_id}`}>{p.name}</Link></td>
              <td className="wrap">{p.department}</td>
              <td className="num"><b className={p.weeks_over >= 2 ? 'text-danger' : ''}>{p.weeks_over}</b> of 4{p.latest_week ? <span className="muted small"> · last week of {day(p.latest_week)}</span> : null}</td>
              <td className="num">{p.max_week_hours} h</td>
              <td className="num">{p.overtime_hours_4w} h{p.over_monthly_cap ? <span className="text-danger small"> over limit</span> : null}</td>
            </tr>
          ))}</tbody>
        </table></div>
      )}
      {v.over_cap.length > 10 && <p className="muted small">And {v.over_cap.length - 10} more.</p>}
    </section>
  );
}
