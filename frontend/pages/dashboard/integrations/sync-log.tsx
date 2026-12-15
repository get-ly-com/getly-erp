import Link from 'next/link';
import { useCallback, useEffect, useState } from 'react';
import AppShell, { useAccount } from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import IntegrationsNav, { IntegrationsLoading, OnlyManagers } from '@/components/IntegrationsNav';
import { toast } from '@/components/Toast';
import { RULE_LABEL, RUN_STATUS, SyncRun, TRIGGER_LABEL, when } from '@/lib/dataSync';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';

// Sync history: every run, every clash between ErpJoy and the other system (with the rule's pick and why),
// and every record waiting for another try.

export default function SyncLogPage() {
  return <AppShell><SyncLog /></AppShell>;
}

type Conflict = {
  id: string; job_id: string; record_ref: string; field: string; our_value: string | null; their_value: string | null;
  our_changed_at: string | null; their_changed_at: string | null; status: 'open' | 'resolved'; winner: 'ours' | 'theirs' | null;
  resolved_how: string | null; resolved_at: string | null; rule: string; suggest: { winner: 'ours' | 'theirs' | null; why: string };
};
type Retry = {
  id: string; job_id: string; record_ref: string; error: string; attempts: number; max_attempts: number;
  next_try_at: string; status: 'waiting' | 'retrying' | 'done' | 'gave_up'; updated_at: string;
};
type Data = { jobs: { id: string; name: string; conflict_rule: string }[]; runs: SyncRun[]; conflicts: Conflict[]; retries: Retry[] };

const RETRY_STATUS: Record<string, [string, string]> = {
  waiting: ['Waiting', 'pending'], retrying: ['Trying again', 'pending'], done: ['Fixed', 'active'], gave_up: ['Gave up', 'failed']
};

