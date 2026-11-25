import { FormEvent, useEffect, useState } from 'react';
import AccountingNav from '@/components/AccountingNav';
import { PageHead } from '@/components/AccountingKit';
import AppShell from '@/components/AppShell';
import ErrorNotice from '@/components/ErrorNotice';
import kit from '@/styles/accounting.module.css';
import EmptyState from '@/components/EmptyState';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { formatDate, money, today } from '@/lib/api';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';

export default function Equity() {
  return <AppShell><EquityApp /></AppShell>;
}

type Option = { id: string; name: string };
type Txn = { id: string; kind: string; amount: number; date: string; shares: number | null; note: string | null };
type OciItem = { id: string; category: string; amount: number; date: string; account: string; note: string | null };
type Overview = { transactions: Txn[]; oci_items: OciItem[]; dividends_payable: number; cash_accounts: Option[]; balance_accounts: Option[] };
type Movements = { opening: number; profit: number; oci: number; dividends: number; share_issues: number; other: number; closing: number };
type Soce = { components: (Movements & { component: string })[]; total: Movements; balance_sheet_equity: number; reconciles: boolean };
type Ci = { profit: number; oci: { category: string; label: string; amount: number; may_be_reclassified: boolean }[];
  total_oci: number; total_comprehensive_income: number };

const COMPONENT: Record<string, string> = { share_capital: 'Share capital', retained_earnings: 'Retained earnings',
  other_reserves: 'Other reserves (OCI)', owner_equity: "Owner's equity" };
const KIND: Record<string, string> = { share_issue: 'Shares issued', dividend_declared: 'Dividend declared', dividend_paid: 'Dividend paid' };
const OCI: Record<string, string> = { revaluation_surplus: 'Revaluation surplus', fx_translation: 'Foreign currency translation',
  fvoci: 'Fair value through OCI', db_remeasurement: 'Remeasurement of defined benefit plans' };
const COLUMNS: [keyof Movements, string][] = [['opening', 'Opening'], ['profit', 'Profit'], ['oci', 'OCI'], ['dividends', 'Dividends'],
  ['share_issues', 'Share issues'], ['other', 'Other'], ['closing', 'Closing']];

const yearStart = () => `${today().slice(0, 4)}-01-01`;

