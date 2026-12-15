import Link from 'next/link';
import { useRouter } from 'next/router';
import { useCallback, useEffect, useMemo, useRef, useState } from 'react';
import AppShell, { useAccount } from '@/components/AppShell';
import { FilterPills } from '@/components/AccountingKit';
import { confirmDialog } from '@/components/ConfirmDialog';
import ErrorNotice from '@/components/ErrorNotice';
import { Card } from '@/components/PlanningKit';
import Skeleton from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import UiStat from '@/components/ui/Stat';
import b from '@/styles/brain.module.css';
import { formatDate } from '@/lib/api';
import { rpc } from '@/lib/db';
import { plural } from '@/lib/format';
import useSubmit from '@/lib/useSubmit';

// AI staff: one AI staff member per core module (27), each made of that module's agents
// (planning.ai_staff_report, 4909). Hours are the 4908 ledger's estimates.
// "Run all now" checks every staff member one after another (planning.run_staff, 4910), so a new
// company sees what its AI staff found within minutes instead of the next morning.
// Hire / let go switches all of a staff member's duties on or off (planning.set_staff_hired).

export default function AiStaffPage() {
  return <AppShell><AiStaff /></AppShell>;
}

type Duty = { agent: string; name: string; on: boolean; tasks: number };
type Staff = { key: string; title: string; job: string; link: string; agents: number; working: number; tasks: number; finished: number; hours: number; duties: Duty[] };
type Report = { from: string; to: string; hours: number; staff: Staff[] };
type Finding = { agent: string; name: string; found: number; title: string | null; status: string | null };
type Check = { staff: string; run_at: string; found: number; findings: Finding[]; failed: number | unknown[] };
type Range = 'month' | 'last' | 'year';
type Show = 'all' | 'busy' | 'quiet' | 'off';
type Progress = { at: number; total: number; title: string } | null;

const rangeDates = (r: Range): [string | null, string | null] => {
  const d = new Date();
  const iso = (x: Date) => x.toISOString().slice(0, 10);
  if (r === 'last') return [iso(new Date(d.getFullYear(), d.getMonth() - 1, 1)), iso(new Date(d.getFullYear(), d.getMonth(), 0))];
  if (r === 'year') return [iso(new Date(d.getFullYear(), 0, 1)), iso(d)];
  return [null, null];
};

const failedCount = (c: Check) => (Array.isArray(c.failed) ? c.failed.length : Number(c.failed) || 0);