function SyncLog() {
  const account = useAccount();
  const manager = account?.role === 'owner' || account?.role === 'admin';
  const [data, setData] = useState<Data | null>(null);
  const [error, setError] = useState('');
  const [job, setJob] = useState('');
  const busy = useSubmit();

  const load = useCallback(async () => {
    try { setData(await rpc<Data>('planning', 'sync_log', { p_job: job || null })); setError(''); }
    catch (err: any) { setError(err.message); }
  }, [job]);
  useEffect(() => { if (account?.tenantId && manager) load(); }, [account?.tenantId, manager, load]);

  if (account && !manager) return <div className="stack"><IntegrationsNav /><div className="page-head"><h1>Sync history</h1></div><OnlyManagers /></div>;
  if (!data) return <div className="stack"><IntegrationsNav />{error ? <ErrorNotice message={error} onRetry={load} /> : <IntegrationsLoading />}</div>;

  const jobName = (id: string) => data.jobs.find((j) => j.id === id)?.name || 'Deleted sync';
  const open = data.conflicts.filter((c) => c.status === 'open');
  const settled = data.conflicts.filter((c) => c.status === 'resolved');
  const autoCount = open.filter((c) => c.rule !== 'ask_me').length;

  const act = (task: () => Promise<unknown>, ok: string, fail: string) => busy.run(async () => {
    try { await task(); toast.success(ok); load(); }
    catch (err: any) { toast.error(fail, { detail: err.message }); }
  });
  const resolve = (c: Conflict, winner: 'ours' | 'theirs') =>
    act(() => rpc('planning', 'sync_conflict_resolve', { p_id: c.id, p_winner: winner }), 'Clash settled', 'Not settled');
  const applyRules = () => busy.run(async () => {
    try {
      const n = await rpc<number>('planning', 'sync_conflicts_apply_rules');
      toast.success(`${n} clash${n === 1 ? '' : 'es'} settled by the rules`); load();
    } catch (err: any) { toast.error('Not settled', { detail: err.message }); }
  });
  const retry = (r: Retry, action: 'retry_now' | 'give_up') =>
    act(() => rpc('planning', 'sync_retry_action', { p_id: r.id, p_action: action }),
      action === 'retry_now' ? 'It will be tried again in the next few minutes' : 'Stopped trying', 'Not changed');

  return (
    <div className="stack">
      <IntegrationsNav />
      <div className="page-head">
        <div><h1>Sync history</h1><p className="muted">What each sync did, where the two sides disagreed, and what is waiting to be tried again.</p></div>
        <div>
          <select value={job} onChange={(e) => setJob(e.target.value)} aria-label="Which sync">
            <option value="">All syncs</option>
            {data.jobs.map((j) => <option key={j.id} value={j.id}>{j.name}</option>)}
          </select>{' '}
          <Link href="/dashboard/integrations/sync" className="button">Set up syncs</Link>
        </div>
      </div>

      <section className="card" id="clashes">
        <div className="page-head">
          <h2>Clashes to settle ({open.length})</h2>
          {autoCount > 0 && <button disabled={busy.busy} onClick={applyRules}>Settle {autoCount} by the rules</button>}
        </div>
        <p className="muted">A clash is when the same field changed in ErpJoy and in the other system since the last sync.</p>
        {open.length === 0 ? <EmptyState icon="check" title="Nothing to settle" line="Both sides agree." compact /> : (
          <table>
            <thead><tr><th>Sync</th><th>Record</th><th>Field</th><th>In ErpJoy</th><th>In the other system</th><th>Suggested</th><th /></tr></thead>
            <tbody>
              {open.map((c) => (
                <tr key={c.id}>
                  <td>{jobName(c.job_id)}<div className="muted">{RULE_LABEL[c.rule]}</div></td>
                  <td>{c.record_ref}</td>
                  <td>{c.field}</td>
                  <td>{c.our_value ?? '(empty)'}<div className="muted">{when(c.our_changed_at)}</div></td>
                  <td>{c.their_value ?? '(empty)'}<div className="muted">{when(c.their_changed_at)}</div></td>
                  <td>{c.suggest.winner ? (c.suggest.winner === 'ours' ? 'Keep ErpJoy' : 'Take theirs') : 'Your call'}
                    <div className="muted">Why? {c.suggest.why}</div></td>
                  <td className="num">
                    <button className="small" disabled={busy.busy} onClick={() => resolve(c, 'ours')}>Keep ErpJoy</button>{' '}
                    <button className="small" disabled={busy.busy} onClick={() => resolve(c, 'theirs')}>Take theirs</button>
                  </td>
                </tr>
              ))}
            </tbody>
          </table>
        )}
        {settled.length > 0 && (
          <details>
            <summary>Settled in the last 30 days ({settled.length})</summary>
            <table>
              <thead><tr><th>When</th><th>Sync</th><th>Record</th><th>Field</th><th>Kept</th><th>Why</th></tr></thead>
              <tbody>
                {settled.map((c) => (
                  <tr key={c.id}>
                    <td>{when(c.resolved_at)}</td><td>{jobName(c.job_id)}</td><td>{c.record_ref}</td><td>{c.field}</td>
                    <td>{c.winner === 'ours' ? `ErpJoy: ${c.our_value ?? '(empty)'}` : `Theirs: ${c.their_value ?? '(empty)'}`}</td>
                    <td>{c.resolved_how}</td>
                  </tr>
                ))}
              </tbody>
            </table>
          </details>
        )}
      </section>

      <section className="card" id="retries">
        <h2>Waiting to try again</h2>
        <p className="muted">Records that failed are tried again after 5, 15, 60 and then 240 minutes. After the last try they stop and stay here.</p>
        {data.retries.length === 0 ? <EmptyState icon="check" title="Nothing waiting" line="No records failed recently." compact /> : (
          <table>
            <thead><tr><th>Sync</th><th>Record</th><th>Problem</th><th className="num">Tries</th><th>Next try</th><th>Status</th><th /></tr></thead>
            <tbody>
              {data.retries.map((r) => {
                const [label, pill] = RETRY_STATUS[r.status];
                return (
                  <tr key={r.id}>
                    <td>{jobName(r.job_id)}</td><td>{r.record_ref}</td><td>{r.error}</td>
                    <td className="num">{r.attempts} of {r.max_attempts}</td>
                    <td>{r.status === 'waiting' ? when(r.next_try_at) : '—'}</td>
                    <td><span className={`badge ${pill}`}>{label}</span></td>
                    <td className="num">
                      {(r.status === 'waiting' || r.status === 'gave_up') && <button className="small" disabled={busy.busy} onClick={() => retry(r, 'retry_now')}>Retry now</button>}{' '}
                      {(r.status === 'waiting' || r.status === 'retrying') && <button className="small" disabled={busy.busy} onClick={() => retry(r, 'give_up')}>Give up</button>}
                    </td>
                  </tr>
                );
              })}
            </tbody>
          </table>
        )}
      </section>

      <section className="card">
        <h2>Runs</h2>
        {data.runs.length === 0 ? <EmptyState icon="inbox" title="No runs yet" line="Runs appear here once a sync starts." compact /> : (
          <table>
            <thead><tr><th>Started</th><th>Sync</th><th>Why it ran</th><th>Result</th><th className="num">Read</th><th className="num">Saved</th><th className="num">Skipped</th><th className="num">Failed</th><th className="num">Clashes</th><th>Note</th></tr></thead>
            <tbody>
              {data.runs.map((r) => {
                const [label, pill] = RUN_STATUS[r.status] || [r.status, 'draft'];
                return (
                  <tr key={r.id}>
                    <td>{when(r.started_at || r.queued_at)}</td><td>{jobName(r.job_id)}</td><td>{TRIGGER_LABEL[r.trigger] || r.trigger}</td>
                    <td><span className={`badge ${pill}`}>{label}</span></td>
                    <td className="num">{r.read_count}</td><td className="num">{r.written}</td><td className="num">{r.skipped}</td>
                    <td className="num">{r.failed}</td><td className="num">{r.conflicts}</td><td>{r.message || '—'}</td>
                  </tr>
                );
              })}
            </tbody>
          </table>
        )}
      </section>
    </div>
  );
}
