import Link from 'next/link';
import { FormEvent, useCallback, useEffect, useState } from 'react';
import AppShell, { useAccount } from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
import gs from '@/styles/governance.module.css';
import ErrorNotice from '@/components/ErrorNotice';
import Modal from '@/components/Modal';
import Skeleton from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { ApiError } from '@/lib/api';
import { currentTenantId, rpc } from '@/lib/db';
import { getSupabase } from '@/lib/supabase';
import useSubmit from '@/lib/useSubmit';
import { GROUPS, SOURCES, type SourceDef } from '@/lib/discoverySources/catalogue';

// Data sources for Discovery: public registers, maps, buying signals and contact lookups.
// Free sources work straight away; the rest use your own key, so you pay the provider directly.
// Keys are stored encrypted and only the server can read them.

export default function DiscoverySourcesPage() {
  return <AppShell><DiscoverySources /></AppShell>;
}

type Row = {
  code: string; is_active: boolean; config: Record<string, string>; has_key: boolean; daily_cap: number; used_today: number;
  runs: number; last_run_at: string | null; last_found: number | null; last_error: string | null; found_total: number;
};
type Call = { code: string; host: string; ok: boolean; http_status: number | null; ms: number | null; error: string | null; is_test: boolean; at: string };
type State = { can_manage: boolean; connectors: Row[]; calls: Call[] };
type RunOut = { test: boolean; found: number; added: number; evidence: number; contacts_saved: number | null; check: { summary: string } | null; preview: { title: string; line: string; url?: string | null }[] };

const COST: Record<SourceDef['cost'], [string, string]> = {
  free: ['active', 'Free'],
  free_key: ['new', 'Free key'],
  your_key: ['archived', 'Your key, pay per use']
};

const when = (iso: string | null) => (iso ? new Date(iso).toLocaleString(undefined, { dateStyle: 'medium', timeStyle: 'short' }) : 'Never');

async function runRoute(body: Record<string, unknown>): Promise<RunOut> {
  const [{ data }, tenant] = await Promise.all([getSupabase().auth.getSession(), currentTenantId()]);
  const response = await fetch('/api/discovery/sources/run', {
    method: 'POST',
    headers: { 'Content-Type': 'application/json', Authorization: `Bearer ${data.session?.access_token || ''}` },
    body: JSON.stringify({ tenant, ...body })
  }).catch(() => { throw new ApiError('We can’t reach Get-ly right now. Check your connection and try again.', 0); });
  const json = await response.json().catch(() => null);
  if (!response.ok) throw new ApiError(json?.error || 'That didn’t work. Please try again.', response.status);
  return json as RunOut;
}

