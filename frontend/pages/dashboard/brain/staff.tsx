import Link from 'next/link';
import { useCallback, useEffect, useMemo, useState } from 'react';
import AppShell, { useAccount } from '@/components/AppShell';
import { FilterPills } from '@/components/AccountingKit';
import ErrorNotice from '@/components/ErrorNotice';
import Skeleton from '@/components/Skeleton';
import UiStat from '@/components/ui/Stat';
import b from '@/styles/brain.module.css';
import { formatDate } from '@/lib/api';
import { rpc } from '@/lib/db';
import { plural } from '@/lib/format';

// AI staff: one AI staff member per core module (27), each made of that module's agents
// (planning.ai_staff_report, migration 4909). Hours are the 4908 ledger's estimates.

export default function AiStaffPage() {
  return <AppShell><AiStaff /></AppShell>;
}

type Duty = { agent: string; name: string; on: boolean; tasks: number };
type Staff = { key: string; title: string; job: string; link: string; agents: number; working: number; tasks: number; finished: number; hours: number; duties: Duty[] };
type Report = { from: string; to: string; hours: number; staff: Staff[] };
type Range = 'month' | 'last' | 'year';
type Show = 'all' | 'busy' | 'quiet';

const rangeDates = (r: Range): [string | null, string | null] => {
  const d = new Date();
  const iso = (x: Date) => x.toISOString().slice(0, 10);
  if (r === 'last') return [iso(new Date(d.getFullYear(), d.getMonth() - 1, 1)), iso(new Date(d.getFullYear(), d.getMonth(), 0))];
  if (r === 'year') return [iso(new Date(d.getFullYear(), 0, 1)), iso(d)];
  return [null, null];
};

function AiStaff() {
  const account = useAccount();
  const tenant = account?.tenantId || '';
  const [range, setRange] = useState<Range>('month');
  const [show, setShow] = useState<Show>('all');
  const [data, setData] = useState<Report | null>(null);
  const [error, setError] = useState('');

  const load = useCallback(() => {
    const [from, to] = rangeDates(range);
    setError('');
    setData(null);
    return rpc<Report>('planning', 'ai_staff_report', { p_from: from, p_to: to }).then(setData, (err: any) => setError(err?.message || 'Something went wrong'));
  }, [range]);
  useEffect(() => { if (tenant) load(); }, [tenant, load]);

  const staff = data?.staff || [];
  const busy = staff.filter((s) => s.tasks > 0);
  const list = useMemo(() => staff.filter((s) => show === 'all' || (show === 'busy' ? s.tasks > 0 : s.tasks === 0)), [staff, show]);
  const tasks = staff.reduce((n, s) => n + s.tasks, 0);
  const finished = staff.reduce((n, s) => n + s.finished, 0);
  const duties = staff.reduce((n, s) => n + s.agents, 0);

  return (
    <div className="stack">
      <div className="page-head">
        <div>
          <nav aria-label="Breadcrumb" className="muted small"><Link href="/dashboard/brain">Brain</Link> · <Link href="/dashboard/brain/my-work">My work</Link></nav>
          <h1>AI staff</h1>
          <p className="muted">One AI staff member for each part of the business. Each morning they check their module, prepare the work for the right person, and finish what you allow inside your limits.</p>
        </div>
      </div>

      <div className={b.headline} aria-live="polite">
        {!data ? <Skeleton width="55%" height={22} /> : (
          <p className={b.headlineMain}>
            <strong className="num">{busy.length}</strong> of {staff.length} AI staff worked {range === 'month' ? 'this month' : range === 'last' ? 'last month' : 'this year'}, saving about <strong className="num">{data.hours.toLocaleString()} h</strong>
          </p>
        )}
      </div>

      <ErrorNotice title="AI staff didn’t load" message={error} onRetry={() => { load(); }} />

      <FilterPills<Range> label="Period" value={range} onChange={setRange} options={[
        { id: 'month', label: 'This month' }, { id: 'last', label: 'Last month' }, { id: 'year', label: 'This year' }
      ]} />

      <div className="stats">
        <Stat label="AI staff" value={data ? String(staff.length) : null} />
        <Stat label="Duties they cover" value={data ? String(duties) : null} />
        <Stat label="Tasks handled" value={data ? tasks.toLocaleString() : null} />
        <Stat label="Finished on their own" value={data ? finished.toLocaleString() : null} />
      </div>

      {data && (
        <FilterPills<Show> label="Show AI staff" value={show} onChange={setShow} options={[
          { id: 'all', label: 'All', count: staff.length },
          { id: 'busy', label: 'Worked', count: busy.length },
          { id: 'quiet', label: 'Nothing yet', count: staff.length - busy.length }
        ]} />
      )}

      {!data && !error && <Skeleton height={240} />}
      {data && (
        <ul style={{ listStyle: 'none', padding: 0, margin: 0, display: 'grid', gap: 12, gridTemplateColumns: 'repeat(auto-fill, minmax(280px, 1fr))' }}>
          {list.map((s) => <StaffCard key={s.key} s={s} />)}
        </ul>
      )}

      {data && (
        <p className="muted small">
          {formatDate(data.from)} to {formatDate(data.to)}. Hours are estimates: a few minutes for each task a person would otherwise find and prepare by hand, more when the agent finished it.
          Turned-down and undone work counts nothing. Switch duties on or off in <Link href="/dashboard/brain/agents">Agents</Link>; set what they may finish in <Link href="/dashboard/brain/my-work">My work</Link>.
        </p>
      )}
    </div>
  );
}

function StaffCard({ s }: { s: Staff }) {
  const [open, setOpen] = useState(false);
  const shown = open ? s.duties : s.duties.slice(0, 3);
  return (
    <li className="card" style={{ display: 'flex', flexDirection: 'column', gap: 8, margin: 0 }}>
      <div style={{ display: 'flex', justifyContent: 'space-between', gap: 8, alignItems: 'baseline' }}>
        <strong>{s.title}</strong>
        <span className="num">{s.hours.toLocaleString()} h</span>
      </div>
      <span className="muted small">{s.job}</span>
      <span className="small">
        {s.tasks ? plural(s.tasks, 'task') : 'No tasks yet'}
        {s.finished ? ` · ${s.finished} finished on its own` : ''}
        {' · '}{s.working === s.agents ? plural(s.agents, 'duty', 'duties') : `${s.working} of ${s.agents} duties on`}
      </span>
      <ul className="small" style={{ margin: 0, paddingLeft: 18 }}>
        {shown.map((d) => (
          <li key={d.agent} className={d.on ? undefined : 'muted'}>
            {d.name}{d.tasks ? ` · ${d.tasks}` : ''}{d.on ? '' : ' (off)'}
          </li>
        ))}
      </ul>
      <span style={{ display: 'flex', gap: 8, marginTop: 'auto' }}>
        {s.duties.length > 3 && <button className="small ghost" onClick={() => setOpen((v) => !v)}>{open ? 'Fewer' : `All ${s.duties.length} duties`}</button>}
        <Link className="button small ghost" href={s.link}>Open module</Link>
      </span>
    </li>
  );
}

function Stat({ label, value }: { label: string; value: string | null }) {
  return <UiStat label={label} value={value === null ? <Skeleton width="50%" height={22} /> : value} />;
}
