import { useEffect, useState } from 'react';
import ErrorNotice from '@/components/ErrorNotice';
import { PlatformMark, formatWhen } from '@/components/SocialForms';
import { toast } from '@/components/Toast';
import { rpc } from '@/lib/db';
import { PLATFORM_LIMITS, takesFollowups } from '@/lib/socialText';
import useSubmit from '@/lib/useSubmit';
import ss from '@/styles/social.module.css';

// Follow-ups go under a post once it is out: the next parts of a thread, or a first comment.
export type FollowUp = { body: string; delay_minutes: number };
export const MAX_FOLLOWUPS = 10;
const MAX_LENGTH = 2000;

const DELAYS = [[0, 'straight away'], [5, 'after 5 minutes'], [30, 'after 30 minutes'], [60, 'after 1 hour'], [240, 'after 4 hours'], [1440, 'after 1 day'], [4320, 'after 3 days'], [10080, 'after 7 days']] as const;

export const shortest = (platforms: string[]) => {
  const limits = platforms.filter(takesFollowups).map((p) => PLATFORM_LIMITS[p]).filter(Boolean);
  return limits.length ? limits.reduce((a, b) => (b.limit < a.limit ? b : a)) : null;
};

// The first thing wrong with the follow-ups, checked before the post is saved
export function followUpProblem(items: FollowUp[], platforms: string[]): string | null {
  const tightest = shortest(platforms);
  const limit = Math.min(MAX_LENGTH, tightest?.limit || MAX_LENGTH);
  for (const [i, { body }] of items.entries()) {
    const used = Array.from(body.trim()).length;
    if (!used) return 'Write each follow-up, or remove the empty one.';
    if (used > limit) return `Follow-up ${i + 1} is ${used} characters. ${tightest && tightest.limit < MAX_LENGTH ? tightest.name : 'A follow-up'} allows ${limit.toLocaleString()}.`;
  }
  return null;
}

export function FollowUpsEditor({ items, onChange, platforms }: { items: FollowUp[]; onChange: (items: FollowUp[]) => void; platforms: string[] }) {
  const tightest = shortest(platforms);
  const without = [...new Set(platforms.filter((p) => !takesFollowups(p)))].map((p) => PLATFORM_LIMITS[p]?.name);
  const set = (index: number, change: Partial<FollowUp>) => onChange(items.map((item, i) => (i === index ? { ...item, ...change } : item)));
  return (
    <>
      <h3 className="social-heading">Follow-ups (optional)</h3>
      <p className="muted" style={{ marginTop: 0 }}>Go under the post by themselves once it’s out: a thread on X, Bluesky and Mastodon, a comment on Facebook, Instagram, LinkedIn and YouTube. Connected accounts only.</p>
      {items.map((item, index) => {
        const used = Array.from(item.body).length;
        return (
          <div key={index} className="social-target">
            <label>Follow-up {index + 1}
              <textarea rows={3} maxLength={MAX_LENGTH} value={item.body} onChange={(e) => set(index, { body: e.target.value })} />
            </label>
            <div className="social-target-foot">
              <small className={tightest && used > tightest.limit ? 'error' : 'muted'}>{used}{tightest ? ` / ${Math.min(MAX_LENGTH, tightest.limit).toLocaleString()} characters (${tightest.name})` : ''}</small>
              <select aria-label={`When follow-up ${index + 1} goes out`} className="social-library-pick" value={item.delay_minutes} onChange={(e) => set(index, { delay_minutes: Number(e.target.value) })}>
                {!DELAYS.some(([m]) => m === item.delay_minutes) && <option value={item.delay_minutes}>after {item.delay_minutes} minutes</option>}
                {DELAYS.map(([minutes, label]) => <option key={minutes} value={minutes}>{label}</option>)}
              </select>
              <button type="button" className="link" aria-label={`Remove follow-up ${index + 1}`} onClick={() => onChange(items.filter((_, i) => i !== index))}>Remove</button>
            </div>
          </div>
        );
      })}
      {items.length < MAX_FOLLOWUPS && <button type="button" onClick={() => onChange([...items, { body: '', delay_minutes: 0 }])}>Add a follow-up</button>}
      {items.length > 0 && without.length > 0 && <p className="muted">{without.join(' and ')} {without.length === 1 ? 'doesn’t' : 'don’t'} allow this, so follow-ups are skipped there.</p>}
    </>
  );
}

const SEND: Record<string, [string, string]> = { waiting: ['Waiting', 'scheduled'], sending: ['Sending', 'scheduled'], sent: ['Sent', 'posted'], failed: ['Didn’t go out', 'failed'], stopped: ['Stopped', 'inactive'] };

export function FollowUpsView({ postId, canEdit }: { postId: string; canEdit: boolean }) {
  const [data, setData] = useState<{ items: FollowUp[]; sends: any[] } | null>(null);
  const { busy, run } = useSubmit();
  const [error, setError] = useState('');
  // Said out loud when it can't load: someone may be about to approve words they haven't seen
  const load = () => rpc('social', 'followups_of', { p_post: postId }).then((all: any) => { setData(all); setError(''); }).catch((err: any) => setError(err.message));
  useEffect(() => { load(); }, [postId]);
  const change = (fn: string, id: string, done: string) => run(async () => {
    try { await rpc('social', fn, { p_send: id }); toast.success(done); await load(); }
    catch (err: any) { toast.error('That didn’t work', { detail: err.message }); }
  });
  if (error) return <ErrorNotice title="This post’s follow-ups didn’t load" message={error} onRetry={load} />;
  if (!data || (!data.items.length && !data.sends.length)) return null;
  return (
    <>
      <h3 className="social-heading">Follow-ups</h3>
      {data.sends.length === 0 && (
        <ol className={ss.followups}>{data.items.map((item, i) => (
          <li key={i}><p className="social-body">{item.body}</p><small className="muted">{DELAYS.find(([m]) => m === item.delay_minutes)?.[1] || `after ${item.delay_minutes} minutes`}</small></li>
        ))}</ol>
      )}
      {data.sends.length > 0 && (
        <ul className={ss.followups}>{data.sends.map((s) => (
          <li key={s.id}>
            <div className="social-target-foot">
              <span style={{ display: 'inline-flex', gap: 6, alignItems: 'center' }}><PlatformMark platform={s.platform} />{s.handle}{s.boost ? ' · from a boost rule' : ''}</span>
              <span className={`badge ${SEND[s.status]?.[1] || ''}`}>{SEND[s.status]?.[0] || s.status}</span>
            </div>
            <p className="social-body">{s.body}</p>
            <small className="muted">{s.sent_at ? formatWhen(s.sent_at) : s.status === 'waiting' ? (s.due_at ? `Due ${formatWhen(s.due_at)}` : 'After the one before it') : ''}</small>
            {s.error && s.status !== 'sent' && <p className="error small">{s.error}</p>}
            {canEdit && ['waiting', 'failed'].includes(s.status) && (
              <div className="row-actions social-left">
                {s.status === 'failed' && <button type="button" className="small" disabled={busy} onClick={() => change('retry_followup', s.id, 'We’ll try it again in the next few minutes')}>Try again</button>}
                {s.status === 'failed' && <button type="button" className="small" disabled={busy} onClick={() => change('followup_went_out', s.id, 'Marked as sent')}>It went out</button>}
                <button type="button" className="small" disabled={busy} onClick={() => change('stop_followup', s.id, 'Stopped')}>Stop</button>
              </div>
            )}
          </li>
        ))}</ul>
      )}
    </>
  );
}
