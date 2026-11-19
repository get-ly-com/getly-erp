import { FormEvent, useEffect, useState } from 'react';
import AppShell from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import IntegrationsNav, { IntegrationsLoading, ShowOnce, dateTime } from '@/components/IntegrationsNav';
import { openCompany } from '@/lib/api';
import { integrationsRpc } from '@/lib/companyRpc';
import useSubmit from '@/lib/useSubmit';

export default function Sandbox() {
  return <AppShell><SandboxApp /></AppShell>;
}

function SandboxApp() {
  const [rows, setRows] = useState<any[] | null>(null);
  const [error, setError] = useState('');
  const [name, setName] = useState('');
  const [created, setCreated] = useState<{ name: string; key: string } | null>(null);
  const { busy, run } = useSubmit();

  const load = async () => {
    try { setRows(await integrationsRpc('list_sandboxes')); setError(''); } catch (err: any) { setError(err.message); }
  };
  useEffect(() => { load(); }, []);

  const make = (event: FormEvent) => {
    event.preventDefault();
    return run(async () => {
      try {
        const made = await integrationsRpc('make_sandbox_key', { p_name: name || 'Sandbox key', p_scope: 'write' });
        setCreated({ name: name || 'Sandbox key', key: made.key });
        setName('');
        await load();
      } catch (err: any) { setError(err.message); }
    });
  };

  return (
    <div className="stack">
      <IntegrationsNav />
      <div className="page-head"><div>
        <h1>Sandbox</h1>
        <p className="muted">Each sandbox key comes with its own empty company, so developers can build and test without touching your live books.</p>
      </div></div>
      {error && <ErrorNotice message={error} onRetry={load} />}
      {created && <ShowOnce title={`Sandbox key: ${created.name}`} value={created.key} onClose={() => setCreated(null)}
        note="Copy it now; it is shown only once. It reads and writes the sandbox company only." />}
      <form className="card row" onSubmit={make}>
        <input aria-label="Key name" value={name} onChange={(e) => setName(e.target.value)} placeholder="Who or what is this for? e.g. Website team" maxLength={80} />
        <button className="button primary" disabled={busy || (rows?.length ?? 0) >= 5}>{busy ? 'Making…' : 'Make a sandbox key'}</button>
      </form>
      {!rows ? <IntegrationsLoading /> : (
        <div className="card table-wrap">
          {rows.length === 0 ? <EmptyState compact icon="inbox" title="No sandboxes yet" line="Name a key above and make one. You get a fresh test company with its own key." /> : (
            <table>
              <thead><tr><th>Sandbox company</th><th>Key</th><th>Made</th><th /></tr></thead>
              <tbody>{rows.map((r) => (
                <tr key={r.id}>
                  <td>{r.company}</td>
                  <td><code>{r.key_prefix}…</code>{r.key_revoked && <span className="muted"> (revoked)</span>}</td>
                  <td>{dateTime(r.created_at)}</td>
                  <td><button className="button" type="button" onClick={() => openCompany(r.company_id)}>Open sandbox</button></td>
                </tr>
              ))}</tbody>
            </table>
          )}
          <p className="muted small">Up to 5 sandboxes per company. Manage or revoke a sandbox key from the sandbox company’s own API keys page.</p>
        </div>
      )}
    </div>
  );
}
