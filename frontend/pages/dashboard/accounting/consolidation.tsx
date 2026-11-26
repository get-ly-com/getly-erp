import { FormEvent, useEffect, useState } from 'react';
import AccountingNav from '@/components/AccountingNav';
import { PageHead, styles } from '@/components/AccountingKit';
import EmptyState from '@/components/EmptyState';
import AppShell from '@/components/AppShell';
import ErrorNotice from '@/components/ErrorNotice';
import FieldError from '@/components/FieldError';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { formatDate, money, today } from '@/lib/api';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';
import { confirmDialog } from '@/components/ConfirmDialog';

export default function Consolidation() {
  return <AppShell><ConsolidationApp /></AppShell>;
}

type Company = { id: string; name: string; currency: string; is_parent: boolean; ownership_pct: number };
type Figures = { goodwill: number; bargain_purchase_gain: number; impaired: number; goodwill_carrying: number; nci_at_acquisition: number;
  book_net_assets: number; fair_value_uplift: number; consideration_in_sub_currency: number; subsidiary_currency: string };
type Acquisition = { id: string; subsidiary_id: string; subsidiary: string; acquisition_date: string; consideration: number;
  fv_net_assets: number; nci_method: string; nci_fair_value: number | null; investment_code: string; fva_code: string; note: string | null; figures: Figures };
type Impairment = { id: string; subsidiary: string; test_date: string; cgu_carrying: number; recoverable_amount: number;
  goodwill_before: number; impairment_loss: number; note: string | null };
type AdjLine = { code: string; name: string; type: string; debit: number; credit: number };
type Adjustment = { id: string; date: string; memo: string; lines: AdjLine[] };
type Overview = { group: null | { id?: string; name: string; currency?: string }; is_parent?: boolean; parent_name?: string; can_edit?: boolean;
  companies?: Company[]; acquisitions?: Acquisition[]; impairments?: Impairment[]; adjustments?: Adjustment[] };
type Row = { code: string; name: string; type: string; amounts: Record<string, number>; elimination: number; consolidated: number };
type Elim = { kind: string; description: string; code: string; name?: string; amount: number };
type Pair = { from: string; to: string; receivable: number; payable: number; difference: number };
type Charge = { id: string; date: string; memo: string; from: string; to: string; sale: number; purchase: number; difference: number; matched: boolean };
type Member = { id: string; name: string; currency: string; closing_rate: number; average_rate: number; ownership: number };
type Totals = { assets: number; liabilities: number; equity: number; equity_owners: number; nci: number; revenue: number; expenses: number;
  profit: number; profit_nci: number; profit_owners: number; oci_translation: number; translation_reserve: number;
  total_comprehensive_income: number; goodwill: number; tb_debit: number; tb_credit: number };
type Worksheet = { currency: string; companies: Member[]; balance_sheet: Row[]; profit_and_loss: Row[]; eliminations: Elim[];
  pl_eliminations: Elim[]; intercompany_pairs: Pair[]; intercompany_charges: Charge[]; totals: Totals; check_difference: number; balanced: boolean };

const TYPE: Record<string, string> = { asset: 'Assets', liability: 'Liabilities', equity: 'Equity', revenue: 'Income', expense: 'Expenses' };
const blankAcq = { subsidiary: '', date: '', consideration: '', fv: '', method: 'proportionate', nciFv: '', investment: '1450', fva: '1500', note: '' };
const num = (v: number) => Number(v || 0).toLocaleString(undefined, { minimumFractionDigits: 2, maximumFractionDigits: 2 });
const blankLine = (): AdjLine => ({ code: '', name: '', type: 'asset', debit: 0, credit: 0 });

