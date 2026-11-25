import { FormEvent, useCallback, useEffect, useState } from 'react';
import AppShell from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import { Pill, Tabs, day, when } from '@/components/GovKit';
import Modal from '@/components/Modal';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';
import g from '@/styles/governance.module.css';
import { confirmDialog } from '@/components/ConfirmDialog';

// User provisioning (SCIM 2.0) for Google Workspace, Microsoft Entra ID, Okta and other identity providers.
// The provider adds and removes people through /api/scim/v2 with a token made here. Adding someone sends them a
// normal company invite; removing them takes them out of the company. No login or outside account is created.
// Server side: core.scim_* and public.scim_call in migration 922f.
export default function Provisioning() {
  return <AppShell><ProvisioningApp /></AppShell>;
}

type Token = { id: string; name: string; hint: string; default_role: string; created_by: string | null; created_at: string; last_used_at: string | null; revoked_at: string | null; owner_ok: boolean; users: number };
type User = { id: string; user_name: string; external_id: string | null; name: string; active: boolean; role: string; last_error: string | null; updated_at: string;
  state: 'member' | 'invited' | 'invite_expired' | 'not_joined' | 'removed'; member_role: string | null };
type Event = { id: number; op: string; user_name: string | null; status: number; detail: string | null; created_at: string; token: string | null };
type Data = { tokens: Token[]; users: User[]; events: Event[] };

const STATE: Record<User['state'], { label: string; tone: 'good' | 'warn' | 'bad' | 'info' | 'muted' }> = {
  member: { label: 'In the company', tone: 'good' }, invited: { label: 'Invited, not joined yet', tone: 'info' },
  invite_expired: { label: 'Invite expired', tone: 'warn' }, not_joined: { label: 'Not invited', tone: 'warn' }, removed: { label: 'Removed', tone: 'muted' }
};
const OP: Record<string, string> = { list: 'Looked up users', get: 'Read a user', create: 'Added a user', replace: 'Updated a user', patch: 'Updated a user', delete: 'Deleted a user' };
const ROLE: Record<string, string> = { accountant: 'Accountant (can make changes)', viewer: 'Viewer (read only)' };

