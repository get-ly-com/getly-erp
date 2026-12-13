import Link from 'next/link';
import { useCallback, useEffect, useMemo, useState } from 'react';
import AppShell, { useAccount } from '@/components/AppShell';
import { FilterPills } from '@/components/AccountingKit';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import FollowUpSwitches from '@/components/FollowUpSwitches';
import { Card } from '@/components/PlanningKit';
import Skeleton from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import UiStat from '@/components/ui/Stat';
import b from '@/styles/brain.module.css';
import { formatDate } from '@/lib/api';
import { rpc } from '@/lib/db';
import { plural } from '@/lib/format';
import useSubmit from '@/lib/useSubmit';

// My work: one list per person across every module (planning.my_work, migration 4907).
// To-dos the agents prepared for you, decisions waiting for you, what the agents finished
// on their own this week, and (owners only) the limits inside which agents may finish work.

export default function MyWorkPage() {
  return <AppShell><MyWork /></AppShell>;
}

type Todo = { id: string; subject: string; due_on: string | null; overdue: boolean; today: boolean; why: string | null; link: string | null; agent: string | null; module: string | null };
type Proposal = { id: string; agent: string; name: string; module: string | null; title: string; items: number; created_at: string };
type Done = { id: string; agent: string; name: string; title: string; at: string; auto: boolean; message: string | null; did: { key: string; what: string }[]; undone: boolean };
type Limit = { agent: LimitAgent; enabled: boolean; below: number | null; unit: string };
type LimitAgent = 'timesheet_approve' | 'purchase_request' | 'travel_spend';
type Data = {
  role: string; manager: boolean; owner: boolean; todos: Todo[]; proposals: Proposal[]; done_for_you: Done[]; limits: Limit[] | null;
  counts: { open: number; overdue: number; today: number; proposals: number };
};
type Filter = 'all' | 'overdue' | 'today' | 'agents';
// Same source as the AI staff page (planning.ai_staff_report, 4909), so names and hours match there.
type Duty = { agent: string; name: string; tasks: number };
type Staff = { key: string; title: string; tasks: number; finished: number; hours: number; duties: Duty[] };
type Saved = { from: string; to: string; hours: number; staff: Staff[] };
const TOP_STAFF = 3;

const LIMIT_TEXT: Record<LimitAgent, { name: string; rule: string }> = {
  timesheet_approve: { name: 'Timesheets', rule: 'Approves submitted hours while the project stays inside its budget hours. Never your own time. Optional cap on hours per person per project.' },
  purchase_request: { name: 'Purchase requests', rule: 'Approves requests below the amount, unless they are your own or already have a purchase order.' },
  travel_spend: { name: 'Trips', rule: 'Approves trips below the amount, in your home currency, with no travel-policy warnings. Not your own trips. Spend requests always come to a person.' }
};

