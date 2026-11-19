// Setup > Company profile: what the Setup Assistant learned about this company (website, what it
// sells, competitors, where it can win, the modules it starts with). View it, correct it, or run the
// research again. The Brain, the Assistant and Today read the saved version.
import Link from 'next/link';
import { useRouter } from 'next/router';
import { FormEvent, useEffect, useState } from 'react';
import AppShell, { useAccount } from '@/components/AppShell';
import ErrorNotice from '@/components/ErrorNotice';
import Icon from '@/components/Icon';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { type CompanyProfile, type Competitor, saveProfile, useCompanyProfile, useFocusModules } from '@/lib/companyProfile';
import { rpc } from '@/lib/db';
import { NAV_GROUPS } from '@/lib/nav';
import { getSupabase } from '@/lib/supabase';

export default function CompanyProfilePage() {
  return <AppShell><Profile /></AppShell>;
}

const PICKABLE = NAV_GROUPS.slice(1).flatMap((g) => g.items).filter((p) => !p.alias && p.status !== 'coming');
const SCAN = ['Reading your homepage', 'Working out what you sell and to whom', 'Searching for your competitors', 'Comparing products, prices and reach', 'Finding where you can win'];
const lines = (v: string) => v.split('\n').map((x) => x.trim()).filter(Boolean);

const blank = (): CompanyProfile => ({ website: '', profile: {}, competitors: [], edge: {}, sources: [], modules: [], team_size: '' });