function EquityApp() {
  const [data, setData] = useState<Overview | null>(null);
  const [from, setFrom] = useState(yearStart());
  const [to, setTo] = useState(today());
  const [soce, setSoce] = useState<Soce | null>(null);
  const [ci, setCi] = useState<Ci | null>(null);
  const [txn, setTxn] = useState<null | { kind: string; amount: string; date: string; cash: string; shares: string; note: string }>(null);
  const [oci, setOci] = useState<null | { category: string; direction: 'gain' | 'loss'; amount: string; date: string; account: string; note: string }>(null);
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();

  const load = async () => {
    try {
      setData(await rpc<Overview>('accounting', 'equity_overview'));
      if (from && to && from <= to) {
        const [s, c] = await Promise.all([
          rpc<Soce>('accounting', 'statement_of_changes_in_equity', { p_from: from, p_to: to }),
          rpc<Ci>('accounting', 'comprehensive_income', { p_from: from, p_to: to })
        ]);
        setSoce(s);
        setCi(c);
      }
      setError('');
    } catch (err: any) {
      setError(err.message);
    }
  };

  useEffect(() => { load(); }, [from, to]);

  const saveTxn = (event: FormEvent) => {
    event.preventDefault();
    if (!txn) return;
    return run(async () => {
      try {
        await rpc('accounting', 'record_equity_transaction', {
          p_kind: txn.kind, p_amount: Number(txn.amount), p_date: txn.date,
          p_cash_account: txn.kind === 'dividend_declared' ? null : txn.cash,
          p_shares: txn.kind === 'share_issue' && txn.shares ? Number(txn.shares) : null, p_note: txn.note
        });
        toast.success(`${KIND[txn.kind]}: ${money(Number(txn.amount))}`);
        setTxn(null);
        await load();
      } catch (err: any) {
        setError(err.message);
      }
    });
  };

  const saveOci = (event: FormEvent) => {
    event.preventDefault();
    if (!oci) return;
    return run(async () => {
      try {
        const amount = Number(oci.amount) * (oci.direction === 'loss' ? -1 : 1);
        await rpc('accounting', 'record_oci_item', {
          p_category: oci.category, p_amount: amount, p_date: oci.date, p_counter_account: oci.account, p_note: oci.note
        });
        toast.success(`OCI ${oci.direction}: ${money(Number(oci.amount))}`, { detail: 'Posted to Other Reserves' });
        setOci(null);
        await load();
      } catch (err: any) {
        setError(err.message);
      }
    });
  };

  if (!data) {
    return <div className="stack"><AccountingNav />{error ? <ErrorNotice title="Equity didn’t load" message={error} onRetry={load} /> : <SkeletonTable rows={4} columns={7} />}</div>;
  }

  const startTxn = (kind: string) => setTxn({ kind, amount: kind === 'dividend_paid' && data.dividends_payable > 0 ? String(data.dividends_payable) : '',
    date: today(), cash: data.cash_accounts[0]?.id || '', shares: '', note: '' });

  return (
    <div className="stack">
      <AccountingNav />
      <PageHead title="Equity" line="IAS 1: the statement of changes in equity and the statement of comprehensive income, with share issues, dividends and other comprehensive income.">
        <button className="primary" onClick={() => startTxn('share_issue')}>Issue shares</button>
        <button onClick={() => startTxn('dividend_declared')}>Declare dividend</button>
        <button onClick={() => startTxn('dividend_paid')}>Pay dividend</button>
        <button onClick={() => setOci({ category: 'revaluation_surplus', direction: 'gain', amount: '', date: today(), account: data.balance_accounts[0]?.id || '', note: '' })}>Record OCI</button>
      </PageHead>

      {error && <ErrorNotice message={error} onRetry={load} />}

      {((soce && !soce.reconciles) || Number(data.dividends_payable) > 0) && (
        <div className={`card ${kit.attention}`} role="note" aria-label="Needs attention">
          <strong>Needs attention</strong>
          <ul>
            {soce && !soce.reconciles && <li>The statement of changes in equity doesn’t agree with balance sheet equity at {formatDate(to)} ({money(soce.balance_sheet_equity)} in the balance sheet, {money(soce.total.closing)} here). Check for postings straight to equity accounts.</li>}
            {Number(data.dividends_payable) > 0 && <li><b>{money(data.dividends_payable)}</b> of declared dividends is still unpaid. <button type="button" className="link" onClick={() => startTxn('dividend_paid')}>Pay dividend</button></li>}
          </ul>
        </div>
      )}

      <div className="card">
        <div className="report-filters">
          <label>From<input type="date" value={from} onChange={(e) => setFrom(e.target.value)} /></label>
          <label>To<input type="date" value={to} onChange={(e) => setTo(e.target.value)} /></label>
        </div>
        <p className="muted">Dividends payable {money(data.dividends_payable)}</p>
      </div>

      {txn && (
        <form className="card" onSubmit={saveTxn}>
          <h2>{KIND[txn.kind]}</h2>
          <div className="form-grid">
            <label>Amount<input required type="number" min="0.01" step="0.01" value={txn.amount} onChange={(e) => setTxn({ ...txn, amount: e.target.value })} /></label>
            <label>Date<input required type="date" max={today()} value={txn.date} onChange={(e) => setTxn({ ...txn, date: e.target.value })} /></label>
            {txn.kind !== 'dividend_declared' && (
              <label>{txn.kind === 'share_issue' ? 'Received into' : 'Paid from'}
                <select required value={txn.cash} onChange={(e) => setTxn({ ...txn, cash: e.target.value })}>
                  {data.cash_accounts.map((a) => <option key={a.id} value={a.id}>{a.name}</option>)}
                </select>
              </label>
            )}
            {txn.kind === 'share_issue' && (
              <label>Number of shares<input type="number" min="0" step="any" value={txn.shares} onChange={(e) => setTxn({ ...txn, shares: e.target.value })} /></label>
            )}
            <label>Note<input maxLength={500} value={txn.note} onChange={(e) => setTxn({ ...txn, note: e.target.value })} /></label>
          </div>
          <p className="muted">
            {txn.kind === 'share_issue' && 'Cash received is credited to Share Capital.'}
            {txn.kind === 'dividend_declared' && 'A declared dividend reduces Retained Earnings and is owed in Dividends Payable until paid.'}
            {txn.kind === 'dividend_paid' && `Pays declared dividends. Unpaid: ${money(data.dividends_payable)}.`}
          </p>
          <div className="form-actions">
            <button type="button" onClick={() => setTxn(null)}>Cancel</button>
            <button className="primary" disabled={busy}>Post</button>
          </div>
        </form>
      )}

      {oci && (
        <form className="card" onSubmit={saveOci}>
          <h2>Record other comprehensive income</h2>
          <div className="form-grid">
            <label>Type
              <select value={oci.category} onChange={(e) => setOci({ ...oci, category: e.target.value })}>
                {Object.entries(OCI).map(([k, v]) => <option key={k} value={k}>{v}</option>)}
              </select>
            </label>
            <label>Gain or loss
              <select value={oci.direction} onChange={(e) => setOci({ ...oci, direction: e.target.value as 'gain' | 'loss' })}>
                <option value="gain">Gain</option>
                <option value="loss">Loss</option>
              </select>
            </label>
            <label>Amount<input required type="number" min="0.01" step="0.01" value={oci.amount} onChange={(e) => setOci({ ...oci, amount: e.target.value })} /></label>
            <label>Date<input required type="date" max={today()} value={oci.date} onChange={(e) => setOci({ ...oci, date: e.target.value })} /></label>
            <label>Asset or liability remeasured
              <select required value={oci.account} onChange={(e) => setOci({ ...oci, account: e.target.value })}>
                {data.balance_accounts.map((a) => <option key={a.id} value={a.id}>{a.name}</option>)}
              </select>
            </label>
            <label>Note<input maxLength={500} value={oci.note} onChange={(e) => setOci({ ...oci, note: e.target.value })} /></label>
          </div>
          <p className="muted">A gain debits the account and credits Other Reserves; a loss does the reverse. It bypasses profit or loss.</p>
          <div className="form-actions">
            <button type="button" onClick={() => setOci(null)}>Cancel</button>
            <button className="primary" disabled={busy}>Post</button>
          </div>
        </form>
      )}

      {ci && (
        <div className="card table-wrap" aria-live="polite">
          <h2>Statement of comprehensive income</h2>
          <p className="muted">{formatDate(from)} to {formatDate(to)}</p>
          <table>
            <tbody>
              <tr><td><strong>Profit for the period</strong></td><td className="num"><strong>{money(ci.profit)}</strong></td></tr>
              <tr><td colSpan={2} className="muted">Items that will not be reclassified to profit or loss</td></tr>
              {ci.oci.filter((o) => !o.may_be_reclassified).map((o) => <tr key={o.category}><td>{o.label}</td><td className="num">{money(o.amount)}</td></tr>)}
              <tr><td colSpan={2} className="muted">Items that may be reclassified to profit or loss</td></tr>
              {ci.oci.filter((o) => o.may_be_reclassified).map((o) => <tr key={o.category}><td>{o.label}</td><td className="num">{money(o.amount)}</td></tr>)}
              <tr><td>Other comprehensive income</td><td className="num">{money(ci.total_oci)}</td></tr>
              <tr><td><strong>Total comprehensive income</strong></td><td className="num"><strong>{money(ci.total_comprehensive_income)}</strong></td></tr>
            </tbody>
          </table>
        </div>
      )}

      {soce && (
        <div className="card table-wrap">
          <h2>Statement of changes in equity</h2>
          <table>
            <thead><tr><th />{COLUMNS.map(([k, label]) => <th key={k} className="num">{label}</th>)}</tr></thead>
            <tbody>
              {soce.components.map((c) => (
                <tr key={c.component}><td>{COMPONENT[c.component]}</td>{COLUMNS.map(([k]) => <td key={k} className="num">{money(c[k])}</td>)}</tr>
              ))}
              <tr><td><strong>Total equity</strong></td>{COLUMNS.map(([k]) => <td key={k} className="num"><strong>{money(soce.total[k])}</strong></td>)}</tr>
            </tbody>
          </table>
          <p className={soce.reconciles ? 'muted' : 'error'} role={soce.reconciles ? undefined : 'alert'}>
            Balance sheet equity at {formatDate(to)}: {money(soce.balance_sheet_equity)}{soce.reconciles ? ' (agrees)' : ' (does not agree)'}
          </p>
        </div>
      )}

      <div className="card table-wrap">
        <h2>Share and dividend transactions</h2>
        {data.transactions.length === 0 ? (
          <EmptyState compact icon="money" title="No equity transactions yet" line="Share issues and dividends you record show here." />
        ) : (
          <table className={kit.collapse}><thead><tr><th>Date</th><th>Transaction</th><th className="num">Amount</th><th className={kit.lo}>Note</th></tr></thead>
            <tbody>{data.transactions.map((t) => (
              <tr key={t.id}><td>{formatDate(t.date)}</td><td>{KIND[t.kind]}{t.shares ? <span className="muted"> {t.shares} shares</span> : null}</td>
                <td className="num">{money(t.amount)}</td><td className={`muted ${kit.lo}`}>{t.note}</td></tr>
            ))}</tbody></table>
        )}
      </div>

      <div className="card table-wrap">
        <h2>Other comprehensive income items</h2>
        {data.oci_items.length === 0 ? (
          <p className="muted">None. Revaluations, translation differences, FVOCI changes and pension remeasurements show here.</p>
        ) : (
          <table className={kit.collapse}><thead><tr><th>Date</th><th>Type</th><th className={kit.lo}>Account</th><th className="num">Gain / (loss)</th><th className={kit.lo}>Note</th></tr></thead>
            <tbody>{data.oci_items.map((o) => (
              <tr key={o.id}><td>{formatDate(o.date)}</td><td>{OCI[o.category]}</td><td className={kit.lo}>{o.account}</td>
                <td className="num">{money(o.amount)}</td><td className={`muted ${kit.lo}`}>{o.note}</td></tr>
            ))}</tbody></table>
        )}
      </div>
    </div>
  );
}
