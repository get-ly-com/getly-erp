import ErrorNotice from '@/components/ErrorNotice';
import Link from 'next/link';
import { useRouter } from 'next/router';
import { useEffect, useState } from 'react';
import { SortTh, useSort } from '@/components/AccountingKit';
import AppShell, { useAccount } from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
import { SkeletonStats } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';
import Stat from '@/components/ui/Stat';
import x from '@/styles/industryScreens.module.css';

// One screen per industry and sub-industry (all 1,475): its prebuilt template, read from
// core.industry_templates on top of the industry pack it runs on, with one-click setup.

type Tpl = { items?: [string, string][]; accounts?: { name: string; type: string }[]; practices?: string[]; steps?: string[] };
type Data = {
  code: string; name: string; level: number; naics: string | null; nace: string | null;
  industry: string | null; industry_code: string | null; sector: string | null;
  pack: string | null; pack_name: string | null; vocabulary: Record<string, string>; kpis: string[]; modules: string[];
  roles: string[]; screens?: any[]; workflows: string[]; coming: string[]; tpl: Tpl; siblings: { code: string; name: string }[] | null;
};

export default function IndustryTemplatePage() {
  return <AppShell><IndustryTemplate /></AppShell>;
}

// Singular, lower-case form of a pack word: 'Patients' -> 'patient'.
const one = (w: string | undefined, d: string) => (w ? w.toLowerCase().replace(/ies$/, 'y').replace(/s$/, '') : d);

const TYPE: Record<string, string> = { revenue: 'Income', expense: 'Cost', asset: 'Asset', liability: 'Liability' };

