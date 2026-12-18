import Link from 'next/link';
import { ReactNode, useCallback, useEffect, useState } from 'react';
import AppShell from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import { Pill, Stat, day } from '@/components/GovKit';
import HrNav from '@/components/HrNav';
import { SkeletonStats, SkeletonTable } from '@/components/Skeleton';
import { rpc } from '@/lib/db';
import g from '@/styles/governance.module.css';

// My team: a line manager's direct reports on one page, with what needs them first.
// HR can switch to any manager. Server side: hr.team_snapshot in migration 7002.
export default function Team() {
  return <AppShell><TeamApp /></AppShell>;
}

type Person = {
  id: string; name: string; job_title: string; leaving_on: string | null;
  off_until: string | null; next_leave: { start: string; end: string; days: number; status: 'approved' | 'pending' } | null; leave_waiting: number;
  goals_open: number; goals_at_risk: number; goals_overdue: number;
  appraisal: 'self_review' | 'manager_review' | 'completed' | null;
  last_one_to_one: string | null; next_one_to_one: string | null; anniversary: string | null; years: number | null;
};
type Data = {
  is_hr: boolean; me: string | null; manager: { id: string; name: string } | null;
  cycle: { id: string; name: string; manager_due: string | null } | null;
  people: Person[]; managers: { id: string; name: string; reports: number }[];
};

const NO_CHAT_DAYS = 30;
const daysSince = (d: string | null) => (d ? Math.floor((Date.now() - new Date(d).getTime()) / 864e5) : null);
const APPRAISAL: Record<string, { label: string; tone: 'good' | 'warn' | 'bad' }> = {
  self_review: { label: 'Self review', tone: 'warn' }, manager_review: { label: 'Your review due', tone: 'bad' }, completed: { label: 'Done', tone: 'good' }
};

function Page({ actions, children }: { actions?: ReactNode; children: ReactNode }) {
  return (
    <div className="stack">
      <HrNav />
      <div className="page-head">
        <div><h1>My team</h1><p className="muted">Your direct reports on one page: who is off, what is waiting for you, and who you haven’t talked to lately.</p></div>
        {actions && <div className={g.actions}>{actions}</div>}
      </div>
      {children}
    </div>
  );
}

// What needs the manager, most urgent first.
function needsYou(people: Person[]) {
  const items: { key: string; text: ReactNode }[] = [];
  people.forEach((p) => {
    if (p.leave_waiting > 0) items.push({ key: `l${p.id}`, text: <><strong>{p.name}</strong> has {p.leave_waiting} leave request{p.leave_waiting > 1 ? 's' : ''} waiting. <Link href="/dashboard/hr/leave">Decide</Link></> });
    if (p.appraisal === 'manager_review') items.push({ key: `a${p.id}`, text: <><strong>{p.name}</strong> is waiting for your review. <Link href="/dashboard/hr/appraisals">Review</Link></> });
    if (p.goals_overdue > 0 || p.goals_at_risk > 0) items.push({ key: `g${p.id}`, text: <><strong>{p.name}</strong> has {p.goals_at_risk} goal{p.goals_at_risk === 1 ? '' : 's'} at risk{p.goals_overdue ? ` and ${p.goals_overdue} overdue` : ''}. <Link href="/dashboard/hr/goals">See goals</Link></> });
    const since = daysSince(p.last_one_to_one);
    if (since === null || since > NO_CHAT_DAYS) items.push({ key: `o${p.id}`, text: <>No 1:1 with <strong>{p.name}</strong> {since === null ? 'yet' : `for ${since} days`}. <Link href="/dashboard/hr/one-to-ones">Book one</Link></> });
  });
  return items;
}