function Profile() {
  const account = useAccount();
  const tenant = account?.tenantId || '';
  const router = useRouter();
  const { profile, loading } = useCompanyProfile(tenant);
  const focus = useFocusModules(tenant);
  const [draft, setDraft] = useState<CompanyProfile>(blank());
  const [dirty, setDirty] = useState(false);
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState('');
  const [hints, setHints] = useState('');
  const [scanning, setScanning] = useState(false);
  const [scan, setScan] = useState(0);
  const [researchOpen, setResearchOpen] = useState(false);

  useEffect(() => {
    if (loading || dirty) return;
    const base = profile || blank();
    setDraft({ ...blank(), ...base, modules: base.modules?.length ? base.modules : focus });
  }, [loading, profile, focus]);
  useEffect(() => { if (router.query.research) setResearchOpen(true); }, [router.query.research]);
  useEffect(() => {
    if (!scanning) return;
    const t = setInterval(() => setScan((n) => Math.min(n + 1, SCAN.length - 1)), 9000);
    return () => clearInterval(t);
  }, [scanning]);

  const edit = (fn: (d: CompanyProfile) => CompanyProfile) => { setDraft((d) => fn(d)); setDirty(true); };
  const setP = (k: keyof CompanyProfile['profile'], v: any) => edit((d) => ({ ...d, profile: { ...d.profile, [k]: v } }));
  const setE = (k: keyof CompanyProfile['edge'], v: any) => edit((d) => ({ ...d, edge: { ...d.edge, [k]: v } }));
  const setC = (i: number, k: keyof Competitor, v: string) => edit((d) => ({ ...d, competitors: d.competitors.map((c, j) => (j === i ? { ...c, [k]: v } : c)) }));
  const canEdit = account?.canEdit !== false;

  const research = async (event: FormEvent) => {
    event.preventDefault();
    if (!draft.website.trim()) { setError('Add your website first'); return; }
    setScanning(true); setScan(0); setError('');
    try {
      const { data } = await getSupabase().auth.getSession();
      const r = await fetch('/api/onboarding/research', {
        method: 'POST',
        headers: { 'content-type': 'application/json', authorization: `Bearer ${data.session?.access_token || ''}` },
        body: JSON.stringify({ website: draft.website.trim(), name: account?.me.tenant.name || '', hints, competitors: draft.competitors.map((c) => c.name).filter(Boolean) })
      });
      const json = await r.json().catch(() => ({}));
      if (!r.ok) throw new Error(json.error || 'Research didn’t work. Try again.');
      edit((d) => ({ ...d, website: json.website || d.website, profile: json.profile || d.profile, competitors: json.competitors || [], edge: json.edge || {}, sources: json.sources || [] }));
      setResearchOpen(false);
      toast.success('Research done. Check it, then save.');
    } catch (err: any) {
      setError(err.message || 'Research didn’t work. Try again.');
    } finally {
      setScanning(false);
    }
  };

  const save = async () => {
    setBusy(true); setError('');
    try {
      await saveProfile(tenant, draft);
      setDirty(false);
      toast.success('Company profile saved. The Brain will use it next time it thinks.');
    } catch (err: any) {
      setError(err.message || 'Couldn’t save');
    } finally {
      setBusy(false);
    }
  };

  if (loading) return <div className="page"><div className="page-head"><div><h1>Company profile</h1></div></div><SkeletonTable /></div>;
  const p = draft.profile;

  return (
    <div className="page company-profile">
      <div className="page-head">
        <div>
          <h1>Company profile</h1>
          <p className="muted">What Get-ly knows about your business. The Brain, the Assistant and Today use it to give advice that fits your market.</p>
        </div>
        <div style={{ display: 'flex', gap: 8, flexWrap: 'wrap' }}>
          {canEdit && <button type="button" className="ghost" onClick={() => setResearchOpen((v) => !v)}><Icon name="sparkle" size={16} />{profile?.profile?.summary ? 'Research again' : 'Research my company'}</button>}
          {canEdit && <button type="button" className="primary" disabled={busy || !dirty} onClick={save}>{busy ? 'Saving…' : 'Save'}</button>}
        </div>
      </div>

      {error && <ErrorNotice message={error} onRetry={researchOpen && draft.website.trim() ? () => research({ preventDefault() {} } as FormEvent) : undefined} />}
      {(() => {
        const missing = [!draft.website && 'website', !p.industry && 'industry', !p.country && 'country', !p.summary && 'what you do', !p.customers && 'who buys from you', !draft.competitors.length && 'competitors'].filter(Boolean) as string[];
        return missing.length > 0 && !scanning ? <p className="notice" role="status"><strong>Missing:</strong> {missing.join(', ')}. Advice gets more specific once these are filled in{canEdit && !profile?.profile?.summary ? '; research can fill most of them for you' : ''}.</p> : null;
      })()}
      {dirty && canEdit && <p className="muted small" role="status">You have unsaved changes.</p>}

      {researchOpen && (
        <form className="card" onSubmit={research} style={{ marginBottom: 16 }}>
          <h2>Research with AI</h2>
          <p className="muted">Claude reads your public website, searches for your closest competitors and suggests where you can win. Public pages only. Nothing is saved until you press Save.</p>
          <div className="cp-grid">
            <label>Website<input value={draft.website} onChange={(e) => edit((d) => ({ ...d, website: e.target.value }))} placeholder="yourcompany.com" disabled={scanning} /></label>
            <label>Anything we should know (optional)<input value={hints} onChange={(e) => setHints(e.target.value)} placeholder="e.g. we only sell in the UAE" disabled={scanning} /></label>
          </div>
          <div style={{ display: 'flex', gap: 8, marginTop: 12, alignItems: 'center', flexWrap: 'wrap' }}>
            <button type="submit" className="primary" disabled={scanning}>{scanning ? 'Researching…' : 'Start research'}</button>
            <span className="muted" aria-live="polite">{scanning && <>{SCAN[scan]}… this takes a minute or two.</>}</span>
          </div>
        </form>
      )}

      <section className="card" style={{ marginBottom: 16 }}>
        <h2>Your business</h2>
        <div className="cp-grid">
          <label>Website<input value={draft.website} onChange={(e) => edit((d) => ({ ...d, website: e.target.value }))} disabled={!canEdit} /></label>
          <label>Industry<input value={p.industry || ''} onChange={(e) => setP('industry', e.target.value)} disabled={!canEdit} /></label>
          <label>Country<input value={p.country || ''} onChange={(e) => setP('country', e.target.value)} disabled={!canEdit} /></label>
          <label>City<input value={p.city || ''} onChange={(e) => setP('city', e.target.value)} disabled={!canEdit} /></label>
        </div>
        <div className="cp-grid" style={{ marginTop: 12 }}>
          <label>What you do<textarea value={p.summary || ''} onChange={(e) => setP('summary', e.target.value)} disabled={!canEdit} /></label>
          <label>Who buys from you<textarea value={p.customers || ''} onChange={(e) => setP('customers', e.target.value)} disabled={!canEdit} /></label>
          <label>How you charge<textarea value={p.business_model || ''} onChange={(e) => setP('business_model', e.target.value)} disabled={!canEdit} /></label>
          <label>What you sell (one per line)<textarea value={(p.offerings || []).join('\n')} onChange={(e) => setP('offerings', lines(e.target.value))} disabled={!canEdit} /></label>
        </div>
      </section>

      <section className="card" style={{ marginBottom: 16 }}>
        <div className="section-head">
          <h2>Competitors</h2>
          {canEdit && <button type="button" className="ghost small always" onClick={() => edit((d) => ({ ...d, competitors: [...d.competitors, { name: '', domain: '', why: '', strength: '', weakness: '' }] }))}><Icon name="plus" size={14} />Add</button>}
        </div>
        {!draft.competitors.length && <p className="muted">None yet. Run the research or add the ones you know.</p>}
        {draft.competitors.map((c, i) => (
          <div className="cp-comp" key={i}>
            <div className="cp-grid">
              <label>Name<input value={c.name} onChange={(e) => setC(i, 'name', e.target.value)} disabled={!canEdit} /></label>
              <label>Website<input value={c.domain} onChange={(e) => setC(i, 'domain', e.target.value)} disabled={!canEdit} /></label>
            </div>
            <div className="cp-grid">
              <label>Their strength<input value={c.strength} onChange={(e) => setC(i, 'strength', e.target.value)} disabled={!canEdit} /></label>
              <label>Their weakness<input value={c.weakness} onChange={(e) => setC(i, 'weakness', e.target.value)} disabled={!canEdit} /></label>
            </div>
            {canEdit && <button type="button" className="ghost small always" aria-label={`Remove ${c.name || 'competitor'}`} onClick={() => edit((d) => ({ ...d, competitors: d.competitors.filter((_, j) => j !== i) }))}><Icon name="x" size={14} /></button>}
          </div>
        ))}
      </section>

      <section className="card" style={{ marginBottom: 16 }}>
        <h2>Where you can win</h2>
        <div className="cp-grid">
          <label>Where you stand<textarea value={draft.edge.position || ''} onChange={(e) => setE('position', e.target.value)} disabled={!canEdit} /></label>
          <label>Moves to make (one per line, shown on Today)<textarea value={(draft.edge.moves || []).join('\n')} onChange={(e) => setE('moves', lines(e.target.value))} disabled={!canEdit} /></label>
          <label>Gaps against competitors (one per line)<textarea value={(draft.edge.gaps || []).join('\n')} onChange={(e) => setE('gaps', lines(e.target.value))} disabled={!canEdit} /></label>
        </div>
      </section>

      <section className="card" style={{ marginBottom: 16 }}>
        <h2>Your modules</h2>
        <p className="muted">These sit at the top of the sidebar. Everything else stays one click away under More modules.</p>
        <div className="cp-mods">
          {PICKABLE.map((m) => {
            const on = draft.modules.includes(m.key);
            return (
              <label key={m.key} className={on ? 'is-on' : ''}>
                <input type="checkbox" checked={on} disabled={!canEdit} onChange={() => edit((d) => ({ ...d, modules: on ? d.modules.filter((k) => k !== m.key) : [...d.modules, m.key] }))} />
                {m.name}
              </label>
            );
          })}
        </div>
      </section>

      {draft.sources.length > 0 && (
        <section className="card">
          <h2>Sources</h2>
          <ul>{draft.sources.map((s) => <li key={s.url}><a href={s.url} target="_blank" rel="noopener noreferrer">{s.title || s.url}</a></li>)}</ul>
          {profile?.updated_at && <p className="muted">Last saved {new Date(profile.updated_at).toLocaleString()}</p>}
        </section>
      )}
      <InstallChanges canEdit={canEdit} />
      <p className="muted" style={{ marginTop: 16 }}><Link href="/saas/brain">Open the Brain</Link> to get ideas based on this profile.</p>
    </div>
  );
}

