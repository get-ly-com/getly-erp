import Link from 'next/link';
import { useRouter } from 'next/router';
import { useEffect, useMemo, useState } from 'react';
import AppShell, { useAccount } from '@/components/AppShell';
import Drawer from '@/components/Drawer';
import ErrorNotice from '@/components/ErrorNotice';
import EmptyState from '@/components/EmptyState';
import Icon from '@/components/Icon';
import { Avatars, BudgetMeter, Health, ProjectForm, ProjectStatus, Progress, STATUS_LABELS } from '@/components/ProjectForms';
import ProjectsNav from '@/components/ProjectsNav';
import { SkeletonStats, SkeletonTable } from '@/components/Skeleton';
import { api, formatDate, money, today } from '@/lib/api';
import s from '@/styles/projects.module.css';

export default function Projects() {
  return <AppShell><ProjectsApp /></AppShell>;
}

const OPEN = ['planned', 'active', 'on_hold'];
const FILTERS = [
  { key: 'open', label: 'Open' },
  { key: 'active', label: 'Active' },
  { key: 'attention', label: 'Needs attention' },
  { key: 'done', label: 'Done' },
  { key: 'all', label: 'All' }
];
const STATUS_TONE: Record<string, string> = {
  planned: 'var(--stage-1)', active: 'var(--accent)', on_hold: 'var(--warn)', done: 'var(--good)', cancelled: 'var(--faint)'
};