function DiscoverySources() {
  const account = useAccount();
  const canEdit = account?.canEdit !== false;
  const [state, setState] = useState<State | null>(null);
  const [error, setError] = useState('');
  const [editing, setEditing] = useState<SourceDef | null>(null);
  const [running, setRunning] = useState<SourceDef | null>(null);
  const busy = useSubmit();

  const load = useCallback(async () => {
    try { setState(await rpc<State>('discovery', 'source_connectors_list')); setError(''); }
    catch (err: any) { setError(err.message); }
  }, []);
  useEffect(() => { if (account?.tenantId) load(); }, [account?.tenantId, load]);

  if (error) return <div className="stack"><div className="card"><ErrorNotice title="Sources didn’t load" message={error} onRetry={load} /></div></div>;

  const rowOf = (code: string) => state?.connectors.find((c) => c.code === code);

  const toggle = (def: SourceDef, on: boolean) => busy.run(async () => {
    try {
      await rpc('discovery', 'save_source_connector', { p_code: def.code, p_active: on, p_config: null, p_daily_cap: null, p_secret: null });
      toast.success(on ? `${def.name} is on` : `${def.name} is off`);
      await load();
    } catch (err: any) { toast.error('Not changed', { detail: err.message }); }
  });

  const test = (def: SourceDef) => busy.run(async () => {
    try {
      const out = await runRoute({ code: def.code, action: 'test' });
      const first = out.check?.summary || (out.preview[0] ? `${out.preview[0].title}: ${out.preview[0].line}` : 'It answered, with nothing for those settings.');
      toast.success(`${def.name} works`, { detail: first.slice(0, 200) });
    } catch (err: any) { toast.error(`${def.name} test didn’t work`, { detail: err.message }); }
    await load();
  });

  return (
    <div className="stack">
      <div className="page-head">
        <div>
          <h1>Data sources</h1>
          <p className="muted">Where Discovery looks for new customers. Each source adds prospects with the evidence behind them and a link to where it came from. Free sources work straight away. The others use your own key, so you pay the provider only for what you use.</p>
        </div>
        <div className="row-actions"><Link href="/saas/discovery" className="button">Back to Discovery</Link></div>
      </div>

      {state && state.connectors.some((r) => r.last_error) && (
        <p className="notice" role="status"><strong>Needs attention:</strong> {state.connectors.filter((r) => r.last_error).map((r) => SOURCES.find((x) => x.code === r.code)?.name || r.code).join(', ')} failed on the last run. Open Settings on {state.connectors.filter((r) => r.last_error).length === 1 ? 'it' : 'each'} to check the key, then Test.</p>
      )}
      {!state ? <div role="status" aria-label="Loading sources"><Skeleton height={300} /></div> : GROUPS.map((group) => (
        <div className="card" key={group.id}>
          <h2 style={{ marginTop: 0 }}>{group.title}</h2>
          <p className="muted" style={{ marginTop: -6 }}>{group.line}</p>
          <div className="table-wrap">
            <table>
              <thead><tr><th>Source</th><th className={gs.phoneHide}>Cost</th><th className={gs.phoneHide}>Today</th><th>Last run</th><th><span className="sr-only">Actions</span></th></tr></thead>
              <tbody>
                {SOURCES.filter((s) => s.group === group.id).map((def) => {
                  const row = rowOf(def.code);
                  const ready = !def.needsKey || row?.has_key;
                  return (
                    <tr key={def.code}>
                      <td className="wrap">
                        <strong>{def.name}</strong>{' '}
                        {row?.is_active ? <span className="badge active">On</span> : <span className="badge archived">Off</span>}
                        {!def.verified && <> <span className="badge new" title={def.verifyNote}>Unverified</span></>}
                        <div className="muted">{def.finds}</div>
                        {!def.verified && def.verifyNote && <div className="muted" style={{ fontSize: 12 }}>{def.verifyNote}</div>}
                        {row?.last_error && <ErrorNotice message={`Last run: ${row.last_error}`} />}
                      </td>
                      <td className={gs.phoneHide}><span className={`badge ${COST[def.cost][0]}`}>{COST[def.cost][1]}</span><div className="muted" style={{ fontSize: 12 }}>{def.costNote}</div></td>
                      <td className={gs.phoneHide}>{row ? `${row.used_today} of ${row.daily_cap}` : <span className="muted">Not set up</span>}</td>
                      <td>
                        {when(row?.last_run_at || null)}
                        {row?.last_found != null && <div className="muted">{row.last_found} found · {row.found_total} in total</div>}
                      </td>
                      <td>
                        <div className="row-actions" style={{ flexWrap: 'wrap' }}>
                          {state.can_manage && <button type="button" className="ghost small" aria-label={`${row ? 'Settings for' : 'Set up'} ${def.name}`} onClick={() => setEditing(def)} disabled={busy.busy}>{row ? 'Settings' : 'Set up'}</button>}
                          {state.can_manage && row && ready && (
                            <button type="button" className="ghost small" aria-label={`${row.is_active ? 'Turn off' : 'Turn on'} ${def.name}`} onClick={() => toggle(def, !row.is_active)} disabled={busy.busy}>{row.is_active ? 'Turn off' : 'Turn on'}</button>
                          )}
                          {canEdit && row && ready && <button type="button" className="ghost small" aria-label={`Test ${def.name}`} onClick={() => test(def)} disabled={busy.busy}>Test</button>}
                          {canEdit && row?.is_active && <button type="button" className="small" aria-label={`Run ${def.name}`} onClick={() => setRunning(def)} disabled={busy.busy}>Run</button>}
                        </div>
                      </td>
                    </tr>
                  );
                })}
              </tbody>
            </table>
          </div>
        </div>
      ))}

      {state && (
        <div className="card table-wrap">
          <h2 style={{ marginTop: 0 }}>Recent calls</h2>
          {state.calls.length === 0 ? <p className="muted">Nothing yet. Every call to an outside service is listed here. Use Test on a source above to make the first one.</p> : (
            <table>
              <thead><tr><th>When</th><th>Source</th><th>Service</th><th>Result</th><th>Time</th></tr></thead>
              <tbody>
                {state.calls.map((c, i) => (
                  <tr key={i}>
                    <td>{when(c.at)}</td>
                    <td>{SOURCES.find((s) => s.code === c.code)?.name || c.code}{c.is_test && <span className="muted"> · test</span>}</td>
                    <td>{c.host}</td>
                    <td className="wrap">{c.ok ? <span className="badge active">OK</span> : <span className="badge overdue">{c.http_status || 'Failed'}</span>}{c.error && <span className="muted"> {c.error}</span>}</td>
                    <td>{c.ms != null ? `${(c.ms / 1000).toFixed(1)}s` : ''}</td>
                  </tr>
                ))}
              </tbody>
            </table>
          )}
          <p className="muted" style={{ marginTop: 12 }}>Get-ly only uses official APIs and public feeds. It never scrapes websites that forbid it, and never LinkedIn or Facebook.</p>
        </div>
      )}

      {editing && <SettingsForm def={editing} row={rowOf(editing.code)} onClose={() => setEditing(null)} onSaved={async () => { setEditing(null); await load(); }} />}
      {running && <RunForm def={running} row={rowOf(running.code)} onClose={() => setRunning(null)} onDone={load} />}
    </div>
  );
}

