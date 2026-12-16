import Link from 'next/link';
import { useCallback, useEffect, useState } from 'react';
import AppShell, { useAccount } from '@/components/AppShell';
import { confirmDialog } from '@/components/ConfirmDialog';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';

export default function AuditSealPage() {
  return <AppShell><AuditSeal /></AppShell>;
}

type Break = { audit_id: string; at: string; kind: 'chain' | 'removed' | 'edited'; why: string; label?: string; table?: string };
type Check = {
  ok: boolean; checked: number; purged: number; sealed_since: string | null; unsealed_new: number; unsealed_old: number;
  last_hash: string | null; breaks: Break[]; checked_at: string;
};
type Retention = {
  keep_days: number | null; purged_before: string | null; updated_at: string | null; is_owner: boolean;
  total: number; oldest: string | null; cutoff: string | null; due: number;
};

const KEEP_OPTIONS: [string, string][] = [
  ['', 'Keep everything'], ['365', '1 year'], ['730', '2 years'], ['1825', '5 years'], ['2555', '7 years'], ['3650', '10 years']
];
const KIND: Record<Break['kind'], string> = { chain: 'Missing link', removed: 'Entry removed', edited: 'Entry changed' };
const when = (v: string | null) => (v ? new Date(v.replace(' ', 'T')).toLocaleString('en-US', { month: 'short', day: 'numeric', year: 'numeric', hour: 'numeric', minute: '2-digit' }) : 'never');
const day = (v: string | null) => (v ? new Date(v.replace(' ', 'T')).toLocaleDateString('en-US', { month: 'short', day: 'numeric', year: 'numeric' }) : '');