function MyWork() {
  const account = useAccount();
  const tenant = account?.tenantId || '';
  const [data, setData] = useState<Data | null>(null);
  const [error, setError] = useState('');
  const [filter, setFilter] = useState<Filter>('all');
  const [saved, setSaved] = useState<Saved | null>(null);
  const busy = useSubmit();

  const load = useCallback(() => {
    setError('');
    return rpc<Data>('planning', 'my_work').then(setData, (err: any) => setError(err?.message || 'Something went wrong'));
  }, []);
  useEffect(() => { if (tenant) load(); }, [tenant, load]);
  useEffect(() => {
    if (!tenant) return;
    rpc<Saved>('planning', 'ai_staff_report', { p_from: null, p_to: null }).then(setSaved, () => setSaved(null));
  }, [tenant]);

  const todos = useMemo(() => (data?.todos || []).filter((t) =>
    filter === 'all' ? true : filter === 'overdue' ? t.overdue : filter === 'today' ? t.today : Boolean(t.agent)), [data, filter]);
  const needYou = data ? data.counts.overdue + data.counts.today + data.counts.proposals : 0;

  const finish = (t: Todo) => busy.run(async () => {
    try {
      await rpc('planning', 'my_work_done', { p_activity: t.id });
      setData((d) => d && { ...d, todos: d.todos.filter((x) => x.id !== t.id), counts: { ...d.counts, open: d.counts.open - 1, overdue: d.counts.overdue - (t.overdue ? 1 : 0), today: d.counts.today - (t.today ? 1 : 0) } });
      toast.success('Done', { detail: t.subject });
    } catch (err: any) { toast.error('Not marked done', { detail: err.message }); load(); }
  });

  const approve = (x: Proposal) => busy.run(async () => {
    try {
      const r = await rpc<any>('planning', 'decide_agent', { p_proposal: x.id, p_approve: true, p_note: null, p_skip: [] });
      if (r.status === 'done') toast.success('Approved and done', { detail: r.result?.message });
      else if (r.status === 'blocked') toast.info('Held back by a limit', { detail: r.result?.error });
      else toast.error('Approved, but it couldn’t be carried out', { detail: r.result?.error });
      load();
    } catch (err: any) { toast.error('Not approved', { detail: err.message }); }
  });

  return (
    <div className="stack">
      <div className="page-head">
        <div>
          <nav aria-label="Breadcrumb" className="muted small"><Link href="/dashboard/brain">Brain</Link> · <Link href="/dashboard/brain/agents">Agents</Link></nav>
          <h1>My work</h1>
          <p className="muted">Everything that needs you, from every module, in one list. Agents prepare it each morning and finish what they safely can.</p>
        </div>
      </div>

      <div className={b.headline} aria-live="polite">
        {!data ? <Skeleton width="55%" height={22} /> : (
          <p className={b.headlineMain}>
            {needYou === 0
              ? <>Nothing needs you right now.</>
              : <><strong className="num">{needYou}</strong> {needYou === 1 ? 'thing needs' : 'things need'} you today</>}
          </p>
        )}
      </div>

      <ErrorNotice title="My work didn’t load" message={error} onRetry={() => { load(); }} />

      <div className="stats">
        <Stat label="Open to-dos" value={data ? String(data.counts.open) : null} />
        <Stat label="Overdue" value={data ? String(data.counts.overdue) : null} />
        {data?.manager !== false && <Stat label="Waiting for your decision" value={data ? String(data.counts.proposals) : null} />}
        <Stat label="Done for you this week" value={data ? String(data.done_for_you.reduce((n, d) => n + Math.max(d.did.length, 1), 0)) : null} />
      </div>

      {saved && <AiStaff saved={saved} />}

      <Card title="Your to-dos" aside={data ? `${data.counts.open.toLocaleString()} open` : undefined}>
        {data && data.todos.length > 0 && (
          <FilterPills<Filter> label="Show to-dos" value={filter} onChange={setFilter} options={[
            { id: 'all', label: 'All', count: data.todos.length },
            { id: 'overdue', label: 'Overdue', count: data.counts.overdue },
            { id: 'today', label: 'Due today', count: data.counts.today },
            { id: 'agents', label: 'From agents', count: data.todos.filter((t) => t.agent).length }
          ]} />
        )}
        {!data && !error && <Skeleton height={120} />}
        {data && data.todos.length === 0 && <EmptyState compact tone="done" icon="check" title="You’re clear" line="No open to-dos. Agents add new ones here when something needs you." />}
        {data && data.todos.length > 0 && todos.length === 0 && <EmptyState compact icon="inbox" title="None here" line="Nothing matches this filter." action={{ label: 'Show all', onClick: () => setFilter('all') }} />}
        {todos.length > 0 && (
          <ul className="stack" style={{ listStyle: 'none', padding: 0, margin: 0, gap: 10 }}>
            {todos.map((t) => (
              <li key={t.id} style={{ display: 'flex', gap: 12, alignItems: 'flex-start' }}>
                <input type="checkbox" aria-label={`Mark ${t.subject} done`} disabled={busy.busy} onChange={() => finish(t)} style={{ marginTop: 4 }} />
                <span style={{ flex: 1, minWidth: 0 }}>
                  <strong className="wrap">{t.subject}</strong>
                  {t.why && <span className="muted small" style={{ display: 'block' }}>{t.why}</span>}
                  <span className="small" style={{ display: 'flex', gap: 8, flexWrap: 'wrap', marginTop: 2 }}>
                    {t.module && <span className="badge">{t.module}</span>}
                    {t.due_on && <span className={t.overdue ? 'badge rejected' : t.today ? 'badge pending' : 'muted'}>{t.overdue ? 'Overdue · ' : t.today ? 'Today · ' : 'Due '}{formatDate(t.due_on)}</span>}
                  </span>
                </span>
                {t.link && <Link className="button small ghost" href={t.link}>Open</Link>}
              </li>
            ))}
          </ul>
        )}
      </Card>

      {data?.manager && (
        <Card title="Waiting for your decision" aside={data.proposals.length ? plural(data.proposals.length, 'proposal') : undefined}>
          {data.proposals.length === 0 && <EmptyState compact tone="done" icon="check" title="Nothing to decide" line="Agents put what they prepared here when it needs a person." />}
          {data.proposals.length > 0 && (
            <div className="table-wrap">
              <table>
                <thead><tr><th>Agent</th><th>What it prepared</th><th className={`num ${b.hideSm}`}>Items</th><th className={b.hideSm}>Since</th><th aria-label="Actions" /></tr></thead>
                <tbody>
                  {data.proposals.map((x) => (
                    <tr key={x.id}>
                      <td>{x.name}{x.module && <span className="muted small" style={{ display: 'block' }}>{x.module}</span>}</td>
                      <td className="wrap">{x.title}</td>
                      <td className={`num ${b.hideSm}`}>{x.items}</td>
                      <td className={b.hideSm}>{formatDate(x.created_at)}</td>
                      <td style={{ whiteSpace: 'nowrap' }}>
                        <button className="small" disabled={busy.busy} onClick={() => approve(x)}>Approve</button>{' '}
                        <Link className="button small ghost" href="/dashboard/brain/agents">Review</Link>
                      </td>
                    </tr>
                  ))}
                </tbody>
              </table>
            </div>
          )}
        </Card>
      )}

      <Card title="Done for you" aside="Last 7 days">
        {!data && !error && <Skeleton height={60} />}
        {data && data.done_for_you.length === 0 && <EmptyState compact icon="sparkle" title="Nothing yet" line={data.owner ? 'Switch on a limit below and agents will finish routine approvals for you.' : 'When agents finish work on their own, it shows here.'} />}
        {data && data.done_for_you.length > 0 && (
          <ul className="stack" style={{ listStyle: 'none', padding: 0, margin: 0, gap: 10 }}>
            {data.done_for_you.map((d) => (
              <li key={d.id}>
                <strong>{d.name}</strong> <span className="muted small">· {formatDate(d.at)}{d.auto ? ' · on its own' : ''}{d.undone ? ' · undone' : ''}</span>
                {d.did.length > 0
                  ? <ul className="small" style={{ margin: '4px 0 0', paddingLeft: 18 }}>{d.did.map((x) => <li key={x.key}>{x.what}</li>)}</ul>
                  : d.message && <span className="muted small" style={{ display: 'block' }}>{d.message}</span>}
              </li>
            ))}
          </ul>
        )}
        {data && data.done_for_you.some((d) => d.auto && !d.undone) && <p className="muted small" style={{ marginBottom: 0 }}>To undo something an agent did on its own, open <Link href="/dashboard/brain/agents">Agents</Link>.</p>}
      </Card>

      {data?.owner && data.limits && <Limits limits={data.limits} onSaved={load} />}
      {data?.owner && <FollowUpSwitches />}
    </div>
  );
}

