// Clickwrap terms (migration 8550): write terms, publish versions, copy the website snippet, see who accepted what.
import { FormEvent, useCallback, useEffect, useState } from 'react';
import AppShell from '@/components/AppShell';
import DocsNav from '@/components/DocsNav';
import ErrorNotice from '@/components/ErrorNotice';
import EmptyState from '@/components/EmptyState';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { rpc } from '@/lib/db';
import { errorText } from '@/lib/revenue';
import dm from '@/styles/docs.module.css';
import r from '@/styles/revenue.module.css';

type Terms = { id: string; name: string; public_key: string; active: boolean; version: number | null; version_id: string | null; published_at: string | null;
  summary: string | null; required_version: number | null; acceptances: number; on_required: number; people: number };
type Version = { id: string; version: number; summary: string | null; major: boolean; sha256: string; published_at: string; body: string; acceptances: number };
type Acceptance = { id: string; version: number; sha256: string; signer_email: string | null; signer_name: string | null; external_id: string | null;
  ip: string | null; user_agent: string | null; page_url: string | null; origin: string | null; accepted_at: string };

export default function ClickwrapPage() {
  return <AppShell><ClickwrapApp /></AppShell>;
}

const when = (v: string) => new Date(v).toLocaleString();
const csvCell = (v: unknown) => `"${String(v ?? '').replace(/"/g, '""')}"`;

function ClickwrapApp() {
  const [list, setList] = useState<Terms[] | null>(null);
  const [error, setError] = useState('');
  const [openId, setOpenId] = useState<string | null>(null);
  const [newName, setNewName] = useState('');

  const load = useCallback(async () => {
    try { setList(await rpc<Terms[]>('revenue', 'clickwrap_list')); setError(''); } catch (err) { setError(errorText(err)); }
  }, []);
  useEffect(() => { load(); }, [load]);

  const create = async (e: FormEvent) => {
    e.preventDefault();
    try {
      const id = await rpc<string>('revenue', 'clickwrap_save_terms', { p_id: null, p_name: newName, p_active: true });
      setNewName(''); await load(); setOpenId(id);
    } catch (err) { toast.error('Couldn’t add the terms', { detail: errorText(err) }); }
  };

  const open = list?.find((t) => t.id === openId) || null;
  return (
    <div className={`stack ${dm.page}`}>
      <DocsNav />
      <div className="page-head"><div>
        <h1>Clickwrap terms</h1>
        <p className="muted">Terms people accept with an “I agree” box on your website, signup or shop. Every acceptance keeps who, which version, when and from where.</p>
      </div></div>

      <form onSubmit={create} className={r.row} style={{ alignItems: 'end', flexWrap: 'wrap' }}>
        <label className="small">New terms<input required maxLength={120} value={newName} onChange={(e) => setNewName(e.target.value)} placeholder="Terms of service" /></label>
        <button className="primary small">Add</button>
      </form>

      {error && !list ? <ErrorNotice title="Terms didn’t load" message={error} onRetry={load} />
        : !list ? <div className="card"><SkeletonTable rows={3} /></div>
        : list.length === 0 ? <EmptyState title="No terms yet" line="Add your terms of service, privacy policy or reseller terms, publish them, then put the snippet on your site." />
        : (
          <div className="card table-wrap">
            <table>
              <thead><tr><th>Terms</th><th>Live version</th><th>On the version they need</th><th>Acceptances</th><th /></tr></thead>
              <tbody>
                {list.map((t) => (
                  <tr key={t.id}>
                    <td className="wrap"><strong>{t.name}</strong>{!t.active && <span className={`${dm.flag}`} style={{ marginLeft: 6 }}>Off</span>}</td>
                    <td>{t.version ? `v${t.version}` : <span className="muted">Not published</span>}</td>
                    <td>{t.people ? `${t.on_required} of ${t.people}` : '-'}</td>
                    <td>{t.acceptances}</td>
                    <td><button className="small" onClick={() => setOpenId(openId === t.id ? null : t.id)}>{openId === t.id ? 'Close' : 'Open'}</button></td>
                  </tr>
                ))}
              </tbody>
            </table>
          </div>
        )}

      {open && <TermsDetail key={open.id} terms={open} reload={load} />}
    </div>
  );
}

