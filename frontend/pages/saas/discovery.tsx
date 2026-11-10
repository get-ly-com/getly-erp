import Link from 'next/link';
import { useCallback, useEffect, useState } from 'react';
import AppShell, { useAccount } from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
import { Card } from '@/components/PlanningKit';
import Skeleton from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { ApiError } from '@/lib/api';
import { currentTenantId, rpc } from '@/lib/db';
import { getSupabase } from '@/lib/supabase';
import useSubmit from '@/lib/useSubmit';

// Discovery finds companies showing a buying signal in public feeds, scores them against your
// ideal customer, and sends the ones you pick to CRM leads. Nothing is emailed from here.

export default function DiscoveryPage() {
  return <AppShell><Discovery /></AppShell>;
}

type Source = {
  id: string; name: string; kind: 'rss' | 'json'; url: string; items_path: string; fields: Record<string, string>; active: boolean;
  last_pulled_at: string | null; last_found: number | null; last_error: string | null; prospects: number; added: number;
};
type Prospect = {
  id: string; company: string; website: string | null; signal: string | null; link: string | null; status: 'new' | 'scored' | 'added';
  score: number | null; reason: string | null; lead_id: string | null; created_at: string; source: string | null;
};
type Data = {
  role: string;
  profile: { ideal_customer: string; offer: string; min_score: number } | null;
  sources: Source[];
  prospects: Prospect[];
  counts: { new: number; scored: number; hot: number; added: number; dismissed: number };
};

const SUGGESTED = [
  { name: 'Show HN launches', kind: 'rss' as const, url: 'https://hnrss.org/show', line: 'New products founders just launched on Hacker News' },
  { name: 'Product Hunt', kind: 'rss' as const, url: 'https://www.producthunt.com/feed', line: 'Products launching today' }
];

const when = (v: string) => new Date(v).toLocaleString(undefined, { day: 'numeric', month: 'short', hour: 'numeric', minute: '2-digit' });

async function route<T = any>(path: string, body: Record<string, unknown> = {}): Promise<T> {
  const [{ data }, tenant] = await Promise.all([getSupabase().auth.getSession(), currentTenantId()]);
  const response = await fetch(`/api/discovery/${path}`, {
    method: 'POST',
    headers: { 'Content-Type': 'application/json', Authorization: `Bearer ${data.session?.access_token || ''}` },
    body: JSON.stringify({ tenant, ...body })
  }).catch(() => { throw new ApiError('We can’t reach Get-ly right now. Check your connection and try again.', 0); });
  const json = await response.json().catch(() => null);
  if (!response.ok) throw new ApiError(json?.error || 'That didn’t work. Please try again.', response.status);
  return json as T;
}

