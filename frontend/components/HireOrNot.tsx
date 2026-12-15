import NewTag from '@/components/NewTag';
import { useEffect, useState } from 'react';
import { rpc } from '@/lib/db';
import { compactMoney } from '@/lib/format';

// Hire-or-Not (migration 5720): per team (department and role), what overtime and declined work cost a month against one
// more person, with the break-even. Owners and admins only (it shows pay); hides until 5720 is applied or when the
// caller isn't allowed to see it.

type Verdict = 'hire' | 'not_yet' | 'overstaffed' | 'no_data';
type Team = {
  key: string; department: string; role: string; headcount: number; verdict: Verdict;
  hire_cost_month: number | null; cost_basis: 'team_payroll' | 'pay_rates' | 'company_payroll' | null;
  overtime_hours_month: number; overtime_cost_month: number; jobs_late: number; jobs_declined: number;
  lost_work_month: number; pressure_month: number; pressure_pct: number | null; sentence: string;
  breakeven: { gap_month: number; extra_overtime_hours_month: number; saving_month: number } | null;
};
type Result = {
  currency: string; teams: Team[];
  summary: { teams: number; hire: number; overstaffed: number; not_yet: number; no_data: number };
};

const LABEL: Record<Verdict, string> = { hire: 'Hire', not_yet: 'Not yet', overstaffed: 'Overstaffed', no_data: 'No pay data' };
const CLASS: Record<Verdict, string> = { hire: 'text-danger', not_yet: '', overstaffed: '', no_data: 'muted' };
const BASIS = { team_payroll: 'from the team’s payroll', pay_rates: 'from pay rates', company_payroll: 'company average' } as const;

export default function HireOrNot() {
  const [v, setV] = useState<Result | null>(null);
  const [all, setAll] = useState(false);
  useEffect(() => { rpc<Result>('hr', 'hire_or_not').then(setV).catch(() => setV(null)); }, []);
  if (!v || v.summary.teams === 0) return null;

  const s = v.summary;
  const m = (x: number | null) => compactMoney(Number(x) || 0, v.currency);
  const rows = all ? v.teams : v.teams.filter((t) => t.verdict === 'hire' || t.verdict === 'overstaffed' || t.pressure_month > 0);

  return (
    <section className="card" id="hire-or-not">
      <h3 style={{ marginTop: 0 }}><NewTag />Hire or not</h3>
      <p className="muted" style={{ marginTop: 0 }}>
        For each team: what overtime and declined work cost a month over the last 3 months, against the full cost of one more person.
        Hiring pays when the first is bigger than the second, month after month.
      </p>
      <p className="small">
        <b className={s.hire > 0 ? 'text-danger' : ''}>{s.hire}</b> to hire · <b>{s.not_yet}</b> not yet · <b>{s.overstaffed}</b> overstaffed · {s.teams} teams checked
      </p>
      {rows.length === 0 ? (
        <p className="muted">No team has overtime or lost work worth a hire right now.</p>
      ) : (
        <div className="table-wrap"><table>
          <thead><tr>
            <th>Team</th><th>Verdict</th><th className="num">Overtime + lost work</th><th className="num">One more person</th><th>Why</th>
          </tr></thead>
          <tbody>{rows.map((t) => (
            <tr key={t.key}>
              <td className="wrap">{t.role}<span className="muted small"> · {t.department} · {t.headcount} {t.headcount === 1 ? 'person' : 'people'}</span></td>
              <td><b className={CLASS[t.verdict]}>{LABEL[t.verdict]}</b></td>
              <td className="num">{m(t.pressure_month)}<span className="muted small"> a month{t.pressure_pct != null ? ` (${t.pressure_pct}%)` : ''}</span></td>
              <td className="num">{t.hire_cost_month != null ? m(t.hire_cost_month) : '—'}
                {t.cost_basis && <div className="muted small">{BASIS[t.cost_basis]}</div>}</td>
              <td className="wrap small">
                {t.sentence}
                <div className="muted">
                  {Math.round(t.overtime_hours_month)} overtime hours a month · {Math.round(t.jobs_late)} late and {Math.round(t.jobs_declined)} declined jobs in 3 months
                </div>
              </td>
            </tr>
          ))}</tbody>
        </table></div>
      )}
      <p><button type="button" className="button ghost" onClick={() => setAll(!all)}>{all ? 'Show only teams under pressure' : `Show every team (${s.teams})`}</button></p>
    </section>
  );
}
