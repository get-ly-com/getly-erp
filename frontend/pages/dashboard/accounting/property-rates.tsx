import { useState } from 'react';
import AccountingNav from '@/components/AccountingNav';
import { PageHead } from '@/components/AccountingKit';
import AppShell from '@/components/AppShell';
import { CsvButton, pct, Stat, Tabs, useAccountingData, useAction } from '@/components/IndustryKit';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import kit from '@/styles/accounting.module.css';
import { SkeletonTable } from '@/components/Skeleton';
import { formatDate, money, today } from '@/lib/api';
import { rpc } from '@/lib/db';
import { confirmDialog } from '@/components/ConfirmDialog';

// Property tax and rates: the property register, rating categories and the yearly billing run.
export default function PropertyRates() {
  return <AppShell><RatesApp /></AppShell>;
}

function RatesApp() {
  const { data, error, reload } = useAccountingData<any>('ps_rates_overview');
  const { busy, act } = useAction(reload);
  const [tab, setTab] = useState<'properties' | 'categories' | 'billing'>('properties');
  const [cat, setCat] = useState<any | null>(null);
  const [prop, setProp] = useState<any | null>(null);
  const [run, setRun] = useState<any | null>(null);
  const [q, setQ] = useState('');

  if (!data) return <div className="stack"><AccountingNav />{error ? <ErrorNotice title="Property rates didn’t load" message={error} onRetry={reload} /> : <SkeletonTable rows={5} columns={6} />}</div>;
  const shown = data.properties.filter((p: any) => !q || `${p.reference} ${p.address} ${p.owner}`.toLowerCase().includes(q.toLowerCase()));
  const arrears = data.properties.reduce((n: number, p: any) => n + Number(p.arrears), 0);
  const owing = data.properties.filter((p: any) => Number(p.arrears) > 0);
  const unbilled = !data.runs.some((r: any) => Number(r.fiscal_year) === Number(data.fiscal_year)) && data.properties.length > 0;
  const preview = async (form: any) => {
    try { setRun({ ...form, result: await rpc('accounting', 'ps_rates_run', { p_fy: Number(form.fy), p_instalments: Number(form.instalments), p_first_due: form.first_due, p_apply: false }) }); }
    catch (err: any) { window.alert(err.message); }
  };

  return (
    <div className="stack">
      <AccountingNav />
      <PageHead title="Property rates" line="Keep the property register, set the rate for each category and bill the year in instalments." />
      <div className="stats">
        <Stat label="Properties" value={data.property_count} />
        <Stat label="Yearly rates (current register)" value={money(data.properties.reduce((n: number, p: any) => n + (p.active ? Number(p.annual) : 0), 0))} />
        <Stat label="Overdue rates" value={money(arrears)} />
      </div>
      {(owing.length > 0 || unbilled) && (
        <div className={`card ${kit.attention}`} role="note" aria-label="Needs attention">
          <strong>Needs attention</strong>
          <ul>
            {owing.length > 0 && <li>{owing.length} propert{owing.length === 1 ? 'y has' : 'ies have'} overdue rates ({money(arrears)}) <button type="button" className="small ghost" onClick={() => { setTab('properties'); setQ(''); }}>See register</button></li>}
            {unbilled && <li>No billing run yet for {data.fiscal_year} <button type="button" className="small ghost" onClick={() => setTab('billing')}>Go to billing</button></li>}
          </ul>
        </div>
      )}
      <Tabs value={tab} onChange={setTab} options={[['properties', 'Property register'], ['categories', 'Rating categories'], ['billing', 'Billing']]} />

      {tab === 'properties' && <>
        <div className="row" style={{ gap: 8, flexWrap: 'wrap' }}>
          {data.can_edit && <button onClick={() => setProp({ exemption_pct: 0 })} disabled={data.categories.length === 0}>Add property</button>}
          {data.can_edit && <CsvButton label="Import properties (CSV)" disabled={data.categories.length === 0} onRows={(rows) => act(() => rpc('accounting', 'ps_property_import', { p_rows: rows }), 'Properties imported')} />}
          <label className={kit.search}><span className="sr-only">Search properties</span><input type="search" placeholder="Search reference, address or owner" value={q} onChange={(e) => setQ(e.target.value)} /></label>
        </div>
        <p className="muted small">CSV columns: reference, address, owner_name, owner_email, category, valuation, exemption_pct, exemption_reason. A reference already in the register is updated.</p>
        {prop && (
          <form className="card" onSubmit={(e) => { e.preventDefault(); act(() => rpc('accounting', 'ps_property_save', { p_data: prop }), 'Property saved').then((r) => r && setProp(null)); }}>
            <div className="form-grid">
              <label>Reference<input required value={prop.reference || ''} onChange={(e) => setProp({ ...prop, reference: e.target.value })} /></label>
              <label>Address<input required value={prop.address || ''} onChange={(e) => setProp({ ...prop, address: e.target.value })} /></label>
              <label>Owner billed<select required value={prop.customer_id || ''} onChange={(e) => setProp({ ...prop, customer_id: e.target.value })}><option value="">Choose…</option>{data.customers.map((c: any) => <option key={c.id} value={c.id}>{c.name}</option>)}</select></label>
              <label>Category<select required value={prop.category_id || ''} onChange={(e) => setProp({ ...prop, category_id: e.target.value })}><option value="">Choose…</option>{data.categories.map((c: any) => <option key={c.id} value={c.id}>{c.name}</option>)}</select></label>
              <label>Valuation<input required type="number" min="0" value={prop.valuation ?? ''} onChange={(e) => setProp({ ...prop, valuation: e.target.value })} /></label>
              <label>Relief / exemption (%)<input type="number" min="0" max="100" value={prop.exemption_pct} onChange={(e) => setProp({ ...prop, exemption_pct: e.target.value })} /></label>
              <label>Reason for relief<input value={prop.exemption_reason || ''} onChange={(e) => setProp({ ...prop, exemption_reason: e.target.value })} /></label>
            </div>
            <div className="form-actions"><button type="button" onClick={() => setProp(null)}>Cancel</button><button className="primary" disabled={busy}>Save</button></div>
          </form>
        )}
        <div className="card table-wrap">
          <table className={kit.collapse}><thead><tr><th>Reference</th><th>Address</th><th className={kit.lo}>Owner</th><th className={kit.lo}>Category</th><th className={`num ${kit.lo}`}>Valuation</th><th className="num">Yearly rates</th><th className="num">Overdue</th><th /></tr></thead>
            <tbody>{shown.map((p: any) => (
              <tr key={p.id}><td>{p.reference}</td><td>{p.address}</td><td className={kit.lo}>{p.owner}</td><td className={kit.lo}>{p.category}{Number(p.exemption_pct) > 0 && <div className="muted small">{pct(p.exemption_pct)} relief</div>}</td>
                <td className={`num ${kit.lo}`}>{money(p.valuation)}</td><td className="num">{money(p.annual)}</td><td className="num">{Number(p.arrears) > 0 ? money(p.arrears) : '—'}</td>
                <td>{data.can_edit && <button className="small" onClick={() => setProp(p)}>Edit</button>}</td></tr>
            ))}</tbody></table>
          {data.properties.length > 0 && shown.length === 0 && <EmptyState icon="search" title="No properties match" line={`Nothing matches “${q}”.`} action={{ label: 'Clear search', onClick: () => setQ('') }} />}
          {data.properties.length === 0 && <p className="muted">{data.categories.length === 0 ? 'Add a rating category first.' : 'No properties yet.'}</p>}
        </div>
      </>}

      {tab === 'categories' && <>
        {data.can_edit && <button onClick={() => setCat({ rate_pct: '', fixed_charge: 0, minimum: 0 })}>Add category</button>}
        {cat && (
          <form className="card" onSubmit={(e) => { e.preventDefault(); act(() => rpc('accounting', 'ps_rate_category_save', { p_data: cat }), 'Category saved').then((r) => r && setCat(null)); }}>
            <div className="form-grid">
              <label>Name<input required value={cat.name || ''} onChange={(e) => setCat({ ...cat, name: e.target.value })} placeholder="Residential, Commercial…" /></label>
              <label>Rate (% of valuation a year)<input required type="number" step="0.0001" min="0" value={cat.rate_pct} onChange={(e) => setCat({ ...cat, rate_pct: e.target.value })} /></label>
              <label>Fixed charge a year<input type="number" step="0.01" min="0" value={cat.fixed_charge} onChange={(e) => setCat({ ...cat, fixed_charge: e.target.value })} /></label>
              <label>Minimum bill a year<input type="number" step="0.01" min="0" value={cat.minimum} onChange={(e) => setCat({ ...cat, minimum: e.target.value })} /></label>
              <label>Income goes to fund<select value={cat.fund_id || ''} onChange={(e) => setCat({ ...cat, fund_id: e.target.value })}><option value="">None</option>{data.funds.map((f: any) => <option key={f.id} value={f.id}>{f.name}</option>)}</select></label>
            </div>
            <div className="form-actions"><button type="button" onClick={() => setCat(null)}>Cancel</button><button className="primary" disabled={busy}>Save</button></div>
          </form>
        )}
        <div className="card table-wrap">
          <table><thead><tr><th>Category</th><th className="num">Rate</th><th className="num">Fixed</th><th className="num">Minimum</th><th /></tr></thead>
            <tbody>{data.categories.map((c: any) => <tr key={c.id}><td>{c.name}</td><td className="num">{pct(c.rate_pct)}</td><td className="num">{money(c.fixed_charge)}</td><td className="num">{money(c.minimum)}</td>
              <td>{data.can_edit && <button className="small" onClick={() => setCat(c)}>Edit</button>}</td></tr>)}</tbody></table>
        </div>
      </>}

      {tab === 'billing' && <>
        <button onClick={() => preview({ fy: data.fiscal_year, instalments: 4, first_due: today() })}>Prepare a billing run</button>
        {run && (
          <div className="card">
            <div className="form-grid">
              <label>Fiscal year<input type="number" value={run.fy} onChange={(e) => preview({ ...run, fy: e.target.value })} /></label>
              <label>Instalments<select value={run.instalments} onChange={(e) => preview({ ...run, instalments: e.target.value })}>{[1, 2, 3, 4, 6, 12].map((n) => <option key={n} value={n}>{n}</option>)}</select></label>
              <label>First due<input type="date" value={run.first_due} onChange={(e) => preview({ ...run, first_due: e.target.value })} /></label>
            </div>
            <p><strong>{run.result.bills} bills · {money(run.result.total)}</strong> in {run.result.instalments} instalment{run.result.instalments > 1 ? 's' : ''}</p>
            <div className="table-wrap"><table><thead><tr><th>Reference</th><th>Address</th><th>Category</th><th className="num">Yearly</th></tr></thead>
              <tbody>{run.result.lines.slice(0, 50).map((l: any) => <tr key={l.reference}><td>{l.reference}</td><td>{l.address}</td><td>{l.category}</td><td className="num">{money(l.annual)}</td></tr>)}</tbody></table></div>
            <div className="form-actions"><button onClick={() => setRun(null)}>Close</button>
              {data.can_edit && run.result.bills > 0 && <button className="primary" disabled={busy} onClick={async () => (await confirmDialog(`Raise ${run.result.bills * run.result.instalments} invoices now?`)) &&
                act(() => rpc('accounting', 'ps_rates_run', { p_fy: Number(run.fy), p_instalments: Number(run.instalments), p_first_due: run.first_due, p_apply: true }), 'Rates billed').then((r) => r && setRun(null))}>Bill now</button>}</div>
          </div>
        )}
        <div className="card table-wrap">
          <table><thead><tr><th>Year</th><th className="num">Bills</th><th>Instalments</th><th className="num">Billed</th><th className="num">Collected</th><th>Run on</th></tr></thead>
            <tbody>{data.runs.map((r: any) => <tr key={r.fiscal_year}><td>{r.fiscal_year}</td><td className="num">{r.bills}</td><td>{r.instalments} from {formatDate(r.first_due)}</td><td className="num">{money(r.total)}</td><td className="num">{money(r.collected)}</td><td>{formatDate(r.created_at)}</td></tr>)}</tbody></table>
          {data.runs.length === 0 && <p className="muted">No billing runs yet.</p>}
        </div>
      </>}
    </div>
  );
}
