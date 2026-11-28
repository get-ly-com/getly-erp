import Link from 'next/link';
import { useEffect, useState } from 'react';
import Drawer from '@/components/Drawer';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import { IntegrationsLoading, OnlyManagers, dateTime } from '@/components/IntegrationsNav';
import { rpc } from '@/lib/db';

// Every module the app has, from core.module_manifest (built from the code and the live database by
// scripts/platform/build-module-manifest.mjs), with a health check run by the database each time it loads.

export const DOMAINS: [string, string][] = [
  ['sales', 'Sales'], ['money', 'Money'], ['operations', 'Operations'], ['people', 'People'],
  ['education', 'Education'], ['insights', 'Insights'], ['governance', 'Governance'], ['workspace', 'Workspace']
];

type Health = {
  status: 'ok' | 'warning' | 'broken' | 'unknown';
  problems: string[];
  tables_listed: number;
  tables_missing_count: number;
  tables_new: number;
  jobs: { name: string; found: boolean; active?: boolean; last_status?: string | null; last_run?: string | null; last_error?: string | null; failed_24h?: number }[];
};
type Mod = {
  id: string; name: string; domain: string; home_path: string; schemas: string[]; tables: number; routes: number;
  events: string[]; webhook_events: string[]; depends_on: string[]; jobs: string[]; health: Health;
};

export function HealthBadge({ health }: { health: Health }) {
  if (health.status === 'ok') return <span className="badge delivered">Healthy</span>;
  if (health.status === 'warning') return <span className="badge pending">Check</span>;
  if (health.status === 'broken') return <span className="badge failed">Broken</span>;
  return <span className="badge">Unknown</span>;
}

export default function PlatformModules() {
  const [data, setData] = useState<any>(null);
  const [error, setError] = useState('');
  const [off, setOff] = useState(false);
  const [open, setOpen] = useState<Mod | null>(null);

  const load = async () => {
    try {
      setData(await rpc('core', 'module_registry'));
      setError('');
    } catch (err: any) {
      if (err?.status === 501) setOff(true);
      else setError(err.message);
    }
  };

  useEffect(() => {
    load();
  }, []);

  if (off) return <div className="card"><EmptyState compact icon="integrations" title="Not switched on yet" line="The module list appears here once it is set up." /></div>;
  if (!data) return error ? <ErrorNotice message={error} onRetry={() => { setError(''); load(); }} /> : <IntegrationsLoading />;
  if (!data.is_manager) return <OnlyManagers />;

  const modules: Mod[] = data.modules || [];
  const count = (status: string) => modules.filter((m) => m.health.status === status).length;
  const names = Object.fromEntries(modules.map((m) => [m.id, m.name]));

  return (
    <div className="stack">
      <p className="muted">
        {modules.length} modules in 8 areas. Checked {dateTime(data.checked_at)}: {count('ok')} healthy, {count('warning')} to check, {count('broken')} broken.
        A module is broken when a table it owns is missing, and needs a check when one of its scheduled jobs is missing, paused or failed last time.
      </p>
      <ErrorNotice message={error} onRetry={() => { load(); }} />
      {DOMAINS.map(([key, label]) => {
        const rows = modules.filter((m) => m.domain === key);
        if (rows.length === 0) return null;
        return (
          <div className="card table-wrap" key={key}>
            <h2>{label}</h2>
            <table>
              <thead><tr><th>Module</th><th>Health</th><th className="num">Tables</th><th className="num">Pages</th><th>Events</th><th>Uses</th></tr></thead>
              <tbody>
                {rows.map((m) => (
                  <tr key={m.id} tabIndex={0} style={{ cursor: 'pointer' }} aria-label={`Open details for ${m.name}`}
                    onClick={() => setOpen(m)} onKeyDown={(e) => { if (e.key === 'Enter' || e.key === ' ') { e.preventDefault(); setOpen(m); } }}>
                    <td><strong>{m.name}</strong><div className="muted small" style={{ fontFamily: 'var(--font-mono)' }}>{m.schemas.join(', ') || 'pages only'}</div></td>
                    <td><HealthBadge health={m.health} />{m.health.problems.length > 0 && <div className="muted small">{m.health.problems[0]}</div>}</td>
                    <td className="num">{m.tables}</td>
                    <td className="num">{m.routes}</td>
                    <td>{m.events.length + m.webhook_events.length || '—'}</td>
                    <td className="small">{m.depends_on.map((d) => names[d] || d).join(', ') || '—'}</td>
                  </tr>
                ))}
              </tbody>
            </table>
          </div>
        );
      })}
      {open && <ModuleDrawer mod={open} names={names} onClose={() => setOpen(null)} />}
    </div>
  );
}

