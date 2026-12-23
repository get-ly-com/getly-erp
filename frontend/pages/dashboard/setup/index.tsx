import ErrorNotice from '@/components/ErrorNotice';
import DeploymentChoice from '@/components/DeploymentChoice';
import Link from 'next/link';
import { useCallback, useEffect, useMemo, useState } from 'react';
import { openRow } from '@/components/GovKit';
import AppShell from '@/components/AppShell';
import { CountryDetails, IndustryDetails, StatusBadge } from '@/components/PackDetails';
import EmptyState from '@/components/EmptyState';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { currentTenantId, rpc } from '@/lib/db';
import { countryPack, industryPack, type CountryPack, type IndustryPack, type Overview } from '@/lib/packs';
import useSubmit from '@/lib/useSubmit';
import { industryCatalog, setIndustryCache, type Catalog, type CatalogIndustry, type MyIndustry } from '@/lib/industry';
import ist from '@/styles/industry.module.css';
import { confirmDialog } from '@/components/ConfirmDialog';
import SetupCheck from '@/components/SetupCheck';
import { useFeature } from '@/lib/features';

export default function Setup() {
  return <AppShell><Wizard /></AppShell>;
}

const STEPS = ['Country', 'Industry', 'Review', 'Next steps'];

function Wizard() {
  const [data, setData] = useState<Overview | null>(null);
  const [error, setError] = useState('');
  const [step, setStep] = useState(0);
  const [search, setSearch] = useState('');
  const [country, setCountry] = useState('');
  const [industry, setIndustry] = useState('');
  const [cPack, setCPack] = useState<CountryPack | null>(null);
  const [iPack, setIPack] = useState<IndustryPack | null>(null);
  const [catalog, setCatalog] = useState<Catalog | null>(null);
  const [iSearch, setISearch] = useState('');
  const { busy, run } = useSubmit();
  const [hasSample, setHasSample] = useState(false);
  const ownAddress = useFeature('app.own_domain');
  const addOns = useFeature('app.add_ons');
  useEffect(() => { rpc<boolean>('accounting', 'has_sample_data').then((v) => setHasSample(v === true)).catch(() => undefined); }, []);
  const removeSample = async () => (await confirmDialog('Remove all sample data? Your own records stay. This can’t be undone.')) && run(async () => {
    try {
      const r = await rpc<{ left: number }>('accounting', 'remove_sample_data');
      setHasSample(r.left > 0);
      toast.success(r.left > 0 ? 'Most sample data removed; a few rows are still linked to your own records' : 'Sample data removed');
    } catch (err: any) { setError(err.message); }
  });

  const load = useCallback(async () => {
    try {
      const d = await rpc<Overview>('accounting', 'setup_overview');
      setData(d);
      setError('');
      const c = d.installed.find((p) => p.kind === 'country');
      const i = d.installed.find((p) => p.kind === 'industry');
      setCountry((v) => v || c?.code || '');
      setIndustry((v) => v || i?.code || '');
    } catch (err: any) {
      setError(err.message);
    }
  }, []);

  useEffect(() => { load(); }, [load]);
  useEffect(() => {
    setCPack(null);
    if (country) countryPack(country).then(setCPack).catch((err) => setError(err.message));
  }, [country]);
  useEffect(() => {
    setIPack(null);
    if (industry) industryPack(industry).then(setIPack).catch((err) => setError(err.message));
  }, [industry]);

  useEffect(() => { industryCatalog().then(setCatalog).catch((err) => setError(err.message)); }, []);
  const sectors = useMemo(() => {
    const q = iSearch.trim().toLowerCase();
    const groups = new Map<string, CatalogIndustry[]>();
    for (const i of catalog?.industries || []) {
      if (q && !`${i.name} ${i.summary} ${i.sector} ${i.customers || ''}`.toLowerCase().includes(q)) continue;
      groups.set(i.sector, [...(groups.get(i.sector) || []), i]);
    }
    return Array.from(groups.entries());
  }, [catalog, iSearch]);

  const countries = useMemo(() => {
    const q = search.trim().toLowerCase();
    return (data?.countries || []).filter((c) => !q || c.name.toLowerCase().includes(q) || c.country.toLowerCase() === q);
  }, [data, search]);

  const install = () => run(async () => {
    try {
      if (country) await rpc('accounting', 'install_country_pack', { p_country: country });
      if (industry) {
        await rpc('accounting', 'install_industry_pack', { p_code: industry });
        const mine = await rpc<MyIndustry>('core', 'my_industry');
        setIndustryCache(await currentTenantId(), mine);
      }
      toast.success('Your company is set up');
      await load();
      setStep(3);
    } catch (err: any) {
      setError(err.message);
    }
  });

  if (!data) return <div className="stack">{error ? <ErrorNotice title="Setup didn’t load" message={error} onRetry={load} /> : <div role="status" aria-label="Loading setup"><SkeletonTable rows={6} columns={3} /></div>}</div>;

  const selected = data.countries.find((c) => c.country === country);
  const chosenIndustry = catalog?.industries.find((i) => i.code === industry) || data.industries.find((i) => i.code === industry);
  const installedC = data.installed.find((p) => p.kind === 'country' && p.code === country);

  return (
    <div className="stack">
      <div className="page-head">
        <div>
          <h1>Set up your company</h1>
          <p className="muted">Pick your country and industry. We add the local taxes, holidays and accounts you need, and never change anything you have already set.</p>
        </div>
        <div className="actions">
          {hasSample && <button type="button" className="ghost" disabled={busy} onClick={removeSample}>Remove sample data</button>}
          <Link href="/dashboard/setup/quick" className="button ghost">Quick start</Link>
          <Link href="/dashboard/setup/packs" className="button ghost">Browse packs</Link>
          <Link href="/dashboard/setup/fields" className="button ghost">Custom fields</Link>
          <Link href="/dashboard/setup/approval-chains" className="button ghost">Approval chains</Link>
          <Link href="/dashboard/setup/company-links" className="button ghost">Company links</Link>
          <Link href="/dashboard/setup/words" className="button ghost">Words and language</Link>
          <Link href="/dashboard/setup/export" className="button ghost">Download all data</Link>
          <Link href="/dashboard/setup/documents" className="button ghost">Documents and branding</Link>
          <Link href="/dashboard/setup/email-sending" className="button ghost">Email sending</Link>
          {ownAddress && <Link href="/dashboard/setup/web-address" className="button ghost">Your web address</Link>}
          {addOns && <Link href="/dashboard/setup/add-ons" className="button ghost">Add-ons</Link>}
          <Link href="/dashboard/setup/notifications" className="button ghost">Notifications</Link>
          <Link href="/dashboard/setup/phone-alerts" className="button ghost">Phone alerts</Link>
          <Link href="/dashboard/setup/messages" className="button ghost">Messages (SMS, WhatsApp, email)</Link>
          <Link href="/dashboard/setup/audit" className="button ghost">Audit trail</Link>
          <Link href="/dashboard/setup/recycle-bin" className="button ghost">Recycle bin</Link>
          <Link href="/dashboard/setup/provisioning" className="button ghost">User provisioning</Link>
        </div>
      </div>

      <div className="tabs" role="tablist">
        {STEPS.map((s, i) => <button key={s} type="button" className={i === step ? 'active' : ''} onClick={() => setStep(i)}>{i + 1}. {s}</button>)}
      </div>

      {error && <ErrorNotice message={error} />}

      {step === 0 && (
        <div className="stack">
          <div className="card">
            <h2>Your company</h2>
            <p><strong>{data.company?.name || 'Unnamed company'}</strong>{data.company?.base_currency ? <> · Base currency {data.company.base_currency}</> : null}</p>
            <p className="muted">Change the name and details in <Link href="/dashboard/team">Team and settings</Link>.</p>
          </div>
          <div className="card">
            <h2>Where is your company based?</h2>
            <input type="search" placeholder="Search countries" value={search} onChange={(e) => setSearch(e.target.value)} aria-label="Search countries" />
            <p className="sr-only" role="status" aria-live="polite">{search ? `${countries.length} ${countries.length === 1 ? 'country matches' : 'countries match'}` : ''}</p>
            {data.countries.length === 0 ? <p className="muted">No country packs are loaded yet.</p> : (
              <div className="table-wrap">
                <table>
                  <tbody>
                    {countries.map((c) => (
                      <tr key={c.country} {...openRow(() => setCountry(c.country), c.country === country ? 'selected' : '')} aria-current={c.country === country ? 'true' : undefined}>
                        <td><input type="radio" name="country" checked={c.country === country} onChange={() => setCountry(c.country)} aria-label={c.name} /></td>
                        <td>{c.name}</td><td className="muted">{c.currency || ''}</td><td><StatusBadge status={c.status} by={c.verified_by} /></td>
                      </tr>
                    ))}
                    {countries.length === 0 && <tr><td colSpan={4} className="muted">No country matches “{search}”.</td></tr>}
                  </tbody>
                </table>
              </div>
            )}
          </div>
          <div className="actions"><button type="button" disabled={!country} onClick={() => setStep(1)}>Next</button></div>
        </div>
      )}

      {step === 1 && (
        <div className="stack">
          <h2>What does your company do?</h2>
          <p className="muted">{catalog ? `${catalog.industry_count} industries, each ready in any of ${catalog.countries} countries.` : 'Loading industries…'} Pick the closest; you can change it later.</p>
          <input type="search" placeholder="Search industries, e.g. clinic, school, restaurant" value={iSearch} onChange={(e) => setISearch(e.target.value)} aria-label="Search industries" />
          {sectors.map(([sector, list]) => (
            <div key={sector} className={ist.sector}>
              <h3>{sector}</h3>
              <div className={ist.grid}>
                {list.map((i) => (
                  <button key={i.code} type="button" className={`card ${ist.card}${i.code === industry ? ' active' : ''}`}
                    style={{ outline: i.code === industry ? '2px solid var(--accent)' : undefined }}
                    onClick={() => setIndustry(i.code)} aria-pressed={i.code === industry}>
                    <strong>{i.name}</strong>
                    <span className="muted">{i.summary}</span>
                    <span className={`${ist.badge}${i.readiness === 'ready' ? ` ${ist.ready}` : ''}`}
                      title={i.coming.length ? `Not in ErpJoy yet: ${i.coming.join(', ')}` : undefined}>
                      {i.readiness === 'ready' ? 'Everything ready' : `Ready · ${i.coming.length} extra ${i.coming.length === 1 ? 'feature' : 'features'} coming`}
                    </span>
                  </button>
                ))}
              </div>
            </div>
          ))}
          {catalog && sectors.length === 0 && <p className="muted">No industry matches “{iSearch}”. Pick the closest one, or skip.</p>}
          <div className="actions">
            <button type="button" className="ghost" onClick={() => setStep(0)}>Back</button>
            <button type="button" onClick={() => setStep(2)}>{industry ? 'Next' : 'Skip'}</button>
          </div>
        </div>
      )}

      {step === 2 && (
        <div className="stack">
          <h2>What will be added</h2>
          {selected ? (
            <>
              <p><strong>{selected.name}</strong> <StatusBadge status={selected.status} by={selected.verified_by} />
                {installedC ? <span className="muted"> · already installed, running it again only adds anything missing</span> : null}</p>
              {selected.status !== 'verified' && <p className="muted">This country pack is a starting point written from public sources. Ask your accountant to check the rates before you file a return.</p>}
              {cPack ? <CountryDetails pack={cPack} /> : <SkeletonTable rows={4} columns={3} />}
            </>
          ) : <p className="muted">No country chosen.</p>}
          {chosenIndustry && (
            <>
              <h2>{chosenIndustry.name}</h2>
              {iPack ? <IndustryDetails pack={iPack} /> : <SkeletonTable rows={3} columns={3} />}
            </>
          )}
          <div className="actions">
            <button type="button" className="ghost" onClick={() => setStep(1)}>Back</button>
            <button type="button" disabled={busy || (!country && !industry)} onClick={install}>{busy ? 'Setting up…' : 'Set up my company'}</button>
          </div>
        </div>
      )}

      {step === 3 && (
        <div className="stack">
          <div className="card">
            <h2>Next steps</h2>
            <ul className="stack" style={{ listStyle: 'none', padding: 0 }}>
              {data.checklist.map((c) => (
                <li key={c.key}>
                  <span aria-hidden>{c.done ? '✓' : '○'}</span>{' '}
                  {c.done ? <span className="muted">{c.title}</span> : <Link href={c.href}>{c.title}</Link>}
                </li>
              ))}
            </ul>
          </div>
          <SetupCheck refresh={data} />
          <div className="actions">
            <Link href="/dashboard/setup/import" className="button">Import opening balances</Link>
            <Link href="/dashboard/accounting/bank-feeds" className="button ghost">Connect your bank</Link>
            <Link href="/dashboard/accounting?new=1" className="button ghost">Create an invoice</Link>
          </div>
          {data.installed.length > 0 && (
            <div className="card table-wrap">
              <h3>What was installed</h3>
              <table>
                <thead><tr><th>Pack</th><th>Installed</th><th>What it did</th></tr></thead>
                <tbody>
                  {data.installed.map((p) => (
                    <tr key={p.kind + p.code}>
                      <td>{p.kind === 'country' ? 'Country' : 'Industry'}: {p.code}</td>
                      <td>{new Date(p.installed_at).toLocaleDateString()}</td>
                      <td className="muted">{Object.entries(p.result || {}).filter(([k, v]) => k !== 'locale' && typeof v !== 'object')
                        .map(([k, v]) => `${k.replace(/_/g, ' ')}: ${v}`).join(' · ')}</td>
                    </tr>
                  ))}
                </tbody>
              </table>
            </div>
          )}
        </div>
      )}
      <DeploymentChoice />
    </div>
  );
}
