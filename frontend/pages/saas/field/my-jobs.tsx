import Link from 'next/link';
import { useEffect, useState } from 'react';
import AppShell, { useAccount } from '@/components/AppShell';
import ErrorNotice from '@/components/ErrorNotice';
import EmptyState from '@/components/EmptyState';
import FieldNav from '@/components/FieldNav';
import { CompleteModal, GLYPHS, Glyph, JobStatus, Priority, STATUS_TONE, TravelModal, addDays, clock, dayName, duration, mapsLink } from '@/components/FieldParts';
import Icon from '@/components/Icon';
import Skeleton from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { today } from '@/lib/api';
import { rpc } from '@/lib/db';
import OfflineBar from '@/components/OfflineBar';
import { isOffline, recall, remember, runOrQueue } from '@/lib/offline';
import useSubmit from '@/lib/useSubmit';
import s from '@/styles/field.module.css';

export default function FieldMyJobs() {
  return <AppShell><MyJobsApp /></AppShell>;
}

const STEP: Record<string, number> = { scheduled: 1, travelling: 2, on_site: 3, completed: 4 };

// The technician's own day, built for a phone in a van: big buttons, call and map in one tap
function MyJobsApp() {
  const account = useAccount();
  const [date, setDate] = useState(today());
  const [data, setData] = useState<any>(null);
  const [error, setError] = useState('');
  const [travel, setTravel] = useState<any>(null);
  const [complete, setComplete] = useState<any>(null);
  const { busy, run } = useSubmit();

  const [savedAt, setSavedAt] = useState<number | null>(null);

  const load = async (day = date) => {
    try {
      const fresh = await rpc('field', 'my_jobs', { p_date: day });
      setData(fresh);
      remember(`field-my-jobs:${day}`, fresh);
      setSavedAt(null);
      setError('');
    } catch (err: any) {
      // No signal: the day as it was last seen, so the job buttons still work
      const cached = recall(`field-my-jobs:${day}`);
      if (isOffline() && cached) {
        setData(cached.value);
        setSavedAt(cached.at);
        setError('');
        return;
      }
      setError(err.message);
    }
  };

  // A step saved on the device shows straight away, and in the copy kept for offline
  const markLocal = (jobId: string, status: string) => {
    setData((now: any) => {
      if (!now) return now;
      const next = { ...now, jobs: now.jobs.map((j: any) => (j.id === jobId ? { ...j, status, arrived_at: status === 'on_site' ? new Date().toISOString() : j.arrived_at } : j)) };
      remember(`field-my-jobs:${date}`, next);
      return next;
    });
  };
  const afterStep = (job: any) => (result: any) => (result?.queued ? markLocal(job.id, result.status) : load());

  useEffect(() => {
    setData(null);
    load(date);
  }, [date]);

  const arrive = (job: any) => run(async () => {
    try {
      const sent = await runOrQueue('job', { p_job: job.id, p_status: 'on_site', p_data: {} }, `Arrived at ${job.number}`);
      toast.success('Marked as arrived', { detail: sent.queued ? 'Saved on this device. It sends when you’re back online.' : `${job.number} ${job.customer_name}` });
      if (sent.queued) markLocal(job.id, 'on_site'); else await load();
    } catch (err: any) {
      toast.error('Couldn’t mark as arrived', { detail: err.message });
    }
  });

  const jobs: any[] = data?.jobs || [];
  const tech = data?.technician;
  const left = jobs.filter((job) => job.status !== 'completed').length;
  const minutes = jobs.reduce((sum, job) => sum + Number(job.estimated_minutes || 0), 0);
  const next = jobs.find((job) => job.status !== 'completed' && job.status !== 'cancelled');
  const urgent = jobs.filter((job) => job.priority === 'urgent' && job.status !== 'completed').length;

  return (
    <div className="stack">
      <FieldNav />
      <div className="page-head">
        <div>
          <h1>My day</h1>
          <p className="muted">{tech ? `${tech.display_name}${tech.van_name ? ` · ${tech.van_name}` : ''}` : 'The jobs booked for you, in order.'}</p>
        </div>
      </div>

      <div className={s.dayNav}>
        <button type="button" onClick={() => setDate(addDays(date, -1))} aria-label="Previous day"><Icon name="chevron-left" size={16} /></button>
        <button type="button" onClick={() => setDate(today())} disabled={date === today()}>Today</button>
        <button type="button" onClick={() => setDate(addDays(date, 1))} aria-label="Next day"><Icon name="chevron-right" size={16} /></button>
        <strong>{dayName(date)}</strong>
        <span className={`${s.toolbarEnd} ${s.num}`} role="status" aria-live="polite">{!data ? 'Loading your day' : tech && jobs.length ? `${left} to go · ${duration(minutes)} booked` : ''}</span>
      </div>

      <ErrorNotice message={error} onRetry={() => load(date)} />

      {data && tech && next && (
        <div className={`${s.attention} ${urgent ? s.attentionBad : s.attentionGood}`} role="note" aria-label="Next up">
          <Icon name={urgent ? 'warn' : 'clock'} size={16} />
          <span>
            <strong>Next up: {clock(next.start_time)} · {next.customer_name}</strong>
            {next.title}{urgent ? ` · ${urgent} urgent ${urgent === 1 ? 'job' : 'jobs'} today` : ''}
          </span>
        </div>
      )}
      <OfflineBar saved={savedAt} />

      {!data ? (error ? null : <div style={{ display: 'grid', gap: 12 }} aria-hidden="true">{[0, 1].map((n) => <Skeleton key={n} height={180} radius={12} />)}</div>) : !tech ? (
        <div className="card">
          <EmptyState icon="team" title="You’re not set up as a technician" line="Jobs booked for you show up here, ready to start from your phone."
            action={account?.isManager ? { label: 'Add yourself as a technician', href: '/saas/field/settings?tab=technicians' } : { label: 'See all jobs', href: '/saas/field' }} />
        </div>
      ) : jobs.length === 0 ? (
        <div className="card">
          <EmptyState tone="done" icon="inbox" title={date === today() ? 'Nothing booked for today' : 'Nothing booked for this day'} line="New jobs show up here as soon as they are booked for you."
            action={{ label: 'Next day', onClick: () => setDate(addDays(date, 1)) }} secondary={{ label: 'See the board', href: '/saas/field/dispatch' }} />
        </div>
      ) : (
        <div style={{ display: 'grid', gap: 'var(--s-3)' }}>
          {jobs.map((job) => {
            const step = STEP[job.status] || 0;
            const steps = (job.checklist || []).length;
            const ticked = (job.checklist || []).filter((row: any) => row.done).length;
            return (
              <article key={job.id} className={`card ${s.visit} ${STATUS_TONE[job.status] || ''} ${job.status === 'completed' ? s.isDone : ''}`}>
                <div className={s.visitTop}>
                  <div>
                    <div className={s.visitWhen}>{clock(job.start_time)} <span className="muted" style={{ fontSize: 'var(--text-sm)', fontWeight: 500 }}>to {clock(job.end_time)}</span></div>
                    <span className="muted" style={{ fontSize: 'var(--text-xs)' }}>{job.number}{job.job_type ? ` · ${job.job_type}` : ''}</span>
                  </div>
                  <span className={s.pills}><Priority priority={job.priority} /><JobStatus status={job.status} /></span>
                </div>
                <div className={s.progressSteps} role="img" aria-label={`Step ${step} of 4: booked, on the way, on site, done`}>
                  {[1, 2, 3, 4].map((n) => <span key={n} className={step >= n ? s.on : ''} />)}
                </div>
                <div>
                  <h2 className={s.visitTitle}>{job.customer_name}</h2>
                  <p style={{ margin: '4px 0 0' }}>{job.title}</p>
                  {job.description && <p className="muted" style={{ margin: '6px 0 0', fontSize: 'var(--text-sm)' }}>{job.description}</p>}
                </div>
                <div className={s.contactLinks}>
                  {job.site_address && <a href={mapsLink(job.site_address)} target="_blank" rel="noreferrer"><Glyph d={GLYPHS.pin} /><span>{job.site_address}</span></a>}
                  {job.customer_phone && <a href={`tel:${job.customer_phone.replace(/[^\d+]/g, '')}`}><Glyph d={GLYPHS.phone} /><span>Call {job.customer_phone}</span></a>}
                </div>
                {steps > 0 && job.status !== 'completed' && <span className="muted" style={{ fontSize: 'var(--text-sm)' }}>Checklist {ticked} of {steps} done</span>}
                {account?.canEdit && (
                  <div className={s.bigActions}>
                    {job.status === 'scheduled' && <button type="button" className="primary" onClick={() => setTravel(job)}><Glyph d={GLYPHS.van} /> On my way</button>}
                    {(job.status === 'scheduled' || job.status === 'travelling') && (
                      <button type="button" className={job.status === 'travelling' ? 'primary' : ''} disabled={busy} aria-busy={busy} onClick={() => arrive(job)}><Glyph d={GLYPHS.pin} /> {busy ? 'Saving…' : 'I’ve arrived'}</button>
                    )}
                    {job.status === 'on_site' && <button type="button" className="primary" onClick={() => setComplete(job)}><Icon name="check" size={16} /> Complete job</button>}
                    <Link href={`/saas/field/jobs/${job.id}`} className="button">{job.status === 'on_site' ? 'Checklist, parts and photos' : 'Open job'}</Link>
                  </div>
                )}
              </article>
            );
          })}
        </div>
      )}

      {travel && <TravelModal offline job={travel} onClose={() => setTravel(null)} onSaved={afterStep(travel)} />}
      {complete && <CompleteModal offline job={complete} onClose={() => setComplete(null)} onSaved={afterStep(complete)} />}
    </div>
  );
}
