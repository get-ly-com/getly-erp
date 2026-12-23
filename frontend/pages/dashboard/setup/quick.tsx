import { openRow } from '@/components/GovKit';
// Quick start: the first run for a new company. Three questions (country, industry, size), then
// ErpJoy installs the matching country and industry packs (taxes, currency, accounts), switches on
// only the modules and AI agents that fit, and offers to import data or load sample data.
// Everything else stays one click away under "More modules" in the sidebar.
import Link from 'next/link';
import { useRouter } from 'next/router';
import { FormEvent, useEffect, useMemo, useState } from 'react';
import ErrorNotice from '@/components/ErrorNotice';
import EmptyState from '@/components/EmptyState';
import Skeleton from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { api, rememberCompany } from '@/lib/api';
import { createCompany as openNewCompany } from '@/lib/createCompany';
import { saveProfile, setFocusModules } from '@/lib/companyProfile';
import { rpc } from '@/lib/db';
import { industryCatalog, setIndustryCache, type Catalog, type MyIndustry } from '@/lib/industry';
import { ALL_PRODUCTS } from '@/lib/nav';
import type { Overview } from '@/lib/packs';
import { getSupabase } from '@/lib/supabase';

const SIZES: [string, string][] = [['1', 'Just me'], ['2-10', '2 to 10 people'], ['11-50', '11 to 50 people'], ['51-200', '51 to 200 people'], ['200+', 'More than 200']];
// Every company gets the money basics; the pack adds what its industry needs
const BASE = ['finance', 'accounting'];
const MAX_MODULES = 8;
const LINK_CARD = { display: 'block' } as const;

// Pure: the short module list for this company, in sidebar order
function pickModules(packModules: string[], size: string): string[] {
  const known = new Set(ALL_PRODUCTS.map((p) => p.key));
  let list = Array.from(new Set([...BASE, ...packModules])).filter((k) => known.has(k));
  // A one-person company has no team to run payroll for yet
  if (size === '1') list = list.filter((k) => k !== 'hr');
  return list.slice(0, MAX_MODULES);
}

type Line = { text: string; ok?: boolean; bad?: boolean };

