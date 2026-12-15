import Link from 'next/link';
import { useCallback, useEffect, useState } from 'react';
import AppShell from '@/components/AppShell';
import ErrorNotice from '@/components/ErrorNotice';
import EmptyState from '@/components/EmptyState';
import ProjectsNav from '@/components/ProjectsNav';
import { SkeletonTable } from '@/components/Skeleton';
import { rpc } from '@/lib/db';
import Segmented from '@/components/ui/Segmented';

export default function ResourcePlan() {
  return <AppShell><PlanApp /></AppShell>;
}

type Wk = { week: string; cap: number; booked: number; unplanned: number; free: number; confidence: string };
type Plan = {
  from: string; weeks: number; is_manager: boolean;
  availability: { user_id: string; name: string; weeks: Wk[] }[];
  forecast: { skill: string; week: string; demand: number; supply: number; people: number; short: number }[];
  gaps: { skill: string; strong: number; able: number; open_tasks: number; no_one_qualified: number; short_hours: number; level: 'gap' | 'thin' | 'ok'; why: string }[];
  bench: { user_id: string; name: string; cap: number; booked: number; free: number; booked_pct: number; idle_cost: number | null; skills: string[]; could_take: { id: string; title: string }[] }[];
  moves: { week: string; task_id: string; task: string; hours: number; from: string; to: string; why: string }[];
};
type Cost = {
  days: number;
  totals: { hours: number; billable_hours: number; cost: number; billable_cost: number; idle_cost: number; no_rate: number };
  people: { user_id: string; name: string; hours: number; billable_hours: number; billable_pct: number | null; rate: number | null; cost: number; non_billable_cost: number; idle_cost: number; used_pct: number | null }[];
};
type Tab = 'availability' | 'forecast' | 'gaps' | 'bench' | 'moves' | 'cost';

const wk = (v: string) => new Date(`${v}T00:00:00`).toLocaleDateString(undefined, { day: 'numeric', month: 'short' });
const money = (n: number | null | undefined) => (n == null ? '—' : Number(n).toLocaleString(undefined, { maximumFractionDigits: 0 }));

function PlanApp() {
  const [weeks, setWeeks] = useState(8);
  const [tab, setTab] = useState<Tab>('availability');
  const [plan, setPlan] = useState<Plan | null>(null);
  const [cost, setCost] = useState<Cost | null>(null);
  const [error, setError] = useState('');

  const load = useCallback(() => {
    rpc<Plan>('projects', 'rp_plan', { p_weeks: weeks }).then((d) => { setPlan(d); setError(''); }).catch((err) => setError(err.message));
  }, [weeks]);
  useEffect(() => { load(); }, [load]);
  useEffect(() => {
    if (tab !== 'cost' || cost) return;
    rpc<Cost>('projects', 'rp_cost', { p_days: 90 }).then(setCost).catch((err) => setError(err.message));
  }, [tab, cost]);

  const gapCount = plan?.gaps.filter((g) => g.level === 'gap').length || 0;
  const shortWeeks = plan?.forecast.filter((f) => f.short > 0).length || 0;
  const tabs = [
    { value: 'availability', label: 'Availability' }, { value: 'forecast', label: `Forecast${shortWeeks ? ` (${shortWeeks})` : ''}` },
    { value: 'gaps', label: `Skills gaps${gapCount ? ` (${gapCount})` : ''}` }, { value: 'bench', label: `Bench (${plan?.bench.length || 0})` },
    { value: 'moves', label: `Suggested moves (${plan?.moves.length || 0})` },
    ...(plan?.is_manager ? [{ value: 'cost', label: 'Cost' }] : [])
  ] as { value: Tab; label: string }[];

  return (
    <div className="stack">
      <ProjectsNav />
      <div className="page-head">
        <div>
          <h1>Resource plan</h1>
          <p className="muted">Who will be free, which skills will run short, who is waiting for work and how to even out the load. Uses tasks, <Link href="/dashboard/projects/resource-skills">skills</Link> and logged time.</p>
        </div>
        <Segmented label="How many weeks" size="sm" value={String(weeks)} onChange={(v) => setWeeks(Number(v))}
          options={[{ value: '4', label: '4 wks' }, { value: '8', label: '8 wks' }, { value: '12', label: '12 wks' }]} />
      </div>
      <ErrorNotice message={error} onRetry={load} />
      {!plan ? (error ? null : <SkeletonTable rows={5} columns={6} />) : (
        <>
          <Segmented label="Show" value={tab} onChange={setTab} options={tabs} />
          {tab === 'availability' && <Availability plan={plan} />}
          {tab === 'forecast' && <Forecast plan={plan} />}
          {tab === 'gaps' && <Gaps plan={plan} />}
          {tab === 'bench' && <Bench plan={plan} />}
          {tab === 'moves' && <Moves plan={plan} />}
          {tab === 'cost' && (cost ? <CostView cost={cost} /> : <SkeletonTable rows={4} columns={6} />)}
        </>
      )}
    </div>
  );
}