function AuditSeal() {
  const account = useAccount();
  const allowed = !!account?.isManager;
  const [check, setCheck] = useState<Check | null>(null);
  const [keep, setKeep] = useState<Retention | null>(null);
  const [choice, setChoice] = useState('');
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();

  const loadKeep = useCallback(async () => {
    try {
      const r = await rpc<Retention>('accounting', 'audit_retention');
      setKeep(r);
      setChoice(r.keep_days ? String(r.keep_days) : '');
      setError('');
    } catch (err: any) { setError(err.message); }
  }, []);

  useEffect(() => { if (allowed) loadKeep(); }, [allowed, loadKeep]);

  const runCheck = () => run(async () => {
    try {
      const c = await rpc<Check>('accounting', 'audit_seal_check');
      setCheck(c);
      if (c.ok) toast.success('The seal holds', { detail: `${c.checked.toLocaleString()} sealed entries checked. None were changed or removed.` });
      else toast.error('The seal is broken', { detail: `${c.breaks.length} problem${c.breaks.length === 1 ? '' : 's'} found. See the list below.` });
    } catch (err: any) { toast.error('The check did not finish', { detail: err.message }); }
  });

  const saveKeep = () => run(async () => {
    try {
      await rpc('accounting', 'audit_retention_set', { p_keep_days: choice ? Number(choice) : null });
      toast.success('Saved', { detail: choice ? 'Older entries can now be cleared.' : 'Every entry is kept.' });
      await loadKeep();
    } catch (err: any) { toast.error('Not saved', { detail: err.message }); }
  });

  const purge = () => run(async () => {
    if (!keep) return;
    const ok = await confirmDialog(`Clear ${keep.due.toLocaleString()} audit entries older than ${day(keep.cutoff)}? This cannot be undone. The clear-up itself is recorded in the audit log.`);
    if (!ok) return;
    try {
      const r = await rpc<{ removed: number }>('accounting', 'audit_retention_purge');
      toast.success('Old entries cleared', { detail: `${r.removed.toLocaleString()} entries removed.` });
      await loadKeep();
    } catch (err: any) { toast.error('Nothing was cleared', { detail: err.message }); }
  });

  const head = (
    <div className="page-head">
      <div>
        <h1>Audit seal and keeping</h1>
        <p className="muted">Every new audit entry is sealed with a fingerprint that also covers the entry before it. If anyone changes or removes an entry later, the check below finds it. You also choose how long entries are kept.</p>
      </div>
      <div className="actions">
        <Link href="/dashboard/setup/audit" className="button ghost">Audit trail</Link>
        <Link href="/dashboard/setup/audit-alerts" className="button ghost">Alerts</Link>
        <Link href="/dashboard/setup/audit-timeline" className="button ghost">Person timeline</Link>
      </div>
    </div>
  );

  if (!account) return <div className="stack">{head}<SkeletonTable rows={4} columns={3} /></div>;
  if (!allowed) return <div className="stack">{head}<EmptyState icon="lock" title="Only an owner or admin can see this" line="Ask the owner of your company to check the audit seal for you." /></div>;

  return (
    <div className="stack">
      {head}
      {error && <ErrorNotice title="This page didn’t load" message={error} onRetry={loadKeep} />}

      <section className="card stack">
        <div style={{ display: 'flex', justifyContent: 'space-between', alignItems: 'center', gap: 12, flexWrap: 'wrap' }}>
          <div>
            <h2 style={{ margin: 0 }}>Check the seal</h2>
            <p className="muted small" style={{ margin: 0 }}>Recomputes every fingerprint from the entries as they are now and compares them with the seal.</p>
          </div>
          <button type="button" className="primary" disabled={busy} onClick={runCheck}>{busy && !check ? 'Checking…' : 'Check now'}</button>
        </div>

        {!check ? (
          <EmptyState icon="shield" compact title="Not checked yet" line="Run a check to confirm nobody has changed the audit log." />
        ) : (
          <div className="stack">
            <p style={{ margin: 0 }}>
              <span className={`badge ${check.ok ? 'active' : 'lost'}`}>{check.ok ? 'Seal holds' : 'Seal broken'}</span>{' '}
              {check.checked.toLocaleString()} sealed entries checked {when(check.checked_at)}.
            </p>
            <ul className="muted small" style={{ margin: 0 }}>
              <li>Sealing started {check.sealed_since ? when(check.sealed_since) : 'with the next change anyone makes'}.</li>
              {check.unsealed_old > 0 && <li>{check.unsealed_old.toLocaleString()} older entries were written before sealing started, so they cannot be checked.</li>}
              {check.unsealed_new > 0 && <li>{check.unsealed_new.toLocaleString()} newer entries have no seal. This happens only if sealing failed for a moment; look at them in the trail.</li>}
              {check.purged > 0 && <li>{check.purged.toLocaleString()} sealed entries were cleared by your own keeping rule. That is expected.</li>}
              {check.last_hash && <li>Latest fingerprint <code>{check.last_hash.slice(0, 16)}…</code> (write it down to prove later that nothing before today changed).</li>}
            </ul>
            {check.breaks.length > 0 && (
              <div className="table-wrap">
                <table>
                  <thead><tr><th>When sealed</th><th>Problem</th><th>Why?</th><th>Entry</th></tr></thead>
                  <tbody>
                    {check.breaks.map((b) => (
                      <tr key={`${b.audit_id}-${b.kind}`}>
                        <td style={{ whiteSpace: 'nowrap' }}>{when(b.at)}</td>
                        <td><span className="badge lost">{KIND[b.kind]}</span></td>
                        <td className="small">{b.why}</td>
                        <td className="small"><code>{b.audit_id.slice(0, 8)}</code>{b.label ? ` ${b.label}` : ''}</td>
                      </tr>
                    ))}
                  </tbody>
                </table>
              </div>
            )}
          </div>
        )}
      </section>

      <section className="card stack">
        <div>
          <h2 style={{ margin: 0 }}>How long to keep entries</h2>
          <p className="muted small" style={{ margin: 0 }}>Many countries expect financial records to be kept for 5 to 10 years. The shortest you can pick is 1 year.</p>
        </div>
        {!keep ? <SkeletonTable rows={2} columns={2} /> : (
          <>
            <p style={{ margin: 0 }}>
              {keep.total.toLocaleString()} entries kept{keep.oldest ? `, the oldest from ${day(keep.oldest)}` : ''}.
              {keep.purged_before ? ` Entries before ${day(keep.purged_before)} were cleared.` : ''}
            </p>
            <div style={{ display: 'flex', gap: 10, alignItems: 'end', flexWrap: 'wrap' }}>
              <label>Keep entries for
                <select value={choice} disabled={!keep.is_owner} onChange={(e) => setChoice(e.target.value)}>
                  {KEEP_OPTIONS.map(([v, l]) => <option key={v} value={v}>{l}</option>)}
                </select>
              </label>
              <button type="button" disabled={busy || !keep.is_owner || choice === (keep.keep_days ? String(keep.keep_days) : '')} onClick={saveKeep}>Save</button>
              {keep.keep_days && keep.due > 0 && (
                <button type="button" className="danger" disabled={busy || !keep.is_owner} onClick={purge}>
                  Clear {keep.due.toLocaleString()} older entries
                </button>
              )}
            </div>
            {!keep.is_owner && <p className="muted small" role="note" style={{ margin: 0 }}>Only the owner can change this or clear old entries.</p>}
            {keep.keep_days && keep.due === 0 && <p className="muted small" style={{ margin: 0 }}>Nothing is older than {day(keep.cutoff)}, so there is nothing to clear.</p>}
          </>
        )}
      </section>
    </div>
  );
}