function IndustryTemplate() {
  const router = useRouter();
  const code = typeof router.query.code === 'string' ? router.query.code : '';
  const account = useAccount();
  const [data, setData] = useState<Data | null>(null);
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  const items = useSort(data?.tpl?.items || [], ([n, u], key) => (key === 'unit' ? u : n));
  const accounts = useSort(data?.tpl?.accounts || [], (a, key) => (key === 'type' ? TYPE[a.type] || a.type : a.name));

  const load = () => rpc<Data | null>('core', 'industry_template', { p_code: code }, false)
    .then((d) => { if (!d || !d.name) setError('That industry was not found. Pick yours from the Industries list.'); else { setData(d); setError(''); } })
    .catch((err) => setError(err.message));
  useEffect(() => { if (code) { setData(null); load(); } }, [code]);

  const setUp = () => run(async () => {
    try {
      await rpc('core', 'set_classification', { p_primary: code, p_secondary: [], p_specializations: [], p_dims: {} });
      const out = await rpc<{ template_items?: number; template_accounts?: number }>('accounting', 'install_industry_template', { p_code: code });
      toast.success(`ErpJoy is set up for ${data?.name}`, { detail: `${out?.template_items || 0} products and ${out?.template_accounts || 0} accounts added. Your checklist and best practices are on Today.` });
      router.push('/dashboard');
    } catch (err: any) { toast.error('Couldn’t set up this industry', { detail: err.message }); }
  });

  if (error) return <ErrorNotice title="Industry didn’t load" message={error} onRetry={load} />;
  if (!data) return <div role="status" aria-label="Loading industry template"><SkeletonStats count={3} /></div>;
  const t = data.tpl || {};
  const v = data.vocabulary || {};

  return (
    <div className="stack">
      <div className={`page-head ${x.head}`}>
        <div>
          <nav aria-label="Breadcrumb" className="muted small"><Link href="/dashboard/industries">Industries</Link>{data.sector ? ` › ${data.sector}` : ''}{data.level === 3 && data.industry ? ` › ${data.industry}` : ''}</nav>
          <h1>{data.name}</h1>
          <p className="small"><Link href={`/dashboard/industries/compare?c=${data.code}`}>Compare with another industry</Link></p>
          <p className="muted">Prebuilt template: runs on the <strong>{data.pack_name || data.pack}</strong> pack{data.naics ? <> · NAICS {data.naics} · NACE {data.nace}</> : null}</p>
        </div>
        {account?.isManager && data.pack && <button className="primary" disabled={busy} aria-busy={busy} onClick={setUp}>{busy ? 'Setting up…' : `Set up ErpJoy for ${data.name.toLowerCase()}`}</button>}
      </div>

      <div className={`card ${x.next}`} role="note">
        <h2 className="small">What happens next</h2>
        <p className="muted small">{account?.isManager
          ? (data.pack ? <>One click adds {t.items?.length || 0} starter {(v.items || 'products').toLowerCase()}, {t.accounts?.length || 0} ledger accounts{data.screens?.length ? <> and {data.screens.length} work screens</> : null}, then puts the {(data.workflows?.length || 0) + (t.steps?.length || 0)}-step go-live checklist on Today. Nothing is deleted; you can change everything afterwards.</> : 'This industry has no pack yet, so there is nothing to install. Pick a related industry below.')
          : 'Ask an owner or manager to set ErpJoy up for this industry.'}</p>
      </div>

      <section className="stats" aria-label="What this template adds">
        <Stat label="Starter catalogue" value={(t.items?.length || 0).toLocaleString()} note="products and services" />
        <Stat label="Ledger accounts" value={(t.accounts?.length || 0).toLocaleString()} note="made for this business" />
        <Stat label="Go-live steps" value={((data.workflows?.length || 0) + (t.steps?.length || 0)).toLocaleString()} note="checklist on Today" />
        {!!data.screens?.length && <Stat label="Work screens" value={data.screens.length.toLocaleString()} note="records, logs and checks" />}
      </section>

      {!!data.screens?.length && data.level === 3 && (
        <div className="card">
          <h2>Work screens for {data.name.toLowerCase()}</h2>
          <p className="muted small">Each one links to a {v.customer?.toLowerCase() || 'customer'} or an item, takes photos, is signed off and keeps a running total. They open in Records once this industry is set up.</p>
          <div className={x.screens}>
            {data.screens.map((s: any) => (
              <Link key={s.code} href={`/dashboard/accounting/records?type=${encodeURIComponent(s.code)}`} className={`card ${x.screen}`}>
                <strong>{s.name}</strong>
                <p className="muted small">{(s.fields || []).map((f: any) => f.label).join(' · ')}</p>
                <p className="small">Linked to {s.link === 'item' ? 'item' : (v.customer?.toLowerCase() || one(v.customers, 'customer'))} · Photos · Sign-off · {s.balance?.label}</p>
              </Link>))}
          </div>
        </div>
      )}
      {!!data.screens?.length && data.level === 2 && (
        <div className="card">
          <h2>Work screens by sub-industry</h2>
          <ul className={x.chips}>{data.screens.map((s: any) => <li key={s.code}><Link href={`/dashboard/industries/${encodeURIComponent(s.code)}`}>{s.name} <span className="muted small" aria-label={`${s.count} screens`}>{s.count}</span></Link></li>)}</ul>
        </div>
      )}

      {!!t.practices?.length && (
        <div className="card">
          <h2>Best practices</h2>
          <p className="muted small">How the best {data.name.toLowerCase()} businesses run.</p>
          <ol>{t.practices.map((p) => <li key={p}>{p}</li>)}</ol>
        </div>
      )}

      <div className={x.two}>
        {!!t.items?.length && (
          <div className="card">
            <h2>{v.items || 'Products'} you start with</h2>
            <div className="table-wrap"><table><caption className="sr-only">{v.items || 'Products'} you start with</caption><thead><tr><SortTh sortKey="name" sort={items.sort} onSort={items.toggle}>Name</SortTh><SortTh sortKey="unit" sort={items.sort} onSort={items.toggle}>Unit</SortTh></tr></thead>
              <tbody>{items.sorted.map(([n, u]) => <tr key={n}><td>{n}</td><td className="muted">{u}</td></tr>)}</tbody></table></div>
            <p className="muted small">Prices start at zero. Add your own after setup.</p>
          </div>
        )}
        {!!t.accounts?.length && (
          <div className="card">
            <h2>Chart of accounts additions</h2>
            <div className="table-wrap"><table><caption className="sr-only">Chart of accounts additions</caption><thead><tr><SortTh sortKey="name" sort={accounts.sort} onSort={accounts.toggle}>Account</SortTh><SortTh sortKey="type" sort={accounts.sort} onSort={accounts.toggle}>Type</SortTh></tr></thead>
              <tbody>{accounts.sorted.map((a) => <tr key={a.name}><td>{a.name}</td><td className="muted">{TYPE[a.type] || a.type}</td></tr>)}</tbody></table></div>
          </div>
        )}
      </div>

      <div className={x.two}>
        <div className="card">
          <h2>Go-live checklist</h2>
          {!(data.workflows?.length || t.steps?.length) && <EmptyState compact icon="check" title="No go-live steps yet" line="This industry has no checklist of its own. The general setup steps on Today still apply." />}
          <ol>
            {(data.workflows || []).map((w) => <li key={w}>{w}</li>)}
            {(t.steps || []).map((s) => <li key={s}><strong>{s}</strong> <span className="badge">Specific to this industry</span></li>)}
          </ol>
        </div>
        <div className="card">
          <h2>Numbers that matter</h2>
          {data.kpis?.length ? <ul>{data.kpis.map((k) => <li key={k}>{k}</li>)}</ul> : <EmptyState compact icon="analytics" title="No key numbers listed" line="Sales, costs and cash from your books are tracked for every industry." />}
          {!!data.roles?.length && <><h3 className="small">Roles</h3><p className="muted small">{data.roles.join(' · ')}</p></>}
          {!!Object.keys(v).length && <><h3 className="small">Your words</h3><p className="muted small">{[v.customers, v.items, v.order, v.project].filter(Boolean).join(' · ')}</p></>}
        </div>
      </div>

      {!!data.coming?.length && <p className="muted small"><strong>Not in ErpJoy yet for this industry:</strong> {data.coming.join(' · ')}.</p>}

      {!!data.siblings?.length && (
        <div className="card">
          <h2>Related in {data.industry}</h2>
          <ul className={x.chips}>{data.siblings.map((s) => <li key={s.code}><Link href={`/dashboard/industries/${encodeURIComponent(s.code)}`}>{s.name}</Link></li>)}</ul>
        </div>
      )}
    </div>
  );
}