function SettingsForm({ def, row, onClose, onSaved }: { def: SourceDef; row?: Row; onClose: () => void; onSaved: () => void }) {
  const [values, setValues] = useState<Record<string, string>>(() => ({ ...(row?.config || {}) }));
  const [key, setKey] = useState('');
  const [cap, setCap] = useState(String(row?.daily_cap ?? def.defaultCap));
  const [error, setError] = useState('');
  const busy = useSubmit();
  const fields = [...def.fields, ...(def.settings || [])];

  const save = (event: FormEvent) => {
    event.preventDefault();
    busy.run(async () => {
      try {
        const config: Record<string, string> = {};
        for (const f of fields) if (values[f.name]?.trim()) config[f.name] = values[f.name].trim();
        const willHaveKey = !def.needsKey || row?.has_key || !!key.trim();
        await rpc('discovery', 'save_source_connector', {
          p_code: def.code, p_active: row ? null : willHaveKey, p_config: config, p_daily_cap: Math.round(Number(cap) || 0), p_secret: key.trim() || null
        });
        toast.success(`${def.name} saved`, { detail: key ? 'Your key is stored encrypted. Only the server can read it.' : undefined });
        onSaved();
      } catch (err: any) { setError(err.message); }
    });
  };

  const removeKey = () => {
    if (!window.confirm(`Remove the ${def.name} key? The source turns off. Prospects already found stay.`)) return;
    busy.run(async () => {
      try { await rpc('discovery', 'save_source_connector', { p_code: def.code, p_active: null, p_config: null, p_daily_cap: null, p_secret: '' }); toast.success('Key removed'); onSaved(); }
      catch (err: any) { setError(err.message); }
    });
  };

  return (
    <Modal title={`${def.name} settings`} onClose={onClose}>
      <form onSubmit={save}>
        <p className="muted">{def.finds} <a href={def.docsUrl} target="_blank" rel="noopener noreferrer">About this source</a></p>
        {def.needsKey && (
          <>
            <label>{def.keyLabel || 'API key'}{row?.has_key ? ' (saved, leave empty to keep it)' : ''}
              <input type="password" autoComplete="off" value={key} onChange={(e) => setKey(e.target.value)} placeholder={row?.has_key ? '••••••••' : 'Paste your key'} required={!row?.has_key} />
            </label>
            <p className="muted" style={{ fontSize: 13 }}>{def.keyHelp} {def.keyUrl && <a href={def.keyUrl} target="_blank" rel="noopener noreferrer">Get a key</a>}</p>
          </>
        )}
        <div className="form-grid">
          {fields.map((f) => (
            <label key={f.name}>{f.label}
              {f.multiline
                ? <textarea rows={4} value={values[f.name] || ''} placeholder={f.placeholder} onChange={(e) => setValues((v) => ({ ...v, [f.name]: e.target.value }))} />
                : <input value={values[f.name] || ''} placeholder={f.placeholder} onChange={(e) => setValues((v) => ({ ...v, [f.name]: e.target.value }))} />}
              {f.help && <span className="muted" style={{ fontSize: 12 }}>{f.help}</span>}
            </label>
          ))}
          <label>Most runs a day
            <input type="number" min={0} max={5000} value={cap} onChange={(e) => setCap(e.target.value)} />
            <span className="muted" style={{ fontSize: 12 }}>Tests count too. {def.cost === 'your_key' ? 'This keeps your provider bill in check.' : 'This keeps us polite to a free service.'}</span>
          </label>
        </div>
        <ErrorNotice message={error} />
        <div className="form-actions">
          <button disabled={busy.busy} className="primary">Save</button>
          {row?.has_key && <button type="button" onClick={removeKey} disabled={busy.busy}>Remove key</button>}
          <button type="button" onClick={onClose}>Cancel</button>
        </div>
      </form>
    </Modal>
  );
}

