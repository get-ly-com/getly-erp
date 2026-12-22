import NewTag from '@/components/NewTag';
import Link from 'next/link';
import { useEffect, useState } from 'react';
import { money } from '@/lib/api';
import { rpc } from '@/lib/db';

// Rep scoreboard (5940): per salesperson (the deal owner), what they won in the last 90 days, margin, open pipeline, win rate and
// average deal, and this month's wins against their own target (set on the Forecast page) and against today's pace. Rules only.
// Owners, admins and accountants only; hides itself until 5940 is applied or when the person may not see it.

type Status = 'ahead' | 'on_pace' | 'behind' | 'no_target';
type Rep = {
  user_id: string | null; email: string | null; won_deals: number; lost_deals: number; revenue: number; avg_deal: number | null;
  win_rate_pct: number | null; decided: number; open_deals: number; open_value: number; open_weighted: number;
  month_won: number; month_target: number | null; pace: number | null; pct_of_target: number | null; pct_of_pace: number | null;
  status: Status; pipeline_short: boolean; margin_pct: number | null; profit: number | null; costed_deals: number;
};
type Board = {
  day_of_month: number; days_in_month: number; window_days: number;
  totals: { reps: number; revenue: number; won_deals: number; lost_deals: number; open_value: number; behind: number };
  reps: Rep[];
};

const STATUS_LABEL: Record<Status, string> = { ahead: 'Ahead of pace', on_pace: 'On pace', behind: 'Behind pace', no_target: 'No target' };
const MIN_DECIDED = 5;

const nameOf = (r: Rep) => (r.user_id ? r.email || 'Former member' : 'Unassigned');

export default function RepScoreboard() {
  const [b, setB] = useState<Board | null>(null);
  useEffect(() => { rpc<Board>('analytics', 'rep_scoreboard').then(setB).catch(() => setB(null)); }, []);
  if (!b || b.reps.length === 0) return null;

  const t = b.totals;
  return (
    <section className="card" id="rep-scoreboard" aria-labelledby="rep-scoreboard-title">
      <h2 id="rep-scoreboard-title" style={{ marginTop: 0 }}><NewTag />How each salesperson is doing</h2>
      <p className="muted" style={{ marginTop: 0 }}>
        Deals won in the last {b.window_days} days by the person who owns them, with this month&apos;s wins against each person&apos;s own
        target. Set targets on the <Link href="/dashboard/crm/sales-targets?tab=set">Sales targets page</Link>.
      </p>
      <p className="small">
        <b>{money(t.revenue)}</b> won · <b>{t.won_deals}</b> won, <b>{t.lost_deals}</b> lost · <b>{money(t.open_value)}</b> open pipeline ·{' '}
        <b className={t.behind > 0 ? 'text-danger' : ''}>{t.behind}</b> behind this month&apos;s pace
      </p>
      <div className="table-wrap"><table>
        <thead><tr>
          <th>Salesperson</th><th className="num">Won ({b.window_days} days)</th><th className="num">Average deal</th>
          <th className="num">Win rate</th><th className="num">Margin</th><th className="num">Open pipeline</th><th>This month</th>
        </tr></thead>
        <tbody>{b.reps.map((r) => (
          <tr key={r.user_id || 'unassigned'}>
            <td><b>{nameOf(r)}</b></td>
            <td className="num">{money(r.revenue)}<div className="muted small">{r.won_deals} deal{r.won_deals === 1 ? '' : 's'}</div></td>
            <td className="num">{r.avg_deal === null ? <span className="muted">-</span> : money(r.avg_deal)}</td>
            <td className="num">
              {r.win_rate_pct === null ? <span className="muted">-</span> : (
                <span title={`${r.won_deals} won, ${r.lost_deals} lost`}>{r.win_rate_pct}%{r.decided < MIN_DECIDED ? '*' : ''}</span>
              )}
            </td>
            <td className="num">
              {r.margin_pct === null ? <span className="muted">-</span> : (
                <span title={`Costed from ${r.costed_deals} of ${r.won_deals} won deals. Profit ${money(r.profit ?? 0)}`}>{r.margin_pct}%{r.costed_deals < r.won_deals ? '*' : ''}</span>
              )}
            </td>
            <td className="num">{money(r.open_value)}<div className="muted small">{r.open_deals} open, {money(r.open_weighted)} weighted</div></td>
            <td>
              {r.status === 'no_target' ? (
                <span>{money(r.month_won)} <span className="muted small">no target set</span></span>
              ) : (
                <>
                  <span>{money(r.month_won)} of {money(r.month_target ?? 0)} <span className="muted small">({r.pct_of_target}%)</span></span>
                  <div className="small">
                    <span className={`badge ${r.status === 'behind' ? 'failed' : r.status === 'on_pace' ? 'pending' : 'paid'}`}>{STATUS_LABEL[r.status]}</span>
                    {r.pipeline_short && <span className="muted"> · open pipeline is less than the gap</span>}
                  </div>
                </>
              )}
            </td>
          </tr>
        ))}</tbody>
      </table></div>
      <p className="muted small">
        Win rate is won divided by won plus lost; * means fewer than {MIN_DECIDED} deals were decided, so it is a small sample. Margin comes from
        each won deal&apos;s accepted or sent quote, using stock cost for the lines that have one; * means some won deals could not be costed.
        Pace is the target times the day of the month ({b.day_of_month} of {b.days_in_month}) over the days in the month; behind means under 70% of it.
        Deals with no owner are shown as Unassigned.
      </p>
    </section>
  );
}
