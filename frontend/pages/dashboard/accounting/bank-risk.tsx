import { FormEvent, useState } from 'react';
import AccountingNav from '@/components/AccountingNav';
import { PageHead } from '@/components/AccountingKit';
import AppShell from '@/components/AppShell';
import { pct, Stat, Tabs, useAccountingData, useAction } from '@/components/IndustryKit';
import ErrorNotice from '@/components/ErrorNotice';
import { SkeletonTable } from '@/components/Skeleton';
import { ShareBar } from '@/components/ui/DataViz';
import k from '@/styles/accounting.module.css';
import { downloadCsv } from '@/lib/csv';
import { formatDate, money, today } from '@/lib/api';
import { rpc } from '@/lib/db';
import { confirmDialog } from '@/components/ConfirmDialog';

// Credit risk and capital for banks and co-ops: expected credit loss in three stages, capital adequacy and
// liquidity, and the returns you send to the regulator.
export default function BankRisk() {
  return <AppShell><BankRiskApp /></AppShell>;
}

const STAGE: Record<number, string> = { 1: 'Stage 1 · performing', 2: 'Stage 2 · risk has gone up', 3: 'Stage 3 · credit impaired' };

function BankRiskApp() {
  const [tab, setTab] = useState<'ecl' | 'capital' | 'returns'>('ecl');
  const [asOf, setAsOf] = useState(today());
  const ecl = useAccountingData<any>('ecl_report', { p_as_of: asOf });
  const cap = useAccountingData<any>('capital_report', { p_as_of: asOf });
  const reload = async () => { await Promise.all([ecl.reload(), cap.reload()]); };
  const { busy, act } = useAction(reload);
  const [settings, setSettings] = useState<any | null>(null);
  const [weights, setWeights] = useState<Record<string, string> | null>(null);
  const [item, setItem] = useState<any | null>(null);

  const saveSettings = (e: FormEvent) => { e.preventDefault(); act(() => rpc('accounting', 'save_ecl_settings', { p_data: settings }), 'Model saved').then((r) => r !== undefined && setSettings(null)); };
  const moveStage = (loan: any) => {
    const stage = window.prompt(`Move loan ${loan.number} to stage 1, 2 or 3 (leave empty to go back to automatic):`, String(loan.stage));
    if (stage === null) return;
    const reason = stage.trim() ? window.prompt('Why? (for the audit trail)') : '';
    if (stage.trim() && !reason) return;
    act(() => rpc('accounting', 'set_ecl_stage', { p_loan: loan.id, p_stage: stage.trim() ? Number(stage) : null, p_reason: reason || null }), 'Stage updated');
  };

  const e = ecl.data; const c = cap.data;
  if (!e || !c) return <div className="stack"><AccountingNav />{ecl.error || cap.error ? <ErrorNotice title="Credit risk didn’t load" message={ecl.error || cap.error} onRetry={reload} /> : <SkeletonTable rows={6} columns={5} />}</div>;
  const change = Number(e.ecl) - Number(e.allowance);
  const exportReturn = async (id: string) => {
    const r = await rpc<any>('accounting', 'reg_return', { p_id: id });
    const d = r.data;
    const rows: (string | number | null)[][] = [['Section', 'Item', 'Value']];
    ['institution', 'currency', 'as_of', 'total_assets', 'total_liabilities', 'equity', 'profit_to_date', 'tier1', 'tier2', 'total_capital', 'rwa', 'car', 'tier1_ratio', 'cash', 'deposits', 'liquidity_ratio']
      .forEach((k) => rows.push(['Summary', k, d[k]]));
    (d.assets || []).forEach((a: any) => rows.push(['Risk-weighted assets', `${a.code} ${a.name} (${a.weight}%)`, a.rwa]));
    (d.ecl_stages || []).forEach((s: any) => rows.push(['Loans by stage', `Stage ${s.stage} (${s.loans} loans)`, s.exposure]));
    (d.deposits_by_product || []).forEach((p: any) => rows.push(['Deposits', p.product, p.balance]));
    (d.large_exposures || []).forEach((x: any) => rows.push(['Largest borrowers', x.borrower, x.exposure]));
    downloadCsv(`prudential-return-${r.as_of}.csv`, rows);
  };

  const belowCar = c.car !== null && Number(c.car) < Number(c.settings.min_car);
  const belowT1 = c.tier1_ratio !== null && Number(c.tier1_ratio) < Number(c.settings.min_tier1);
  const belowLiq = c.liquidity_ratio !== null && Number(c.liquidity_ratio) < Number(c.settings.min_liquidity);
  const largeCount = (c.large_exposures || []).filter((x: any) => Number(x.of_capital) > Number(c.settings.large_exposure_pct)).length;
  const stage3 = (e.loans || []).filter((l: any) => Number(l.stage) === 3).length;
  const draftReturns = (c.returns || []).filter((r: any) => r.status === 'draft').length;
  const issues = [belowCar, belowT1, belowLiq].filter(Boolean).length + (largeCount ? 1 : 0) + (stage3 ? 1 : 0) + (Math.abs(change) >= 0.005 ? 1 : 0) + (draftReturns ? 1 : 0);

  return (
    <div className="stack">
      <AccountingNav />
      <PageHead title="Credit risk and capital" line="Expected credit loss, capital adequacy and liquidity, and your regulatory returns. Every rate and minimum is a setting you take from your regulator.">
        <label className="small">As of <input type="date" max={today()} value={asOf} onChange={(ev) => setAsOf(ev.target.value)} /></label>
      </PageHead>
      {issues > 0 && (
        <div className={`card ${k.attention}`} role="note" aria-label="Needs attention">
          <strong>Needs attention</strong>
          <ul>
            {belowCar && <li>Capital adequacy is <b>{pct(c.car)}</b>, below the {pct(c.settings.min_car)} minimum. <button type="button" className="link" onClick={() => setTab('capital')}>Show capital</button></li>}
            {belowT1 && <li>Tier 1 ratio is <b>{pct(c.tier1_ratio)}</b>, below the {pct(c.settings.min_tier1)} minimum.</li>}
            {belowLiq && <li>Liquidity is <b>{pct(c.liquidity_ratio)}</b>, below the {pct(c.settings.min_liquidity)} minimum.</li>}
            {largeCount > 0 && <li><b>{largeCount}</b> {largeCount === 1 ? 'borrower is' : 'borrowers are'} over the large exposure limit.</li>}
            {stage3 > 0 && <li><b>{stage3}</b> {stage3 === 1 ? 'loan is' : 'loans are'} credit impaired (stage 3). <button type="button" className="link" onClick={() => setTab('ecl')}>Show loans</button></li>}
            {Math.abs(change) >= 0.005 && <li>The allowance in the books is <b>{money(Math.abs(change))}</b> {change > 0 ? 'short of' : 'above'} the expected credit loss. {e.is_manager ? 'Post the allowance on the first tab.' : ''}</li>}
            {draftReturns > 0 && <li><b>{draftReturns}</b> regulatory {draftReturns === 1 ? 'return is' : 'returns are'} still a draft. <button type="button" className="link" onClick={() => setTab('returns')}>Show returns</button></li>}
          </ul>
        </div>
      )}
      <Tabs value={tab} onChange={setTab} options={[['ecl', 'Expected credit loss'], ['capital', 'Capital and liquidity'], ['returns', 'Regulatory returns']]} />

      {tab === 'ecl' && <>
        <div className="stats">
          <Stat label="Exposure" value={money(e.exposure)} />
          <Stat label="Expected credit loss" value={money(e.ecl)} line={`Scenario weighting × ${e.scenario_factor}`} />
          <Stat label="Allowance in the books" value={money(e.allowance)} line={Math.abs(change) < 0.005 ? 'Up to date' : `${change > 0 ? 'Raise' : 'Release'} ${money(Math.abs(change))}`} />
        </div>
        <div className="row" style={{ gap: 8, flexWrap: 'wrap' }}>
          {e.is_manager && <button onClick={() => setSettings({ ...e.settings, products: e.product_params })}>Model settings</button>}
          {e.is_manager && Math.abs(change) >= 0.005 && <button className="primary" disabled={busy}
            onClick={async () => (await confirmDialog(`Bring the allowance to ${money(e.ecl)}? This posts ${money(change)} to your books.`)) && act(() => rpc('accounting', 'post_ecl', { p_as_of: asOf }), 'Allowance posted')}>Post allowance</button>}
        </div>
        <p className="muted small">Use this or the simpler Loan provisions page, not both: they keep the same allowance account.</p>
        {settings && (
          <form className="card" onSubmit={saveSettings}>
            <h2>Model settings</h2>
            <div className="form-grid">
              <label>Stage 2 after (days late)<input type="number" min="1" value={settings.stage2_days} onChange={(ev) => setSettings({ ...settings, stage2_days: ev.target.value })} /></label>
              <label>Stage 3 after (days late)<input type="number" min="2" value={settings.stage3_days} onChange={(ev) => setSettings({ ...settings, stage3_days: ev.target.value })} /></label>
              <label>12-month chance of default (%)<input type="number" step="0.01" value={settings.pd_12m} onChange={(ev) => setSettings({ ...settings, pd_12m: ev.target.value })} /></label>
              <label>Lifetime chance of default (%)<input type="number" step="0.01" value={settings.pd_lifetime} onChange={(ev) => setSettings({ ...settings, pd_lifetime: ev.target.value })} /></label>
              <label>Loss if it defaults (%)<input type="number" step="0.01" value={settings.lgd} onChange={(ev) => setSettings({ ...settings, lgd: ev.target.value })} /></label>
            </div>
            <h3>Economic scenarios</h3>
            <p className="muted small">Weights must add to 100. A factor of 1.4 means defaults 40% more likely than your base rates.</p>
            {settings.scenarios.map((s: any, i: number) => (
              <div key={i} className="form-grid">
                <label>Name<input value={s.name} onChange={(ev) => { const x = [...settings.scenarios]; x[i] = { ...s, name: ev.target.value }; setSettings({ ...settings, scenarios: x }); }} /></label>
                <label>Weight (%)<input type="number" value={s.weight} onChange={(ev) => { const x = [...settings.scenarios]; x[i] = { ...s, weight: Number(ev.target.value) }; setSettings({ ...settings, scenarios: x }); }} /></label>
                <label>Factor<input type="number" step="0.01" value={s.factor} onChange={(ev) => { const x = [...settings.scenarios]; x[i] = { ...s, factor: Number(ev.target.value) }; setSettings({ ...settings, scenarios: x }); }} /></label>
              </div>
            ))}
            <button type="button" onClick={() => setSettings({ ...settings, scenarios: [...settings.scenarios, { name: 'New scenario', weight: 0, factor: 1 }] })}>Add scenario</button>
            {settings.products.length > 0 && <>
              <h3>By loan product (leave empty to use the defaults)</h3>
              {settings.products.map((p: any, i: number) => (
                <div key={p.product_id} className="form-grid">
                  <strong>{p.name}</strong>
                  {(['pd_12m', 'pd_lifetime', 'lgd'] as const).map((k) => (
                    <label key={k}>{k === 'pd_12m' ? '12-month PD' : k === 'pd_lifetime' ? 'Lifetime PD' : 'LGD'} (%)
                      <input type="number" step="0.01" value={p[k] ?? ''} onChange={(ev) => { const x = [...settings.products]; x[i] = { ...p, [k]: ev.target.value }; setSettings({ ...settings, products: x }); }} /></label>
                  ))}
                </div>
              ))}
            </>}
            <div className="form-actions"><button type="button" onClick={() => setSettings(null)}>Cancel</button><button className="primary" disabled={busy}>Save</button></div>
          </form>
        )}
        {Number(e.exposure) > 0 && (
          <div className="card">
            <ShareBar title="Exposure by stage" total={Number(e.exposure)} fmt={(n: number) => money(n)}
              parts={e.stages.map((s: any) => ({ label: STAGE[s.stage], amount: Number(s.exposure), tone: s.stage === 3 ? 'danger' : s.stage === 2 ? 'warn' : 'good' }))} />
          </div>
        )}
        <div className="card table-wrap">
          <table>
            <thead><tr><th>Stage</th><th className="num">Loans</th><th className="num">Exposure</th><th className="num">ECL</th></tr></thead>
            <tbody>{e.stages.map((s: any) => <tr key={s.stage}><td>{STAGE[s.stage]}</td><td className="num">{s.loans}</td><td className="num">{money(s.exposure)}</td><td className="num">{money(s.ecl)}</td></tr>)}</tbody>
          </table>
        </div>
        {e.loans.length > 0 && (
          <div className="card table-wrap">
            <table className={k.collapse}>
              <thead><tr><th>Loan</th><th>Borrower</th><th className="num">Days late</th><th>Stage</th><th className="num">Exposure</th><th className={`num ${k.lo}`}>PD</th><th className={`num ${k.lo}`}>LGD</th><th className="num">ECL</th><th /></tr></thead>
              <tbody>{e.loans.map((l: any) => (
                <tr key={l.id}><td>{l.number}</td><td>{l.borrower}</td><td className="num">{l.days || '—'}</td>
                  <td>{l.stage}{l.manual && <span className="muted small" title={l.reason}> (set by hand)</span>}</td>
                  <td className="num">{money(l.ead)}</td><td className={`num ${k.lo}`}>{pct(l.pd)}</td><td className={`num ${k.lo}`}>{pct(l.lgd)}</td><td className="num">{money(l.ecl)}</td>
                  <td>{e.is_manager && <button className="small" onClick={() => moveStage(l)}>Change stage</button>}</td></tr>
              ))}</tbody>
            </table>
          </div>
        )}
      </>}

      {tab === 'capital' && <>
        <div className="stats">
          <Stat label="Capital adequacy ratio" value={pct(c.car)} line={`Minimum ${pct(c.settings.min_car)}${c.car !== null && Number(c.car) < Number(c.settings.min_car) ? ' · BELOW MINIMUM' : ''}`} />
          <Stat label="Tier 1 ratio" value={pct(c.tier1_ratio)} line={`Minimum ${pct(c.settings.min_tier1)}`} />
          <Stat label="Liquidity (cash ÷ deposits)" value={pct(c.liquidity_ratio)} line={`Minimum ${pct(c.settings.min_liquidity)}`} />
          <Stat label="Risk-weighted assets" value={money(c.rwa)} />
        </div>
        <div className="card">
          <h2>Capital</h2>
          <table><tbody>
            <tr><td>Equity</td><td className="num">{money(c.equity)}</td></tr>
            <tr><td>Profit to date</td><td className="num">{money(c.profit_to_date)}</td></tr>
            <tr><td>Other Tier 1 additions</td><td className="num">{money(c.tier1_additions)}</td></tr>
            <tr><td>Deductions</td><td className="num">−{money(c.tier1_deductions)}</td></tr>
            <tr><th>Tier 1</th><th className="num">{money(c.tier1)}</th></tr>
            <tr><td>Tier 2 items</td><td className="num">{money(c.tier2_items)}</td></tr>
            <tr><td>Stage 1 and 2 provisions (up to 1.25% of risk-weighted assets)</td><td className="num">{money(c.tier2_ecl)}</td></tr>
            <tr><th>Total capital</th><th className="num">{money(c.total_capital)}</th></tr>
          </tbody></table>
          {c.items.map((i: any) => <div key={i.id} className="small">{i.label} · {i.tier === 'tier2' ? 'Tier 2' : i.tier === 'tier1_add' ? 'Tier 1 addition' : 'Deduction'} · {money(i.amount)}
            {c.is_manager && <button className="small" onClick={() => act(() => rpc('accounting', 'save_capital_item', { p_id: i.id, p_data: null }), 'Removed')}>Remove</button>}</div>)}
          {c.is_manager && <button onClick={() => setItem({ tier: 'tier1_deduct', label: '', amount: '' })}>Add capital item</button>}
        </div>
        {item && (
          <form className="card" onSubmit={(ev) => { ev.preventDefault(); act(() => rpc('accounting', 'save_capital_item', { p_id: null, p_data: item }), 'Saved').then((r) => r && setItem(null)); }}>
            <div className="form-grid">
              <label>Kind<select value={item.tier} onChange={(ev) => setItem({ ...item, tier: ev.target.value })}>
                <option value="tier1_deduct">Deduction (for example intangibles)</option><option value="tier1_add">Tier 1 addition</option><option value="tier2">Tier 2 (for example subordinated debt)</option></select></label>
              <label>Description<input required value={item.label} onChange={(ev) => setItem({ ...item, label: ev.target.value })} /></label>
              <label>Amount<input required type="number" min="0" step="0.01" value={item.amount} onChange={(ev) => setItem({ ...item, amount: ev.target.value })} /></label>
            </div>
            <div className="form-actions"><button type="button" onClick={() => setItem(null)}>Cancel</button><button className="primary" disabled={busy}>Save</button></div>
          </form>
        )}
        <div className="card table-wrap">
          <div className="row" style={{ justifyContent: 'space-between' }}><h2>Risk weights</h2>
            {c.is_manager && <button onClick={() => setWeights(Object.fromEntries(c.all_asset_accounts.map((a: any) => [a.account_id, String(a.weight)])))}>Set weights</button>}</div>
          {weights ? (
            <form onSubmit={(ev) => { ev.preventDefault(); act(() => rpc('accounting', 'save_capital_settings', { p_data: { weights: Object.entries(weights).map(([account_id, weight]) => ({ account_id, weight: Number(weight) })) } }), 'Weights saved').then((r) => r !== undefined && setWeights(null)); }}>
              <div className="form-grid">{c.all_asset_accounts.map((a: any) => <label key={a.account_id}>{a.code} {a.name} (%)<input type="number" min="0" max="1250" value={weights[a.account_id]} onChange={(ev) => setWeights({ ...weights, [a.account_id]: ev.target.value })} /></label>)}</div>
              <div className="form-actions"><button type="button" onClick={() => setWeights(null)}>Cancel</button><button className="primary" disabled={busy}>Save</button></div>
            </form>
          ) : (
            <table><thead><tr><th>Asset</th><th className="num">Balance</th><th className="num">Weight</th><th className="num">Risk-weighted</th></tr></thead>
              <tbody>{c.assets.map((a: any) => <tr key={a.account_id}><td>{a.code} {a.name}</td><td className="num">{money(a.balance)}</td><td className="num">{pct(a.weight)}</td><td className="num">{money(a.rwa)}</td></tr>)}</tbody></table>
          )}
        </div>
        {c.is_manager && (
          <form className="card" onSubmit={(ev) => { ev.preventDefault(); const f = new FormData(ev.currentTarget); act(() => rpc('accounting', 'save_capital_settings', { p_data: Object.fromEntries(f) }), 'Minimums saved'); }}>
            <h2>Minimums</h2>
            <div className="form-grid">
              <label>Regulator<input name="regulator" defaultValue={c.settings.regulator || ''} /></label>
              <label>Minimum capital ratio (%)<input name="min_car" type="number" step="0.01" defaultValue={c.settings.min_car} /></label>
              <label>Minimum Tier 1 (%)<input name="min_tier1" type="number" step="0.01" defaultValue={c.settings.min_tier1} /></label>
              <label>Minimum liquidity (%)<input name="min_liquidity" type="number" step="0.01" defaultValue={c.settings.min_liquidity} /></label>
              <label>Large exposure flag (% of capital)<input name="large_exposure_pct" type="number" step="0.01" defaultValue={c.settings.large_exposure_pct} /></label>
            </div>
            <div className="form-actions"><button className="primary" disabled={busy}>Save</button></div>
          </form>
        )}
        <div className="card table-wrap"><h2>Largest borrowers</h2>
          <table><thead><tr><th>Borrower</th><th className="num">Loans</th><th className="num">Owed</th><th className="num">Of capital</th></tr></thead>
            <tbody>{c.large_exposures.map((x: any, i: number) => <tr key={i}><td>{x.borrower}{Number(x.of_capital) > Number(c.settings.large_exposure_pct) && <strong> · large exposure</strong>}</td><td className="num">{x.loans}</td><td className="num">{money(x.exposure)}</td><td className="num">{pct(x.of_capital)}</td></tr>)}</tbody></table>
        </div>
      </>}

      {tab === 'returns' && <>
        {c.is_manager && <button className="primary" disabled={busy} onClick={() => act(() => rpc('accounting', 'make_reg_return', { p_kind: 'bank_prudential', p_as_of: asOf }), 'Return prepared')}>Prepare return as of {formatDate(asOf)}</button>}
        <p className="muted small">A return freezes the capital, liquidity, loan and deposit figures on the date you choose. Download it, file it with your regulator, then mark it submitted with their reference.</p>
        <div className="card table-wrap">
          <table><thead><tr><th>As of</th><th>Status</th><th>Reference</th><th /></tr></thead>
            <tbody>{c.returns.map((r: any) => (
              <tr key={r.id}><td>{formatDate(r.as_of)}</td><td>{r.status === 'submitted' ? `Submitted ${formatDate(r.submitted_at)}` : 'Draft'}</td><td>{r.reference || '—'}</td>
                <td className="row" style={{ gap: 6 }}><button className="small" onClick={() => exportReturn(r.id)}>Download CSV</button>
                  {c.is_manager && r.status === 'draft' && <button className="small" onClick={() => { const ref = window.prompt('Regulator reference'); if (ref) act(() => rpc('accounting', 'submit_reg_return', { p_id: r.id, p_reference: ref }), 'Marked submitted'); }}>Mark submitted</button>}</td></tr>
            ))}</tbody></table>
          {c.returns.length === 0 && <p className="muted">No returns yet.</p>}
        </div>
      </>}
    </div>
  );
}