function ConsolidationApp() {
  const year = today().slice(0, 4);
  const [data, setData] = useState<Overview | null>(null);
  const [period, setPeriod] = useState({ from: `${year}-01-01`, to: today() });
  const [sheet, setSheet] = useState<Worksheet | null>(null);
  const [acq, setAcq] = useState<typeof blankAcq | null>(null);
  const [imp, setImp] = useState<null | { acquisition: string; date: string; carrying: string; recoverable: string; note: string }>(null);
  const [adj, setAdj] = useState<null | { date: string; memo: string; lines: AdjLine[] }>(null);
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();

  const load = async () => {
    try {
      const o = await rpc<Overview>('accounting', 'consolidation_overview');
      setData(o);
      setSheet(o.group && o.is_parent ? await rpc<Worksheet>('accounting', 'consolidation_worksheet', { p_from: period.from, p_to: period.to }) : null);
      setError('');
    } catch (err: any) {
      setError(err.message);
      setData((d) => d || { group: null });
    }
  };

  useEffect(() => { load(); }, []);

  const act = (fn: () => Promise<unknown>, message: string, after?: () => void) => run(async () => {
    try {
      await fn();
      toast.success(message);
      after?.();
      await load();
    } catch (err: any) {
      setError(err.message);
    }
  });

  const saveAcq = (event: FormEvent) => {
    event.preventDefault();
    if (!acq) return;
    act(() => rpc('accounting', 'save_acquisition', {
      p_subsidiary: acq.subsidiary, p_date: acq.date, p_consideration: Number(acq.consideration), p_fv_net_assets: Number(acq.fv),
      p_nci_method: acq.method, p_nci_fair_value: acq.method === 'fair_value' ? Number(acq.nciFv) : null,
      p_investment_code: acq.investment, p_fva_code: acq.fva, p_note: acq.note,
    }), 'Acquisition saved', () => setAcq(null));
  };

  const saveImp = (event: FormEvent) => {
    event.preventDefault();
    if (!imp) return;
    act(() => rpc('accounting', 'record_goodwill_impairment', {
      p_acquisition: imp.acquisition, p_date: imp.date, p_cgu_carrying: Number(imp.carrying), p_recoverable: Number(imp.recoverable), p_note: imp.note,
    }), 'Impairment test recorded', () => setImp(null));
  };

  const saveAdj = (event: FormEvent) => {
    event.preventDefault();
    if (!adj) return;
    act(() => rpc('accounting', 'add_consolidation_adjustment', { p_date: adj.date, p_memo: adj.memo, p_lines: adj.lines }),
      'Adjustment added', () => setAdj(null));
  };

  if (!data) {
    return <div className="stack"><AccountingNav />{error ? <ErrorNotice title="Consolidation didn’t load" message={error} onRetry={load} /> : <SkeletonTable rows={6} columns={5} />}</div>;
  }

  const companies = data.companies || [];
  const name = (id: string) => companies.find((c) => c.id === id)?.name || 'Company';
  const cur = sheet?.currency || data.group?.currency;
  const m = (v: number) => money(v, cur);
  const edit = !!data.can_edit;

  const rowsTable = (rows: Row[], members: Member[]) => {
    const groups = Array.from(new Set(rows.map((r) => r.type)));
    return (
      <table>
        <thead>
          <tr><th>Line</th>{members.map((c) => <th key={c.id} className="num">{c.name}</th>)}<th className="num">Eliminations</th><th className="num">Consolidated</th></tr>
        </thead>
        <tbody>
          {groups.map((t) => {
            const list = rows.filter((r) => r.type === t);
            return [
              <tr key={`h-${t}`}><td colSpan={members.length + 3}><strong>{TYPE[t] || t}</strong></td></tr>,
              ...list.map((r) => (
                <tr key={`${t}-${r.code}`}>
                  <td>{/^[0-9]/.test(r.code) ? `${r.code} ` : ''}{r.name}</td>
                  {members.map((c) => <td key={c.id} className="num">{r.amounts[c.id] ? m(r.amounts[c.id]) : '—'}</td>)}
                  <td className="num">{Number(r.elimination) ? m(r.elimination) : '—'}</td>
                  <td className="num"><strong>{m(r.consolidated)}</strong></td>
                </tr>
              )),
              <tr key={`t-${t}`}>
                <td className="muted">Total {(TYPE[t] || t).toLowerCase()}</td>
                {members.map((c) => <td key={c.id} className="num muted">{m(list.reduce((s, r) => s + Number(r.amounts[c.id] || 0), 0))}</td>)}
                <td className="num muted">{m(list.reduce((s, r) => s + Number(r.elimination), 0))}</td>
                <td className="num"><strong>{m(list.reduce((s, r) => s + Number(r.consolidated), 0))}</strong></td>
              </tr>,
            ];
          })}
        </tbody>
      </table>
    );
  };

  return (
    <div className="stack">
      <AccountingNav />
      <PageHead title="Consolidation" line="Group accounts under IFRS 10, IFRS 3 and IAS 21: translate each company, take out intercompany balances and trading, and replace the investment with goodwill and non-controlling interests. Nothing here posts to any company's books." />

      {error && <ErrorNotice title="Consolidation didn’t load" message={error} onRetry={load} />}

      {sheet && !sheet.balanced && (
        <div className={`card ${styles.attention}`} role="note" aria-label="Needs attention">
          <strong>Needs attention</strong>
          <ul><li>The worksheet is out by {money(sheet.check_difference, sheet.currency || data.group?.currency)}. Check intercompany balances and acquisition entries before relying on these figures.</li></ul>
        </div>
      )}

      {!data.group ? (
        <div className="card"><EmptyState icon="accounting" title="Not in a group" line="This company is not in a group. Set one up under Group companies first."
          action={{ label: 'Open group companies', href: '/dashboard/accounting/group' }} /></div>
      ) : !data.is_parent ? (
        <div className="card"><p className="muted">{data.group.name}: open this page from the parent company{data.parent_name ? ` (${data.parent_name})` : ''}.</p></div>
      ) : (
        <>
          <form className="card report-filters" onSubmit={(e) => { e.preventDefault(); run(load); }}>
            <label>From<input type="date" required value={period.from} onChange={(e) => setPeriod({ ...period, from: e.target.value })} /></label>
            <label>To<input type="date" required value={period.to} onChange={(e) => setPeriod({ ...period, to: e.target.value })} /></label>
            <button className="primary" disabled={busy}>Run</button>
          </form>

          {sheet && (
            <>
              <div className="card">
                <h2>{data.group.name} at {formatDate(period.to)}</h2>
                <p>
                  Total assets <strong>{m(sheet.totals.assets)}</strong>, liabilities <strong>{m(sheet.totals.liabilities)}</strong>,
                  equity <strong>{m(sheet.totals.equity)}</strong> (owners of the parent {m(sheet.totals.equity_owners)}, non-controlling interests {m(sheet.totals.nci)}).
                  {' '}Goodwill <strong>{m(sheet.totals.goodwill)}</strong>.
                </p>
                <p className={sheet.balanced ? 'muted' : 'error'}>
                  {sheet.balanced ? 'The worksheet balances: assets equal liabilities plus equity.' : `The worksheet is out by ${m(sheet.check_difference)}.`}
                </p>
                <p className="muted">
                  Rates: {sheet.companies.map((c) => `${c.name} ${c.currency} closing ${Number(c.closing_rate)}, average ${Number(c.average_rate)}`).join('; ')}
                </p>
              </div>

              <div className="card table-wrap" aria-live="polite">
                <h2>Consolidated balance sheet worksheet</h2>
                {rowsTable(sheet.balance_sheet, sheet.companies)}
              </div>

              <div className="card table-wrap">
                <h2>Consolidated profit and loss, {formatDate(period.from)} to {formatDate(period.to)}</h2>
                {rowsTable(sheet.profit_and_loss, sheet.companies)}
                <table>
                  <tbody>
                    <tr><td>Profit for the period</td><td className="num"><strong>{m(sheet.totals.profit)}</strong></td></tr>
                    <tr><td className="muted">Attributable to owners of the parent</td><td className="num">{m(sheet.totals.profit_owners)}</td></tr>
                    <tr><td className="muted">Attributable to non-controlling interests</td><td className="num">{m(sheet.totals.profit_nci)}</td></tr>
                    <tr><td>Other comprehensive income: exchange differences on translating foreign operations</td><td className="num">{m(sheet.totals.oci_translation)}</td></tr>
                    <tr><td><strong>Total comprehensive income</strong></td><td className="num"><strong>{m(sheet.totals.total_comprehensive_income)}</strong></td></tr>
                    <tr><td className="muted">Translation reserve (3360) at the end of the period</td><td className="num">{m(sheet.totals.translation_reserve)}</td></tr>
                  </tbody>
                </table>
              </div>

              <div className="card table-wrap">
                <h2>Eliminations</h2>
                <table>
                  <thead><tr><th>Type</th><th>What</th><th>Line</th><th className="num">Debit</th><th className="num">Credit</th></tr></thead>
                  <tbody>
                    {[...sheet.eliminations, ...sheet.pl_eliminations].map((e, i) => (
                      <tr key={i}>
                        <td>{e.kind}</td><td>{e.description}</td><td>{e.name || e.code}</td>
                        <td className="num">{e.amount > 0 ? m(e.amount) : ''}</td>
                        <td className="num">{e.amount < 0 ? m(-e.amount) : ''}</td>
                      </tr>
                    ))}
                    {!sheet.eliminations.length && !sheet.pl_eliminations.length && <tr><td colSpan={5} className="muted">No eliminations.</td></tr>}
                  </tbody>
                </table>
              </div>

              <div className="card table-wrap">
                <h2>Intercompany matching</h2>
                <table>
                  <thead><tr><th>Owed by</th><th>Owed to</th><th className="num">Receivable</th><th className="num">Payable</th><th className="num">Difference</th></tr></thead>
                  <tbody>
                    {sheet.intercompany_pairs.map((p, i) => (
                      <tr key={i}>
                        <td>{name(p.to)}</td><td>{name(p.from)}</td><td className="num">{m(p.receivable)}</td><td className="num">{m(p.payable)}</td>
                        <td className={`num ${Number(p.difference) ? 'error' : ''}`}>{m(p.difference)}</td>
                      </tr>
                    ))}
                    {!sheet.intercompany_pairs.length && <tr><td colSpan={5} className="muted">No intercompany balances.</td></tr>}
                  </tbody>
                </table>
                <h3>Intercompany sales and purchases this period</h3>
                <table>
                  <thead><tr><th>Date</th><th>Seller</th><th>Buyer</th><th>Description</th><th className="num">Sale</th><th className="num">Purchase</th><th className="num">Difference</th></tr></thead>
                  <tbody>
                    {sheet.intercompany_charges.map((c) => (
                      <tr key={c.id}>
                        <td>{formatDate(c.date)}</td><td>{name(c.from)}</td><td>{name(c.to)}</td><td>{c.memo}{!c.matched && <FieldError> (account not found)</FieldError>}</td>
                        <td className="num">{m(c.sale)}</td><td className="num">{m(c.purchase)}</td><td className="num">{m(c.difference)}</td>
                      </tr>
                    ))}
                    {!sheet.intercompany_charges.length && <tr><td colSpan={7} className="muted">No intercompany charges in this period.</td></tr>}
                  </tbody>
                </table>
              </div>
            </>
          )}

          <div className="card table-wrap">
            <h2>Acquisitions (IFRS 3)</h2>
            <p className="muted">Goodwill = consideration + non-controlling interest - fair value of net assets acquired. Goodwill is not amortised; test it for impairment every year.</p>
            {edit && !acq && <button type="button" className="ghost" onClick={() => setAcq({ ...blankAcq, date: today() })}>Record an acquisition</button>}
            {acq && (
              <form className="form-grid" onSubmit={saveAcq}>
                <label>Subsidiary
                  <select required value={acq.subsidiary} onChange={(e) => setAcq({ ...acq, subsidiary: e.target.value })}>
                    <option value="">Choose</option>
                    {companies.filter((c) => !c.is_parent).map((c) => <option key={c.id} value={c.id}>{c.name} ({c.currency}, {Number(c.ownership_pct)}% owned)</option>)}
                  </select>
                </label>
                <label>Acquisition date<input type="date" required value={acq.date} onChange={(e) => setAcq({ ...acq, date: e.target.value })} /></label>
                <label>Consideration paid (parent's currency)<input type="number" step="0.01" min="0" required value={acq.consideration} onChange={(e) => setAcq({ ...acq, consideration: e.target.value })} /></label>
                <label>Fair value of net assets acquired (subsidiary's currency)<input type="number" step="0.01" required value={acq.fv} onChange={(e) => setAcq({ ...acq, fv: e.target.value })} /></label>
                <label>Non-controlling interest measured at
                  <select value={acq.method} onChange={(e) => setAcq({ ...acq, method: e.target.value })}>
                    <option value="proportionate">Share of net assets</option>
                    <option value="fair_value">Fair value</option>
                  </select>
                </label>
                {acq.method === 'fair_value' && (
                  <label>Fair value of non-controlling interest (subsidiary's currency)<input type="number" step="0.01" min="0" required value={acq.nciFv} onChange={(e) => setAcq({ ...acq, nciFv: e.target.value })} /></label>
                )}
                <label>Parent's investment account code<input required value={acq.investment} onChange={(e) => setAcq({ ...acq, investment: e.target.value })} /></label>
                <label>Account for the fair value uplift<input required value={acq.fva} onChange={(e) => setAcq({ ...acq, fva: e.target.value })} /></label>
                <label>Note<input maxLength={500} value={acq.note} onChange={(e) => setAcq({ ...acq, note: e.target.value })} /></label>
                <div><button className="primary" disabled={busy}>Save</button> <button type="button" className="ghost" onClick={() => setAcq(null)}>Cancel</button></div>
              </form>
            )}
            <table>
              <thead><tr><th>Subsidiary</th><th>Date</th><th className="num">Consideration</th><th className="num">Fair value of net assets</th>
                <th className="num">NCI at acquisition</th><th className="num">Goodwill</th><th className="num">Bargain gain</th><th className="num">Impaired</th><th className="num">Carrying goodwill</th><th /></tr></thead>
              <tbody>
                {(data.acquisitions || []).map((a) => {
                  const c = a.figures.subsidiary_currency;
                  return (
                    <tr key={a.id}>
                      <td>{a.subsidiary}</td><td>{formatDate(a.acquisition_date)}</td><td className="num">{money(a.consideration)}</td>
                      <td className="num">{money(a.fv_net_assets, c)}</td><td className="num">{money(a.figures.nci_at_acquisition, c)}</td>
                      <td className="num">{money(a.figures.goodwill, c)}</td><td className="num">{money(a.figures.bargain_purchase_gain, c)}</td>
                      <td className="num">{money(a.figures.impaired, c)}</td><td className="num"><strong>{money(a.figures.goodwill_carrying, c)}</strong></td>
                      <td className="num">
                        {edit && (
                          <>
                            <button type="button" className="ghost small" onClick={() => setImp({ acquisition: a.id, date: period.to, carrying: '', recoverable: '', note: '' })}>Impairment test</button>
                            <button type="button" className="ghost small" disabled={busy} onClick={async () => {
                              if ((await confirmDialog(`Remove the acquisition of ${a.subsidiary}?`))) act(() => rpc('accounting', 'delete_acquisition', { p_acquisition: a.id }), 'Acquisition removed');
                            }}>Remove</button>
                          </>
                        )}
                      </td>
                    </tr>
                  );
                })}
                {!(data.acquisitions || []).length && <tr><td colSpan={10} className="muted">No acquisitions recorded. Subsidiaries without one are treated as owned from the start, with no goodwill.</td></tr>}
              </tbody>
            </table>
            {imp && (
              <form className="form-grid" onSubmit={saveImp}>
                <h3>Goodwill impairment test (IAS 36)</h3>
                <label>Test date<input type="date" required value={imp.date} onChange={(e) => setImp({ ...imp, date: e.target.value })} /></label>
                <label>Carrying amount of the unit, before goodwill<input type="number" step="0.01" required value={imp.carrying} onChange={(e) => setImp({ ...imp, carrying: e.target.value })} /></label>
                <label>Recoverable amount of the unit<input type="number" step="0.01" min="0" required value={imp.recoverable} onChange={(e) => setImp({ ...imp, recoverable: e.target.value })} /></label>
                <label>Note<input maxLength={500} value={imp.note} onChange={(e) => setImp({ ...imp, note: e.target.value })} /></label>
                <p className="muted">Amounts in the subsidiary's currency. The loss is the carrying amount plus goodwill less the recoverable amount, up to the goodwill.</p>
                <div><button className="primary" disabled={busy}>Record</button> <button type="button" className="ghost" onClick={() => setImp(null)}>Cancel</button></div>
              </form>
            )}
            {!!(data.impairments || []).length && (
              <>
                <h3>Impairment tests</h3>
                <table>
                  <thead><tr><th>Subsidiary</th><th>Date</th><th className="num">Carrying amount</th><th className="num">Recoverable amount</th><th className="num">Goodwill before</th><th className="num">Loss</th><th /></tr></thead>
                  <tbody>
                    {data.impairments!.map((i) => (
                      <tr key={i.id}>
                        <td>{i.subsidiary}</td><td>{formatDate(i.test_date)}</td><td className="num">{num(i.cgu_carrying)}</td>
                        <td className="num">{num(i.recoverable_amount)}</td><td className="num">{num(i.goodwill_before)}</td>
                        <td className="num"><strong>{num(i.impairment_loss)}</strong></td>
                        <td className="num">{edit && <button type="button" className="ghost small" disabled={busy}
                          aria-label={`Remove impairment test for ${i.subsidiary}`} onClick={async () => { if ((await confirmDialog(`Remove the impairment test for ${i.subsidiary}?`))) act(() => rpc('accounting', 'delete_goodwill_impairment', { p_impairment: i.id }), 'Impairment test removed'); }}>Remove</button>}</td>
                      </tr>
                    ))}
                  </tbody>
                </table>
              </>
            )}
          </div>

          <div className="card table-wrap">
            <h2>Consolidation adjustments</h2>
            <p className="muted">Worksheet-only entries in the group's currency, for example depreciation on fair value uplifts or unrealised profit in stock.</p>
            {edit && !adj && <button type="button" className="ghost" onClick={() => setAdj({ date: period.to, memo: '', lines: [blankLine(), blankLine()] })}>Add an adjustment</button>}
            {adj && (
              <form onSubmit={saveAdj} className="stack">
                <div className="form-grid">
                  <label>Date<input type="date" required value={adj.date} onChange={(e) => setAdj({ ...adj, date: e.target.value })} /></label>
                  <label>Description<input required maxLength={500} value={adj.memo} onChange={(e) => setAdj({ ...adj, memo: e.target.value })} /></label>
                </div>
                <table>
                  <thead><tr><th>Code</th><th>Name</th><th>Type</th><th className="num">Debit</th><th className="num">Credit</th></tr></thead>
                  <tbody>
                    {adj.lines.map((l, i) => {
                      const set = (patch: Partial<AdjLine>) => setAdj({ ...adj, lines: adj.lines.map((x, j) => (j === i ? { ...x, ...patch } : x)) });
                      return (
                        <tr key={i}>
                          <td><input required aria-label={`Line ${i + 1} code`} value={l.code} style={{ width: '6rem' }} onChange={(e) => set({ code: e.target.value })} /></td>
                          <td><input aria-label={`Line ${i + 1} name`} value={l.name} onChange={(e) => set({ name: e.target.value })} /></td>
                          <td><select aria-label={`Line ${i + 1} type`} value={l.type} onChange={(e) => set({ type: e.target.value })}>
                            {Object.entries(TYPE).map(([k, v]) => <option key={k} value={k}>{v}</option>)}
                          </select></td>
                          <td className="num"><input type="number" step="0.01" min="0" aria-label={`Line ${i + 1} debit`} style={{ width: '8rem' }} value={l.debit || ''} onChange={(e) => set({ debit: Number(e.target.value) })} /></td>
                          <td className="num"><input type="number" step="0.01" min="0" aria-label={`Line ${i + 1} credit`} style={{ width: '8rem' }} value={l.credit || ''} onChange={(e) => set({ credit: Number(e.target.value) })} /></td>
                        </tr>
                      );
                    })}
                  </tbody>
                </table>
                <div>
                  <button type="button" className="ghost small" onClick={() => setAdj({ ...adj, lines: [...adj.lines, blankLine()] })}>Add line</button>
                  {' '}<button className="primary" disabled={busy}>Save</button> <button type="button" className="ghost" onClick={() => setAdj(null)}>Cancel</button>
                </div>
              </form>
            )}
            <table>
              <thead><tr><th>Date</th><th>Description</th><th>Lines</th><th /></tr></thead>
              <tbody>
                {(data.adjustments || []).map((a) => (
                  <tr key={a.id}>
                    <td>{formatDate(a.date)}</td><td>{a.memo}</td>
                    <td>{a.lines.map((l) => `${l.code} ${l.debit ? `Dr ${m(l.debit)}` : `Cr ${m(l.credit)}`}`).join(', ')}</td>
                    <td className="num">{edit && <button type="button" className="ghost small" disabled={busy}
                      aria-label={`Remove adjustment ${a.memo}`} onClick={async () => { if ((await confirmDialog(`Remove the adjustment “${a.memo}”?`))) act(() => rpc('accounting', 'delete_consolidation_adjustment', { p_adjustment: a.id }), 'Adjustment removed'); }}>Remove</button>}</td>
                  </tr>
                ))}
                {!(data.adjustments || []).length && <tr><td colSpan={4} className="muted">No adjustments.</td></tr>}
              </tbody>
            </table>
          </div>
        </>
      )}
    </div>
  );
}
