import Link from 'next/link';
import { useCallback, useEffect, useState } from 'react';
import ErrorNotice from '@/components/ErrorNotice';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { Banner, Section, errorText } from '@/components/admin/AdminKit';
import PlatformAskModal from '@/components/admin/PlatformAskModal';
import { AiStop as Status, aiStopApi, entryLine, reasonProblems, stopHeadline } from '@/lib/aiStop';

const when = (iso: string) => new Date(iso).toLocaleString(undefined, { dateStyle: 'medium', timeStyle: 'short' });

// One button that stops every AI agent in every company, and starts them again
export default function AiStop() {
  const [status, setStatus] = useState<Status | null>(null);
  const [error, setError] = useState('');
  const [asking, setAsking] = useState(false);
  const load = useCallback(async () => {
    try { setStatus(await aiStopApi.status()); setError(''); } catch (err) { setError(errorText(err)); }
  }, []);
  useEffect(() => { load(); }, [load]);

  if (!status) return error ? <ErrorNotice title="We couldn’t load the AI stop" message={error} onRetry={load} /> : <SkeletonTable rows={4} />;
  const stopping = !status.active;
  const save = async (reason: string) => {
    await aiStopApi.set(stopping, reason);
    setAsking(false);
    toast.success(stopping ? 'All AI agents are stopped' : 'AI agents can run again');
    await load();
  };

  return (
    <div className="stack">
      {error && <Banner tone="danger">We couldn’t refresh this page: {error}. What you see may be old.</Banner>}
      <Banner tone={status.active ? 'danger' : 'note'}>
        <strong>{stopHeadline(status)}</strong>
        {status.active && status.changed_at && <> Since {when(status.changed_at)}{status.reason ? `: ${status.reason}` : ''}.</>}
      </Banner>
      <div>
        <button type="button" className={stopping ? 'danger' : 'primary'} onClick={() => setAsking(true)}>{stopping ? 'Stop all AI agents' : 'Start AI agents again'}</button>
      </div>
      <Section title="What the stop does">
        <ul style={{ margin: 0, paddingLeft: 18 }}>
          <li>Agents don’t start new work, and approved agent work is not carried out.</li>
          <li>It also pauses automatic work that runs like an agent: failed-payment follow-up, payment reminders, price changes and closing the books.</li>
          <li>A step that is already running may still finish.</li>
          <li>AI help that a person asks for, such as writing or summarising text, keeps working.</li>
          <li>Companies are not told automatically.</li>
        </ul>
      </Section>
      <Section title="History" line="The last 10 changes. They are in the audit log too.">
        {status.log.length === 0 ? <p className="muted small" style={{ margin: 0 }}>The stop has never been used.</p> : (
          <ul style={{ margin: 0, paddingLeft: 18 }}>
            {status.log.map((e) => <li key={e.at} className="small">{when(e.at)}: {entryLine(e)}</li>)}
          </ul>
        )}
      </Section>
      {asking && (
        <PlatformAskModal danger={stopping} title={stopping ? 'Stop all AI agents?' : 'Start AI agents again?'}
          line={stopping ? 'This takes effect at once, in every company.' : 'Agents and automatic work carry on from their next run. A company that stopped its own agents stays stopped.'}
          fields={[{ key: 'reason', label: 'Reason', required: stopping, help: 'Kept in the history.' }]}
          validate={(v) => reasonProblems(v.reason, stopping)}
          confirm={stopping ? 'Stop all AI agents' : 'Start again'} onSubmit={(v) => save(v.reason)} onClose={() => setAsking(false)} />
      )}
    </div>
  );
}

// Shown on the overview while the stop is on, so nobody forgets it
export function AiStopReminder() {
  const [on, setOn] = useState(false);
  useEffect(() => { aiStopApi.status().then((s) => setOn(s.active)).catch(() => undefined); }, []);   // the AI stop page shows load errors
  if (!on) return null;
  return <Banner tone="danger">AI agents are stopped in every company. <Link href="/dashboard/platform/ai-stop">Open AI stop</Link></Banner>;
}