export default function QuickStart() {
  const router = useRouter();
  const [ready, setReady] = useState(false);
  const [tenant, setTenant] = useState('');
  const [name, setName] = useState('');
  const [step, setStep] = useState(0);
  const [overview, setOverview] = useState<Overview | null>(null);
  const [catalog, setCatalog] = useState<Catalog | null>(null);
  const [country, setCountry] = useState('');
  const [cSearch, setCSearch] = useState('');
  const [industry, setIndustry] = useState('');
  const [iSearch, setISearch] = useState('');
  const [size, setSize] = useState('2-10');
  const [error, setError] = useState('');
  const [busy, setBusy] = useState(false);
  const [log, setLog] = useState<Line[]>([]);
  const [summary, setSummary] = useState<{ modules: string[]; agents: string[]; currency?: string } | null>(null);
  const [started] = useState(() => Date.now());

  useEffect(() => {
    if (!router.isReady) return;
    getSupabase().auth.getSession().then(({ data }) => {
      if (!data.session) { router.replace('/login'); return; }
      api.get('/api/me').then((me) => {
        // "Add a company" starts with a blank name even when the person already has one
        if (me?.tenant?.id && router.query.new !== '1') { setTenant(me.tenant.id); setName(me.tenant.name || ''); rememberCompany(me.tenant.id); }
      }).catch(() => undefined).finally(() => setReady(true));
    });
    loadCatalog();
  }, [router.isReady]);
  const loadCatalog = () => industryCatalog().then(setCatalog).catch((e) => setError(e.message));

  const loadOverview = async () => {
    const d = await rpc<Overview>('accounting', 'setup_overview');
    setOverview(d);
    const c = d.installed.find((p) => p.kind === 'country');
    if (c) setCountry((v) => v || c.code);
    const ind = d.installed.find((p) => p.kind === 'industry');
    if (ind) setIndustry((v) => v || ind.code);
    return d;
  };
  useEffect(() => { if (tenant) loadOverview().catch((e) => setError(e.message)); }, [tenant]);
  // Try again re-fetches whatever has not loaded yet; for a failed save the person just presses the button again
  const retry = () => {
    setError('');
    if (!catalog) loadCatalog();
    if (tenant && !overview) loadOverview().catch((e) => setError(e.message));
  };

  const countries = useMemo(() => {
    const q = cSearch.trim().toLowerCase();
    return (overview?.countries || []).filter((c) => !q || c.name.toLowerCase().includes(q) || c.country.toLowerCase() === q);
  }, [overview, cSearch]);
  const industries = useMemo(() => {
    const q = iSearch.trim().toLowerCase();
    return (catalog?.industries || []).filter((i) => !q || `${i.name} ${i.summary} ${i.sector}`.toLowerCase().includes(q));
  }, [catalog, iSearch]);

  const createCompany = async (e: FormEvent) => {
    e.preventDefault();
    if (!name.trim()) return;
    setBusy(true); setError('');
    try {
      const company = await openNewCompany(name);
      rememberCompany(company.id);
      setTenant(company.id);
      toast.success(`${name.trim()} created`);
    } catch (err: any) { setError(err.message || 'Could not create the company'); }
    setBusy(false);
  };

  const install = async () => {
    setBusy(true); setError(''); setLog([]); setStep(3);
    let failed = 0;
    const say = (text: string) => setLog((l) => [...l, { text }]);
    const mark = (ok: boolean, text?: string) => setLog((l) => l.map((x, i) => (i === l.length - 1 ? { ...x, ok, bad: !ok, text: text || x.text } : x)));
    const step = async <T,>(text: string, fn: () => Promise<T>): Promise<T | null> => {
      say(text);
      try { const r = await fn(); mark(true); return r; } catch (err: any) { failed += 1; mark(false, `${text}: ${err.message || 'failed'}`); return null; }
    };
    const pack = catalog?.industries.find((i) => i.code === industry);
    const modules = pickModules(pack?.modules || [], size);
    const cName = overview?.countries.find((c) => c.country === country)?.name || country;
    const res: any = await step(`Adding ${cName} taxes, currency, holidays and chart of accounts`, () => rpc('accounting', 'install_country_pack', { p_country: country }));
    if (industry) await step(`Adding the ${pack?.name || industry} pack: accounts, words and checklist`, async () => {
      await rpc('accounting', 'install_industry_pack', { p_code: industry });
      setIndustryCache(tenant, await rpc<MyIndustry>('core', 'my_industry'));
    });
    await step(`Switching on ${modules.length} modules`, async () => {
      setFocusModules(tenant, modules);
      await saveProfile(tenant, { profile: { name, country, industry: pack?.name, size_hint: size }, modules, team_size: size, competitors: [], sources: [], edge: {} } as any);
    });
    const agents: any = await step('Switching on the AI agents that fit', () => rpc('accounting', 'quick_start_agents', { p_size: size, p_modules: modules }));
    getSupabase().rpc('log_onboarding_event', { p_event: 'quick_start_done', p_step: 'install', p_tenant: tenant, p_data: { seconds: Math.round((Date.now() - started) / 1000), country, industry, size, modules } })
      .then(() => undefined, () => undefined);
    const cur = typeof res?.base_currency === 'string' ? res.base_currency.replace(/^(set to|kept) /, '') : undefined;
    setSummary({ modules, agents: agents?.on || [], currency: cur });
    setBusy(false);
    if (failed) toast.info('Set up with some gaps', { detail: `${failed} ${failed === 1 ? 'step' : 'steps'} did not finish. You can redo them from Setup.` });
    else toast.success('Your company is set up');
  };

  const sample = async () => {
    setBusy(true); setError('');
    try {
      await rpc('accounting', 'load_sample_data');
      toast.success('Sample data loaded');
      window.location.assign('/dashboard/finance');
    } catch (err: any) { setError(err.message || 'Could not load sample data'); setBusy(false); }
  };

  if (!ready) return <main className="stack" style={{ maxWidth: 720, margin: '48px auto', padding: 16 }} aria-busy="true"><div role="status" aria-label="Loading quick start" className="stack"><Skeleton height={20} width="40%" /><Skeleton height={120} /></div></main>;

  const label = (key: string) => ALL_PRODUCTS.find((p) => p.key === key)?.name || key;
  const progress = tenant ? step + 1 : 0;

  return (
    <main className="stack" style={{ maxWidth: 760, margin: '40px auto', padding: 16 }}>
      <div>
        <p className="muted" style={{ margin: 0 }}>Quick start{tenant && step < 3 ? ` · question ${progress} of 3` : ''}</p>
        <h1 style={{ marginTop: 4 }}>{!tenant ? 'Name your company' : ['Where is your company based?', 'What does your company do?', 'How many people work there?', summary ? 'You are set up' : 'Setting up your company'][step]}</h1>
        {tenant && step < 3 && <p className="muted">Three questions. We set up taxes, currency, accounts and the right modules for you. You can change any of it later.</p>}
      </div>

      {error && <ErrorNotice message={error} onRetry={retry} />}

      {!tenant && (
        <form className="card stack" onSubmit={createCompany}>
          <label>Company name<input value={name} onChange={(e) => setName(e.target.value)} placeholder="e.g. Blue Harbor Cafe" autoFocus required maxLength={120} /></label>
          <div className="actions"><button type="submit" disabled={busy || !name.trim()}>{busy ? 'Creating…' : 'Continue'}</button></div>
        </form>
      )}

      {tenant && step === 0 && (
        <div className="card stack">
          <input type="search" placeholder="Search countries" value={cSearch} onChange={(e) => setCSearch(e.target.value)} aria-label="Search countries" autoFocus />
          <div className="table-wrap" style={{ maxHeight: 360, overflow: 'auto' }}>
            <table><tbody>
              {countries.map((c) => (
                <tr key={c.country} {...openRow(() => setCountry(c.country), c.country === country ? 'selected' : '')} aria-current={c.country === country ? 'true' : undefined}>
                  <td><input type="radio" name="country" checked={c.country === country} onChange={() => setCountry(c.country)} aria-label={c.name} /></td>
                  <td>{c.name}</td><td className="muted">{c.currency || ''}</td>
                </tr>
              ))}
            </tbody></table>
            {!overview && <div role="status" aria-label="Loading countries" className="stack"><Skeleton height={18} /><Skeleton height={18} /><Skeleton height={18} /></div>}
            {overview && countries.length === 0 && <EmptyState compact icon="search" title="No countries match" line={`Nothing matches “${cSearch}”.`} action={{ label: 'Clear search', onClick: () => setCSearch('') }} />}
          </div>
          <div className="actions"><button type="button" disabled={!country} onClick={() => setStep(1)}>Next</button></div>
        </div>
      )}

      {tenant && step === 1 && (
        <div className="card stack">
          <input type="search" placeholder="Search, e.g. clinic, restaurant, agency" value={iSearch} onChange={(e) => setISearch(e.target.value)} aria-label="Search industries" autoFocus />
          <div style={{ display: 'grid', gridTemplateColumns: 'repeat(auto-fill, minmax(200px, 1fr))', gridAutoRows: 'max-content', alignContent: 'start', gap: 8, maxHeight: 420, overflow: 'auto' }}>
            {industries.map((i) => (
              <button key={i.code} type="button" className="card" aria-pressed={i.code === industry} onClick={() => setIndustry(i.code)}
                style={{ textAlign: 'left', outline: i.code === industry ? '2px solid var(--accent)' : undefined, display: 'flex', flexDirection: 'column', alignItems: 'flex-start', justifyContent: 'flex-start', gap: 4, height: 'auto', minHeight: 0, whiteSpace: 'normal', lineHeight: 1.35 }}>
                <strong>{i.name}</strong><span className="muted small">{i.summary}</span>
              </button>
            ))}
            {!catalog && <div role="status" aria-label="Loading industries" className="stack"><Skeleton height={60} /><Skeleton height={60} /></div>}
          </div>
          {catalog && industries.length === 0 && <EmptyState compact icon="search" title="No industries match" line={`Nothing matches “${iSearch}”. Try a broader word, or skip this step.`} action={{ label: 'Clear search', onClick: () => setISearch('') }} />}
          <div className="actions">
            <button type="button" className="ghost" onClick={() => setStep(0)}>Back</button>
            <button type="button" onClick={() => setStep(2)}>{industry ? 'Next' : 'Skip'}</button>
          </div>
        </div>
      )}

      {tenant && step === 2 && (
        <div className="card stack">
          <div role="radiogroup" aria-label="Company size" className="stack">
            {SIZES.map(([v, l]) => (
              <label key={v} style={{ display: 'flex', gap: 8, alignItems: 'center', cursor: 'pointer' }}>
                <input type="radio" name="size" checked={size === v} onChange={() => setSize(v)} /> {l}
              </label>
            ))}
          </div>
          <p className="muted">You will start with {pickModules(catalog?.industries.find((i) => i.code === industry)?.modules || [], size).map(label).join(', ')}.</p>
          <div className="actions">
            <button type="button" className="ghost" onClick={() => setStep(1)}>Back</button>
            <button type="button" disabled={busy} onClick={install}>Set up my company</button>
          </div>
        </div>
      )}

      {tenant && step === 3 && (
        <div className="stack">
          <ul className="card" style={{ listStyle: 'none', margin: 0 }} aria-live="polite">
            {log.map((l, i) => <li key={i}><span aria-hidden>{l.ok ? '✓' : l.bad ? '✕' : '…'}</span> {l.text}</li>)}
          </ul>
          {summary && (
            <>
              <div className="card">
                <p><strong>Your modules:</strong> {summary.modules.map(label).join(', ')}. The rest are under “More modules” in the sidebar.</p>
                {summary.agents.length > 0 && <p><strong>AI agents on:</strong> {summary.agents.length.toLocaleString()} (they only suggest; you approve everything).</p>}
                {summary.currency && <p><strong>Base currency:</strong> {summary.currency}</p>}
              </div>
              <h2>Get your data in</h2>
              <div style={{ display: 'grid', gridTemplateColumns: 'repeat(auto-fit, minmax(220px, 1fr))', gap: 12 }}>
                <Link href="/dashboard/setup/import" className="card" style={LINK_CARD}>
                  <strong>Import my data</strong><p className="muted">Customers, suppliers, items and opening balances from a spreadsheet, QuickBooks, Xero and more.</p>
                </Link>
                <button type="button" className="card" style={{ textAlign: 'left' }} disabled={busy} onClick={sample}>
                  <strong>{busy ? 'Loading…' : 'Try it with sample data'}</strong><p className="muted">A few sample customers, invoices and expenses. Remove them in one click from Setup.</p>
                </button>
                <Link href="/dashboard/finance" className="card" style={LINK_CARD}>
                  <strong>Start empty</strong><p className="muted">Go straight to your Finance cockpit.</p>
                </Link>
              </div>
            </>
          )}
        </div>
      )}

      {!summary && <p className="muted small">Need more control? Use the <Link href="/onboarding">full Setup Assistant</Link>.</p>}
    </main>
  );
}