type Change = { id: string; kind: string; label: string; created_at: string; undone_at: string | null };

// Everything the AI set up during install, each with an Undo
function InstallChanges({ canEdit }: { canEdit: boolean }) {
  const [rows, setRows] = useState<Change[] | null>(null);
  const [busy, setBusy] = useState('');
  const load = () => rpc<Change[]>('accounting', 'install_changes_list').then(setRows).catch(() => setRows([]));
  useEffect(() => { load(); }, []);
  if (!rows?.length) return null;
  const undo = async (row: Change) => {
    setBusy(row.id);
    try {
      await rpc('accounting', 'undo_install_change', { p_id: row.id });
      toast.success('Undone');
      await load();
    } catch (err: any) {
      toast.error(err.message || 'Couldn’t undo that');
    } finally {
      setBusy('');
    }
  };
  return (
    <section className="card" style={{ marginTop: 16 }}>
      <h2>Set up for you by AI</h2>
      <p className="muted">What the Setup Assistant created from your research. Undo anything you don’t want.</p>
      <ul className="edge-moves">
        {rows.map((row) => (
          <li key={row.id}>
            <label className={row.undone_at ? 'is-done' : ''} style={{ display: 'flex', cursor: 'default', justifyContent: 'space-between', alignItems: 'center', gap: 12 }}>
              <span>{row.label}</span>
              {row.undone_at ? <small className="muted">Undone</small> : canEdit && (
                <button type="button" className="ghost small always" disabled={busy === row.id} aria-label={`Undo ${row.label}`} onClick={() => window.confirm(`Undo “${row.label}”?`) && undo(row)}>{busy === row.id ? 'Undoing…' : 'Undo'}</button>
              )}
            </label>
          </li>
        ))}
      </ul>
    </section>
  );
}
