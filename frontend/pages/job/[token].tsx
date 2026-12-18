import Head from 'next/head';
import { useRouter } from 'next/router';
import { FormEvent, useEffect, useState } from 'react';
import Icon from '@/components/Icon';
import Skeleton from '@/components/Skeleton';
import { getSupabase } from '@/lib/supabase';
import p from '@/styles/public.module.css';

// Public: the link in the "on my way" and "job done" messages. Shows the visit and lets the customer rate it.
const TOKEN = /^[0-9a-f]{64}$/;
const STATUS: Record<string, string> = {
  new: 'Booked in', scheduled: 'Booked', travelling: 'On the way', on_site: 'Technician on site', completed: 'Done', cancelled: 'Cancelled'
};
const failure = (err: any) => (err?.code === 'P0001' ? err.message : 'Something went wrong. Please try again.');

export default function PublicJob() {
  const router = useRouter();
  const token = typeof router.query.token === 'string' ? router.query.token : '';
  const [job, setJob] = useState<any>(null);
  const [missing, setMissing] = useState('');
  const [rating, setRating] = useState(0);
  const [comment, setComment] = useState('');
  const [error, setError] = useState('');
  const [busy, setBusy] = useState(false);
  const [track, setTrack] = useState<any>(null);

  const load = () => getSupabase().schema('field').rpc('job_by_token', { p_token: token }).then(({ data, error: err }) => {
    if (err) setMissing(failure(err));
    else if (!data) setMissing('This link is not available.');
    else setJob(data);
  });

  useEffect(() => {
    if (!router.isReady) return;
    if (!TOKEN.test(token)) { setMissing('This link is not available.'); return; }
    load();
  }, [router.isReady, token]);

  // While the technician is on the way, check how far away they are every minute
  useEffect(() => {
    if (job?.status !== 'travelling') { setTrack(null); return; }
    let stop = false;
    const check = () => getSupabase().schema('field').rpc('track_by_token', { p_token: token }).then(({ data }) => {
      if (stop || !data) return;
      setTrack(data);
      if (data.status !== 'travelling') load();
    });
    check();
    const timer = window.setInterval(check, 60000);
    return () => { stop = true; window.clearInterval(timer); };
  }, [job?.status, token]);

  const rate = async (event: FormEvent) => {
    event.preventDefault();
    setBusy(true);
    const { error: err } = await getSupabase().schema('field').rpc('rate_job_by_token', { p_token: token, p_rating: rating, p_comment: comment });
    setBusy(false);
    if (err) setError(failure(err));
    else await load();
  };

  return (
    <div className={p.page}>
      <Head><title>{job ? `${job.title} · ${job.company}` : 'Your visit'}</title><meta name="robots" content="noindex" /></Head>
      <div className={p.narrow} style={{ display: 'grid', gap: 16 }}>
        {missing ? (
          <div className={`${p.panel} ${p.message}`}>
            <div className="empty-state is-compact">
              <div className="empty-art" aria-hidden="true"><span className="empty-ring" /><Icon name="info" size={20} /></div>
              <h3>{missing}</h3>
            </div>
          </div>
        ) : !job ? (
          <div className={p.panel} style={{ display: 'grid', gap: 12 }}><Skeleton width="60%" height={22} /><Skeleton height={14} /></div>
        ) : (
          <>
            <div className={p.panel}>
              <p className="muted" style={{ margin: 0 }}>{job.company} · {job.number}</p>
              <h1 style={{ margin: '4px 0 6px', fontSize: 'var(--text-2xl)' }}>{job.title}</h1>
              <p style={{ margin: 0 }}><strong>{STATUS[job.status] || job.status}</strong>
                {job.status === 'travelling' && job.eta_time ? ` · arriving about ${job.eta_time}` : ''}
                {job.technician ? ` · ${job.technician}` : ''}
              </p>
              {job.status === 'travelling' && track?.minutes && (
                <p style={{ margin: '8px 0 0' }} role="status" aria-live="polite">
                  About <strong>{track.minutes} {track.minutes === 1 ? 'minute' : 'minutes'}</strong> away
                  {track.km !== null && track.km !== undefined ? ` (${track.km} km)` : ''}
                  {track.live ? '' : ' · estimate'}
                </p>
              )}
              {job.work_summary && job.status === 'completed' && <p style={{ marginBottom: 0, whiteSpace: 'pre-wrap' }}>{job.work_summary}</p>}
            </div>
            {job.can_rate && (
              <form className={p.panel} onSubmit={rate} style={{ display: 'grid', gap: 12 }}>
                <h2 style={{ margin: 0, fontSize: 'var(--text-lg)' }}>How did we do?</h2>
                <div role="group" aria-label="Rating" style={{ display: 'flex', gap: 4 }}>
                  {[1, 2, 3, 4, 5].map((n) => (
                    <button key={n} type="button" className="ghost" aria-pressed={n <= rating} aria-label={`${n} ${n === 1 ? 'star' : 'stars'}`} onClick={() => setRating(n)}
                      style={{ color: n <= rating ? 'var(--warn)' : undefined, minWidth: 44, minHeight: 44 }}>
                      <Icon name="star" size={24} />
                    </button>
                  ))}
                </div>
                <label>Anything to add? (optional)<textarea rows={3} maxLength={1000} value={comment} onChange={(e) => setComment(e.target.value)} /></label>
                {error && <p className="error" style={{ margin: 0 }}>{error}</p>}
                <button className="primary" disabled={busy || !rating} style={{ minHeight: 44 }}>Send rating</button>
              </form>
            )}
            {job.rating && (
              <div className={`${p.panel} ${p.message}`}>
                <div className="empty-state is-compact tone-done">
                  <div className="empty-art" aria-hidden="true"><span className="empty-ring" /><Icon name="check" size={20} /></div>
                  <h3>Thanks for rating us {job.rating} of 5</h3>
                </div>
              </div>
            )}
          </>
        )}
      </div>
    </div>
  );
}