function TeamApp() {
  const [data, setData] = useState<Data | null>(null);
  const [error, setError] = useState('');
  const [manager, setManager] = useState('');

  const load = useCallback(async () => {
    try { setData(await rpc<Data>('hr', 'team_snapshot', { p_manager: manager || null })); setError(''); } catch (err: any) { setError(err.message); }
  }, [manager]);
  useEffect(() => { load(); }, [load]);
  // HR who manage nobody themselves: open on the first manager instead of an empty page
  useEffect(() => {
    if (!manager && data?.is_hr && data.managers.length > 0 && !data.managers.some((m) => m.id === data.manager?.id)) setManager(data.managers[0].id);
  }, [data, manager]);

  const picker = data?.is_hr && data.managers.length > 0 ? (
    <label className="small">Team of{' '}
      <select value={manager || data.manager?.id || ''} onChange={(e) => setManager(e.target.value)}>
        {!data.manager && <option value="">Choose a manager</option>}
        {data.managers.map((m) => <option key={m.id} value={m.id}>{m.name} ({m.reports})</option>)}
      </select>
    </label>
  ) : undefined;

  if (!data) return <Page>{error ? <ErrorNotice message={error} onRetry={load} /> : <><SkeletonStats count={4} /><SkeletonTable rows={6} /></>}</Page>;
  if (data.people.length === 0) {
    return (
      <Page actions={picker}>
        <div className="card">
          <EmptyState icon="users" title={data.manager ? 'Nobody reports here yet' : 'Your login isn’t linked to a staff record'}
            line={data.manager ? 'People show up once their manager is set on their staff record.' : data.is_hr ? 'Pick a manager above to see their team.' : 'Ask HR to link your login to your staff record.'} />
        </div>
      </Page>
    );
  }

  const off = data.people.filter((p) => p.off_until);
  const todo = needsYou(data.people);
  const soon = data.people.filter((p) => p.anniversary);
  const reviewsDone = data.people.filter((p) => p.appraisal === 'completed').length;
  const inCycle = data.people.filter((p) => p.appraisal).length;

  return (
    <Page actions={picker}>
      <div className="stats">
        <Stat label="People" value={data.people.length} note={data.manager && data.manager.id !== data.me ? `Reporting to ${data.manager.name}` : undefined} />
        <Stat label="Off today" value={off.length} tone={off.length ? 'warn' : undefined} note={off.length ? off.map((p) => p.name.split(' ')[0]).join(', ') : 'Everyone is in'} />
        <Stat label="Needs you" value={todo.length} tone={todo.length ? 'bad' : 'good'} note={todo.length ? 'See the list below' : 'Nothing waiting'} />
        {data.cycle && <Stat label="Reviews done" value={`${reviewsDone}/${inCycle}`} tone={reviewsDone === inCycle ? 'good' : 'warn'}
          note={data.cycle.manager_due ? `${data.cycle.name}, due ${day(data.cycle.manager_due)}` : data.cycle.name} />}
      </div>

      {todo.length > 0 && (
        <div className="card">
          <h3>Needs you</h3>
          <ul className={g.list}>{todo.map((t) => <li key={t.key}>{t.text}</li>)}</ul>
        </div>
      )}

      <div className="card table-wrap">
        <table>
          <thead><tr><th>Person</th><th>This week</th><th>Goals</th>{data.cycle && <th>Review</th>}<th>1:1</th></tr></thead>
          <tbody>
            {data.people.map((p) => {
              const since = daysSince(p.last_one_to_one);
              return (
                <tr key={p.id}>
                  <td className="wrap"><Link href={`/dashboard/hr/employee/${p.id}`}><strong>{p.name}</strong></Link>
                    <div className="muted small">{p.job_title || '-'}</div>
                    {p.leaving_on && <Pill tone="warn">Leaving {day(p.leaving_on)}</Pill>}</td>
                  <td className="wrap small">
                    {p.off_until ? <Pill tone="warn">Off until {day(p.off_until)}</Pill> : <span className="muted">In</span>}
                    {p.next_leave && <div>{p.next_leave.status === 'pending' ? 'Asked for' : 'Off'} {day(p.next_leave.start)} to {day(p.next_leave.end)}</div>}
                    {p.anniversary && <div>{p.years} year{p.years === 1 ? '' : 's'} here on {day(p.anniversary)}</div>}
                  </td>
                  <td className="small">{p.goals_open === 0 ? <span className="muted">None open</span> : <>
                    {p.goals_open} open{p.goals_at_risk ? <> · <Pill tone="bad">{p.goals_at_risk} at risk</Pill></> : null}{p.goals_overdue ? <> · <Pill tone="warn">{p.goals_overdue} overdue</Pill></> : null}</>}</td>
                  {data.cycle && <td>{p.appraisal ? <Pill tone={APPRAISAL[p.appraisal].tone}>{APPRAISAL[p.appraisal].label}</Pill> : <span className="muted small">Not in cycle</span>}</td>}
                  <td className="small">{p.last_one_to_one ? <span className={since !== null && since > NO_CHAT_DAYS ? 'bad' : undefined}>Last {day(p.last_one_to_one)}</span> : <span className="muted">Never</span>}
                    {p.next_one_to_one && <div className="muted">Next {day(p.next_one_to_one)}</div>}</td>
                </tr>
              );
            })}
          </tbody>
        </table>
      </div>

      {soon.length > 0 && (
        <p className="muted small">Coming up: {soon.map((p) => `${p.name.split(' ')[0]} (${p.years} year${p.years === 1 ? '' : 's'}, ${day(p.anniversary)})`).join(', ')}.</p>
      )}
    </Page>
  );
}
