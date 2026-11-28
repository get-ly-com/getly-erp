// "Who can do this?" (migration 1606): one permission, every person in the company, and the reason.
// Read-only. Hides itself until the migration is applied (the first call errors).
import { FormEvent, useEffect, useState } from 'react';
import { toast } from '@/components/Toast';
import { accessApi, WhoCan } from '@/lib/access';
import a from '@/styles/access.module.css';

const csvCell = (value: unknown) => `"${String(value ?? '').replace(/"/g, '""')}"`;

export default function AccessWhoCan({ catalogue, initialKey }: { catalogue: { key: string; label?: string }[]; initialKey: string }) {
  const [ready, setReady] = useState<boolean | null>(null);
  const [key, setKey] = useState(initialKey);
  const [result, setResult] = useState<WhoCan | null>(null);
  const [busy, setBusy] = useState(false);

  useEffect(() => {
    accessApi.whoCan(initialKey).then((r) => { setResult(r); setReady(true); }).catch(() => setReady(false));
  }, [initialKey]);

  if (!ready) return null;

  const look = async (event: FormEvent) => {
    event.preventDefault();
    setBusy(true);
    try { setResult(await accessApi.whoCan(key)); } catch (err: any) { toast.error('Could not check', { detail: err.message }); }
    setBusy(false);
  };

  const download = () => {
    if (!result) return;
    const rows = [['Email', 'Base role', 'Allowed', 'Why', 'From', 'Scope'],
      ...result.people.map((p) => [p.email, p.base_role, p.allowed ? 'yes' : 'no', p.why, p.sources.join('; '), p.scopes.join('; ')])];
    const blob = new Blob([rows.map((r) => r.map(csvCell).join(',')).join('\n')], { type: 'text/csv' });
    const link = document.createElement('a');
    link.href = URL.createObjectURL(blob);
    link.download = `who-can-${result.key}.csv`;
    link.click();
    URL.revokeObjectURL(link.href);
  };

  return (
    <div className={a.section}>
      <h2>Who can do this?</h2>
      <p className="muted">Pick a permission to see everyone in the company who has it, and where it comes from. Nothing is changed here.</p>
      <form onSubmit={look} className={a.row}>
        <label>Permission
          <select value={key} onChange={(e) => setKey(e.target.value)}>
            {catalogue.map((p) => <option key={p.key} value={p.key}>{p.key}</option>)}
          </select>
        </label>
        <button className="primary" disabled={busy}>Check</button>
        {result && result.people.length > 0 && <button type="button" className="ghost" onClick={download}>Download CSV</button>}
      </form>
      {result && (
        <>
          <p>
            <strong>{result.allowed} of {result.total}</strong> {result.total === 1 ? 'person' : 'people'} can use <code>{result.key}</code>
            {result.label ? ` (${result.label})` : ''}{result.sensitive ? <span className="badge rejected" style={{ marginLeft: 8 }}>sensitive</span> : null}
          </p>
          <div className="table-wrap">
            <table>
              <thead><tr><th>Person</th><th>Base role</th><th>Answer</th><th>Why</th><th>From</th></tr></thead>
              <tbody>
                {result.people.map((p) => (
                  <tr key={p.user_id}>
                    <td>{p.email || p.user_id}</td>
                    <td>{p.base_role}</td>
                    <td><span className={`badge ${p.allowed ? 'approved' : 'rejected'}`}>{p.allowed ? 'Allowed' : 'Not allowed'}</span></td>
                    <td className="muted">{p.why}{p.allowed && p.scopes.length ? ` · ${p.scopes.join(', ')}` : ''}</td>
                    <td>{p.sources.join(', ') || '-'}</td>
                  </tr>
                ))}
              </tbody>
            </table>
          </div>
        </>
      )}
    </div>
  );
}