function ProvisioningApp() {
  const [data, setData] = useState<Data | null>(null);
  const [error, setError] = useState('');
  const [tab, setTab] = useState<'users' | 'tokens' | 'log'>('users');
  const [making, setMaking] = useState(false);
  const [shown, setShown] = useState<string | null>(null);
  const { busy, run } = useSubmit();
  const endpoint = typeof window !== 'undefined' ? `${window.location.origin}/api/scim/v2` : '/api/scim/v2';

  const load = useCallback(async () => {
    try { setData(await rpc<Data>('core', 'scim_admin')); setError(''); } catch (err: any) { setError(err.message); }
  }, []);
  useEffect(() => { load(); }, [load]);
  const copy = (text: string, what: string) => navigator.clipboard?.writeText(text).then(() => toast.success(`${what} copied`), () => toast.error('Couldn’t copy'));

  const head = (
    <div className="page-head">
      <div>
        <h1>User provisioning</h1>
        <p className="muted">Let Google Workspace, Microsoft Entra ID or Okta add people to the company and take them out when they leave.</p>
      </div>
      {data && <div className={g.actions}><button className="primary" onClick={() => setMaking(true)}>Make a token</button></div>}
    </div>
  );
  if (!data) return <div className="stack">{head}{error ? <ErrorNotice message={error} onRetry={load} /> : <SkeletonTable rows={5} />}</div>;

  const live = data.tokens.filter((t) => !t.revoked_at);
  const revoke = async (t: Token) => {
    if (!(await confirmDialog(`Revoke ${t.name}? The identity provider stops syncing straight away. People already added stay in the company.`))) return;
    run(async () => { try { await rpc('core', 'scim_token_revoke', { p_id: t.id }); toast.success('Token revoked'); load(); } catch (err: any) { toast.error('Couldn’t revoke it', { detail: err.message }); } });
  };
  const unlink = async (u: User) => {
    if (!(await confirmDialog(`Forget ${u.user_name} here? This only removes the sync record. It doesn’t remove them from the company.`))) return;
    run(async () => { try { await rpc('core', 'scim_unlink', { p_id: u.id }); toast.success('Sync record removed'); load(); } catch (err: any) { toast.error('Couldn’t remove it', { detail: err.message }); } });
  };

  return (
    <div className="stack">
      {head}
      <div className="card">
        <div className={g.section}>
          <h4>How to connect</h4>
          <ol className="small" style={{ margin: 0, paddingLeft: 18, display: 'grid', gap: 4 }}>
            <li>Make a token here and copy it. It is shown once.</li>
            <li>In your identity provider, add a SCIM app. Use this endpoint as the tenant or base URL: <code style={{ wordBreak: 'break-all' }}>{endpoint}</code> <button type="button" className="link small" onClick={() => copy(endpoint, 'Endpoint')}>Copy</button></li>
            <li>Paste the token as the secret or bearer token, then test the connection and assign people.</li>
          </ol>
          <p className="muted small">
            Each person added gets a normal invite and joins by signing in to Get-ly with that email. Turning someone off or deleting them in the identity provider
            removes them from the company. Owners and admins can’t be removed this way. Groups aren’t synced, and no login or outside account is ever created.
          </p>
        </div>
      </div>

      <Tabs<'users' | 'tokens' | 'log'> value={tab} onChange={setTab} options={[{ id: 'users', label: `Synced people (${data.users.length})` }, { id: 'tokens', label: `Tokens (${live.length})` }, { id: 'log', label: 'Recent activity' }]} />

      {tab === 'users' && (
        <div className="card table-wrap">
          {data.users.length === 0 ? <EmptyState icon="users" title="Nobody synced yet" line="Once your identity provider is connected, the people you assign show here." /> : (
            <table>
              <thead><tr><th>Person</th><th>In the provider</th><th>In Get-ly</th><th>Updated</th><th /></tr></thead>
              <tbody>
                {data.users.map((u) => (
                  <tr key={u.id}>
                    <td className="wrap"><strong>{u.name}</strong><div className="muted small">{u.user_name}</div>{u.last_error && <div className={`small ${g.bad}`}>{u.last_error}</div>}</td>
                    <td><Pill tone={u.active ? 'good' : 'muted'}>{u.active ? 'Active' : 'Turned off'}</Pill></td>
                    <td><Pill tone={STATE[u.state].tone}>{STATE[u.state].label}</Pill>{u.member_role && <div className="muted small">{u.member_role}</div>}</td>
                    <td>{day(u.updated_at)}</td>
                    <td><button className="small" disabled={busy} onClick={() => unlink(u)}>Forget</button></td>
                  </tr>
                ))}
              </tbody>
            </table>
          )}
        </div>
      )}

      {tab === 'tokens' && (
        <div className="card table-wrap">
          {data.tokens.length === 0 ? <EmptyState icon="key" title="No tokens yet" line="Make one for each identity provider you connect." action={{ label: 'Make a token', onClick: () => setMaking(true) }} /> : (
            <table>
              <thead><tr><th>Token</th><th>New people join as</th><th>Made by</th><th>Last used</th><th>Status</th><th /></tr></thead>
              <tbody>
                {data.tokens.map((t) => (
                  <tr key={t.id}>
                    <td><strong>{t.name}</strong><div className="muted small">Ends in {t.hint} · {t.users} {t.users === 1 ? 'person' : 'people'}</div></td>
                    <td>{t.default_role === 'accountant' ? 'Accountant' : 'Viewer'}</td>
                    <td>{t.created_by || '-'}{!t.owner_ok && !t.revoked_at && <div className={`small ${g.bad}`}>No longer an owner or admin, so this token doesn’t work</div>}</td>
                    <td>{t.last_used_at ? when(t.last_used_at) : 'Never'}</td>
                    <td><Pill tone={t.revoked_at ? 'muted' : 'good'}>{t.revoked_at ? `Revoked ${day(t.revoked_at)}` : 'Active'}</Pill></td>
                    <td>{!t.revoked_at && <button className="small danger" disabled={busy} onClick={() => revoke(t)}>Revoke</button>}</td>
                  </tr>
                ))}
              </tbody>
            </table>
          )}
        </div>
      )}

      {tab === 'log' && (
        <div className="card table-wrap">
          {data.events.length === 0 ? <EmptyState icon="clock" title="No activity yet" /> : (
            <table>
              <thead><tr><th>When</th><th>What</th><th>Person</th><th>Result</th></tr></thead>
              <tbody>
                {data.events.map((e) => (
                  <tr key={e.id}>
                    <td>{when(e.created_at)}<div className="muted small">{e.token || ''}</div></td>
                    <td>{OP[e.op] || e.op}</td>
                    <td>{e.user_name || '-'}</td>
                    <td>{e.status < 400 ? <Pill tone="good">Done</Pill> : <><Pill tone="bad">Refused</Pill><div className="muted small">{e.detail}</div></>}</td>
                  </tr>
                ))}
              </tbody>
            </table>
          )}
        </div>
      )}

      {making && <TokenForm onClose={() => setMaking(false)} onMade={(token) => { setMaking(false); setShown(token); setTab('tokens'); load(); }} />}
      {shown && (
        <Modal title="Copy your token now" onClose={() => setShown(null)}>
          <div className={g.fields}>
            <p style={{ margin: 0 }}>This is the only time it is shown. Get-ly keeps only a fingerprint of it.</p>
            <code style={{ wordBreak: 'break-all', padding: 8, border: '1px solid var(--border, #ddd)', borderRadius: 6 }}>{shown}</code>
            <div className="form-actions"><button onClick={() => copy(shown, 'Token')}>Copy token</button><button className="primary" onClick={() => setShown(null)}>Done</button></div>
          </div>
        </Modal>
      )}
    </div>
  );
}

function TokenForm({ onClose, onMade }: { onClose: () => void; onMade: (token: string) => void }) {
  const [name, setName] = useState('');
  const [role, setRole] = useState('viewer');
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  const submit = (e: FormEvent) => {
    e.preventDefault();
    run(async () => {
      try { setError(''); const r = await rpc<{ token: string }>('core', 'scim_token_create', { p_name: name, p_role: role }); onMade(r.token); } catch (err: any) { setError(err.message); }
    });
  };
  return (
    <Modal title="Make a provisioning token" onClose={onClose}>
      <form onSubmit={submit} className={g.fields}>
        <label>Name<input required maxLength={80} value={name} onChange={(e) => setName(e.target.value)} placeholder="Microsoft Entra ID" /></label>
        <label>New people join as<select value={role} onChange={(e) => setRole(e.target.value)}>{Object.entries(ROLE).map(([k, v]) => <option key={k} value={k}>{v}</option>)}</select></label>
        <p className="muted small" style={{ margin: 0 }}>Invites and removals run as you, so the token stops working if you stop being an owner or admin. You can change anyone’s role later on the Team page.</p>
        {error && <ErrorNotice message={error} />}
        <div className="form-actions"><button type="button" onClick={onClose}>Cancel</button><button className="primary" disabled={busy}>Make token</button></div>
      </form>
    </Modal>
  );
}
