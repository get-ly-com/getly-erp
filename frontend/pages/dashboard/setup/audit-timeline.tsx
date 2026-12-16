import Link from 'next/link';
import { useCallback, useEffect, useState } from 'react';
import AppShell, { useAccount } from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import { SkeletonTable } from '@/components/Skeleton';
import { rpc } from '@/lib/db';

export default function AuditTimelinePage() {
  return <AppShell><AuditTimeline /></AppShell>;
}

type Person = { id: string; name: string; email: string; role: string; is_me: boolean };
type Day = { day: string; total: number; added: number; changed: number; deleted: number; modules: Record<string, number> | null; first: string; last: string };
type Timeline = { from: string; days: number; total: number; first_ever: string | null; last_ever: string | null; by_day: Day[]; alerts: number };
type Entry = { id: string; created_at: string; table: string; label: string | null; action: string; module: string; masked: boolean };

const MODULES: Record<string, string> = {
  accounting: 'Accounting', purchasing: 'Purchasing', pricing: 'Prices', inventory: 'Inventory', crm: 'CRM',
  hr: 'HR', payroll: 'Payroll and pay', governance: 'Governance', team: 'Team and access'
};
const ACTION: Record<string, string> = { insert: 'Added', update: 'Changed', delete: 'Deleted' };
const nice = (k: string) => { const t = k.replace(/_/g, ' '); return t.charAt(0).toUpperCase() + t.slice(1); };
const time = (v: string) => new Date(v.replace(' ', 'T')).toLocaleTimeString('en-US', { hour: 'numeric', minute: '2-digit' });
const date = (v: string | null) => (v ? new Date(v.replace(' ', 'T')).toLocaleDateString('en-US', { weekday: 'short', month: 'short', day: 'numeric', year: 'numeric' }) : 'never');

function AuditTimeline() {
  const account = useAccount();
  const allowed = !!account?.isManager;
  const [people, setPeople] = useState<Person[] | null>(null);
  const [user, setUser] = useState('');
  const [days, setDays] = useState(30);
  const [data, setData] = useState<Timeline | null>(null);
  const [openDay, setOpenDay] = useState<string | null>(null);
  const [entries, setEntries] = useState<Entry[] | null>(null);
  const [error, setError] = useState('');

  useEffect(() => {
    if (!allowed) return;
    rpc<{ people: Person[] }>('accounting', 'audit_trail_options')
      .then((o) => { setPeople(o.people || []); setError(''); })
      .catch((err: any) => setError(err.message));
  }, [allowed]);

  const load = useCallback(async () => {
    if (!user) { setData(null); return; }
    try {
      setData(null); setOpenDay(null); setEntries(null);
      setData(await rpc<Timeline>('accounting', 'audit_user_timeline', { p_user: user, p_days: days }));
      setError('');
    } catch (err: any) { setError(err.message); }
  }, [user, days]);

  useEffect(() => { load(); }, [load]);

  const showDay = async (d: string) => {
    if (openDay === d) { setOpenDay(null); return; }
    setOpenDay(d); setEntries(null);
    try {
      const p = await rpc<{ rows: Entry[] }>('accounting', 'audit_trail', {
        p_user: user, p_from: d, p_to: d, p_module: null, p_table: null, p_record: null, p_action: null, p_limit: 200, p_offset: 0
      });
      setEntries(p.rows);
    } catch (err: any) { setError(err.message); }
  };

  const max = Math.max(1, ...(data?.by_day || []).map((d) => d.total));
  const person = people?.find((p) => p.id === user);

  const head = (
    <div className="page-head">
      <div>
        <h1>Person timeline</h1>
        <p className="muted">Day by day, what one person added, changed or deleted, and in which part of the business. Open a day to see each change.</p>
      </div>
      <div className="actions">
        <Link href="/dashboard/setup/audit" className="button ghost">Audit trail</Link>
        <Link href="/dashboard/setup/audit-alerts" className="button ghost">Alerts</Link>
        <Link href="/dashboard/setup/audit-seal" className="button ghost">Seal and keeping</Link>
      </div>
    </div>
  );

  if (!account) return <div className="stack">{head}<SkeletonTable rows={6} columns={3} /></div>;
  if (!allowed) return <div className="stack">{head}<EmptyState icon="lock" title="Only an owner or admin can see this" line="Ask the owner of your company to make you an admin." /></div>;

  return (
    <div className="stack">
      {head}
      {error && <ErrorNotice title="The timeline didn’t load" message={error} onRetry={load} />}

      <section className="card stack">
        <div style={{ display: 'flex', gap: 10, alignItems: 'end', flexWrap: 'wrap' }}>
          <label>Person
            <select value={user} onChange={(e) => setUser(e.target.value)} disabled={!people}>
              <option value="">Pick someone</option>
              {(people || []).map((p) => <option key={p.id} value={p.id}>{p.name}{p.is_me ? ' (you)' : ''}</option>)}
            </select>
          </label>
          <label>Period
            <select value={days} onChange={(e) => setDays(Number(e.target.value))}>
              <option value={7}>Last 7 days</option>
              <option value={30}>Last 30 days</option>
              <option value={90}>Last 90 days</option>
              <option value={365}>Last year</option>
            </select>
          </label>
        </div>

        {!user ? (
          <EmptyState icon="user" compact title="Pick a person" line="Their changes show here, one row per day." />
        ) : !data ? (
          <SkeletonTable rows={6} columns={3} />
        ) : (
          <>
            <p style={{ margin: 0 }}>
              <strong>{person?.name || 'This person'}</strong> made {data.total.toLocaleString()} changes in the last {data.days} days
              {data.alerts > 0 ? <>, and set off <Link href="/dashboard/setup/audit-alerts">{data.alerts} alert{data.alerts === 1 ? '' : 's'}</Link></> : ''}.
              <span className="muted small"> First change ever {date(data.first_ever)}; latest {date(data.last_ever)}.</span>
            </p>
            {data.by_day.length === 0 ? (
              <EmptyState icon="search" compact title="No changes in this period" line="Try a longer period." />
            ) : (
              <div className="table-wrap">
                <table>
                  <thead><tr><th>Day</th><th>Changes</th><th>Where</th><th>Hours</th></tr></thead>
                  <tbody>
                    {data.by_day.map((d) => (
                      <DayRow key={d.day} d={d} max={max} open={openDay === d.day} entries={openDay === d.day ? entries : null} onToggle={() => showDay(d.day)} />
                    ))}
                  </tbody>
                </table>
              </div>
            )}
          </>
        )}
      </section>
    </div>
  );
}