function TermsDetail({ terms, reload }: { terms: Terms; reload: () => Promise<void> }) {
  const [versions, setVersions] = useState<Version[] | null>(null);
  const [body, setBody] = useState('');
  const [summary, setSummary] = useState('');
  const [major, setMajor] = useState(true);
  const [busy, setBusy] = useState(false);
  const [search, setSearch] = useState('');
  const [log, setLog] = useState<{ total: number; rows: Acceptance[] } | null>(null);
  const origin = typeof window !== 'undefined' ? window.location.origin : 'https://app.erpjoy.com';

  const loadVersions = useCallback(async () => {
    const v = await rpc<Version[]>('revenue', 'clickwrap_versions_list', { p_terms: terms.id }).catch(() => []);
    setVersions(v);
    setBody((b) => b || v[0]?.body || '');
  }, [terms.id]);
  const loadLog = useCallback(async () => {
    setLog(await rpc<{ total: number; rows: Acceptance[] }>('revenue', 'clickwrap_acceptances_list', { p_terms: terms.id, p_search: search || null, p_limit: 200, p_offset: 0 }).catch(() => ({ total: 0, rows: [] })));
  }, [terms.id, search]);
  useEffect(() => { loadVersions(); }, [loadVersions]);
  useEffect(() => { const t = setTimeout(loadLog, 250); return () => clearTimeout(t); }, [loadLog]);

  const publish = async (e: FormEvent) => {
    e.preventDefault();
    setBusy(true);
    try {
      const out = await rpc<{ version: number }>('revenue', 'clickwrap_publish', { p_terms: terms.id, p_body: body, p_summary: summary, p_major: major });
      toast.success(`Version ${out.version} is live`);
      setSummary('');
      await Promise.all([loadVersions(), reload()]);
    } catch (err) { toast.error('Couldn’t publish', { detail: errorText(err) }); }
    setBusy(false);
  };
  const toggle = async () => {
    try { await rpc('revenue', 'clickwrap_save_terms', { p_id: terms.id, p_name: terms.name, p_active: !terms.active }); await reload(); }
    catch (err) { toast.error('Couldn’t change it', { detail: errorText(err) }); }
  };
  const exportCsv = async () => {
    const all = await rpc<{ rows: Acceptance[] }>('revenue', 'clickwrap_acceptances_list', { p_terms: terms.id, p_search: search || null, p_limit: 1000, p_offset: 0 });
    const head = ['accepted_at', 'email', 'name', 'their_id', 'version', 'sha256', 'ip', 'browser', 'page', 'origin', 'receipt'];
    const rows = all.rows.map((a) => [a.accepted_at, a.signer_email, a.signer_name, a.external_id, a.version, a.sha256, a.ip, a.user_agent, a.page_url, a.origin, a.id].map(csvCell).join(','));
    const url = URL.createObjectURL(new Blob([[head.join(','), ...rows].join('\n')], { type: 'text/csv' }));
    const a = document.createElement('a'); a.href = url; a.download = `${terms.name.replace(/[^\w-]+/g, '-')}-acceptances.csv`; a.click(); URL.revokeObjectURL(url);
  };
  const snippet = `<div data-erpjoy-terms="${terms.public_key}"></div>\n<script src="${origin}/clickwrap.js" async></script>`;
  const copy = (text: string) => navigator.clipboard.writeText(text).then(() => toast.success('Copied'), () => toast.error('Couldn’t copy'));
  const changed = versions?.[0] && body.trim() !== versions[0].body;

  return (
    <>
      <section className="card" aria-labelledby="cw-edit">
        <div className={r.row} style={{ justifyContent: 'space-between', flexWrap: 'wrap' }}>
          <h2 id="cw-edit" className={r.title} style={{ margin: 0 }}>{terms.name}</h2>
          <button className="small" onClick={toggle}>{terms.active ? 'Turn off' : 'Turn on'}</button>
        </div>
        <form onSubmit={publish} className="stack" style={{ marginTop: 'var(--s-2)' }}>
          <label className="small">Wording<textarea required rows={12} maxLength={200000} value={body} onChange={(e) => setBody(e.target.value)} /></label>
          {versions && versions.length > 0 && (
            <>
              <label className="small">What changed (shown to people)<input maxLength={500} value={summary} onChange={(e) => setSummary(e.target.value)} placeholder="Updated payment terms" /></label>
              <label className="small" style={{ display: 'flex', gap: 8, alignItems: 'center' }}>
                <input type="checkbox" checked={major} onChange={(e) => setMajor(e.target.checked)} style={{ width: 'auto' }} />
                Everyone must accept again (leave off for a typo fix)
              </label>
            </>
          )}
          <div><button className="primary small" disabled={busy || (versions !== null && versions.length > 0 && !changed)}>
            {versions && versions.length ? `Publish version ${versions[0].version + 1}` : 'Publish version 1'}</button></div>
          <p className="muted small" style={{ margin: 0 }}>Published versions can’t be edited. Each one keeps a fingerprint (sha256) of its exact wording.</p>
        </form>
      </section>

      {versions && versions.length > 0 && (
        <section className="card" aria-labelledby="cw-embed">
          <h2 id="cw-embed" className={r.title}>Put it on your site</h2>
          <p className="small">Paste this inside your signup or checkout form. It shows the “I agree” box, records the tick with the email from the form, and stops the form until it’s ticked.</p>
          <pre style={{ whiteSpace: 'pre-wrap', wordBreak: 'break-all' }}><code>{snippet}</code></pre>
          <div className={r.row}>
            <button className="small" onClick={() => copy(snippet)}>Copy snippet</button>
            <a className="button small" href={`/t/${terms.public_key}`} target="_blank" rel="noreferrer">Open the hosted page</a>
            <button className="small ghost" onClick={() => copy(`${origin}/t/${terms.public_key}`)}>Copy page link</button>
          </div>
        </section>
      )}

      {versions && versions.length > 0 && (
        <section className="card" aria-labelledby="cw-versions">
          <h2 id="cw-versions" className={r.title}>Versions</h2>
          <ul style={{ margin: 0, paddingLeft: 18 }}>
            {versions.map((v) => (
              <li key={v.id} className="small">v{v.version} · {when(v.published_at)} · {v.major ? 'everyone re-accepts' : 'minor'} · {v.acceptances} accepted
                {v.summary && <span className="muted"> · {v.summary}</span>} <span className="muted" title={v.sha256}>· {v.sha256.slice(0, 12)}…</span></li>
            ))}
          </ul>
        </section>
      )}

      <section className="card" aria-labelledby="cw-log">
        <div className={r.row} style={{ justifyContent: 'space-between', flexWrap: 'wrap' }}>
          <h2 id="cw-log" className={r.title} style={{ margin: 0 }}>Who accepted {log ? `(${log.total})` : ''}</h2>
          <div className={r.row}>
            <input type="search" aria-label="Search acceptances" placeholder="Email, name or id" value={search} onChange={(e) => setSearch(e.target.value)} />
            <button className="small" onClick={exportCsv} disabled={!log?.total}>Export CSV</button>
          </div>
        </div>
        {!log ? <SkeletonTable rows={3} /> : log.rows.length === 0 ? <p className="muted small">No acceptances yet.</p> : (
          <div className="table-wrap">
            <table>
              <thead><tr><th>When</th><th>Who</th><th>Version</th><th>From</th></tr></thead>
              <tbody>
                {log.rows.map((a) => (
                  <tr key={a.id}>
                    <td>{when(a.accepted_at)}</td>
                    <td className="wrap">{a.signer_email || a.external_id}{a.signer_name && <div className="muted small">{a.signer_name}</div>}</td>
                    <td>v{a.version}{terms.required_version && a.version < terms.required_version && <span className={`${dm.flag} ${dm.flagWarn}`} style={{ marginLeft: 6 }}>Old</span>}</td>
                    <td className="wrap small">{a.page_url || a.origin || '-'}<div className="muted">{a.ip}</div></td>
                  </tr>
                ))}
              </tbody>
            </table>
          </div>
        )}
      </section>
    </>
  );
}