function AiStaff() {
  const account = useAccount();
  const tenant = account?.tenantId || '';
  const manager = Boolean(account?.isManager);
  const router = useRouter();
  const [range, setRange] = useState<Range>('month');
  const [show, setShow] = useState<Show>('all');
  const [data, setData] = useState<Report | null>(null);
  const [checks, setChecks] = useState<Record<string, Check>>({});
  const [error, setError] = useState('');
  const [progress, setProgress] = useState<Progress>(null);
  const [lastRun, setLastRun] = useState<{ found: number; staff: number } | null>(null);
  const started = useRef(false);

  const load = useCallback(() => {
    const [from, to] = rangeDates(range);
    setError('');
    return rpc<Report>('planning', 'ai_staff_report', { p_from: from, p_to: to }).then(setData, (err: any) => setError(err?.message || 'Something went wrong'));
  }, [range]);
  const loadChecks = useCallback(() => rpc<Check[]>('planning', 'ai_staff_runs_list')
    .then((rows) => setChecks(Object.fromEntries((rows || []).map((c) => [c.staff, c])))).catch(() => null), []);
  useEffect(() => { if (tenant) load(); }, [tenant, load]);
  useEffect(() => { if (tenant) loadChecks(); }, [tenant, loadChecks]);

  // Check every staff member now, one after another, so no single call runs every agent at once.
  const runAll = useCallback(async () => {
    if (!data || progress) return;
    const working = data.staff.filter((s) => s.working > 0);
    let found = 0;
    let failed = 0;
    for (let i = 0; i < working.length; i += 1) {
      const s = working[i];
      setProgress({ at: i + 1, total: working.length, title: s.title });
      try {
        const c = await rpc<Check>('planning', 'run_staff', { p_staff: s.key });
        found += c.found;
        failed += failedCount(c);
        setChecks((prev) => ({ ...prev, [s.key]: c }));
      } catch { failed += 1; }
    }
    setProgress(null);
    setLastRun({ found, staff: working.length });
    if (failed) toast.info('Some checks didn’t finish', { detail: `${plural(failed, 'duty', 'duties')} couldn’t run. The others are done.` });
    else toast.success(found ? `Your AI staff found ${found.toLocaleString()} things` : 'All clear', { detail: found ? 'They are waiting for you in My work.' : 'Nothing needs you right now.' });
    load();
  }, [data, progress, load]);

  // Arriving from an import with ?run=1 starts the day-one check once.
  useEffect(() => {
    if (!data || !manager || started.current || router.query.run !== '1') return;
    started.current = true;
    runAll();
  }, [data, manager, router.query.run, runAll]);

  const staff = data?.staff || [];
  const busy = staff.filter((s) => s.tasks > 0);
  const off = staff.filter((s) => s.working === 0);
  const list = useMemo(() => staff.filter((s) => show === 'all' || (show === 'busy' ? s.tasks > 0 : show === 'off' ? s.working === 0 : s.tasks === 0)), [staff, show]);
  const tasks = staff.reduce((n, s) => n + s.tasks, 0);
  const hired = staff.length - off.length;
  const foundNow = Object.values(checks).reduce((n, c) => n + c.found, 0);

  return (
    <div className="stack">
      <div className="page-head">
        <div>
          <nav aria-label="Breadcrumb" className="muted small"><Link href="/dashboard/brain">Brain</Link> · <Link href="/dashboard/brain/my-work">My work</Link> · <Link href="/dashboard/brain/audit">AI staff audit</Link></nav>
          <h1>AI staff</h1>
          <p className="muted">One AI staff member for each part of the business. Each morning they check their module, prepare the work for the right person, and finish what you allow inside your limits.</p>
        </div>
        {manager && data && (
          <button disabled={Boolean(progress) || hired === 0} onClick={runAll}>
            {progress ? `Checking ${progress.at} of ${progress.total}…` : 'Run all AI staff now'}
          </button>
        )}
      </div>

      <div className={b.headline} aria-live="polite">
        {!data ? <Skeleton width="55%" height={22} /> : progress ? (
          <p className={b.headlineMain}>{progress.title} is checking your books and records… <span className="muted">({progress.at} of {progress.total})</span></p>
        ) : lastRun ? (
          <p className={b.headlineMain}>Your AI staff found <strong className="num">{lastRun.found.toLocaleString()}</strong> {lastRun.found === 1 ? 'thing' : 'things'} across {lastRun.staff} parts of the business. <Link href="/dashboard/brain/my-work">Open My work</Link></p>
        ) : (
          <p className={b.headlineMain}>
            <strong className="num">{busy.length}</strong> of {staff.length} AI staff worked {range === 'month' ? 'this month' : range === 'last' ? 'last month' : 'this year'}, saving about <strong className="num">{data.hours.toLocaleString()} h</strong>
          </p>
        )}
      </div>

      <ErrorNotice title="AI staff didn’t load" message={error} onRetry={() => { load(); }} />
      {data && !manager && <div className="notice">Owners and admins can run the AI staff now and hire or let them go.</div>}

      {lastRun && !progress && <Findings staff={staff} checks={checks} />}

      <FilterPills<Range> label="Period" value={range} onChange={setRange} options={[
        { id: 'month', label: 'This month' }, { id: 'last', label: 'Last month' }, { id: 'year', label: 'This year' }
      ]} />

      <div className="stats">
        <Stat label="AI staff hired" value={data ? `${hired} of ${staff.length}` : null} />
        <Stat label="Found on their last check" value={data ? foundNow.toLocaleString() : null} />
        <Stat label="Tasks handled" value={data ? tasks.toLocaleString() : null} />
        <Stat label="Hours saved (estimate)" value={data ? `${data.hours.toLocaleString()} h` : null} />
      </div>

      {data && (
        <FilterPills<Show> label="Show AI staff" value={show} onChange={setShow} options={[
          { id: 'all', label: 'All', count: staff.length },
          { id: 'busy', label: 'Worked', count: busy.length },
          { id: 'quiet', label: 'Nothing yet', count: staff.length - busy.length },
          { id: 'off', label: 'Not hired', count: off.length }
        ]} />
      )}

      {!data && !error && <Skeleton height={240} />}
      {data && (
        <ul style={{ listStyle: 'none', padding: 0, margin: 0, display: 'grid', gap: 12, gridTemplateColumns: 'repeat(auto-fill, minmax(280px, 1fr))' }}>
          {list.map((s) => <StaffCard key={s.key} s={s} check={checks[s.key]} manager={manager} running={Boolean(progress)}
            onChecked={(c) => setChecks((prev) => ({ ...prev, [s.key]: c }))} onChanged={load} />)}
        </ul>
      )}

      {data && (
        <p className="muted small">
          {formatDate(data.from)} to {formatDate(data.to)}. Hours are estimates: a few minutes for each task a person would otherwise find and prepare by hand, more when the agent finished it.
          Turned-down and undone work counts nothing. A check never sends or pays anything: what it finds waits for a person in <Link href="/dashboard/brain/my-work">My work</Link>.
        </p>
      )}
    </div>
  );
}