function Availability({ plan }: { plan: Plan }) {
  if (!plan.availability.length) return <div className="card"><EmptyState icon="inbox" title="No people yet" /></div>;
  const weeks = plan.availability[0].weeks.map((w) => w.week);
  return (
    <div className="card table-wrap">
      <table>
        <thead><tr><th scope="col">Person</th>{weeks.map((w) => <th scope="col" key={w} className="num">{wk(w)}</th>)}</tr></thead>
        <tbody>
          {plan.availability.map((p) => (
            <tr key={p.user_id}>
              <td className="wrap"><strong>{p.name}</strong></td>
              {p.weeks.map((w) => (
                <td key={w.week} className="num" title={`${w.cap}h working week − ${w.booked}h planned − ${w.unplanned}h usual unplanned work. Confidence ${w.confidence}.`}>
                  <strong>{w.free}h</strong> free<div className="muted small">{w.confidence} confidence</div>
                </td>
              ))}
            </tr>
          ))}
        </tbody>
      </table>
      <p className="muted small">Predicted free hours = working week − planned task hours − the hours they usually log on work with no task (last 8 weeks). The further ahead, the less sure: high for the next 2 weeks, medium to week 4, low after.</p>
    </div>
  );
}

function Forecast({ plan }: { plan: Plan }) {
  if (!plan.forecast.length) {
    return <div className="card"><EmptyState icon="inbox" title="No demand to forecast" line="Add skill needs to unassigned tasks, or add expected work on the Skills page." /></div>;
  }
  return (
    <div className="card table-wrap">
      <table>
        <thead><tr><th scope="col">Skill</th><th scope="col">Week of</th><th scope="col" className="num">Hours needed</th><th scope="col" className="num">Free hours of people with it</th><th scope="col">Outlook</th></tr></thead>
        <tbody>
          {plan.forecast.map((f) => (
            <tr key={`${f.skill}-${f.week}`}>
              <td>{f.skill}</td><td>{wk(f.week)}</td><td className="num">{f.demand}</td>
              <td className="num">{f.supply} <span className="muted small">({f.people} people)</span></td>
              <td>{f.short > 0 ? <span className="tag tag-red">Short by {f.short}h</span> : <span className="tag tag-green">Covered</span>}</td>
            </tr>
          ))}
        </tbody>
      </table>
      <p className="muted small">Hours needed = expected work plus unassigned tasks that need the skill (by due week). Free hours count people at level 2 or more.</p>
    </div>
  );
}

function Gaps({ plan }: { plan: Plan }) {
  if (!plan.gaps.length) return <div className="card"><EmptyState icon="inbox" title="No skills recorded yet" line="Add skills on the Skills page." /></div>;
  return (
    <div className="card table-wrap">
      <table>
        <thead><tr><th scope="col">Skill</th><th scope="col" className="num">Level 3+</th><th scope="col" className="num">Level 2+</th><th scope="col" className="num">Open tasks</th><th scope="col">Status</th><th scope="col">Why</th></tr></thead>
        <tbody>
          {plan.gaps.map((g) => (
            <tr key={g.skill}>
              <td><strong>{g.skill}</strong></td><td className="num">{g.strong}</td><td className="num">{g.able}</td><td className="num">{g.open_tasks}</td>
              <td>{g.level === 'gap' ? <span className="tag tag-red">Gap</span> : g.level === 'thin' ? <span className="tag">Only one person</span> : <span className="tag tag-green">Fine</span>}</td>
              <td className="wrap muted small">{g.why}</td>
            </tr>
          ))}
        </tbody>
      </table>
      <p className="muted small">Fix a gap by training someone, hiring, or bringing in a contractor.</p>
    </div>
  );
}