function Discovery() {
  const account = useAccount();
  const manager = account?.role === 'owner' || account?.role === 'admin';
  const canEdit = account?.canEdit !== false;
  const [data, setData] = useState<Data | null>(null);
  const [error, setError] = useState('');
  const [tab, setTab] = useState<'prospects' | 'sources' | 'ideal'>('prospects');
  const [show, setShow] = useState<'hot' | 'all' | 'added'>('all');
  const busy = useSubmit();

  const load = useCallback(async () => {
    try { setData(await rpc<Data>('discovery', 'overview')); setError(''); }
    catch (err: any) { setError(err.message); }
  }, []);
  useEffect(() => { if (account?.tenantId) load(); }, [account?.tenantId, load]);

  useEffect(() => {
    if (data && !data.profile?.ideal_customer) setTab('ideal');
    else if (data && !data.sources.length) setTab('sources');
  }, [data === null]); // eslint-disable-line react-hooks/exhaustive-deps

  if (error) return <div className="stack"><div className="card"><EmptyState icon="error" title="Discovery didn’t load" line={error} action={{ label: 'Try again', onClick: load }} /></div></div>;

  const min = data?.profile?.min_score ?? 60;

  const pullAll = () => busy.run(async () => {
    const active = (data?.sources || []).filter((s) => s.active);
    if (!active.length) { toast.info('Add a source first', { detail: 'Discovery reads public feeds to find companies.' }); setTab('sources'); return; }
    let added = 0; const failed: string[] = [];
    for (const s of active) {
      try { added += (await route<{ added: number }>('pull', { source: s.id })).added; }
      catch { failed.push(s.name); }
    }
    let scored = 0;
    if (added && data?.profile?.ideal_customer) {
      try { scored = (await route<{ scored: number }>('score')).scored; } catch (err: any) { toast.error('Found companies, but scoring didn’t work', { detail: err.message }); }
    }
    if (added) toast.success(`${added} new ${added === 1 ? 'company' : 'companies'} found`, { detail: scored ? `${scored} scored against your ideal customer.` : undefined });
    else if (!failed.length) toast.info('Nothing new', { detail: 'Every company in your feeds has been seen already.' });
    if (failed.length) toast.error(`Couldn’t read ${failed.join(', ')}`, { detail: 'See Sources for what went wrong.' });
    await load();
  });

  const score = () => busy.run(async () => {
    try {
      const { scored } = await route<{ scored: number }>('score');
      if (scored) toast.success(`${scored} scored`); else toast.info('Nothing waiting to be scored');
      await load();
    } catch (err: any) { toast.error('Scoring didn’t work', { detail: err.message }); }
  });

  const addToCrm = (p: Prospect) => busy.run(async () => {
    try {
      await rpc('discovery', 'add_to_crm', { p_prospect: p.id });
      toast.success(`${p.company} is now a lead`, { detail: 'Find it in CRM leads.' });
      await load();
    } catch (err: any) { toast.error('Not added', { detail: err.message }); }
  });

  const dismiss = (p: Prospect) => busy.run(async () => {
    try { await rpc('discovery', 'dismiss', { p_prospect: p.id }); await load(); }
    catch (err: any) { toast.error('Not dismissed', { detail: err.message }); }
  });

  const list = (data?.prospects || []).filter((p) =>
    show === 'added' ? p.status === 'added' : show === 'hot' ? p.status === 'scored' && (p.score ?? 0) >= min : p.status !== 'added');

  return (
    <div className="stack">
      <div className="page-head">
        <div>
          <h1>Discovery</h1>
          <p className="muted">Companies showing a buying signal, scored against your ideal customer. Pick the good ones and they become CRM leads.</p>
        </div>
        {canEdit && (
          <div className="row-actions">
            <Link className="button" href="/saas/discovery/contacts">Find people</Link>
            <button className="primary" disabled={busy.busy || !data} onClick={pullAll}>Find companies now</button>
          </div>
        )}
      </div>

      <div className="stats">
        <div className="card"><div className="stat-label">Hot (score {min}+)</div><div className="stat-value">{data ? data.counts.hot : '·'}</div></div>
        <div className="card"><div className="stat-label">Waiting to be scored</div><div className="stat-value">{data ? data.counts.new : '·'}</div></div>
        <div className="card"><div className="stat-label">Sent to CRM</div><div className="stat-value">{data ? data.counts.added : '·'}</div></div>
        <div className="card"><div className="stat-label">Sources</div><div className="stat-value">{data ? data.sources.filter((s) => s.active).length : '·'}</div></div>
      </div>

      <div className="tabs" role="tablist">
        <button className={tab === 'prospects' ? 'active' : ''} onClick={() => setTab('prospects')}>Prospects</button>
        <button className={tab === 'sources' ? 'active' : ''} onClick={() => setTab('sources')}>Sources</button>
        <button className={tab === 'ideal' ? 'active' : ''} onClick={() => setTab('ideal')}>Ideal customer</button>
      </div>

      {!data && <Skeleton height={160} />}

      {data && tab === 'prospects' && (
        <Card title="Prospects" aside={
          <span className="row-actions">
            <select aria-label="Show" value={show} onChange={(e) => setShow(e.target.value as any)}>
              <option value="all">To review</option>
              <option value="hot">Hot only</option>
              <option value="added">Sent to CRM</option>
            </select>
            {canEdit && data.counts.new > 0 && <button className="small" disabled={busy.busy} onClick={score}>Score {data.counts.new} new</button>}
          </span>
        }>
          {list.length === 0 ? (
            <EmptyState compact icon="lead" title={show === 'added' ? 'Nothing sent to CRM yet' : 'No prospects to review'}
              line={data.sources.length ? 'Press “Find companies now” to read your sources.' : 'Add a source so Discovery has somewhere to look.'}
              action={data.sources.length ? undefined : { label: 'Add a source', onClick: () => setTab('sources') }} />
          ) : (
            <div className="table-wrap">
              <table>
                <thead><tr><th>Company</th><th>Signal</th><th className="num">Fit</th><th /></tr></thead>
                <tbody>
                  {list.map((p) => (
                    <tr key={p.id}>
                      <td>
                        <strong>{p.company}</strong>
                        {p.website && <div className="small"><a href={p.website} target="_blank" rel="noopener noreferrer nofollow">{p.website.replace(/^https?:\/\//, '').slice(0, 48)}</a></div>}
                        <div className="muted small">{p.source || 'Feed'} · {when(p.created_at)}</div>
                      </td>
                      <td className="wrap small">{p.signal}{p.reason && <div className="muted">{p.reason}</div>}</td>
                      <td className="num">
                        {p.score === null ? <span className="badge">Not scored</span> : <span className={`badge ${p.score >= min ? 'approved' : p.score >= 40 ? 'pending' : 'inactive'}`}>{p.score}</span>}
                      </td>
                      <td className="row-actions">
                        {p.status === 'added' ? (
                          p.lead_id && <Link className="button small" href={`/saas/crm/lead/${p.lead_id}`}>Open lead</Link>
                        ) : canEdit && (
                          <>
                            <button className="small primary" disabled={busy.busy} onClick={() => addToCrm(p)}>Add to CRM</button>
                            <button className="small ghost" disabled={busy.busy} onClick={() => dismiss(p)}>Not a fit</button>
                          </>
                        )}
                        {p.website && (
                          <Link className="button small ghost" href={`/saas/discovery/contacts?domain=${encodeURIComponent(p.website.replace(/^https?:\/\//, '').replace(/^www\./, '').split('/')[0])}&prospect=${p.id}`}>Find people</Link>
                        )}
                      </td>
                    </tr>
                  ))}
                </tbody>
              </table>
            </div>
          )}
        </Card>
      )}

      {data && tab === 'sources' && <Sources data={data} manager={manager} onChanged={load} />}
      {data && tab === 'ideal' && <Ideal data={data} canEdit={canEdit} onSaved={() => { load(); setTab(data.sources.length ? 'prospects' : 'sources'); }} />}
    </div>
  );
}

function Ideal({ data, canEdit, onSaved }: { data: Data; canEdit: boolean; onSaved: () => void }) {
  const [ideal, setIdeal] = useState(data.profile?.ideal_customer || '');
  const [offer, setOffer] = useState(data.profile?.offer || '');
  const [min, setMin] = useState(String(data.profile?.min_score ?? 60));
  const saving = useSubmit();
  const save = () => saving.run(async () => {
    try {
      await rpc('discovery', 'save_profile', { p_ideal: ideal, p_offer: offer, p_min_score: Number(min) || 60 });
      toast.success('Saved', { detail: 'New prospects are scored against this.' });
      onSaved();
    } catch (err: any) { toast.error('Not saved', { detail: err.message }); }
  });
  return (
    <Card title="Your ideal customer" aside="Scores are measured against this">
      <div className="stack" style={{ gap: 12 }}>
        <label>What you sell
          <textarea rows={2} maxLength={1000} value={offer} disabled={!canEdit} onChange={(e) => setOffer(e.target.value)} placeholder="Bookkeeping and payroll software for small businesses" />
        </label>
        <label>Who buys it, and what tells you they need it now
          <textarea rows={5} maxLength={2000} value={ideal} disabled={!canEdit} onChange={(e) => setIdeal(e.target.value)}
            placeholder="Companies with 5 to 50 staff that just launched, raised money or started hiring. They still run finance on spreadsheets. Not agencies or enterprises." />
        </label>
        <label style={{ maxWidth: 220 }}>Hot from this score
          <input inputMode="numeric" value={min} disabled={!canEdit} onChange={(e) => setMin(e.target.value.replace(/\D/g, '').slice(0, 3))} />
        </label>
        {canEdit && <div className="form-actions"><button className="primary" disabled={saving.busy || !ideal.trim()} onClick={save}>Save</button></div>}
      </div>
    </Card>
  );
}

function Sources({ data, manager, onChanged }: { data: Data; manager: boolean; onChanged: () => void }) {
  const [form, setForm] = useState<{ name: string; kind: 'rss' | 'json'; url: string; items_path: string; company: string; website: string; signal: string; link: string; id: string } | null>(null);
  const busy = useSubmit();
  const taken = new Set(data.sources.map((s) => s.url));

  const save = (input: { name: string; kind: 'rss' | 'json'; url: string; items_path?: string; fields?: Record<string, string> }, id: string | null = null) => busy.run(async () => {
    try {
      await rpc('discovery', 'save_source', { p_source: id, p_data: input });
      toast.success('Source saved', { detail: 'Press “Find companies now” to read it.' });
      setForm(null); onChanged();
    } catch (err: any) { toast.error('Not saved', { detail: err.message }); }
  });

  const toggle = (s: Source) => busy.run(async () => {
    try { await rpc('discovery', 'save_source', { p_source: s.id, p_data: { ...s, active: !s.active } }); onChanged(); }
    catch (err: any) { toast.error('Not changed', { detail: err.message }); }
  });

  const remove = (s: Source) => busy.run(async () => {
    if (!window.confirm(`Remove ${s.name}? Prospects you haven’t sent to CRM are removed with it.`)) return;
    try { await rpc('discovery', 'delete_source', { p_source: s.id }); onChanged(); }
    catch (err: any) { toast.error('Not removed', { detail: err.message }); }
  });

  return (
    <>
      <Card title="Sources" aside="Public feeds that need no login">
        {!manager && <p className="notice" style={{ marginTop: 0 }}>Only owners and admins can add or change sources.</p>}
        {data.sources.length === 0 ? <EmptyState compact icon="search" title="No sources yet" line="Start with a suggestion below, or add any public RSS feed or JSON API." /> : (
          <div className="table-wrap">
            <table>
              <thead><tr><th>Source</th><th>Last read</th><th className="num">Found</th><th className="num">Sent to CRM</th><th /></tr></thead>
              <tbody>
                {data.sources.map((s) => (
                  <tr key={s.id}>
                    <td><strong>{s.name}</strong> {!s.active && <span className="badge inactive">Paused</span>}<div className="muted small">{s.kind.toUpperCase()} · {s.url}</div></td>
                    <td className="small">{s.last_error ? <span className="badge failed" title={s.last_error}>Didn’t work</span> : s.last_pulled_at ? when(s.last_pulled_at) : <span className="muted">Not yet</span>}
                      {s.last_error && <div className="muted small">{s.last_error}</div>}</td>
                    <td className="num">{s.prospects}</td>
                    <td className="num">{s.added}</td>
                    <td className="row-actions">{manager && <>
                      <button className="small ghost" disabled={busy.busy} onClick={() => toggle(s)}>{s.active ? 'Pause' : 'Resume'}</button>
                      <button className="small ghost" disabled={busy.busy} onClick={() => remove(s)}>Remove</button>
                    </>}</td>
                  </tr>
                ))}
              </tbody>
            </table>
          </div>
        )}
        {manager && !form && <div className="form-actions"><button onClick={() => setForm({ name: '', kind: 'rss', url: '', items_path: '', company: '', website: '', signal: '', link: '', id: '' })}>Add a source</button></div>}
        {manager && form && (
          <div className="stack" style={{ gap: 12, marginTop: 12 }}>
            <div className="form-grid">
              <label>Name<input maxLength={80} value={form.name} onChange={(e) => setForm({ ...form, name: e.target.value })} /></label>
              <label>Kind
                <select value={form.kind} onChange={(e) => setForm({ ...form, kind: e.target.value as any })}><option value="rss">RSS or Atom feed</option><option value="json">JSON API</option></select>
              </label>
              <label style={{ gridColumn: '1 / -1' }}>Address<input maxLength={500} placeholder="https://" value={form.url} onChange={(e) => setForm({ ...form, url: e.target.value })} /></label>
              {form.kind === 'json' && <>
                <label>Path to the list<input placeholder="data.items" value={form.items_path} onChange={(e) => setForm({ ...form, items_path: e.target.value })} /></label>
                <label>Company name field<input placeholder="name" value={form.company} onChange={(e) => setForm({ ...form, company: e.target.value })} /></label>
                <label>ID field<input placeholder="id" value={form.id} onChange={(e) => setForm({ ...form, id: e.target.value })} /></label>
                <label>Website field<input placeholder="url" value={form.website} onChange={(e) => setForm({ ...form, website: e.target.value })} /></label>
                <label>Signal field<input placeholder="description" value={form.signal} onChange={(e) => setForm({ ...form, signal: e.target.value })} /></label>
                <label>Link field<input placeholder="link" value={form.link} onChange={(e) => setForm({ ...form, link: e.target.value })} /></label>
              </>}
            </div>
            <p className="muted small" style={{ margin: 0 }}>Only use feeds whose terms allow automated reading. Discovery never logs in or reads private pages.</p>
            <div className="form-actions">
              <button className="primary" disabled={busy.busy} onClick={() => save({
                name: form.name, kind: form.kind, url: form.url, items_path: form.items_path,
                fields: form.kind === 'json' ? { id: form.id, company: form.company, website: form.website, signal: form.signal, link: form.link } : {}
              })}>Save source</button>
              <button className="ghost" onClick={() => setForm(null)}>Cancel</button>
            </div>
          </div>
        )}
      </Card>

      {manager && SUGGESTED.some((s) => !taken.has(s.url)) && (
        <Card title="Suggested sources">
          <div className="stack" style={{ gap: 8 }}>
            {SUGGESTED.filter((s) => !taken.has(s.url)).map((s) => (
              <div key={s.url} className="row-actions" style={{ justifyContent: 'space-between' }}>
                <span><strong>{s.name}</strong> <span className="muted small">{s.line}</span></span>
                <button className="small" disabled={busy.busy} onClick={() => save({ name: s.name, kind: s.kind, url: s.url })}>Add</button>
              </div>
            ))}
          </div>
        </Card>
      )}
    </>
  );
}
