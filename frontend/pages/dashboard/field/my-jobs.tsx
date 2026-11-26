import Link from 'next/link';
import { useRouter } from 'next/router';
import { useEffect, useState } from 'react';
import AppShell, { useAccount } from '@/components/AppShell';
import ErrorNotice from '@/components/ErrorNotice';
import EmptyState from '@/components/EmptyState';
import FieldJobOffline, { OfflineShell, hasSavedSignIn } from '@/components/FieldJobOffline';
import FieldNav from '@/components/FieldNav';
import { CompleteModal, GLYPHS, Glyph, JobStatus, Priority, STATUS_TONE, TravelModal, addDays, clock, dayName, duration, mapsLink } from '@/components/FieldParts';
import Icon from '@/components/Icon';
import OfflineBar from '@/components/OfflineBar';
import Skeleton from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { today } from '@/lib/api';
import { rpc } from '@/lib/db';
import { queueField } from '@/lib/offline';
import { overlayJob, useFieldPack } from '@/lib/offlineStoreField';
import s from '@/styles/field.module.css';

// Opened with no signal, the usual shell can't check the account, so a light one is used instead.
// It still needs this phone to have signed in before (the saved sign-in), and the data kept on the phone.
export default function FieldMyJobs() {
  const [start, setStart] = useState<'online' | 'offline' | ''>('');
  useEffect(() => setStart(navigator.onLine === false && hasSavedSignIn() ? 'offline' : 'online'), []);
  if (start === 'offline') return <OfflineShell><MyJobsApp /></OfflineShell>;
  return <AppShell><MyJobsApp /></AppShell>;
}

const STEP: Record<string, number> = { scheduled: 1, travelling: 2, on_site: 3, completed: 4 };
const ACTIVE = ['travelling', 'on_site'];
const at = (when: number) => new Date(when).toLocaleTimeString(undefined, { hour: 'numeric', minute: '2-digit' });