function Bench({ plan }: { plan: Plan }) {
  if (!plan.bench.length) return <div className="card"><EmptyState icon="inbox" title="Nobody is waiting for work" line="Everyone is at least half booked for the next 2 weeks." /></div>;
  return (
    <div className="card table-wrap">
      <table>
        <thead><tr><th scope="col">Person</th><th scope="col" className="num">Booked (2 wks)</th><th scope="col" className="num">Free hours</th>{plan.is_manager && <th scope="col" className="num">Cost of free time</th>}<th scope="col">Skills</th><th scope="col">Could take</th></tr></thead>
        <tbody>
          {plan.bench.map((b) => (
            <tr key={b.user_id}>
              <td><strong>{b.name}</strong></td>
              <td className="num">{b.booked_pct}%</td><td className="num">{b.free}</td>
              {plan.is_manager && <td className="num">{money(b.idle_cost)}</td>}
              <td className="wrap small">{b.skills.join(', ') || <span className="muted">None recorded</span>}</td>
              <td className="wrap small">{b.could_take.length ? b.could_take.map((t) => t.title).join(', ') : <span className="muted">No unassigned task matches</span>}</td>
            </tr>
          ))}
        </tbody>
      </table>
      <p className="muted small">On the bench = less than half of the next 2 weeks booked. “Could take” lists unassigned tasks whose skill needs they meet.</p>
    </div>
  );
}

function Moves({ plan }: { plan: Plan }) {
  if (!plan.moves.length) return <div className="card"><EmptyState icon="inbox" title="No moves to suggest" line="Nobody is over-booked, or no one with room has the right skills." /></div>;
  return (
    <div className="card table-wrap">
      <table>
        <thead><tr><th scope="col">Week of</th><th scope="col">Task</th><th scope="col" className="num">Hours</th><th scope="col">From</th><th scope="col">To</th><th scope="col">Why</th></tr></thead>
        <tbody>
          {plan.moves.map((m) => (
            <tr key={`${m.week}-${m.task_id}-${m.from}`}>
              <td>{wk(m.week)}</td><td className="wrap">{m.task}</td><td className="num">{m.hours}</td><td>{m.from}</td><td><strong>{m.to}</strong></td>
              <td className="wrap muted small">{m.why}</td>
            </tr>
          ))}
        </tbody>
      </table>
      <p className="muted small">Suggestions only. Change the task’s people on the project to act on one.</p>
    </div>
  );
}

function CostView({ cost }: { cost: Cost }) {
  const t = cost.totals;
  return (
    <>
      <div className="stats">
        <div className="card"><div className="stat-label">Cost of logged time ({cost.days} days)</div><div className="stat-value">{money(t.cost)}</div></div>
        <div className="card"><div className="stat-label">Not billable</div><div className="stat-value">{money(t.cost - t.billable_cost)}</div><div className="muted">{t.hours ? Math.round((100 * t.billable_hours) / t.hours) : 0}% of hours billable</div></div>
        <div className="card"><div className="stat-label">Paid time with nothing logged</div><div className="stat-value">{money(t.idle_cost)}</div><div className="muted">Against a 40 hour week</div></div>
      </div>
      {t.no_rate > 0 && <p className="muted small">{t.no_rate} people have no cost rate in payroll, so their cost shows as 0.</p>}
      <div className="card table-wrap">
        <table>
          <thead><tr><th scope="col">Person</th><th scope="col" className="num">Hours</th><th scope="col" className="num">Billable</th><th scope="col" className="num">Cost an hour</th><th scope="col" className="num">Cost</th><th scope="col" className="num">Not billable</th><th scope="col" className="num">Unlogged</th></tr></thead>
          <tbody>
            {cost.people.map((p) => (
              <tr key={p.user_id}>
                <td><strong>{p.name}</strong></td><td className="num">{p.hours}</td>
                <td className="num">{p.billable_pct == null ? '—' : `${p.billable_pct}%`}</td>
                <td className="num">{money(p.rate)}</td><td className="num">{money(p.cost)}</td>
                <td className="num">{money(p.non_billable_cost)}</td><td className="num">{money(p.idle_cost)}</td>
              </tr>
            ))}
          </tbody>
        </table>
      </div>
    </>
  );
}