function ProjectsApp() {
  const router = useRouter();
  const canEdit = useAccount()?.canEdit;
  const [projects, setProjects] = useState<any[] | null>(null);
  const [summary, setSummary] = useState<any>(null);
  const [error, setError] = useState('');
  const [adding, setAdding] = useState(false);
  const [show, setShow] = useState('open');
  const [search, setSearch] = useState('');
  const [peek, setPeek] = useState<any>(null);

  const load = async () => {
    try {
      const [list, overview] = await Promise.all([api.get('/api/projects'), api.get('/api/projects/summary')]);
      setProjects(list);
      setSummary(overview);
      setError('');
    } catch (err: any) {
      setError(err.message);
    }
  };

  useEffect(() => {
    load();
  }, []);

  const shown = useMemo(() => {
    const words = search.trim().toLowerCase();
    return (projects || [])
      .filter((row) => {
        if (show === 'open') return OPEN.includes(row.status);
        if (show === 'attention') return OPEN.includes(row.status) && ['at_risk', 'over_budget'].includes(row.stats?.health);
        if (show === 'all') return true;
        return row.status === show;
      })
      .filter((row) => !words || `${row.number} ${row.name} ${row.customer_name || ''} ${row.manager_name || ''}`.toLowerCase().includes(words));
  }, [projects, show, search]);

  const byStatus = useMemo(() => {
    const counts: Record<string, number> = {};
    for (const row of projects || []) counts[row.status] = (counts[row.status] || 0) + 1;
    return counts;
  }, [projects]);
  const total = (projects || []).length;
  const attention = (summary?.at_risk?.length || 0) + (summary?.over_budget?.length || 0);

  return (
    <div className="stack">
      <ProjectsNav />
      <div className="page-head">
        <div>
          <h1>Projects</h1>
          <p className="muted">Plan the work, track every hour against it, and turn approved time into invoices.</p>
        </div>
        {canEdit && <button className="primary" onClick={() => setAdding(true)}><Icon name="plus" size={16} /> New project</button>}
      </div>

      <ErrorNotice message={error} onRetry={() => load()} />

      {!summary ? (error ? null : <SkeletonStats count={4} />) : (
        <div className={s.tiles}>
          <div className={s.tile}>
            <span className={s.tileLabel}><Icon name="projects" size={15} /> Open projects</span>
            <span className={s.tileValue}>{summary.open_projects}</span>
            {total > 0 && (
              <>
                <div className={s.split} aria-hidden="true">
                  {Object.keys(STATUS_LABELS).filter((key) => byStatus[key]).map((key) => (
                    <span key={key} style={{ flexGrow: byStatus[key], background: STATUS_TONE[key] }} />
                  ))}
                </div>
                <div className={s.legend}>
                  {Object.keys(STATUS_LABELS).filter((key) => byStatus[key]).map((key) => (
                    <span key={key}><i style={{ background: STATUS_TONE[key] }} />{STATUS_LABELS[key]} {byStatus[key]}</span>
                  ))}
                </div>
              </>
            )}
          </div>
          <button type="button" className={`${s.tile} ${attention ? s.tileWarn : ''}`} onClick={() => setShow('attention')}
            style={{ font: 'inherit', cursor: 'pointer' }}>
            <span className={s.tileLabel}><Icon name="warn" size={15} /> Needs attention</span>
            <span className={s.tileValue}>{attention}</span>
            <span className={s.tileNote}>{summary.at_risk?.length || 0} at risk · {summary.over_budget?.length || 0} over budget</span>
          </button>
          <div className={`${s.tile} ${summary.overdue_count ? s.tileBad : ''}`}>
            <span className={s.tileLabel}><Icon name="clock" size={15} /> Overdue tasks</span>
            <span className={s.tileValue}>{summary.overdue_count}</span>
            <span className={s.tileNote}>{summary.my_open_tasks} open tasks on your plate</span>
          </div>
          <Link href="/saas/projects/approvals" className={s.tile}>
            <span className={s.tileLabel}><Icon name="money" size={15} /> Ready to bill</span>
            <span className={s.tileValue}>{money(summary.unbilled_value)}</span>
            <span className={s.tileNote}>{Number(summary.hours_waiting_approval || 0)} hours waiting for approval</span>
          </Link>
        </div>
      )}

      <div className={s.toolbar}>
        <input type="search" aria-label="Search projects" placeholder="Search by name, customer or manager" value={search} onChange={(e) => setSearch(e.target.value)} />
        <div className="tabs" role="tablist" aria-label="Show">
          {FILTERS.map((item) => (
            <button key={item.key} type="button" role="tab" aria-selected={show === item.key} className={show === item.key ? 'active' : ''} onClick={() => setShow(item.key)}>{item.label}</button>
          ))}
        </div>
        {projects && <span className={s.toolbarEnd} aria-live="polite">{shown.length} of {total} projects</span>}
      </div>

      {!projects ? (error ? null : <SkeletonTable rows={4} columns={7} />) : total === 0 ? (
        <div className="card">
          <EmptyState icon="projects" title="No projects yet" line="Make one for each job you do for a customer. Tasks, time and billing all hang off it."
            action={canEdit ? { label: 'New project', onClick: () => setAdding(true) } : undefined} />
        </div>
      ) : shown.length === 0 ? (
        <div className="card"><EmptyState compact icon="search" title="Nothing matches" line="Try another word or show all projects." action={{ label: 'Show all', onClick: () => { setShow('all'); setSearch(''); } }} /></div>
      ) : (
        <div className="card table-wrap">
          <table>
            <thead>
              <tr><th>Project</th><th>Customer</th><th>Lead</th><th>Status</th><th>Health</th><th>Progress</th><th>Hours</th><th>Due</th></tr>
            </thead>
            <tbody>
              {shown.map((row) => {
                const late = OPEN.includes(row.status) && row.end_date && row.end_date < today();
                return (
                  <tr key={row.id} onClick={(e) => { if (!(e.target as HTMLElement).closest('a')) setPeek(row); }} style={{ cursor: 'pointer' }}>
                    <td className="wrap">
                      <div className={s.projectName}>
                        <Link href={`/saas/projects/${row.id}`} onClick={(e) => { if (!e.metaKey && !e.ctrlKey) { e.preventDefault(); setPeek(row); } }}>{row.name}</Link>
                        <span className={s.projectNumber}>{row.number}{row.billing_type === 'fixed' && row.fixed_price ? ` · Fixed ${money(row.fixed_price)}` : row.hourly_rate ? ` · ${money(row.hourly_rate)}/h` : ''}</span>
                      </div>
                    </td>
                    <td className="wrap">{row.customer_name || <span className="muted">—</span>}</td>
                    <td>{row.manager_name ? <Avatars names={[row.manager_name]} /> : <span className="muted">—</span>}</td>
                    <td><ProjectStatus status={row.status} /></td>
                    <td><Health stats={row.stats} /></td>
                    <td><Progress value={row.stats?.progress} label={`${row.name} progress`} note={`${row.stats?.tasks_done || 0}/${row.stats?.tasks_total || 0}`} /></td>
                    <td><BudgetMeter used={row.stats?.hours} budget={row.budget_hours} /></td>
                    <td>{row.end_date ? <span className={late ? s.late : ''}>{formatDate(row.end_date)}</span> : <span className="muted">—</span>}</td>
                  </tr>
                );
              })}
            </tbody>
          </table>
        </div>
      )}

      <Drawer open={!!peek} title={peek?.name} subtitle={peek ? `${peek.number}${peek.customer_name ? ` · ${peek.customer_name}` : ''}` : undefined}
        onClose={() => setPeek(null)}
        footer={peek && <Link href={`/saas/projects/${peek.id}`} className="button primary always">Open project</Link>}>
        {peek && (
          <div className="stack">
            <div style={{ display: 'flex', gap: 'var(--s-2)', flexWrap: 'wrap' }}><ProjectStatus status={peek.status} /><Health stats={peek.stats} /></div>
            <dl className={s.peekFacts}>
              <dt>Lead</dt><dd>{peek.manager_name || <span className="muted">No lead</span>}</dd>
              <dt>Customer</dt><dd>{peek.customer_name || <span className="muted">Internal</span>}</dd>
              <dt>Dates</dt><dd>{peek.start_date ? formatDate(peek.start_date) : 'Not set'} to {peek.end_date ? formatDate(peek.end_date) : 'no end date'}</dd>
              <dt>Billing</dt><dd className="num">{peek.billing_type === 'fixed' && peek.fixed_price ? `Fixed ${money(peek.fixed_price)}` : peek.hourly_rate ? `${money(peek.hourly_rate)}/h` : 'Not billed'}</dd>
              <dt>Tasks</dt><dd>{peek.stats?.tasks_done || 0} of {peek.stats?.tasks_total || 0} done</dd>
              <dt>Hours</dt><dd>{Number(peek.stats?.hours || 0)}{peek.budget_hours ? ` of ${peek.budget_hours} h budget` : ' h, no budget'}</dd>
            </dl>
            <Progress value={peek.stats?.progress} label={`${peek.name} progress`} note={`${peek.stats?.tasks_done || 0}/${peek.stats?.tasks_total || 0}`} />
            <BudgetMeter used={peek.stats?.hours} budget={peek.budget_hours} />
          </div>
        )}
      </Drawer>

      {adding && (
        <ProjectForm onClose={() => setAdding(false)} onSaved={(result) => router.push(`/saas/projects/${result.id}`)} />
      )}
    </div>
  );
}
