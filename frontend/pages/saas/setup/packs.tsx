import ErrorNotice from '@/components/ErrorNotice';
import Link from 'next/link';
import { useRouter } from 'next/router';
import { useCallback, useEffect, useMemo, useState } from 'react';
import AppShell from '@/components/AppShell';
import { CountryDetails, IndustryDetails, StatusBadge } from '@/components/PackDetails';
import EmptyState from '@/components/EmptyState';
import { SkeletonTable } from '@/components/Skeleton';
import { rpc } from '@/lib/db';
import { countryPack, industryPack, type CountryPack, type IndustryPack, type Overview } from '@/lib/packs';

export default function Packs() {
  return <AppShell><Browser /></AppShell>;
}

function Browser() {
  const [data, setData] = useState<Overview | null>(null);
  const [error, setError] = useState('');
  const [tab, setTab] = useState<'country' | 'industry'>('country');
  const [search, setSearch] = useState('');
  const [open, setOpen] = useState('');
  const [cPack, setCPack] = useState<CountryPack | null>(null);
  const [iPack, setIPack] = useState<IndustryPack | null>(null);

  const { query } = useRouter();
  const linked = typeof query.industry === 'string' ? query.industry : '';
  useEffect(() => {
    if (!linked) return;
    setTab('industry');
    setOpen(linked);
  }, [linked]);
  useEffect(() => {
    if (!linked || !iPack) return;
    // after the shell's own scroll reset on navigation
    const t = window.setTimeout(() => document.getElementById('industry-pack')?.scrollIntoView({ block: 'start' }), 150);
    return () => window.clearTimeout(t);
  }, [linked, iPack]);

  const load = useCallback(async () => {
    try {
      setData(await rpc<Overview>('accounting', 'setup_overview'));
      setError('');
    } catch (err: any) {
      setError(err.message);
    }
  }, []);
  useEffect(() => { load(); }, [load]);

  useEffect(() => {
    setCPack(null); setIPack(null);
    if (!open) return;
    (tab === 'country' ? countryPack(open).then(setCPack) : industryPack(open).then(setIPack)).catch((err) => setError(err.message));
  }, [open, tab]);

  const countries = useMemo(() => {
    const q = search.trim().toLowerCase();
    return (data?.countries || []).filter((c) => !q || c.name.toLowerCase().includes(q) || c.country.toLowerCase() === q);
  }, [data, search]);

  if (!data) return <div className="stack">{error ? <ErrorNotice message={error} /> : <SkeletonTable rows={8} columns={4} />}</div>;

  const installed = (kind: string, code: string) => data.installed.find((p) => p.kind === kind && p.code === code);
  const verified = data.countries.filter((c) => c.status === 'verified').length;

  return (
    <div className="stack">
      <div className="page-head">
        <div>
          <h1>Country and industry packs</h1>
          <p className="muted">{data.countries.length} countries ({verified} verified by a partner accountant) and {data.industries.length} industries. Starter packs are written from public sources and should be checked before you rely on them.</p>
        </div>
        <div className="actions"><Link href="/saas/setup" className="button">Set up my company</Link></div>
      </div>

      <div className="tabs" role="tablist">
        <button type="button" className={tab === 'country' ? 'active' : ''} onClick={() => { setTab('country'); setOpen(''); }}>Countries</button>
        <button type="button" className={tab === 'industry' ? 'active' : ''} onClick={() => { setTab('industry'); setOpen(''); }}>Industries</button>
      </div>

      {error && <ErrorNotice message={error} />}

      {tab === 'country' && (
        <div className="card table-wrap">
          <input type="search" placeholder="Search countries" value={search} onChange={(e) => setSearch(e.target.value)} aria-label="Search countries" />
          <p className="sr-only" role="status" aria-live="polite">{countries.length} {countries.length === 1 ? 'country' : 'countries'}{search ? ' match' : ''}</p>
          <table>
            <thead><tr><th>Country</th><th>Currency</th><th>Status</th><th>Version</th><th /></tr></thead>
            <tbody>
              {countries.map((c) => (
                <tr key={c.country}>
                  <td>{c.name} <span className="muted">{c.country}</span></td>
                  <td>{c.currency || ''}</td>
                  <td><StatusBadge status={c.status} by={c.verified_by} />{installed('country', c.country) ? <span className="badge active">Installed</span> : null}</td>
                  <td>{c.version}</td>
                  <td><button type="button" className="ghost" onClick={() => setOpen(open === c.country ? '' : c.country)}>{open === c.country ? 'Hide' : 'View'}</button></td>
                </tr>
              ))}
              {countries.length === 0 && <tr><td colSpan={5} className="muted">No countries found.</td></tr>}
            </tbody>
          </table>
        </div>
      )}

      {tab === 'industry' && (
        <div className="card table-wrap">
          <table>
            <thead><tr><th>Industry</th><th>About</th><th /></tr></thead>
            <tbody>
              {data.industries.map((i) => (
                <tr key={i.code}>
                  <td>{i.name} {installed('industry', i.code) ? <span className="badge active">Installed</span> : null}</td>
                  <td className="muted">{i.summary}</td>
                  <td><button type="button" className="ghost" onClick={() => setOpen(open === i.code ? '' : i.code)}>{open === i.code ? 'Hide' : 'View'}</button></td>
                </tr>
              ))}
              {data.industries.length === 0 && <tr><td colSpan={3}><EmptyState compact icon="brain" title="No industry packs yet" line="Industry packs show here once they are loaded." /></td></tr>}
            </tbody>
          </table>
        </div>
      )}

      {open && tab === 'country' && (cPack ? <CountryDetails pack={cPack} full /> : <SkeletonTable rows={5} columns={3} />)}
      {open && tab === 'industry' && <div id="industry-pack">{iPack ? <IndustryDetails pack={iPack} /> : <SkeletonTable rows={4} columns={3} />}</div>}
    </div>
  );
}
