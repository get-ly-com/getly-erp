import { useState } from 'react';
import AccountingNav from '@/components/AccountingNav';
import { PageHead } from '@/components/AccountingKit';
import AppShell from '@/components/AppShell';
import { pct, Stat, Tabs, useAccountingData, useAction } from '@/components/IndustryKit';
import ErrorNotice from '@/components/ErrorNotice';
import kit from '@/styles/accounting.module.css';
import { SkeletonTable } from '@/components/Skeleton';
import { downloadCsv } from '@/lib/csv';
import { formatDate, money, today } from '@/lib/api';
import { rpc } from '@/lib/db';
import { confirmDialog } from '@/components/ConfirmDialog';

// IFRS 17 measurement (premium allocation approach) and the solvency return.
export default function Ifrs17() {
  return <AppShell><Ifrs17App /></AppShell>;
}

function Ifrs17App() {
  const [asOf, setAsOf] = useState(today());
  const [tab, setTab] = useState<'ifrs17' | 'solvency'>('ifrs17');
  const m = useAccountingData<any>('ifrs17_report', { p_as_of: asOf });
  const s = useAccountingData<any>('solvency_report', { p_as_of: asOf });
  const { busy, act } = useAction(async () => { await Promise.all([m.reload(), s.reload()]); });
  const [edit, setEdit] = useState<any | null>(null);
  const [solv, setSolv] = useState<any | null>(null);

  const r = m.data; const v = s.data;
  if (!r || !v) return <div className="stack"><AccountingNav />{m.error || s.error ? <ErrorNotice title="IFRS 17 didn’t load" message={m.error || s.error} onRetry={() => { m.reload(); s.reload(); }} /> : <SkeletonTable rows={6} columns={6} />}</div>;
  const t = r.totals; const b = r.booked;
  const out = Math.abs(t.ibnr - b.ibnr) + Math.abs(t.ra - b.ra) + Math.abs(t.loss_component - b.loss_component) >= 0.01;

  const onerous = r.groups.filter((g: any) => g.onerous);
  const below = v.ratio !== null && Number(v.ratio) < Number(v.settings.min_ratio);
  const drafts = v.returns.filter((x: any) => x.status === 'draft');

  const exportReturn = async (id: string) => {
    const x = await rpc<any>('accounting', 'reg_return', { p_id: id }); const d = x.data;
    const rows: (string | number | null)[][] = [['Section', 'Item', 'Value']];
    ['institution', 'currency', 'as_of', 'net_premium_12m', 'net_reserves', 'premium_risk', 'reserve_risk', 'cat_charge', 'operational_risk', 'scr', 'mcr', 'assets', 'liabilities', 'own_funds', 'ratio', 'mcr_ratio']
      .forEach((k) => rows.push(['Summary', k, d[k]]));
    (d.by_line || []).forEach((l: any) => ['written_12m', 'ceded_12m', 'claims_paid_12m', 'outstanding', 'policies'].forEach((k) => rows.push([`Line: ${l.line}`, k, l[k]])));
    Object.entries(d.ifrs17 || {}).forEach(([k, val]) => rows.push(['IFRS 17', k, val as any]));
    downloadCsv(`solvency-return-${x.as_of}.csv`, rows);
  };

  return (
    <div className="stack">
      <AccountingNav />
      <PageHead title="IFRS 17 and solvency" line="Your insurance contracts measured under IFRS 17 (premium allocation approach), and the solvency figures your regulator asks for.">
        <label className="small">As of <input type="date" max={today()} value={asOf} onChange={(e) => setAsOf(e.target.value)} /></label>
      </PageHead>
      {(out || onerous.length > 0 || below || drafts.length > 0) && (
        <div className={`card ${kit.attention}`} role="note" aria-label="Needs attention">
          <strong>Needs attention</strong>
          <ul>
            {out && <li>Books differ from the measurement as of {formatDate(asOf)} <button type="button" className="small ghost" onClick={() => setTab('ifrs17')}>Review</button></li>}
            {onerous.length > 0 && <li>{onerous.length} onerous group{onerous.length === 1 ? '' : 's'}: {onerous.map((g: any) => `${g.line} · ${g.cohort}`).join(', ')}</li>}
            {below && <li>Solvency ratio {pct(v.ratio)} is below the minimum {pct(v.settings.min_ratio)} <button type="button" className="small ghost" onClick={() => setTab('solvency')}>See solvency</button></li>}
            {drafts.length > 0 && <li>{drafts.length} regulator return{drafts.length === 1 ? '' : 's'} still in draft</li>}
          </ul>
        </div>
      )}
      <Tabs value={tab} onChange={setTab} options={[['ifrs17', 'IFRS 17 measurement'], ['solvency', 'Solvency return']]} />

      {tab === 'ifrs17' && <>
        <div className="stats">
          <Stat label="Liability for remaining coverage" value={money(t.lrc)} line={`Loss component ${money(t.loss_component)}`} />
          <Stat label="Liability for incurred claims" value={money(t.lic)} line={`Case ${money(t.case_reserve)} · IBNR ${money(t.ibnr)} · risk adj. ${money(t.ra)}`} />
          <Stat label="Insurance revenue earned" value={money(t.earned)} />
        </div>
        <div className="row" style={{ gap: 8, flexWrap: 'wrap' }}>
          {r.is_manager && <button onClick={() => setEdit({ ...r.settings, line_overrides: JSON.stringify(r.settings.line_overrides) })}>Assumptions</button>}
          {r.is_manager && out && <button className="primary" disabled={busy} onClick={async () => (await confirmDialog('Post IBNR, risk adjustment and loss component to the measured amounts?')) && act(() => rpc('accounting', 'post_ifrs17', { p_as_of: asOf }), 'Measurement posted')}>Post to the books</button>}
          {!out && <span className="muted small">Books match the measurement.</span>}
        </div>
        {edit && (
          <form className="card" onSubmit={(e) => { e.preventDefault(); let lo: any; try { lo = JSON.parse(edit.line_overrides || '{}'); } catch { lo = null; }
            if (lo === null) { window.alert('Line overrides must be written like {"motor": {"expected_loss_ratio": 75}}'); return; }
            act(() => rpc('accounting', 'save_ifrs17_settings', { p_data: { ...edit, line_overrides: lo } }), 'Assumptions saved').then((x) => x && setEdit(null)); }}>
            <div className="form-grid">
              <label>IBNR (% of premium earned in 12 months)<input type="number" step="0.01" value={edit.ibnr_pct} onChange={(e) => setEdit({ ...edit, ibnr_pct: e.target.value })} /></label>
              <label>Risk adjustment (% of claims liability)<input type="number" step="0.01" value={edit.ra_pct} onChange={(e) => setEdit({ ...edit, ra_pct: e.target.value })} /></label>
              <label>Expected loss ratio (%)<input type="number" step="0.01" value={edit.expected_loss_ratio} onChange={(e) => setEdit({ ...edit, expected_loss_ratio: e.target.value })} /></label>
              <label>Expense ratio (%)<input type="number" step="0.01" value={edit.expense_ratio} onChange={(e) => setEdit({ ...edit, expense_ratio: e.target.value })} /></label>
              <label>Discount rate (% a year, 0 = none)<input type="number" step="0.01" value={edit.discount_rate} onChange={(e) => setEdit({ ...edit, discount_rate: e.target.value })} /></label>
              <label>Average years to settle claims<input type="number" step="0.1" value={edit.settle_years} onChange={(e) => setEdit({ ...edit, settle_years: e.target.value })} /></label>
            </div>
            <label>By product line (advanced)<textarea rows={2} value={edit.line_overrides} onChange={(e) => setEdit({ ...edit, line_overrides: e.target.value })} /></label>
            <div className="form-actions"><button type="button" onClick={() => setEdit(null)}>Cancel</button><button className="primary" disabled={busy}>Save</button></div>
          </form>
        )}
        <div className="card table-wrap">
          <table><thead><tr><th>Group (line · year)</th><th className="num">Invoiced</th><th className="num">Earned</th><th className="num">LRC</th><th className="num">Loss component</th><th className="num">Case reserves</th><th className="num">IBNR</th><th className="num">Risk adj.</th><th className="num">LIC</th></tr></thead>
            <tbody>{r.groups.map((g: any) => (
              <tr key={`${g.line}-${g.cohort}`}><td>{g.line} · {g.cohort}{g.onerous && <strong> · onerous</strong>}</td><td className="num">{money(g.invoiced)}</td><td className="num">{money(g.earned)}</td>
                <td className="num">{money(g.lrc)}</td><td className="num">{money(g.loss_component)}</td><td className="num">{money(g.case_reserve)}</td><td className="num">{money(g.ibnr)}</td><td className="num">{money(g.ra)}</td><td className="num">{money(g.lic)}</td></tr>
            ))}</tbody></table>
          {r.groups.length === 0 && <p className="muted">No policies yet.</p>}
        </div>
        <p className="muted small">Groups are by product line and the year cover started. A group is onerous when expected claims and expenses on the cover still to run are more than its premium.</p>
      </>}

      {tab === 'solvency' && <>
        <div className="stats">
          <Stat label="Solvency ratio" value={pct(v.ratio)} line={`Minimum ${pct(v.settings.min_ratio)}${v.ratio !== null && Number(v.ratio) < Number(v.settings.min_ratio) ? ' · BELOW MINIMUM' : ''}`} />
          <Stat label="Capital required (SCR)" value={money(v.scr)} line={`Minimum capital ${money(v.mcr)}`} />
          <Stat label="Own funds" value={money(v.own_funds)} />
        </div>
        <div className="card"><table><tbody>
          <tr><td>Net premium, last 12 months</td><td className="num">{money(v.net_premium_12m)}</td></tr>
          <tr><td>Net claims reserves and IBNR</td><td className="num">{money(v.net_reserves)}</td></tr>
          <tr><td>Premium risk</td><td className="num">{money(v.premium_risk)}</td></tr>
          <tr><td>Reserve risk</td><td className="num">{money(v.reserve_risk)}</td></tr>
          <tr><td>Catastrophe charge</td><td className="num">{money(v.cat_charge)}</td></tr>
          <tr><td>Operational risk</td><td className="num">{money(v.operational_risk)}</td></tr>
          <tr><th>Solvency capital required</th><th className="num">{money(v.scr)}</th></tr>
        </tbody></table></div>
        {v.is_manager && (solv ? (
          <form className="card" onSubmit={(e) => { e.preventDefault(); act(() => rpc('accounting', 'save_solvency_settings', { p_data: solv }), 'Factors saved').then((x) => x && setSolv(null)); }}>
            <div className="form-grid">
              {([['regulator', 'Regulator'], ['premium_factor', 'Premium risk factor (%)'], ['reserve_factor', 'Reserve risk factor (%)'], ['correlation', 'Correlation (-1 to 1)'], ['cat_charge', 'Catastrophe charge'], ['op_pct', 'Operational risk (% of premium)'], ['mcr_floor', 'Minimum capital floor'], ['min_ratio', 'Minimum solvency ratio (%)']] as const).map(([k, label]) => (
                <label key={k}>{label}<input value={solv[k] ?? ''} onChange={(e) => setSolv({ ...solv, [k]: e.target.value })} /></label>))}
            </div>
            <div className="form-actions"><button type="button" onClick={() => setSolv(null)}>Cancel</button><button className="primary" disabled={busy}>Save</button></div>
          </form>
        ) : <button onClick={() => setSolv(v.settings)}>Regulator factors</button>)}
        <div className="card table-wrap"><h2>By line of business</h2>
          <table><thead><tr><th>Line</th><th className="num">Policies</th><th className="num">Written</th><th className="num">Ceded</th><th className="num">Claims paid</th><th className="num">Outstanding</th></tr></thead>
            <tbody>{v.by_line.map((l: any) => <tr key={l.line}><td>{l.line}</td><td className="num">{l.policies}</td><td className="num">{money(l.written_12m)}</td><td className="num">{money(l.ceded_12m)}</td><td className="num">{money(l.claims_paid_12m)}</td><td className="num">{money(l.outstanding)}</td></tr>)}</tbody></table>
        </div>
        {v.is_manager && <button disabled={busy} onClick={() => act(() => rpc('accounting', 'make_reg_return', { p_kind: 'insurer_solvency', p_as_of: asOf }), 'Return prepared')}>Prepare return as of {formatDate(asOf)}</button>}
        <div className="card table-wrap">
          <table><thead><tr><th>As of</th><th>Status</th><th>Reference</th><th /></tr></thead>
            <tbody>{v.returns.map((x: any) => (
              <tr key={x.id}><td>{formatDate(x.as_of)}</td><td>{x.status === 'submitted' ? `Submitted ${formatDate(x.submitted_at)}` : 'Draft'}</td><td>{x.reference || '—'}</td>
                <td className="row" style={{ gap: 6 }}><button className="small" onClick={() => exportReturn(x.id)}>Download CSV</button>
                  {v.is_manager && x.status === 'draft' && <button className="small" onClick={() => { const ref = window.prompt('Regulator reference'); if (ref) act(() => rpc('accounting', 'submit_reg_return', { p_id: x.id, p_reference: ref }), 'Marked submitted'); }}>Mark submitted</button>}</td></tr>
            ))}</tbody></table>
          {v.returns.length === 0 && <p className="muted">No returns yet.</p>}
        </div>
      </>}
    </div>
  );
}
