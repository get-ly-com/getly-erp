import Link from 'next/link';
import { useEffect, useMemo, useState } from 'react';
import AppShell, { useAccount } from '@/components/AppShell';
import ErrorNotice from '@/components/ErrorNotice';
import EmptyState from '@/components/EmptyState';
import FieldNav from '@/components/FieldNav';
import {
  GLYPHS, Glyph, JobForm, JobStatus, Priority, STATUS_TONE, ScheduleModal, SlaPill, addDays, clock, dayName, duration, minutesToClock, useOverview, when
} from '@/components/FieldParts';
import Icon from '@/components/Icon';
import { Avatar } from '@/components/ProjectForms';
import Skeleton from '@/components/Skeleton';
import Segmented from '@/components/ui/Segmented';
import { today } from '@/lib/api';
import { rpc } from '@/lib/db';
import s from '@/styles/field.module.css';

export default function FieldDispatch() {
  return <AppShell><DispatchApp /></AppShell>;
}

// The day for every technician on one board, with the jobs still waiting to be booked
function DispatchApp() {
  const canEdit = useAccount()?.canEdit;
  const { overview, reload: reloadOverview } = useOverview();
  const [date, setDate] = useState(today());
  const [board, setBoard] = useState<any>(null);
  const [error, setError] = useState('');
  const [booking, setBooking] = useState<{ job: any; techId?: string; time?: string } | null>(null);
  const [adding, setAdding] = useState(false);
  const [view, setView] = useState<'timeline' | 'list'>('timeline');

  const load = async (day = date) => {
    try {
      const result = await rpc('field', 'board', { p_date: day });
      setBoard(result);
      setError('');
    } catch (err: any) {
      setError(err.message);
    }
  };

  useEffect(() => {
    setBoard((current: any) => (current && current.date === date ? current : null));
    load(date);
  }, [date]);

  // Keep the "now" line and live statuses fresh while the board is open
  useEffect(() => {
    const timer = setInterval(() => load(date), 60000);
    return () => clearInterval(timer);
  }, [date]);

  const techs: any[] = board?.technicians || [];
  const queue: any[] = board?.queue || [];
  const bookedCount = techs.reduce((sum, row) => sum + row.jobs.length, 0);
  const urgentWaiting = queue.filter((job) => job.priority === 'urgent' || job.sla === 'breached' || job.sla === 'at_risk');
  const idleTechs = techs.filter((tech) => tech.works_today && !tech.away && tech.jobs.length === 0);

  // Show working hours, widened to fit any job booked outside them
  const range = useMemo(() => {
    let from = 8 * 60;
    let to = 18 * 60;
    if (techs.length) {
      from = Math.min(...techs.map((row) => row.work_start_min));
      to = Math.max(...techs.map((row) => row.work_end_min));
    }
    for (const tech of techs) for (const job of tech.jobs) {
      if (job.start_min !== null) from = Math.min(from, Math.max(0, job.start_min));
      if (job.end_min !== null) to = Math.max(to, Math.min(24 * 60, job.end_min));
    }
    from = Math.floor(from / 60) * 60;
    to = Math.ceil(to / 60) * 60;
    return { from, to, span: Math.max(60, to - from) };
  }, [board]);
  const pct = (minutes: number) => `${((Math.min(Math.max(minutes, range.from), range.to) - range.from) / range.span) * 100}%`;
  const width = (start: number, end: number) => `${((Math.min(end, range.to) - Math.max(start, range.from)) / range.span) * 100}%`;
  const hourMarks = Array.from({ length: range.span / 60 + 1 }, (_, n) => range.from + n * 60);

  const onBooked = async () => {
    await Promise.all([load(date), reloadOverview()]);
  };

  return (
    <div className="stack">
      <FieldNav />
      <div className="page-head">
        <div>
          <h1>Dispatch</h1>
          <p className="muted">Who is where, and when. Book waiting jobs into the gaps.</p>
        </div>
        {canEdit && <button className="primary" onClick={() => setAdding(true)} disabled={!overview}><Icon name="plus" size={16} /> New job</button>}
      </div>

      <div className={s.dayNav}>
        <button type="button" onClick={() => setDate(addDays(date, -1))} aria-label="Previous day"><Icon name="chevron-left" size={16} /></button>
        <button type="button" onClick={() => setDate(today())} disabled={date === today()}>Today</button>
        <button type="button" onClick={() => setDate(addDays(date, 1))} aria-label="Next day"><Icon name="chevron-right" size={16} /></button>
        <strong>{dayName(date)}</strong>
        <input type="date" aria-label="Go to day" value={date} onChange={(e) => e.target.value && setDate(e.target.value)} />
        <div className={s.segWrap}>
          <Segmented label="Board view" value={view} onChange={setView}
            options={[{ value: 'timeline', label: 'Timeline' }, { value: 'list', label: 'List' }]} />
        </div>
        <span className={`${s.toolbarEnd} ${s.num}`} role="status" aria-live="polite">{board ? `${bookedCount} booked · ${queue.length} waiting` : 'Loading the day'}</span>
      </div>

      <ErrorNotice message={error} onRetry={() => load(date)} />

      {board && (urgentWaiting.length > 0 || (queue.length > 0 && idleTechs.length > 0)) && (
        <div className={`${s.attention} ${urgentWaiting.length ? s.attentionBad : ''}`} role="note" aria-label="Needs attention">
          <Icon name="warn" size={16} />
          <span>
            <strong>Needs attention</strong>
            {[
              urgentWaiting.length ? `${urgentWaiting.length} urgent or at-risk ${urgentWaiting.length === 1 ? 'job is' : 'jobs are'} still not booked` : '',
              queue.length && idleTechs.length ? `${idleTechs.map((tech) => tech.name).join(', ')} ${idleTechs.length === 1 ? 'has' : 'have'} nothing booked today` : ''
            ].filter(Boolean).join(' · ')}
          </span>
        </div>
      )}

      <div className={s.dispatch}>
        <div style={{ display: 'grid', gap: 'var(--s-4)', minWidth: 0 }}>
          {!board ? (
            error ? null : <div className="card" aria-hidden="true" style={{ display: 'grid', gap: 12 }}>{[0, 1, 2].map((n) => <Skeleton key={n} height={56} />)}</div>
          ) : techs.length === 0 ? (
            <div className="card">
              <EmptyState icon="team" title="No technicians yet" line="Add the people who go out to customers. Their day shows up here as a timeline."
                action={{ label: 'Add a technician', href: '/dashboard/field/settings?tab=technicians' }} />
            </div>
          ) : (
            <>
              <div className={`card ${s.timeline} ${view === 'list' ? s.timelineHidden : ''}`}>
                <div className={s.timelineScroll}>
                  <div className={s.timelineInner}>
                    <div className={s.hours}>
                      <div />
                      <div className={s.hoursTrack} aria-hidden="true">
                        {hourMarks.slice(0, -1).map((mark, index) => index > 0 && (
                          <span key={mark} className={s.hourMark} style={{ left: pct(mark) }}>{clock(minutesToClock(mark)).replace(':00', '')}</span>
                        ))}
                      </div>
                    </div>
                    {techs.map((tech) => (
                      <div key={tech.id} className={s.lane}>
                        <div className={s.laneHead}>
                          <Avatar name={tech.name} size={28} />
                          <div className={s.laneName}>
                            <strong>{tech.name}</strong>
                            <span>{tech.away ? tech.away : !tech.works_today ? 'Day off' : `${tech.jobs.length} ${tech.jobs.length === 1 ? 'job' : 'jobs'} · ${clock(minutesToClock(tech.work_start_min))} to ${clock(minutesToClock(tech.work_end_min))}`}</span>
                          </div>
                        </div>
                        <div className={s.track} style={{ backgroundSize: `${100 / (range.span / 60)}% 100%` }}>
                          {tech.works_today && tech.work_start_min > range.from && <span className={s.offHours} style={{ left: 0, width: width(range.from, tech.work_start_min) }} />}
                          {tech.works_today && tech.work_end_min < range.to && <span className={s.offHours} style={{ left: pct(tech.work_end_min), right: 0 }} />}
                          {!tech.works_today && !tech.away && <span className={s.awayBand}>Doesn’t usually work on this day</span>}
                          {tech.away && <span className={s.awayBand}>{tech.away}</span>}
                          {tech.busy.map((row: any, index: number) => (
                            <span key={index} className={s.busy} style={{ left: pct(row.start_min), width: width(row.start_min, row.end_min) }} title={row.label}>{row.label}</span>
                          ))}
                          {tech.jobs.map((job: any) => (
                            <Link key={job.id} href={`/dashboard/field/jobs/${job.id}`} className={`${s.block} ${STATUS_TONE[job.status] || ''}`}
                              style={{ left: pct(job.start_min), width: width(job.start_min, job.end_min) }}
                              title={`${job.number} ${job.title} · ${job.customer_name} · ${clock(job.start_time)} to ${clock(job.end_time)}`}
                              aria-label={`${job.customer_name}, ${job.title}, ${clock(job.start_time)} to ${clock(job.end_time)}, ${job.status.replace('_', ' ')}`}>
                              <strong>{job.customer_name}</strong>
                              <span>{clock(job.start_time)} · {job.title}</span>
                            </Link>
                          ))}
                          {board.now_min !== null && board.now_min >= range.from && board.now_min <= range.to && (
                            <span className={s.nowLine} style={{ left: pct(board.now_min) }} aria-hidden="true" />
                          )}
                        </div>
                      </div>
                    ))}
                  </div>
                </div>
              </div>

              {/* Phones get the same day as a list, one technician after another */}
              <div className={`${s.agenda} ${view === 'list' ? s.agendaShow : ''}`}>
                {techs.map((tech) => (
                  <section key={tech.id} className={s.agendaTech} aria-label={tech.name}>
                    <h3><Avatar name={tech.name} size={24} />{tech.name}<span className="muted" style={{ fontWeight: 400, fontSize: 'var(--text-sm)' }}>{tech.away || (!tech.works_today ? 'Day off' : `${tech.jobs.length} ${tech.jobs.length === 1 ? 'job' : 'jobs'}`)}</span></h3>
                    {tech.jobs.length === 0 ? <div className={s.emptyDashed}>Nothing booked</div> : tech.jobs.map((job: any) => (
                      <Link key={job.id} href={`/dashboard/field/jobs/${job.id}`} className={`${s.stop} ${STATUS_TONE[job.status] || ''}`}>
                        <div className={s.stopTime}><strong>{clock(job.start_time)}</strong><span>{duration(job.estimated_minutes)}</span></div>
                        <div className={s.stopBody}>
                          <span className={s.stopTitle}>{job.customer_name}</span>
                          <span className="muted" style={{ fontSize: 'var(--text-sm)' }}>{job.title}</span>
                          <span className={s.pills} style={{ justifyContent: 'flex-start' }}><JobStatus status={job.status} /><Priority priority={job.priority} /></span>
                        </div>
                      </Link>
                    ))}
                  </section>
                ))}
              </div>
            </>
          )}
        </div>

        <aside className={s.queue} aria-label="Waiting to be booked">
          <div className={s.queueHead}>
            <h2>Waiting to be booked</h2>
            {board && <span className={`muted ${s.num}`}>{queue.length}</span>}
          </div>
          {!board ? (
            error ? null : [0, 1].map((n) => <Skeleton key={n} height={92} />)
          ) : queue.length === 0 ? (
            <div className="card"><EmptyState compact tone="done" icon="inbox" title="All booked" line="Every job has a technician and a time." /></div>
          ) : queue.map((job) => {
            const time = when(job);
            return (
              <div key={job.id} className={`${s.queueCard} ${job.priority === 'urgent' ? s.isUrgent : ''}`}>
                <Link href={`/dashboard/field/jobs/${job.id}`}>{job.title}</Link>
                <div className={s.meta}>
                  <span><strong>{job.customer_name}</strong></span>
                  <span>{job.number}</span>
                  <span><Icon name="clock" size={12} />{duration(job.estimated_minutes)}</span>
                </div>
                {job.site_address && <div className={s.meta}><span><Glyph d={GLYPHS.pin} size={12} />{job.site_address}</span></div>}
                {time.sub && job.window_date && <div className={s.meta}><span>{time.sub}</span></div>}
                <div className={s.queueFoot}>
                  <span className={s.pills} style={{ justifyContent: 'flex-start' }}><Priority priority={job.priority} /><SlaPill sla={job.sla} /></span>
                  {canEdit && techs.length > 0 && (
                    <button type="button" className="small" onClick={() => setBooking({ job })} aria-label={`Book ${job.title}`}>Book</button>
                  )}
                </div>
              </div>
            );
          })}
        </aside>
      </div>

      {booking && overview && (
        <ScheduleModal job={booking.job} technicians={overview.technicians} date={date} techId={booking.techId} time={booking.time}
          onClose={() => setBooking(null)} onSaved={onBooked} />
      )}
      {adding && overview && (
        <JobForm overview={overview} onClose={() => setAdding(false)} onSaved={onBooked} />
      )}
    </div>
  );
}