// AI staff this month: the busiest few staff, with the same names and hours as /dashboard/brain/staff.
// Minutes per task are estimates, and the card says so.
function AiStaff({ saved }: { saved: Saved }) {
  const working = saved.staff.filter((s) => s.tasks > 0).sort((a, b) => b.hours - a.hours || b.tasks - a.tasks);
  const tasks = working.reduce((n, s) => n + s.tasks, 0);
  const finished = working.reduce((n, s) => n + s.finished, 0);
  return (
    <Card title="Your AI staff this month" aside={<Link href="/dashboard/brain/staff">About {saved.hours.toLocaleString()} h saved · see all {saved.staff.length}</Link>}>
      {tasks === 0 ? (
        <EmptyState compact icon="sparkle" title="No work counted yet" line="When you approve what the AI staff prepared, or they finish work inside your limits, the time it saved shows here." />
      ) : (
        <>
          <div className="stats">
            {working.slice(0, TOP_STAFF).map((s) => {
              const top = [...s.duties].sort((a, b) => b.tasks - a.tasks)[0];
              return (
                <UiStat key={s.key} label={s.title} value={`${s.hours.toLocaleString()} h`}
                  note={`${plural(s.tasks, 'task')}${s.finished ? ` · ${s.finished} finished on its own` : ''}${top && top.tasks ? ` · most: ${top.name}` : ''}`} />
              );
            })}
          </div>
          <p className="muted small" style={{ marginBottom: 0 }}>
            {working.length} of {saved.staff.length} AI staff handled {plural(tasks, 'task')}{finished ? `, ${finished} finished inside your limits` : ''}, since {formatDate(saved.from)}.
            Hours are estimates: a few minutes for each task a person would otherwise find and prepare by hand. Turned-down and undone work counts nothing.
          </p>
        </>
      )}
    </Card>
  );
}