function DayRow({ d, max, open, entries, onToggle }: { d: Day; max: number; open: boolean; entries: Entry[] | null; onToggle: () => void }) {
  const where = Object.entries(d.modules || {}).sort((a, b) => b[1] - a[1]).map(([m, n]) => `${MODULES[m] || m} ${n}`).join(', ');
  return (
    <>
      <tr>
        <td style={{ whiteSpace: 'nowrap' }}>
          <button type="button" className="ghost small" aria-expanded={open} onClick={onToggle}>{open ? '▾' : '▸'} {date(d.day)}</button>
        </td>
        <td>
          <div style={{ display: 'flex', alignItems: 'center', gap: 8 }}>
            <div aria-hidden style={{ height: 8, width: `${Math.max(4, (d.total / max) * 120)}px`, background: 'var(--accent, #4f46e5)', borderRadius: 4 }} />
            <span>{d.total}</span>
          </div>
          <div className="muted small">{d.added} added · {d.changed} changed · {d.deleted} deleted</div>
        </td>
        <td className="small">{where}</td>
        <td className="small" style={{ whiteSpace: 'nowrap' }}>{time(d.first)} to {time(d.last)}</td>
      </tr>
      {open && (
        <tr>
          <td colSpan={4}>
            {!entries ? <span className="muted small" role="status">Loading…</span> : entries.length === 0 ? <span className="muted small">No entries you can see.</span> : (
              <ul className="small" style={{ margin: 0, paddingLeft: 18 }}>
                {entries.map((e) => (
                  <li key={e.id}>
                    {time(e.created_at)} · {ACTION[e.action] || e.action} {nice(e.table)}{e.label ? ` “${e.label}”` : ''}
                    <span className="muted"> · {MODULES[e.module] || e.module}{e.masked ? ' · values hidden' : ''}</span>
                  </li>
                ))}
              </ul>
            )}
          </td>
        </tr>
      )}
    </>
  );
}