// The technician's own day, built for a phone in a van: big buttons, call and map in one tap.
// Today and the next two days are kept on the phone, so the whole day works with no signal.
function MyJobsApp() {
  const account = useAccount();
  const router = useRouter();
  const field = useFieldPack();
  const { pack, online, pending } = field;
  const [date, setDate] = useState(today());
  const [other, setOther] = useState<any>(null); // a day outside what is kept on the phone
  const [otherError, setOtherError] = useState('');
  const [travel, setTravel] = useState<any>(null);
  const [complete, setComplete] = useState<any>(null);
  const openId = typeof router.query.job === 'string' ? router.query.job : '';
  // Opened offline there is no account check, so the role kept with the jobs decides
  const canEdit = account ? !!account.canEdit : !!pack?.role && pack.role !== 'viewer';

  // Ask the service worker to keep this screen, so it opens with no signal tomorrow too
  useEffect(() => {
    if (!online) return;
    navigator.serviceWorker?.ready.then((reg) => reg.active?.postMessage({ type: 'getly-warm', urls: ['/dashboard/field/my-jobs'] })).catch(() => undefined);
  }, [online]);

  const kept = pack ? Array.from({ length: 3 }, (_, n) => addDays(pack.today, n)) : [];
  const inPack = !!pack && kept.includes(date);

  useEffect(() => {
    if (!pack || inPack) { setOther(null); setOtherError(''); return; }
    setOther(null);
    rpc('field', 'my_jobs', { p_date: date }).then((fresh) => { setOther(fresh); setOtherError(''); })
      .catch((err) => setOtherError(online ? err.message : 'This day isn’t kept on your phone. Today and the next two days are; other days need signal.'));
  }, [date, inPack, !!pack]);

  const open = (job: any) => router.push({ pathname: router.pathname, query: { job: job.id } }, undefined, { shallow: true });
  const back = () => router.push({ pathname: router.pathname }, undefined, { shallow: true });

  const arrive = async (job: any) => {
    try {
      await queueField(job.id, 'status', { status: 'on_site', data: {}, base_technician: job.technician_id || '' }, `Arrived at ${job.number}`);
      toast.success('Marked as arrived', { detail: online ? `${job.number} ${job.customer_name}` : 'Saved on this phone. It sends when you’re back online.' });
    } catch (err: any) {
      toast.error('Couldn’t mark as arrived', { detail: err.message });
    }
  };

  // The open job, straight from the copy on the phone
  if (openId && pack) {
    const job = field.jobs.find((row) => row.id === openId);
    if (job) return <div className="stack"><FieldNav /><FieldJobOffline job={job} pack={pack} canEdit={canEdit} online={online} onBack={back} /></div>;
    return (
      <div className="stack">
        <FieldNav />
        <div className="card">
          <EmptyState icon="inbox" title="This job isn’t kept on your phone" line="Only your jobs for today and the next two days work offline."
            action={{ label: 'Back to my day', onClick: back }} secondary={online ? { label: 'Open the full job', href: `/dashboard/field/jobs/${openId}` } : undefined} />
        </div>
      </div>
    );
  }

  const tech = pack?.technician;
  const jobs: any[] = inPack
    ? field.jobs.filter((job) => job.date === date || (date === pack!.today && ACTIVE.includes(job.status) && job.date !== date))
    : (other?.jobs || []).map((job: any) => overlayJob(job, pending, pack));
  const left = jobs.filter((job) => job.status !== 'completed').length;
  const minutes = jobs.reduce((sum, job) => sum + Number(job.estimated_minutes || 0), 0);
  const next = jobs.find((job) => job.status !== 'completed' && job.status !== 'cancelled');
  const urgent = jobs.filter((job) => job.priority === 'urgent' && job.status !== 'completed').length;
  const ready = !!pack && (inPack || other || otherError);

  return (
    <div className="stack">
      <FieldNav />
      <div className="page-head">
        <div>
          <h1>My day</h1>
          <p className="muted">{tech ? `${tech.display_name}${tech.van_name ? ` · ${tech.van_name}` : ''}` : 'The jobs booked for you, in order.'}</p>
        </div>
        {pack && (
          <div style={{ display: 'flex', gap: 8, alignItems: 'center', flexWrap: 'wrap' }}>
            <span className="muted" style={{ fontSize: 'var(--text-sm)' }} role="status">{field.refreshing ? 'Updating…' : field.savedAt ? `Updated ${at(field.savedAt)}` : ''}</span>
            {online && <button type="button" className="small" onClick={() => field.refresh()} disabled={field.refreshing}>Update now</button>}
          </div>
        )}
      </div>

      <div className={s.dayNav}>
        <button type="button" onClick={() => setDate(addDays(date, -1))} aria-label="Previous day"><Icon name="chevron-left" size={16} /></button>
        <button type="button" onClick={() => setDate(today())} disabled={date === today()}>Today</button>
        <button type="button" onClick={() => setDate(addDays(date, 1))} aria-label="Next day"><Icon name="chevron-right" size={16} /></button>
        <strong>{dayName(date)}</strong>
        <span className={`${s.toolbarEnd} ${s.num}`} role="status" aria-live="polite">{!ready ? 'Loading your day' : tech && jobs.length ? `${left} to go · ${duration(minutes)} booked` : ''}</span>
      </div>

      {!pack && !field.loading && <ErrorNotice title="Your day isn’t on this phone yet" message={online ? field.error : 'Open My day once with signal, and it will work offline after that.'} onRetry={online ? () => field.refresh() : undefined} />}
      {pack && !inPack && <ErrorNotice message={otherError} />}

      {pack && tech && next && (
        <div className={`${s.attention} ${urgent ? s.attentionBad : s.attentionGood}`} role="note" aria-label="Next up">
          <Icon name={urgent ? 'warn' : 'clock'} size={16} />
          <span>
            <strong>Next up: {clock(next.start_time)} · {next.customer_name}</strong>
            {next.title}{urgent ? ` · ${urgent} urgent ${urgent === 1 ? 'job' : 'jobs'} today` : ''}
          </span>
        </div>
      )}
      <OfflineBar saved={online ? null : field.savedAt} />

      {!ready ? (field.loading || !pack ? (pack || field.loading ? <div style={{ display: 'grid', gap: 12 }} aria-hidden="true">{[0, 1].map((n) => <Skeleton key={n} height={180} radius={12} />)}</div> : null) : null) : !tech ? (
        <div className="card">
          <EmptyState icon="team" title="You’re not set up as a technician" line="Jobs booked for you show up here, ready to start from your phone."
            action={account?.isManager ? { label: 'Add yourself as a technician', href: '/dashboard/field/settings?tab=technicians' } : { label: 'See all jobs', href: '/dashboard/field' }} />
        </div>
      ) : jobs.length === 0 ? (
        <div className="card">
          <EmptyState tone="done" icon="inbox" title={date === today() ? 'Nothing booked for today' : 'Nothing booked for this day'} line="New jobs show up here as soon as they are booked for you."
            action={{ label: 'Next day', onClick: () => setDate(addDays(date, 1)) }} secondary={{ label: 'See the board', href: '/dashboard/field/dispatch' }} />
        </div>
      ) : (
        <div style={{ display: 'grid', gap: 'var(--s-3)' }}>
          {jobs.map((job) => {
            const step = STEP[job.status] || 0;
            const steps = (job.checklist || []).length;
            const ticked = (job.checklist || []).filter((row: any) => row.done).length;
            const kept = inPack;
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
                <span className="muted" style={{ fontSize: 'var(--text-sm)' }}>
                  {steps > 0 && job.status !== 'completed' ? `Checklist ${ticked} of ${steps} done` : ''}
                  {job.waiting ? `${steps > 0 && job.status !== 'completed' ? ' · ' : ''}${job.waiting} ${job.waiting === 1 ? 'change' : 'changes'} waiting to send` : ''}
                </span>
                {canEdit && (
                  <div className={s.bigActions}>
                    {job.status === 'scheduled' && <button type="button" className="primary" onClick={() => setTravel(job)}><Glyph d={GLYPHS.van} /> On my way</button>}
                    {(job.status === 'scheduled' || job.status === 'travelling') && (
                      <button type="button" className={job.status === 'travelling' ? 'primary' : ''} onClick={() => arrive(job)}><Glyph d={GLYPHS.pin} /> I’ve arrived</button>
                    )}
                    {job.status === 'on_site' && <button type="button" className="primary" onClick={() => setComplete(job)}><Icon name="check" size={16} /> Complete job</button>}
                    {kept
                      ? <button type="button" onClick={() => open(job)}>{job.status === 'on_site' ? 'Checklist, parts and photos' : 'Open job'}</button>
                      : <Link href={`/dashboard/field/jobs/${job.id}`} className="button">Open job</Link>}
                  </div>
                )}
                {!canEdit && kept && <div><button type="button" onClick={() => open(job)}>Open job</button></div>}
              </article>
            );
          })}
        </div>
      )}

      {travel && <TravelModal offline job={travel} onClose={() => setTravel(null)} onSaved={() => undefined} />}
      {complete && <CompleteModal offline job={complete} onClose={() => setComplete(null)} onSaved={() => undefined} />}
    </div>
  );
}