function Stat({ label, value }: { label: string; value: string | null }) {
  return <UiStat label={label} value={value === null ? <Skeleton width="50%" height={22} /> : value} />;
}

function Limits({ limits, onSaved }: { limits: Limit[]; onSaved: () => void }) {
  return (
    <Card title="Let agents finish work" aside="Owners only">
      <p className="muted small" style={{ marginTop: 0 }}>Inside these limits an agent approves the item itself, through the same checks a person goes through. Anything outside them still comes to a person as a to-do. Every change is logged.</p>
      <div className="stack" style={{ gap: 14 }}>
        {limits.map((l) => <LimitRow key={l.agent} limit={l} onSaved={onSaved} />)}
      </div>
    </Card>
  );
}

function LimitRow({ limit, onSaved }: { limit: Limit; onSaved: () => void }) {
  const [enabled, setEnabled] = useState(limit.enabled);
  const [below, setBelow] = useState(limit.below == null ? '' : String(limit.below));
  const busy = useSubmit();
  const text = LIMIT_TEXT[limit.agent];
  const hours = limit.agent === 'timesheet_approve';
  const changed = enabled !== limit.enabled || below !== (limit.below == null ? '' : String(limit.below));

  const save = () => busy.run(async () => {
    const n = below.trim() === '' ? null : Number(below.replace(/,/g, ''));
    if (n !== null && (!Number.isFinite(n) || n <= 0)) { toast.error('Enter a number above zero'); return; }
    if (enabled && n === null && !hours) { toast.error('Set the amount it may approve below'); return; }
    try {
      await rpc('planning', 'save_act_limit', { p_agent: limit.agent, p_enabled: enabled, p_below: n });
      toast.success(enabled ? `${text.name}: the agent will finish these inside your limit` : `${text.name}: back to to-dos only`);
      onSaved();
    } catch (err: any) { toast.error('Not saved', { detail: err.message }); }
  });

  const id = `limit-${limit.agent}`;
  return (
    <div style={{ display: 'flex', gap: 12, alignItems: 'flex-start', flexWrap: 'wrap' }}>
      <label style={{ display: 'flex', gap: 8, alignItems: 'center', minWidth: 180 }}>
        <input type="checkbox" checked={enabled} onChange={(e) => setEnabled(e.target.checked)} />
        <strong>{text.name}</strong>
      </label>
      <span className="muted small" style={{ flex: '1 1 260px' }}>{text.rule}</span>
      <span style={{ display: 'flex', gap: 6, alignItems: 'center' }}>
        <label htmlFor={id} className="small">{hours ? 'Max hours' : 'Below'}</label>
        <input id={id} inputMode="decimal" style={{ width: 110 }} value={below} placeholder={hours ? 'No cap' : '0'} onChange={(e) => setBelow(e.target.value)} />
        <span className="muted small">{limit.unit}</span>
        <button className="small" disabled={busy.busy || !changed} onClick={save}>Save</button>
      </span>
    </div>
  );
}
