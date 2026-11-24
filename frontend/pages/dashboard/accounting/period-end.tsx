import Link from 'next/link';
import ErrorNotice from '@/components/ErrorNotice';
import FieldError from '@/components/FieldError';
import { useEffect, useState } from 'react';
import AccountingNav from '@/components/AccountingNav';
import { PageHead, styles } from '@/components/AccountingKit';
import { ShareBar, type Tone } from '@/components/ui/DataViz';
import AppShell from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
import Skeleton, { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { api, formatDate, money, today } from '@/lib/api';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';

type BankRow = { account_id: string; name: string; currency: string | null; foreign_balance: number | null;
  closing_rate: number | null; gl_balance: number; restated: number | null; change: number | null };
type BankData = { accounts: BankRow[]; runs: { as_of: string; total_change: number }[]; base_currency: string };

type Band = { min_days: number; label: string; rate_percent: string };

export default function PeriodEnd() {
  return <AppShell><PeriodEndApp /></AppShell>;
}

// Last day of the previous month: the usual date to close
const lastMonthEnd = () => {
  const d = new Date();
  d.setDate(0);
  return `${d.getFullYear()}-${String(d.getMonth() + 1).padStart(2, '0')}-${String(d.getDate()).padStart(2, '0')}`;
};

function PeriodEndApp() {
  const [asOf, setAsOf] = useState(lastMonthEnd());
  const [data, setData] = useState<any>(null);
  const [bands, setBands] = useState<Band[]>([]);
  const [editing, setEditing] = useState(false);
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();

  const load = async (date = asOf) => {
    try {
      const result = await api.get(`/api/accounting/period-end?as_of=${date}`);
      setData(result);
      setBands((result.ecl || []).map((row: any) => ({
        min_days: row.min_days, label: row.label, rate_percent: String(Number(row.rate) * 100)
      })));
      setError('');
    } catch (err: any) {
      setError(err.message);
    }
  };

  const [bank, setBank] = useState<BankData | null>(null);
  const [bankInput, setBankInput] = useState<Record<string, { currency: string; balance: string }>>({});

  const loadBank = async (date = asOf) => {
    try {
      const result = await rpc<BankData>('accounting', 'fx_bank_revaluation_preview', { p_as_of: date });
      setBank(result);
      setBankInput(Object.fromEntries(result.accounts.map((a) => [a.account_id,
        { currency: a.currency || '', balance: a.foreign_balance === null ? '' : String(a.foreign_balance) }])));
    } catch (err: any) {
      setError(err.message);
    }
  };

  useEffect(() => {
    load(asOf);
    loadBank(asOf);
  }, [asOf]);

  const saveBankRow = (row: BankRow) => run(async () => {
    const input = bankInput[row.account_id] || { currency: '', balance: '' };
    try {
      if ((input.currency.trim().toUpperCase() || null) !== row.currency) {
        await rpc('accounting', 'set_cash_account_currency', { p_account: row.account_id, p_currency: input.currency || null });
      }
      if (input.currency.trim() && input.currency.trim().toUpperCase() !== bank?.base_currency) {
        await rpc('accounting', 'set_cash_foreign_balance', { p_account: row.account_id, p_as_of: asOf,
          p_balance: input.balance.trim() === '' ? null : Number(input.balance) });
      }
      toast.success(`${row.name} saved`);
      await loadBank();
    } catch (err: any) {
      setError(err.message);
    }
  });

  const runBankFx = () => run(async () => {
    try {
      const id = await rpc<string | null>('accounting', 'run_fx_bank_revaluation', { p_as_of: asOf });
      toast.success(id ? 'Bank revaluation posted' : 'Bank balances already at the closing rate',
        { detail: id ? `Posted at ${formatDate(asOf)} and reversed the next day` : undefined });
      await loadBank();
    } catch (err: any) {
      setError(err.message);
    }
  });

  const runEcl = () => run(async () => {
    try {
      const result = await api.post('/api/accounting/period-end/ecl', { as_of: asOf });
      toast.success(result.entry_id ? 'Allowance updated' : 'Allowance already up to date',
        { detail: `Expected credit losses at ${formatDate(asOf)}` });
      await load();
    } catch (err: any) {
      setError(err.message);
    }
  });

  const runFx = () => run(async () => {
    try {
      const result = await api.post('/api/accounting/period-end/fx', { as_of: asOf });
      toast.success(result.entry_id ? 'Revaluation posted' : 'Nothing to revalue',
        { detail: result.entry_id ? `Posted at ${formatDate(asOf)} and reversed the next day` : 'No open foreign-currency balances' });
      await load();
    } catch (err: any) {
      setError(err.message);
    }
  });

  const saveBands = () => run(async () => {
    try {
      await api.put('/api/accounting/period-end/ecl-rates', { rates: bands });
      toast.success('Loss rates saved');
      setEditing(false);
      await load();
    } catch (err: any) {
      setError(err.message);
    }
  });

  const setBand = (index: number, patch: Partial<Band>) =>
    setBands(bands.map((band, i) => (i === index ? { ...band, ...patch } : band)));

  if (!data) {
    return error ? <div className="stack"><AccountingNav /><ErrorNotice title="Period end didn’t load" message={error} onRetry={() => { load(); }} /></div> : (
      <div className="stack" role="status" aria-label="Loading">
        <AccountingNav />
        <Skeleton width={180} height={26} />
        <SkeletonTable rows={5} columns={4} />
      </div>
    );
  }

  const ecl = data.ecl || [];
  const fx = data.fx || [];
  const exposure = ecl.reduce((sum: number, row: any) => sum + Number(row.exposure), 0);
  const allowance = ecl.reduce((sum: number, row: any) => sum + Number(row.allowance), 0);
  const fxNet = fx.reduce((sum: number, row: any) => sum + Number(row.change) * (row.kind === 'payable' ? -1 : 1), 0);
  const revalued = (data.fx_runs || []).some((row: any) => row.as_of === asOf);
  const eclDone = (data.ecl_runs || []).some((row: any) => row.as_of === asOf);
  const bankDone = !bank || !bank.accounts.some((a) => a.currency) || bank.runs.some((r) => r.as_of === asOf);
  const noRate = bank ? bank.accounts.filter((a) => a.currency && a.closing_rate === null).length : 0;
  const todo = [
    fx.length > 0 && !revalued && 'Post the foreign currency revaluation for open invoices and bills.',
    !bankDone && 'Post the bank account revaluation.',
    noRate > 0 && `${noRate} foreign currency bank ${noRate === 1 ? 'account has' : 'accounts have'} no closing rate. Save it on Currencies first.`,
    exposure > 0 && !eclDone && 'Update the credit-loss allowance.'
  ].filter(Boolean) as string[];
  const BAND_TONES: Tone[] = ['good', 'accent', 'warn', 'danger', 'danger', 'danger'];

  return (
    <div className="stack">
      <AccountingNav />
      <PageHead title="Period end" line="Credit-loss allowance (IFRS 9) and foreign currency revaluation (IAS 21). Run both before you lock the period." />

      <ErrorNotice message={error} onRetry={() => { load(); }} />

      {todo.length > 0 && (
        <div className={`card ${styles.attention}`} role="note" aria-label="Needs attention">
          <strong>Needs attention before you lock {formatDate(asOf)}</strong>
          <ul>{todo.map((line) => <li key={line}>{line}</li>)}</ul>
        </div>
      )}

      <div className="card">
        <div className="report-filters">
          <label>Period-end date<input type="date" max={today()} value={asOf} onChange={(e) => setAsOf(e.target.value)} /></label>
        </div>
        <p className="muted">Steps: save closing rates on <Link href="/dashboard/accounting/currencies">Currencies</Link>, revalue, update the allowance, then set the lock date on <Link href="/dashboard/accounting/controls">Controls</Link>.</p>
      </div>

      <div className="card table-wrap" aria-live="polite">
        <h2>Foreign currency revaluation</h2>
        <p className="muted">Open invoices and bills in other currencies, restated at the closing rate. The difference goes to Unrealised Exchange Gain or Loss and is reversed the next day.</p>
        {fx.length === 0 ? (
          <EmptyState compact icon="money" title="No open foreign-currency balances" line={`Nothing to revalue at ${formatDate(asOf)}.`} />
        ) : (
          <table className={styles.collapse}>
            <thead><tr><th>Document</th><th>Currency</th><th className="num">Open</th><th className={`num ${styles.lo}`}>Booked</th><th className={`num ${styles.lo}`}>Closing rate</th><th className="num">Restated</th><th className="num">Gain or loss</th></tr></thead>
            <tbody>
              {fx.map((row: any) => {
                const effect = Number(row.change) * (row.kind === 'payable' ? -1 : 1);
                return (
                  <tr key={row.doc_id}>
                    <td>{row.doc_number} <span className="muted">{row.kind === 'payable' ? 'bill' : 'invoice'}</span></td>
                    <td>{row.currency}</td>
                    <td className="num">{money(row.foreign_open, row.currency)}</td>
                    <td className={`num ${styles.lo}`}>{money(row.booked_base)}</td>
                    <td className={`num ${styles.lo}`}>{Number(row.closing_rate)}</td>
                    <td className="num">{money(row.revalued_base)}</td>
                    <td className="num">{money(effect)}</td>
                  </tr>
                );
              })}
              <tr><td colSpan={4}><strong>Net gain or loss</strong></td><td className={styles.lo} /><td className={styles.lo} /><td className="num"><strong>{money(fxNet)}</strong></td></tr>
            </tbody>
          </table>
        )}
        <div className="form-actions">
          <button className="primary" disabled={busy || revalued} onClick={runFx}>
            {revalued ? 'Already revalued for this date' : 'Post revaluation'}
          </button>
        </div>
      </div>

      {bank && bank.accounts.length > 0 && (
        <div className="card table-wrap">
          <h2>Foreign currency bank accounts</h2>
          <p className="muted">Give a bank account its currency, enter its balance in that currency at {formatDate(asOf)} (from the statement), and post. The balance is restated at the closing rate against the ledger in {bank.base_currency}; the difference goes to Unrealised Exchange Gain or Loss and is reversed the next day.</p>
          <table>
            <thead><tr><th>Account</th><th>Currency</th><th className="num">Balance in currency</th><th className="num">Closing rate</th><th className="num">Ledger</th><th className="num">Restated</th><th className="num">Gain or loss</th><th /></tr></thead>
            <tbody>
              {bank.accounts.map((row) => {
                const input = bankInput[row.account_id] || { currency: '', balance: '' };
                return (
                  <tr key={row.account_id}>
                    <td>{row.name}</td>
                    <td><input aria-label={`Currency for ${row.name}`} maxLength={3} style={{ width: 64 }} placeholder={bank.base_currency} value={input.currency}
                      onChange={(e) => setBankInput({ ...bankInput, [row.account_id]: { ...input, currency: e.target.value.toUpperCase() } })} /></td>
                    <td className="num"><input aria-label={`Balance for ${row.name}`} type="number" step="0.01" style={{ width: 120 }} disabled={!input.currency} value={input.balance}
                      onChange={(e) => setBankInput({ ...bankInput, [row.account_id]: { ...input, balance: e.target.value } })} /></td>
                    <td className="num">{row.closing_rate === null ? (row.currency ? <FieldError>none</FieldError> : '—') : Number(row.closing_rate)}</td>
                    <td className="num">{money(row.gl_balance)}</td>
                    <td className="num">{row.restated === null ? '—' : money(row.restated)}</td>
                    <td className="num">{row.change === null ? '—' : money(row.change)}</td>
                    <td className="num"><button type="button" className="ghost small" disabled={busy} onClick={() => saveBankRow(row)}>Save</button></td>
                  </tr>
                );
              })}
            </tbody>
          </table>
          <div className="form-actions">
            <button className="primary" disabled={busy || bank.runs.some((r) => r.as_of === asOf) || !bank.accounts.some((a) => a.currency)} onClick={runBankFx}>
              {bank.runs.some((r) => r.as_of === asOf) ? 'Bank accounts already revalued for this date' : 'Post bank revaluation'}
            </button>
          </div>
          {bank.runs.length > 0 && (
            <p className="muted">Earlier runs: {bank.runs.slice(0, 6).map((r) => `${formatDate(r.as_of)} ${money(r.total_change)}`).join(' · ')}</p>
          )}
        </div>
      )}

      <div className="card table-wrap">
        <h2>Expected credit losses</h2>
        <p className="muted">What customers owe at {formatDate(asOf)}, grouped by how overdue it is, times the loss rate for each band. Base the rates on your own loss history and outlook.</p>
        {editing ? (
          <table>
            <thead><tr><th>From days past due</th><th>Label</th><th className="num">Loss rate %</th><th /></tr></thead>
            <tbody>
              {bands.map((band, i) => (
                <tr key={i}>
                  <td><input aria-label={`Band ${i + 1} from days past due`} type="number" min="0" value={band.min_days} disabled={i === 0} onChange={(e) => setBand(i, { min_days: Number(e.target.value) })} /></td>
                  <td><input aria-label={`Band ${i + 1} label`} value={band.label} onChange={(e) => setBand(i, { label: e.target.value })} /></td>
                  <td className="num"><input aria-label={`Band ${i + 1} loss rate percent`} type="number" min="0" max="100" step="any" value={band.rate_percent} onChange={(e) => setBand(i, { rate_percent: e.target.value })} /></td>
                  <td>{i > 0 && <button type="button" className="small ghost" onClick={() => setBands(bands.filter((_, j) => j !== i))}>Remove</button>}</td>
                </tr>
              ))}
            </tbody>
          </table>
        ) : (
          <>
          {exposure > 0 && (
            <ShareBar title="What customers owe, by days overdue" total={exposure}
              parts={ecl.map((row: any, i: number) => ({ label: row.label, amount: Number(row.exposure), tone: BAND_TONES[Math.min(i, BAND_TONES.length - 1)] }))}
              fmt={(n) => money(n)} />
          )}
          <table>
            <thead><tr><th>Band</th><th className="num">Owed</th><th className="num">Loss rate</th><th className="num">Allowance</th></tr></thead>
            <tbody>
              {ecl.map((row: any) => (
                <tr key={row.min_days}>
                  <td>{row.label}</td>
                  <td className="num">{money(row.exposure)}</td>
                  <td className="num">{(Number(row.rate) * 100).toFixed(2)}%</td>
                  <td className="num">{money(row.allowance)}</td>
                </tr>
              ))}
              <tr><td><strong>Total</strong></td><td className="num"><strong>{money(exposure)}</strong></td><td /><td className="num"><strong>{money(allowance)}</strong></td></tr>
            </tbody>
          </table>
          </>
        )}
        <div className="form-actions">
          {editing ? (
            <>
              <button type="button" onClick={() => setBands([...bands, { min_days: (bands[bands.length - 1]?.min_days || 0) + 30, label: '', rate_percent: '0' }])}>Add band</button>
              <button type="button" onClick={() => { setEditing(false); load(); }}>Cancel</button>
              <button className="primary" disabled={busy} onClick={saveBands}>Save rates</button>
            </>
          ) : (
            <>
              <button type="button" onClick={() => setEditing(true)}>Edit loss rates</button>
              <button className="primary" disabled={busy} onClick={runEcl}>Update allowance</button>
            </>
          )}
        </div>
      </div>

      <div className="card table-wrap">
        <h2>History</h2>
        {(data.ecl_runs || []).length === 0 && (data.fx_runs || []).length === 0 ? (
          <EmptyState compact icon="money" title="No period-end runs yet" line="Runs appear here once posted." />
        ) : (
          <table>
            <thead><tr><th>Date</th><th>Run</th><th className="num">Result</th></tr></thead>
            <tbody>
              {(data.fx_runs || []).map((row: any) => (
                <tr key={`fx-${row.as_of}`}>
                  <td>{formatDate(row.as_of)}</td>
                  <td>FX revaluation</td>
                  <td className="num">{money(Number(row.receivable_change) - Number(row.payable_change))}</td>
                </tr>
              ))}
              {(data.ecl_runs || []).map((row: any, i: number) => (
                <tr key={`ecl-${i}`}>
                  <td>{formatDate(row.as_of)}</td>
                  <td>Credit-loss allowance</td>
                  <td className="num">{money(row.previous_allowance)} → {money(row.required_allowance)}</td>
                </tr>
              ))}
            </tbody>
          </table>
        )}
      </div>
    </div>
  );
}
