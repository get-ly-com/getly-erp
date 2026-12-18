import Link from 'next/link';
import { useRouter } from 'next/router';
import { useEffect, useMemo, useState } from 'react';
import AppShell, { useAccount, useWords } from '@/components/AppShell';
import { pluralize } from '@/lib/industry';
import Drawer from '@/components/Drawer';
import ErrorNotice from '@/components/ErrorNotice';
import EmptyState from '@/components/EmptyState';
import Icon from '@/components/Icon';
import { Avatars, BudgetMeter, Health, ProjectForm, ProjectStatus, Progress, STATUS_LABELS } from '@/components/ProjectForms';
import ProjectProfitGuard from '@/components/ProjectProfitGuard';
import ProjectFolderBar from '@/components/ProjectFolderBar';
import ProjectsNav from '@/components/ProjectsNav';
import { SkeletonStats, SkeletonTable } from '@/components/Skeleton';
import Segmented from '@/components/ui/Segmented';
import { ShareBar, Tone } from '@/components/ui/DataViz';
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
const STATUS_TONE: Record<string, Tone> = { planned: 'neutral', active: 'accent', on_hold: 'warn', done: 'good', cancelled: 'neutral' };
type Show = 'open' | 'active' | 'attention' | 'done' | 'all';
const isAttention = (row: any) => OPEN.includes(row.status) && ['at_risk', 'over_budget'].includes(row.stats?.health);