function Findings({ staff, checks }: { staff: Staff[]; checks: Record<string, Check> }) {
  const rows = staff.map((s) => ({ s, c: checks[s.key] })).filter((x) => x.c && x.c.found > 0).sort((a, z) => z.c.found - a.c.found);
  return (
    <Card title="What your AI staff found" aside={<Link href="/dashboard/brain/my-work">Decide in My work</Link>}>
      {rows.length === 0 ? <p className="muted" style={{ margin: 0 }}>Nothing needs you right now.</p> : (
        <ul className="stack" style={{ listStyle: 'none', padding: 0, margin: 0, gap: 10 }}>
          {rows.map(({ s, c }) => (
            <li key={s.key}>
              <strong>{s.title}</strong> <span className="muted small">· {plural(c.found, 'thing')}</span>
              <ul className="small" style={{ margin: '4px 0 0', paddingLeft: 18 }}>
                {c.findings.map((f) => <li key={f.agent}>{f.title || f.name}{f.status === 'done' ? ' · handled on its own' : ''}</li>)}
              </ul>
            </li>
          ))}
        </ul>
      )}
    </Card>
  );
}

function StaffCard({ s, check, manager, running, onChecked, onChanged }: {
  s: Staff; check?: Check; manager: boolean; running: boolean; onChecked: (c: Check) => void; onChanged: () => void;
}) {
  const [open, setOpen] = useState(false);
  const busy = useSubmit();
  const shown = open ? s.duties : s.duties.slice(0, 3);
  const hired = s.working > 0;

  const runOne = () => busy.run(async () => {
    try {
      const c = await rpc<Check>('planning', 'run_staff', { p_staff: s.key });
      onChecked(c);
      toast.success(c.found ? `${s.title} found ${plural(c.found, 'thing')}` : `${s.title}: all clear`, { detail: c.found ? 'Waiting for you in My work.' : undefined });
      onChanged();
    } catch (err: any) { toast.error('Check didn’t run', { detail: err.message }); }
  });

  const setHired = (on: boolean) => busy.run(async () => {
    if (!on && !(await confirmDialog(`Let go ${s.title}? Its ${plural(s.agents, 'duty', 'duties')} stop checking ${s.job.toLowerCase()}. You can hire it again at any time.`))) return;
    try {
      const r = await rpc<{ message: string }>('planning', 'set_staff_hired', { p_staff: s.key, p_hired: on });
      toast.success(r.message);
      onChanged();
    } catch (err: any) { toast.error(on ? 'Not hired' : 'Not let go', { detail: err.message }); }
  });

  return (
    <li className="card" style={{ display: 'flex', flexDirection: 'column', gap: 8, margin: 0, opacity: hired ? 1 : 0.75 }}>
      <div style={{ display: 'flex', justifyContent: 'space-between', gap: 8, alignItems: 'baseline' }}>
        <strong>{s.title}</strong>
        {hired ? <span className="num">{s.hours.toLocaleString()} h</span> : <span className="badge">Not hired</span>}
      </div>
      <span className="muted small">{s.job}</span>
      <span className="small">
        {s.tasks ? plural(s.tasks, 'task') : 'No tasks yet'}
        {s.finished ? ` · ${s.finished} finished on its own` : ''}
        {' · '}{s.working === s.agents ? plural(s.agents, 'duty', 'duties') : `${s.working} of ${s.agents} duties on`}
      </span>
      {check && (
        <span className="small">
          Last check {formatDate(check.run_at)}: {check.found ? <strong>{plural(check.found, 'thing')} found</strong> : 'all clear'}
          {failedCount(check) ? <span className="muted"> · {failedCount(check)} couldn’t run</span> : null}
        </span>
      )}
      <ul className="small" style={{ margin: 0, paddingLeft: 18 }}>
        {shown.map((d) => (
          <li key={d.agent} className={d.on ? undefined : 'muted'}>
            {d.name}{d.tasks ? ` · ${d.tasks}` : ''}{d.on ? '' : ' (off)'}
          </li>
        ))}
      </ul>
      <span style={{ display: 'flex', gap: 8, flexWrap: 'wrap', marginTop: 'auto' }}>
        {manager && hired && <button className="small" disabled={busy.busy || running} onClick={runOne}>Check now</button>}
        {manager && !hired && <button className="small" disabled={busy.busy || running} onClick={() => setHired(true)}>Hire</button>}
        {s.duties.length > 3 && <button className="small ghost" onClick={() => setOpen((v) => !v)}>{open ? 'Fewer' : `All ${s.duties.length} duties`}</button>}
        <Link className="button small ghost" href={s.link}>Open module</Link>
        {manager && hired && <button className="small ghost" disabled={busy.busy || running} onClick={() => setHired(false)}>Let go</button>}
      </span>
    </li>
  );
}

function Stat({ label, value }: { label: string; value: string | null }) {
  return <UiStat label={label} value={value === null ? <Skeleton width="50%" height={22} /> : value} />;
}
