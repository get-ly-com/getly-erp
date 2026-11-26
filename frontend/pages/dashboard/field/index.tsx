import Link from 'next/link';
import { useRouter } from 'next/router';
import { useEffect, useState } from 'react';
import AppShell, { useAccount } from '@/components/AppShell';
import Drawer from '@/components/Drawer';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import FieldNav from '@/components/FieldNav';
import { JobForm, JobStatus, Priority, STATUS_TONE, SlaPill, useOverview, when } from '@/components/FieldParts';
import Icon from '@/components/Icon';
import { SkeletonStats, SkeletonTable } from '@/components/Skeleton';
import { isUuid } from '@/lib/api';
import Segmented from '@/components/ui/Segmented';
import { rpc } from '@/lib/db';
import s from '@/styles/field.module.css';

export default function FieldJobs() {
  return <AppShell><FieldJobsApp /></AppShell>;
}

const FILTERS = [
  { key: 'open', label: 'Open' },
  { key: 'new', label: 'Unscheduled' },
  { key: 'scheduled', label: 'Scheduled' },
  { key: 'on_site', label: 'On site' },
  { key: 'completed', label: 'Completed' },
  { key: 'cancelled', label: 'Cancelled' },
  { key: 'all', label: 'All' }
];

function FieldJobsApp() {
  const router = useRouter();
  const canEdit = useAccount()?.canEdit;
  const { overview, error: overviewError, reload } = useOverview();
  const [jobs, setJobs] = useState<any[] | null>(null);
  const [error, setError] = useState('');
  const [status, setStatus] = useState('open');
  const [sla, setSla] = useState('');
  const [tech, setTech] = useState('');
  const [search, setSearch] = useState('');
  const [adding, setAdding] = useState(false);
  const [preview, setPreview] = useState<any>(null);
  const agreement = typeof router.query.agreement === 'string' && isUuid(router.query.agreement) ? router.query.agreement : '';

  const load = async () => {
    try {
      const filter: Record<string, string> = { status: sla ? 'all' : status };
      if (search.trim()) filter.search = search.trim();
      if (tech) filter.technician_id = tech;
      if (sla) filter.sla = sla;
      if (agreement) filter.agreement_id = agreement;
      setJobs(await rpc('field', 'list_jobs', { p_filter: filter }));
      setError('');
    } catch (err: any) {
      setError(err.message);
    }
  };

  // Search waits for a pause in typing
  useEffect(() => {
    const timer = setTimeout(load, search ? 250 : 0);
    return () => clearTimeout(timer);
  }, [status, sla, tech, search, agreement]);

  const counts = overview?.counts;
  const technicians = overview?.technicians || [];
  const filtered = status !== 'open' || !!sla || !!tech || !!search || !!agreement;
  const setupNeeded = overview && technicians.length === 0;

  const clearAll = () => { setStatus('open'); setSla(''); setTech(''); setSearch(''); if (agreement) router.replace('/dashboard/field'); };

  const pickSla = (value: string) => {
    setSla(sla === value ? '' : value);
    if (sla !== value) setStatus('all');
    else setStatus('open');
  };

  return (
    <div className="stack">
      <FieldNav />
      <div className="page-head">
        <div>
          <h1>Jobs</h1>
          <p className="muted">Every visit to a customer, from the first call to the signed sheet and the invoice.</p>
        </div>
        {canEdit && <button className="primary" onClick={() => setAdding(true)} disabled={!overview}><Icon name="plus" size={16} /> New job</button>}
      </div>

      <ErrorNotice message={error || overviewError} onRetry={() => { load(); reload(); }} />

      {setupNeeded && overview.role !== 'viewer' && (
        <div className={s.callout}>
          <Icon name="info" size={16} />
          <span>Jobs can be booked once you have a technician. <Link href="/dashboard/field/settings?tab=technicians">Add your first technician</Link> and a few job types.</span>
        </div>
      )}

      {!counts ? (overviewError ? null : <SkeletonStats count={4} />) : (
        <div className={s.tiles}>
          <button type="button" className={`${s.tile} ${counts.unscheduled ? s.tileWarn : ''}`} aria-pressed={status === 'new' && !sla}
            onClick={() => { setSla(''); setStatus(status === 'new' ? 'open' : 'new'); }}>
            <span className={s.tileLabel}><Icon name="inbox" size={15} /> Waiting to be booked</span>
            <span className={s.tileValue}>{counts.unscheduled}</span>
            <span className={s.tileNote}>{counts.unscheduled ? 'Book them from Dispatch' : 'Nothing waiting'}</span>
          </button>
          <Link href="/dashboard/field/dispatch" className={s.tile}>
            <span className={s.tileLabel}><Icon name="scheduler" size={15} /> Booked for today</span>
            <span className={s.tileValue}>{counts.today}</span>
            <span className={s.tileNote}>See the day on the board</span>
          </Link>
          <button type="button" className={s.tile} aria-pressed={status === 'on_site' && !sla} onClick={() => { setSla(''); setStatus(status === 'on_site' ? 'open' : 'on_site'); }}>
            <span className={s.tileLabel}><Icon name="clock" size={15} /> Out on jobs now</span>
            <span className={s.tileValue}>{counts.in_progress}</span>
            <span className={s.tileNote}>On the way or on site</span>
          </button>
          <button type="button" className={`${s.tile} ${counts.breached ? s.tileBad : counts.at_risk ? s.tileWarn : ''}`} aria-pressed={!!sla}
            onClick={() => pickSla(counts.breached ? 'breached' : 'at_risk')}>
            <span className={s.tileLabel}><Icon name="warn" size={15} /> Agreement targets</span>
            <span className={s.tileValue}>{counts.breached + counts.at_risk}</span>
            <span className={s.tileNote}>{counts.breached} missed · {counts.at_risk} at risk</span>
          </button>
        </div>
      )}

      {agreement && (
        <div className={s.callout}>
          <Icon name="info" size={16} />
          <span>Showing the jobs under one service agreement.<Link href="/dashboard/field" scroll={false}>Show all jobs</Link></span>
        </div>
      )}

      {counts && !sla && (counts.breached > 0 || counts.at_risk > 0 || counts.unscheduled > 0) && (
        <div className={`${s.attention} ${counts.breached ? s.attentionBad : ''}`} role="note" aria-label="Needs attention">
          <Icon name="warn" size={16} />
          <span>
            <strong>Needs attention</strong>
            {[
              counts.breached ? `${counts.breached} ${counts.breached === 1 ? 'job has' : 'jobs have'} missed an agreement target` : '',
              counts.at_risk ? `${counts.at_risk} at risk of missing one` : '',
              counts.unscheduled ? `${counts.unscheduled} waiting to be booked` : ''
            ].filter(Boolean).join(' · ')}
          </span>
          {(counts.breached > 0 || counts.at_risk > 0) && <button type="button" className="small" onClick={() => pickSla(counts.breached ? 'breached' : 'at_risk')}>Show {counts.breached ? 'missed' : 'at risk'}</button>}
          {counts.unscheduled > 0 && <Link href="/dashboard/field/dispatch" className="button small">Book on Dispatch</Link>}
        </div>
      )}

      <div className={s.toolbar} role="search" aria-label="Find jobs">
        <input type="search" aria-label="Search jobs" placeholder="Search by job, customer, address or number" value={search} onChange={(e) => setSearch(e.target.value)} />
        <div className={s.segWrap}>
          <Segmented label="Show jobs" value={sla ? ('' as string) : status}
            onChange={(value) => { setSla(''); setStatus(value); }}
            options={FILTERS.map((item) => ({
              value: item.key,
              label: item.key === 'new' && counts ? `${item.label} (${counts.unscheduled})`
                : item.key === 'on_site' && counts ? `${item.label} (${counts.in_progress})` : item.label
            }))} />
        </div>
        {technicians.length > 1 && (
          <select aria-label="Technician" value={tech} onChange={(e) => setTech(e.target.value)}>
            <option value="">Every technician</option>
            {technicians.map((row: any) => <option key={row.id} value={row.id}>{row.display_name}</option>)}
          </select>
        )}
        {filtered && <button type="button" className="small ghost" onClick={clearAll}>Clear filters</button>}
        <span className={`${s.toolbarEnd} ${s.num}`} role="status" aria-live="polite">
          {jobs ? `${jobs.length} ${jobs.length === 1 ? 'job' : 'jobs'}${sla ? (sla === 'breached' ? ' that missed a target' : ' at risk') : ''}` : 'Loading jobs'}
        </span>
      </div>

      {!jobs ? (error ? null : <SkeletonTable rows={5} columns={5} />) : jobs.length === 0 ? (
        <div className="card">
          {filtered ? (
            <EmptyState compact icon="search" title="Nothing matches" line="Try another word or show every open job."
              action={{ label: 'Clear filters', onClick: clearAll }} />
          ) : (
            <EmptyState icon="scheduler" title="No open jobs" line="Add a job when a customer calls. Book it with a technician, and they finish it on their phone."
              action={canEdit ? { label: 'New job', onClick: () => setAdding(true) } : undefined}
              secondary={{ label: 'See finished jobs', onClick: () => setStatus('completed') }} />
          )}
        </div>
      ) : (
        <div className={`card ${s.list}`}>
          {jobs.map((job) => {
            const time = when(job);
            return (
              <div key={job.id} className={`${s.jobRow} ${STATUS_TONE[job.status] || ''}`}
                onClick={(e) => { if (!(e.target as HTMLElement).closest('a')) setPreview(job); }}>
                <div className={s.jobMain}>
                  <Link href={`/dashboard/field/jobs/${job.id}`} className={s.jobTitle}>{job.title}</Link>
                  <span className={s.jobNumber}>{job.number}{job.job_type ? ` · ${job.job_type}` : ''}{job.source === 'agreement' || job.agreement_id ? ' · Agreement' : ''}{job.source === 'follow_up' ? ' · Return visit' : ''}</span>
                </div>
                <div className={`${s.cell} ${s.hideSm}`}>
                  <span><strong>{job.customer_name}</strong></span>
                  <span className={s.cellSub}>{job.site_address || 'No address'}</span>
                </div>
                <div className={s.cell}>
                  <span>{time.main}</span>
                  {time.sub && <span className={s.cellSub}>{time.sub}</span>}
                </div>
                <div className={`${s.cell} ${s.hideSm}`}>
                  <span>{job.technician || <span className="muted">No one yet</span>}</span>
                </div>
                <div className={s.pills}>
                  <Priority priority={job.priority} />
                  <SlaPill sla={job.sla} />
                  <JobStatus status={job.status} />
                </div>
              </div>
            );
          })}
        </div>
      )}

      <Drawer open={!!preview} title={preview?.title} subtitle={preview ? `${preview.number}${preview.job_type ? ` · ${preview.job_type}` : ''}` : undefined}
        onClose={() => setPreview(null)}
        footer={preview && <Link href={`/dashboard/field/jobs/${preview.id}`} className="button primary">Open full job</Link>}>
        {preview && (
          <div className="stack">
            <div className={s.pills}><Priority priority={preview.priority} /><SlaPill sla={preview.sla} /><JobStatus status={preview.status} /></div>
            <dl className={s.previewList}>
              <dt>Customer</dt><dd>{preview.customer_name || '-'}</dd>
              <dt>Address</dt><dd>{preview.site_address || 'No address'}</dd>
              <dt>When</dt><dd>{when(preview).main}{when(preview).sub ? ` · ${when(preview).sub}` : ''}</dd>
              <dt>Technician</dt><dd>{preview.technician || 'No one yet'}</dd>
            </dl>
          </div>
        )}
      </Drawer>

      {adding && overview && (
        <JobForm overview={overview} onClose={() => setAdding(false)} onSaved={async (result) => { await reload(); router.push(`/dashboard/field/jobs/${result.id}`); }} />
      )}
    </div>
  );
}
