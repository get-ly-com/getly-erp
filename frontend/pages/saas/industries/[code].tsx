import ErrorNotice from '@/components/ErrorNotice';
import Link from 'next/link';
import { useRouter } from 'next/router';
import { useEffect, useState } from 'react';
import AppShell, { useAccount } from '@/components/AppShell';
import { SkeletonStats } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';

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

  const load = () => rpc<Data | null>('core', 'industry_template', { p_code: code }, false)
    .then((d) => { if (!d || !d.name) setError('That industry was not found. Pick yours from the Industries list.'); else { setData(d); setError(''); } })
    .catch((err) => setError(err.message));
  useEffect(() => { if (code) { setData(null); load(); } }, [code]);

  const setUp = () => run(async () => {
    try {
      await rpc('core', 'set_classification', { p_primary: code, p_secondary: [], p_specializations: [], p_dims: {} });
      const out = await rpc<{ template_items?: number; template_accounts?: number }>('accounting', 'install_industry_template', { p_code: code });
      toast.success(`GET-LY is set up for ${data?.name}`, { detail: `${out?.template_items || 0} products and ${out?.template_accounts || 0} accounts added. Your checklist and best practices are on Today.` });
      router.push('/saas');
    } catch (err: any) { toast.error('Couldn’t set up this industry', { detail: err.message }); }
  });

  if (error) return <ErrorNotice title="Industry didn’t load" message={error} onRetry={load} />;
  if (!data) return <div role="status" aria-label="Loading"><SkeletonStats count={3} /></div>;
  const t = data.tpl || {};
  const v = data.vocabulary || {};

  return (
    <div className="stack">
      <div className="page-head">
        <div>
          <p className="muted small"><Link href="/saas/industries">Industries</Link>{data.sector ? ` › ${data.sector}` : ''}{data.level === 3 && data.industry ? ` › ${data.industry}` : ''}</p>
          <h1>{data.name}</h1>
          <p className="muted">Prebuilt template: runs on the <strong>{data.pack_name || data.pack}</strong> pack{data.naics ? <> · NAICS {data.naics} · NACE {data.nace}</> : null}</p>
        </div>
        {account?.isManager && data.pack && <button className="primary" disabled={busy} onClick={setUp}>Set up GET-LY for {data.name.toLowerCase()}</button>}
      </div>

      <div className="stats">
        <div className="card"><span className="stat-label">Starter catalogue</span><span className="stat-value">{t.items?.length || 0}</span><span className="muted">products and services</span></div>
        <div className="card"><span className="stat-label">Ledger accounts</span><span className="stat-value">{t.accounts?.length || 0}</span><span className="muted">made for this business</span></div>
        <div className="card"><span className="stat-label">Go-live steps</span><span className="stat-value">{(data.workflows?.length || 0) + (t.steps?.length || 0)}</span><span className="muted">checklist on Today</span></div>
      </div>

      {!!data.screens?.length && data.level === 3 && (
        <div className="card">
          <h2>Work screens for {data.name.toLowerCase()}</h2>
          <p className="muted small">Each one links to a {v.customer?.toLowerCase() || 'customer'} or an item, takes photos, is signed off and keeps a running total. They open in Records once this industry is set up.</p>
          <div style={{ display: 'grid', gap: 12, gridTemplateColumns: 'repeat(auto-fit, minmax(240px, 1fr))' }}>
            {data.screens.map((s: any) => (
              <Link key={s.code} href={`/saas/accounting/records?type=${encodeURIComponent(s.code)}`} className="card" style={{ display: 'block' }}>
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
          <p className="small">{data.screens.map((s: any, i: number) => <span key={s.code}>{i ? ' · ' : ''}<Link href={`/saas/industries/${encodeURIComponent(s.code)}`}>{s.name}</Link> ({s.count})</span>)}</p>
        </div>
      )}

      {!!t.practices?.length && (
        <div className="card">
          <h2>Best practices</h2>
          <p className="muted small">How the best {data.name.toLowerCase()} businesses run.</p>
          <ol>{t.practices.map((p) => <li key={p}>{p}</li>)}</ol>
        </div>
      )}

      <div className="grid-2" style={{ display: 'grid', gap: 16, gridTemplateColumns: 'repeat(auto-fit, minmax(280px, 1fr))' }}>
        {!!t.items?.length && (
          <div className="card">
            <h2>{v.items || 'Products'} you start with</h2>
            <table><thead><tr><th>Name</th><th>Unit</th></tr></thead>
              <tbody>{t.items.map(([n, u]) => <tr key={n}><td>{n}</td><td className="muted">{u}</td></tr>)}</tbody></table>
            <p className="muted small">Prices start at zero. Add your own after setup.</p>
          </div>
        )}
        {!!t.accounts?.length && (
          <div className="card">
            <h2>Chart of accounts additions</h2>
            <table><thead><tr><th>Account</th><th>Type</th></tr></thead>
              <tbody>{t.accounts.map((a) => <tr key={a.name}><td>{a.name}</td><td className="muted">{TYPE[a.type] || a.type}</td></tr>)}</tbody></table>
          </div>
        )}
      </div>

      <div className="grid-2" style={{ display: 'grid', gap: 16, gridTemplateColumns: 'repeat(auto-fit, minmax(280px, 1fr))' }}>
        <div className="card">
          <h2>Go-live checklist</h2>
          <ol>
            {(data.workflows || []).map((w) => <li key={w}>{w}</li>)}
            {(t.steps || []).map((s) => <li key={s}><strong>{s}</strong></li>)}
          </ol>
          <p className="muted small">Bold steps are specific to {data.name.toLowerCase()}.</p>
        </div>
        <div className="card">
          <h2>Numbers that matter</h2>
          <ul>{(data.kpis || []).map((k) => <li key={k}>{k}</li>)}</ul>
          {!!data.roles?.length && <><h3 className="small">Roles</h3><p className="muted small">{data.roles.join(' · ')}</p></>}
          {!!Object.keys(v).length && <><h3 className="small">Your words</h3><p className="muted small">{[v.customers, v.items, v.order, v.project].filter(Boolean).join(' · ')}</p></>}
        </div>
      </div>

      {!!data.coming?.length && <p className="muted small"><strong>Not in GET-LY yet for this industry:</strong> {data.coming.join(' · ')}.</p>}

      {!!data.siblings?.length && (
        <div className="card">
          <h2>Related in {data.industry}</h2>
          <p className="small">{data.siblings.map((s, i) => <span key={s.code}>{i ? ' · ' : ''}<Link href={`/saas/industries/${encodeURIComponent(s.code)}`}>{s.name}</Link></span>)}</p>
        </div>
      )}
    </div>
  );
}