function ModuleDrawer({ mod, names, onClose }: { mod: Mod; names: Record<string, string>; onClose: () => void }) {
  const [detail, setDetail] = useState<any>(null);
  const [error, setError] = useState('');
  const [showTables, setShowTables] = useState(false);

  useEffect(() => {
    rpc('core', 'module_detail', { p_id: mod.id }).then(setDetail).catch((err: any) => setError(err.message));
  }, [mod.id]);

  const health: Health = detail?.health || mod.health;
  const list = (items: string[]) => (items.length ? items.join(', ') : '—');

  return (
    <Drawer open title={mod.name} subtitle={<Link href={mod.home_path}>{mod.home_path}</Link>} onClose={onClose}>
      <div className="stack">
        <ErrorNotice message={error} />
        <div><HealthBadge health={health} /></div>
        {health.problems.length > 0 && <ul>{health.problems.map((p) => <li key={p}>{p}</li>)}</ul>}
        <p className="muted small">
          {health.tables_listed} tables listed{health.tables_missing_count ? `, ${health.tables_missing_count} missing` : ''}
          {health.tables_new ? `. ${health.tables_new} newer tables match this module but are not in the list yet` : ''}.
        </p>
        <h3>Writes these events</h3>
        <p className="small">{list(mod.events)}</p>
        <h3>Sends these webhook events</h3>
        <p className="small">{list(mod.webhook_events)}</p>
        <h3>Uses</h3>
        <p className="small">{list(mod.depends_on.map((d) => names[d] || d))}</p>
        <h3>Scheduled jobs</h3>
        {health.jobs.length === 0 && <p className="muted small">None</p>}
        {health.jobs.length > 0 && (
          <div className="table-wrap">
            <table>
              <thead><tr><th>Job</th><th>Last run</th><th>Result</th></tr></thead>
              <tbody>
                {health.jobs.map((j) => (
                  <tr key={j.name}>
                    <td style={{ fontFamily: 'var(--font-mono)' }} className="small">{j.name}</td>
                    <td className="small">{!j.found ? 'Not scheduled' : j.active === false ? 'Paused' : j.last_run ? dateTime(j.last_run) : 'Not yet'}</td>
                    <td className="small">
                      {j.last_status === 'succeeded' && <span className="badge delivered">Worked</span>}
                      {j.last_status === 'failed' && <span className="badge failed">Failed</span>}
                      {Number(j.failed_24h) > 0 && <div className="muted">{j.failed_24h} failed in the last day</div>}
                    </td>
                  </tr>
                ))}
              </tbody>
            </table>
          </div>
        )}
        {detail && (
          <>
            <h3>Pages ({detail.routes.length})</h3>
            <ul className="small">{detail.routes.map((r: string) => <li key={r}>{r.includes('[') ? r : <Link href={r}>{r}</Link>}</li>)}</ul>
            <h3>Tables ({detail.tables.length})</h3>
            <button type="button" className="small" onClick={() => setShowTables(!showTables)}>{showTables ? 'Hide tables' : 'Show tables'}</button>
            {showTables && <pre className="code-block">{detail.tables.join('\n')}</pre>}
          </>
        )}
      </div>
    </Drawer>
  );
}