function ProjectsApp() {
  const router = useRouter();
  const words = useWords();
  const project = words.project.toLowerCase();
  const projects_ = pluralize(words.project);
  const account = useAccount();
  const canEdit = account?.canEdit;
  const [projects, setProjects] = useState<any[] | null>(null);
  const [summary, setSummary] = useState<any>(null);
  const [error, setError] = useState('');
  const [adding, setAdding] = useState(false);
  const [show, setShowState] = useState<Show>('open');
  const [search, setSearch] = useState('');
  const [peek, setPeek] = useState<any>(null);
  const [folder, setFolder] = useState('');
  const [folderIds, setFolderIds] = useState<Set<string> | null>(null);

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

  // Deep link: /dashboard/projects?show=attention
  useEffect(() => {
    const wanted = router.query.show;
    if (typeof wanted === 'string' && FILTERS.some((f) => f.key === wanted)) setShowState(wanted as Show);
  }, [router.query.show]);
  const setShow = (next: Show) => {
    setShowState(next);
    router.replace({ pathname: router.pathname, query: next === 'open' ? {} : { show: next } }, undefined, { shallow: true });
  };

  const shown = useMemo(() => {
    const words = search.trim().toLowerCase();
    return (projects || [])
      .filter((row) => {
        if (show === 'open') return OPEN.includes(row.status);
        if (show === 'attention') return isAttention(row);
        if (show === 'all') return true;
        return row.status === show;
      })
      .filter((row) => !folderIds || folderIds.has(row.id))
      .filter((row) => !words || `${row.number} ${row.name} ${row.customer_name || ''} ${row.manager_name || ''}`.toLowerCase().includes(words));
  }, [projects, show, search, folderIds]);

  const byStatus = useMemo(() => {
    const counts: Record<string, number> = {};
    for (const row of projects || []) counts[row.status] = (counts[row.status] || 0) + 1;
    return counts;
  }, [projects]);
  const total = (projects || []).length;
  const counts: Record<Show, number> = {
    open: (projects || []).filter((row) => OPEN.includes(row.status)).length,
    active: byStatus.active || 0,
    attention: (projects || []).filter(isAttention).length,
    done: byStatus.done || 0,
    all: total
  };
  const lateProjects = (projects || []).filter((row) => OPEN.includes(row.status) && row.end_date && row.end_date < today()).length;
  const attention = (summary?.at_risk?.length || 0) + (summary?.over_budget?.length || 0);

  return (
    <div className="stack">
      <ProjectsNav />
      <div className="page-head">
        <div>
          <h1>{projects_}</h1>
          <p className="muted">Plan the work, track every hour against it, and turn approved time into invoices.</p>
        </div>
        {canEdit && (
          <div style={{ display: 'flex', gap: 'var(--s-2)', flexWrap: 'wrap' }}>
            <Link href="/dashboard/projects/templates" className="button">From a template or copy</Link>
            <button className="primary" onClick={() => setAdding(true)}><Icon name="plus" size={16} /> New {project}</button>
          </div>
        )}
      </div>

      <ErrorNotice message={error} onRetry={() => load()} />

      {summary && (
        <p className={s.headline} aria-live="polite">
          {attention || summary.overdue_count || lateProjects
            ? <>{attention} {attention === 1 ? project : pluralize(project)} need{attention === 1 ? 's' : ''} attention, {summary.overdue_count || 0} task{summary.overdue_count === 1 ? ' is' : 's are'} overdue{lateProjects ? `, ${lateProjects} past the end date` : ''}.</>
            : <>All {summary.open_projects} open {pluralize(project)} are on track.</>}
        </p>
      )}
      {summary && attention > 0 && show !== 'attention' && (
        <div className={s.callout} role="status">
          <span><b>Needs attention:</b> {summary.at_risk?.length || 0} at risk, {summary.over_budget?.length || 0} over budget.</span>
          <button type="button" className="small always" onClick={() => setShow('attention')}>Show them</button>
        </div>
      )}

      {account?.isManager && <ProjectProfitGuard tenant={account.tenantId} />}

      {!summary ? (error ? null : <SkeletonStats count={4} />) : (
        <div className={s.tiles}>
          <div className={s.tile}>
            <span className={s.tileLabel}><Icon name="projects" size={15} /> Open projects</span>
            <span className={s.tileValue}>{summary.open_projects}</span>
            {total > 0 && (
              <ShareBar title="By status" total={total} fmt={(n) => `${n} project${n === 1 ? '' : 's'}`}
                parts={Object.keys(STATUS_LABELS).filter((key) => byStatus[key]).map((key) => ({ label: `${STATUS_LABELS[key]} ${byStatus[key]}`, amount: byStatus[key], tone: STATUS_TONE[key] }))} />
            )}
          </div>
          <button type="button" className={`${s.tile} ${attention ? s.tileWarn : ''}`} onClick={() => setShow('attention')}
            aria-pressed={show === 'attention'}>
            <span className={s.tileLabel}><Icon name="warn" size={15} /> Needs attention</span>
            <span className={s.tileValue}>{attention}</span>
            <span className={s.tileNote}>{summary.at_risk?.length || 0} at risk · {summary.over_budget?.length || 0} over budget</span>
          </button>
          <Link href="/dashboard/projects/my-tasks" className={`${s.tile} ${summary.overdue_count ? s.tileBad : ''}`}>
            <span className={s.tileLabel}><Icon name="clock" size={15} /> Overdue tasks</span>
            <span className={s.tileValue}>{summary.overdue_count}</span>
            <span className={s.tileNote}>{summary.my_open_tasks} open tasks on your plate</span>
          </Link>
          <Link href="/dashboard/projects/approvals" className={s.tile}>
            <span className={s.tileLabel}><Icon name="money" size={15} /> Ready to bill</span>
            <span className={s.tileValue}>{money(summary.unbilled_value)}</span>
            <span className={s.tileNote}>{Number(summary.hours_waiting_approval || 0)} hours waiting for approval</span>
          </Link>
        </div>
      )}

      <ProjectFolderBar selected={folder} onSelect={setFolder} onFiltered={setFolderIds} />
      <div className={s.toolbar}>
        <input type="search" aria-label="Search projects" placeholder="Search by name, customer or manager" value={search} onChange={(e) => setSearch(e.target.value)} />
        <Segmented label="Show projects" value={show} onChange={setShow}
          options={FILTERS.map((item) => ({ value: item.key as Show, label: projects ? `${item.label} ${counts[item.key as Show]}` : item.label }))} />
        {(show !== 'open' || search) && <button type="button" className="small ghost always" onClick={() => { setShow('open'); setSearch(''); }}>Clear filters</button>}
        {projects && <span className={s.toolbarEnd} aria-live="polite">{shown.length} of {total} projects</span>}
      </div>

      {!projects ? (error ? null : <SkeletonTable rows={4} columns={7} />) : total === 0 ? (
        <div className="card">
          <EmptyState icon="projects" title="No projects yet" line="Make one for each job you do for a customer. Tasks, time and billing all hang off it."
            action={canEdit ? { label: 'New project', onClick: () => setAdding(true) } : undefined} />
        </div>
      ) : shown.length === 0 ? (
        <div className="card"><EmptyState compact icon="search" title="Nothing matches" line="Try another word or show all projects." action={{ label: 'Clear filters', onClick: () => { setShow('all'); setSearch(''); } }} /></div>
      ) : (
        <div className="card table-wrap">
          <table>
            <thead>
              <tr><th scope="col">{words.project}</th><th scope="col" className={s.hideSm}>{words.customer}</th><th scope="col" className={s.hideSm}>Lead</th><th scope="col" className={s.hideSm}>Status</th><th scope="col">Health</th><th scope="col">Progress</th><th scope="col" className={s.hideSm}>Hours</th><th scope="col" className={s.hideSm}>Due</th></tr>
            </thead>
            <tbody>
              {shown.map((row) => {
                const late = OPEN.includes(row.status) && row.end_date && row.end_date < today();
                return (
                  <tr key={row.id} draggable onDragStart={(e) => e.dataTransfer.setData('text/project', row.id)} onClick={(e) => { if (!(e.target as HTMLElement).closest('a')) setPeek(row); }} style={{ cursor: 'pointer' }}>
                    <td className="wrap">
                      <div className={s.projectName}>
                        <Link href={`/dashboard/projects/${row.id}`} onClick={(e) => { if (!e.metaKey && !e.ctrlKey) { e.preventDefault(); setPeek(row); } }}>{row.name}</Link>
                        <span className={s.projectNumber}>{row.number}{row.billing_type === 'fixed' && row.fixed_price ? ` · Fixed ${money(row.fixed_price)}` : row.hourly_rate ? ` · ${money(row.hourly_rate)}/h` : ''}</span>
                      </div>
                    </td>
                    <td className={`wrap ${s.hideSm}`}>{row.customer_name || <span className="muted">—</span>}</td>
                    <td className={s.hideSm}>{row.manager_name ? <Avatars names={[row.manager_name]} /> : <span className="muted">—</span>}</td>
                    <td className={s.hideSm}><ProjectStatus status={row.status} /></td>
                    <td><Health stats={row.stats} /></td>
                    <td><Progress value={row.stats?.progress} label={`${row.name} progress`} note={`${row.stats?.tasks_done || 0}/${row.stats?.tasks_total || 0}`} /></td>
                    <td className={s.hideSm}><BudgetMeter used={row.stats?.hours} budget={row.budget_hours} /></td>
                    <td className={s.hideSm}>{row.end_date ? <span className={late ? s.late : ''}>{formatDate(row.end_date)}{late ? ' · late' : ''}</span> : <span className="muted">—</span>}</td>
                  </tr>
                );
              })}
            </tbody>
          </table>
        </div>
      )}

      <Drawer open={!!peek} title={peek?.name} subtitle={peek ? `${peek.number}${peek.customer_name ? ` · ${peek.customer_name}` : ''}` : undefined}
        onClose={() => setPeek(null)}
        footer={peek && <Link href={`/dashboard/projects/${peek.id}`} className="button primary always">Open project</Link>}>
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
        <ProjectForm onClose={() => setAdding(false)} onSaved={(result) => router.push(`/dashboard/projects/${result.id}`)} />
      )}
    </div>
  );
}
