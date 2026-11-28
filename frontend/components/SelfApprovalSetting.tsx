// No self-approval (migration 1640): the person who created a bill, payment run, pay run, expense claim
// or staff loan can't approve it. On by default; only an owner can turn it off. Hidden until the
// migration is live, so the page is unchanged before then.
import { useEffect, useState } from 'react';
import { toast } from '@/components/Toast';
import { formatDate } from '@/lib/api';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';

type Setting = { enabled: boolean; reason: string | null; updated_at: string | null; can_change: boolean; approvers: number };

export default function SelfApprovalSetting() {
  const [setting, setSetting] = useState<Setting | null>(null);
  const [reason, setReason] = useState('');
  const [asking, setAsking] = useState(false);
  const { busy, run } = useSubmit();

  useEffect(() => {
    rpc<Setting>('access', 'self_approval_get').then(setSetting).catch(() => setSetting(null));
  }, []);

  if (!setting) return null;

  const save = (enabled: boolean) => run(async () => {
    try {
      const next = await rpc<Setting>('access', 'self_approval_set', { p_enabled: enabled, p_reason: enabled ? null : reason });
      setSetting(next);
      setAsking(false);
      setReason('');
      toast.success(enabled ? 'Self-approval is blocked again' : 'People can now approve their own items', { detail: 'The change is in the audit log.' });
    } catch (err: any) {
      toast.error(err.message);
    }
  });

  return (
    <div className="card">
      <h2>No self-approval</h2>
      <p className="muted">
        {setting.enabled
          ? 'Whoever created a bill, payment run, pay run, expense claim or staff loan can’t approve it; someone else has to. If nobody else in the company can approve, it goes through and is marked as self-approved in the audit log. Agents never approve these on their own.'
          : `Turned off${setting.updated_at ? ` on ${formatDate(setting.updated_at)}` : ''}: people can approve items they created.${setting.reason ? ` Reason given: ${setting.reason}` : ''}`}
      </p>
      {setting.enabled && setting.approvers < 2 && (
        <p className="muted">Only one owner or admin today, so their own items are approved and logged as self-approved.</p>
      )}
      {setting.can_change ? (
        setting.enabled ? (
          asking ? (
            <form className="stack" onSubmit={(e) => { e.preventDefault(); save(false); }}>
              <label>Why should people approve their own items?
                <textarea required minLength={5} maxLength={500} value={reason} onChange={(e) => setReason(e.target.value)} />
              </label>
              <div className="actions">
                <button type="button" onClick={() => setAsking(false)}>Cancel</button>
                <button className="danger" disabled={busy}>Turn off</button>
              </div>
            </form>
          ) : (
            <div className="actions"><button type="button" onClick={() => setAsking(true)}>Turn off…</button></div>
          )
        ) : (
          <div className="actions"><button type="button" className="primary" disabled={busy} onClick={() => save(true)}>Turn back on</button></div>
        )
      ) : (
        <p className="muted">Only an owner can change this.</p>
      )}
    </div>
  );
}