function RunForm({ def, row, onClose, onDone }: { def: SourceDef; row?: Row; onClose: () => void; onDone: () => void }) {
  const [values, setValues] = useState<Record<string, string>>(() => ({ ...(row?.config || {}) }));
  const [out, setOut] = useState<RunOut | null>(null);
  const [error, setError] = useState('');
  const busy = useSubmit();

  const run = (event: FormEvent) => {
    event.preventDefault();
    setError('');
    busy.run(async () => {
      try {
        const result = await runRoute({ code: def.code, action: 'run', input: values });
        setOut(result);
        if (result.contacts_saved != null) toast.success(`${result.contacts_saved} ${result.contacts_saved === 1 ? 'person' : 'people'} saved`, { detail: 'They are on the Find people page.' });
        else toast.success(`${result.found} found, ${result.added} new`, { detail: result.evidence ? `${result.evidence} pieces of evidence saved.` : undefined });
      } catch (err: any) { setError(err.message); }
      onDone();
    });
  };

  return (
    <Modal title={`Run ${def.name}`} onClose={onClose}>
      <form onSubmit={run}>
        <div className="form-grid">
          {def.fields.map((f) => (
            <label key={f.name}>{f.label}
              {f.multiline
                ? <textarea rows={4} value={values[f.name] || ''} placeholder={f.placeholder} onChange={(e) => setValues((v) => ({ ...v, [f.name]: e.target.value }))} />
                : <input value={values[f.name] || ''} placeholder={f.placeholder} onChange={(e) => setValues((v) => ({ ...v, [f.name]: e.target.value }))} />}
            </label>
          ))}
        </div>
        {def.cost === 'your_key' && <p className="muted" style={{ fontSize: 13 }}>This uses credits on your {def.name} account.</p>}
        <ErrorNotice message={error} />
        {out && (
          <div style={{ marginTop: 8 }} role="status" aria-live="polite">
            {out.check && <p><strong>{out.check.summary}</strong></p>}
            {out.preview.length === 0 ? <p className="muted">Nothing found for that.</p> : (
              <ul style={{ paddingLeft: 18 }}>
                {out.preview.map((p, i) => (
                  <li key={i}><strong>{p.title}</strong> <span className="muted">{p.line}</span>{p.url && <> · <a href={p.url} target="_blank" rel="noopener noreferrer">Source</a></>}</li>
                ))}
              </ul>
            )}
            {out.contacts_saved != null
              ? <Link href="/saas/discovery/contacts" className="button">See people</Link>
              : <Link href="/saas/discovery" className="button">See prospects</Link>}
          </div>
        )}
        <div className="form-actions">
          <button disabled={busy.busy} className="primary">{out ? 'Run again' : 'Run'}</button>
          <button type="button" onClick={onClose}>Close</button>
        </div>
      </form>
    </Modal>
  );
}
