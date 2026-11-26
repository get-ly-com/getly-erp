import { useState } from 'react';
import { OfflineProblem, dismissProblem, keepMine, useOffline } from '@/lib/offline';

const time = (at: number | string) => new Date(at).toLocaleString(undefined, { weekday: 'short', hour: 'numeric', minute: '2-digit' });

// Shown on screens that work with no signal: says when you're offline, what is waiting to send,
// when the screen's data was last updated, and any change that clashed with the office.
// saved: when the data on screen was last fetched (shown when it is an older copy).
// job: only show problems for this field job.
export default function OfflineBar({ saved, job, always }: { saved?: number | null; job?: string; always?: boolean }) {
  const { online, pending, problems, flush } = useOffline();
  const mine = problems.filter((row) => !job || row.job === job);
  const waiting = (job ? pending.filter((op) => (op.job || op.args.p_job) === job) : pending).length;
  if (online && !waiting && !mine.length && !always) return null;
  return (
    <>
      {(!online || waiting > 0 || always) && (
        <p className="notice" role="status" style={{ display: 'flex', gap: 12, alignItems: 'center', flexWrap: 'wrap' }}>
          <span style={{ flex: 1, minWidth: 200 }}>
            {online ? (waiting ? 'Sending your changes. ' : '') : 'You’re offline. '}
            {waiting
              ? `${waiting} ${waiting === 1 ? 'change is' : 'changes are'} saved on this device and ${online ? 'sending now' : 'will send when you’re back online'}.`
              : online ? 'Everything is sent.' : 'You can keep working. Changes are saved on this device.'}
            {saved ? ` Last updated ${time(saved)}.` : ''}
          </span>
          {online && waiting > 0 && <button className="small always" onClick={() => flush()}>Send now</button>}
        </p>
      )}
      {mine.map((problem) => <ProblemCard key={problem.id} problem={problem} />)}
    </>
  );
}

function ProblemCard({ problem }: { problem: OfflineProblem }) {
  const [busy, setBusy] = useState(false);
  const act = async (task: () => Promise<void>) => {
    setBusy(true);
    try { await task(); } finally { setBusy(false); }
  };
  // A cancelled job or a refusal can't be forced through, so there is only "OK"
  const forceable = problem.type === 'conflict' && !(problem.clashes || []).some((row) => row.what === 'status');
  return (
    <div className="notice" role="alert" style={{ borderColor: 'var(--warn)', display: 'grid', gap: 8 }}>
      <strong>{problem.type === 'conflict' ? `“${problem.op.label}” clashed with a change from the office` : `“${problem.op.label}” didn’t go through`}</strong>
      <span>{problem.message}{problem.type === 'conflict' ? '. Nothing was overwritten.' : ''}</span>
      <span className="muted" style={{ fontSize: 'var(--text-xs)' }}>Made {time(problem.op.at)}</span>
      <div style={{ display: 'flex', gap: 8, flexWrap: 'wrap' }}>
        {forceable ? (
          <>
            <button className="small primary" disabled={busy} onClick={() => act(() => keepMine(problem.id))}>Keep mine</button>
            <button className="small" disabled={busy} onClick={() => act(() => dismissProblem(problem.id))}>Keep the office’s</button>
          </>
        ) : (
          <button className="small" disabled={busy} onClick={() => act(() => dismissProblem(problem.id))}>OK</button>
        )}
      </div>
    </div>
  );
}
