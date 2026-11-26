import { FormEvent, useEffect, useState } from 'react';
import ErrorNotice from '@/components/ErrorNotice';
import FieldError from '@/components/FieldError';
import AccountingNav from '@/components/AccountingNav';
import { PageHead, styles } from '@/components/AccountingKit';
import AppShell from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { formatDate, money, today } from '@/lib/api';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';
import { confirmDialog } from '@/components/ConfirmDialog';

export default function IncomeTax() {
  return <AppShell><IncomeTaxApp /></AppShell>;
}

type Period = { id: string; start: string; end: string; runs: number; note: string | null; rate: number;
  profit_before_tax: number; non_deductible: number; exempt_income: number; taxable_profit: number; current_tax: number;
  ledger_profit_now: number; tax_at_rate: number; non_deductible_effect: number; exempt_effect: number; loss_effect: number;
  loss_incurred: number; losses_utilised: number; loss_unrelieved_effect: number; loss_utilised_effect: number; other_effect: number;
  deferred_tax: number; effective_rate: number | null; total_effective_rate: number | null };
type Payment = { id: string; amount: number; date: string; note: string | null; account: string };
type Difference = { id: string; name: string; kind: 'asset' | 'liability'; carrying_amount: number; tax_base: number; as_at: string;
  asset_id: string | null; difference: number; deferred_tax: number | null };
type Suggestion = { asset_id: string; name: string; book_value: number };
type Run = { id: string; date: string; rate: number; taxable_total: number; deductible_total: number; dtl: number; dta: number;
  dta_unrecognised: number; dta_probable: boolean; expense: number; posted: boolean };
type Loss = { id: string; source: 'period' | 'manual'; year: number; incurred_on: string; amount: number; utilised: number;
  remaining: number; expiry_date: string | null; expired: boolean; note: string | null };
type LossRun = { id: string; date: string; rate: number; unused_losses: number; dta_full: number; dta: number; probable: boolean;
  expense: number; posted: boolean };
type Option = { id: string; name: string };
type Data = { rate: number | null; loss_carry_years: number | null;
  balances: { payable: number; dta: number; dta_losses: number; dtl: number; unused_losses: number }; periods: Period[]; payments: Payment[];
  differences: Difference[]; asset_suggestions: Suggestion[]; runs: Run[]; tax_losses: Loss[]; loss_runs: LossRun[]; cash_accounts: Option[] };
type LossForm = { id: string | null; source: 'period' | 'manual'; year: string; amount: string; expiry: string; note: string };
type DiffForm = { id: string | null; name: string; kind: string; carrying: string; base: string; as_at: string; asset: string | null };

const yearStart = () => `${today().slice(0, 4)}-01-01`;
const pct = (v: number | null) => (v === null || v === undefined ? '—' : `${Number(v).toFixed(2)}%`);

function IncomeTaxApp() {
  const [data, setData] = useState<Data | null>(null);
  const [error, setError] = useState('');
  const [rate, setRate] = useState('');
  const [cur, setCur] = useState({ start: yearStart(), end: today(), nd: '0', ex: '0', note: '' });
  const [pay, setPay] = useState<null | { amount: string; date: string; cash: string; note: string }>(null);
  const [diff, setDiff] = useState<DiffForm | null>(null);
  const [dt, setDt] = useState({ date: today(), probable: false });
  const [carry, setCarry] = useState('');
  const [loss, setLoss] = useState<LossForm | null>(null);
  const [ldt, setLdt] = useState({ date: today(), probable: false });
  const { busy, run } = useSubmit();

  const load = async () => {
    try {
      const d = await rpc<Data>('accounting', 'income_tax_overview');
      setData(d);
      setRate(d.rate === null ? '' : String(Number(d.rate)));
      setCarry(d.loss_carry_years === null || d.loss_carry_years === undefined ? '' : String(d.loss_carry_years));
      setError('');
    } catch (err: any) {
      setError(err.message);
    }
  };

  useEffect(() => { load(); }, []);

  const act = (fn: () => Promise<void>) => run(async () => {
    try {
      await fn();
      await load();
    } catch (err: any) {
      setError(err.message);
    }
  });

  const saveRate = (event: FormEvent) => {
    event.preventDefault();
    return act(async () => {
      await rpc('accounting', 'set_tax_rate', { p_rate: Number(rate) });
      toast.success(`Corporate tax rate set to ${Number(rate)}%`);
    });
  };

  const runCurrent = (event: FormEvent) => {
    event.preventDefault();
    return act(async () => {
      await rpc('accounting', 'run_current_tax', { p_start: cur.start, p_end: cur.end, p_non_deductible: Number(cur.nd || 0),
        p_exempt_income: Number(cur.ex || 0), p_note: cur.note });
      toast.success('Current tax posted', { detail: 'Dr Income Tax Expense / Cr Income Tax Payable' });
    });
  };

  const savePay = (event: FormEvent) => {
    event.preventDefault();
    if (!pay) return;
    return act(async () => {
      await rpc('accounting', 'pay_income_tax', { p_amount: Number(pay.amount), p_date: pay.date, p_cash_account: pay.cash, p_note: pay.note });
      toast.success(`Tax paid: ${money(Number(pay.amount))}`);
      setPay(null);
    });
  };

  const saveDiff = (event: FormEvent) => {
    event.preventDefault();
    if (!diff) return;
    return act(async () => {
      await rpc('accounting', 'save_temporary_difference', { p_id: diff.id, p_name: diff.name, p_kind: diff.kind,
        p_carrying: Number(diff.carrying), p_tax_base: Number(diff.base), p_as_at: diff.as_at, p_asset: diff.asset });
      toast.success('Temporary difference saved');
      setDiff(null);
    });
  };

  const removeDiff = async (d: Difference) => (await confirmDialog(`Remove ${d.name}? The next deferred tax run will no longer include it.`)) && act(async () => {
    await rpc('accounting', 'remove_temporary_difference', { p_id: d.id });
    toast.success(`Removed ${d.name}`);
  });

  const runDeferred = (event: FormEvent) => {
    event.preventDefault();
    return act(async () => {
      await rpc('accounting', 'run_deferred_tax', { p_date: dt.date, p_dta_probable: dt.probable });
      toast.success('Deferred tax updated', { detail: 'Deferred tax balances moved through Income Tax Expense' });
    });
  };

  const saveCarry = (event: FormEvent) => {
    event.preventDefault();
    return act(async () => {
      await rpc('accounting', 'set_tax_loss_carry_years', { p_years: carry === '' ? null : Number(carry) });
      toast.success(carry === '' ? 'Tax losses never expire' : `Tax losses expire after ${carry} years`);
    });
  };

  const saveLoss = (event: FormEvent) => {
    event.preventDefault();
    if (!loss) return;
    return act(async () => {
      await rpc('accounting', 'save_tax_loss', { p_id: loss.id, p_year: Number(loss.year), p_amount: Number(loss.amount),
        p_expiry: loss.expiry || null, p_note: loss.note });
      toast.success('Tax loss saved');
      setLoss(null);
    });
  };

  const removeLoss = async (l: Loss) => (await confirmDialog(`Remove the ${l.year} tax loss?`)) && act(async () => {
    await rpc('accounting', 'remove_tax_loss', { p_id: l.id });
    toast.success(`Removed the ${l.year} loss`);
  });

  const runLossDta = (event: FormEvent) => {
    event.preventDefault();
    return act(async () => {
      await rpc('accounting', 'run_tax_loss_dta', { p_date: ldt.date, p_probable: ldt.probable });
      toast.success('Deferred tax on losses updated', { detail: 'Deferred Tax Asset moved through Income Tax Expense' });
    });
  };

  if (!data) {
    return <div className="stack"><AccountingNav />{error ? <ErrorNotice title="Income tax didn’t load" message={error} onRetry={() => { load(); }} /> : <SkeletonTable rows={4} columns={5} />}</div>;
  }

  const r = data.rate === null ? null : Number(data.rate);
  const taxable = data.differences.reduce((s, d) => s + Math.max(Number(d.difference), 0), 0);
  const deductible = data.differences.reduce((s, d) => s + Math.max(-Number(d.difference), 0), 0);
  const latest = data.periods[0];
  const inYear = new Date(Date.now() + 365 * 86400000).toISOString().slice(0, 10);
  const expiring = data.tax_losses.filter((l) => !l.expired && l.expiry_date && l.expiry_date <= inYear && Number(l.remaining) > 0);

  return (
    <div className="stack">
      <AccountingNav />
      <PageHead title="Income tax" line="IAS 12: book current tax on this period's taxable profit, and deferred tax on the differences between what your books and the tax authority say assets and liabilities are worth." />

      <ErrorNotice message={error} onRetry={() => { load(); }} />

      {(r === null || Number(data.balances.payable) > 0 || expiring.length > 0) && (
        <div className={`card ${styles.attention}`} role="note" aria-label="Needs attention">
          <strong>Needs attention</strong>
          <ul>
            {r === null && <li>No tax rate set. Current and deferred tax can’t be calculated until you save one below.</li>}
            {Number(data.balances.payable) > 0 && <li>{money(data.balances.payable)} of income tax is payable. <button type="button" className="small" onClick={() => setPay({ amount: String(data.balances.payable), date: today(), cash: data.cash_accounts[0]?.id || '', note: '' })}>Pay tax</button></li>}
            {expiring.length > 0 && <li>{expiring.length} tax {expiring.length === 1 ? 'loss expires' : 'losses expire'} within 12 months with {money(expiring.reduce((n, l) => n + Number(l.remaining), 0))} unused.</li>}
          </ul>
        </div>
      )}

      <div className="card">
        <p>Income tax payable <strong>{money(data.balances.payable)}</strong> · deferred tax asset <strong>{money(data.balances.dta)}</strong>{Number(data.balances.dta_losses) !== 0 && <> (on tax losses {money(data.balances.dta_losses)})</>} · deferred tax liability <strong>{money(data.balances.dtl)}</strong></p>
      </div>

      <form className="card" onSubmit={saveRate}>
        <h2>Tax rate</h2>
        <div className="form-grid">
          <label>Corporate income tax rate (%)<input required type="number" min="0" max="100" step="0.001" value={rate} onChange={(e) => setRate(e.target.value)} /></label>
        </div>
        <div className="form-actions"><button disabled={busy}>Save rate</button></div>
      </form>

      <form className="card" onSubmit={runCurrent}>
        <h2>Current tax for a period</h2>
        <p className="muted">Profit before tax comes from the ledger. Add expenses the tax rules do not allow and take off income that is not taxed. Running the same period again reverses the earlier entry and posts the new amount.</p>
        <div className="form-grid">
          <label>From<input required type="date" value={cur.start} onChange={(e) => setCur({ ...cur, start: e.target.value })} /></label>
          <label>To<input required type="date" max={today()} value={cur.end} onChange={(e) => setCur({ ...cur, end: e.target.value })} /></label>
          <label>Non-deductible expenses<input type="number" min="0" step="0.01" value={cur.nd} onChange={(e) => setCur({ ...cur, nd: e.target.value })} /></label>
          <label>Exempt income<input type="number" min="0" step="0.01" value={cur.ex} onChange={(e) => setCur({ ...cur, ex: e.target.value })} /></label>
          <label>Note<input maxLength={500} value={cur.note} onChange={(e) => setCur({ ...cur, note: e.target.value })} /></label>
        </div>
        <div className="form-actions">
          <button type="button" className="ghost" disabled={data.balances.payable <= 0}
            onClick={() => setPay({ amount: String(data.balances.payable), date: today(), cash: data.cash_accounts[0]?.id || '', note: '' })}>Pay tax</button>
          <button className="primary" disabled={busy || r === null}>{r === null ? 'Set a rate first' : 'Calculate and post'}</button>
        </div>
      </form>

      {pay && (
        <form className="card" onSubmit={savePay}>
          <h2>Pay income tax</h2>
          <div className="form-grid">
            <label>Amount<input required type="number" min="0.01" step="0.01" value={pay.amount} onChange={(e) => setPay({ ...pay, amount: e.target.value })} /></label>
            <label>Date<input required type="date" max={today()} value={pay.date} onChange={(e) => setPay({ ...pay, date: e.target.value })} /></label>
            <label>Paid from
              <select required value={pay.cash} onChange={(e) => setPay({ ...pay, cash: e.target.value })}>
                {data.cash_accounts.map((a) => <option key={a.id} value={a.id}>{a.name}</option>)}
              </select>
            </label>
            <label>Note<input maxLength={500} value={pay.note} onChange={(e) => setPay({ ...pay, note: e.target.value })} /></label>
          </div>
          <div className="form-actions">
            <button type="button" onClick={() => setPay(null)}>Cancel</button>
            <button className="primary" disabled={busy}>Post payment</button>
          </div>
        </form>
      )}

      {latest && (
        <div className="card table-wrap" aria-live="polite">
          <h2>Effective tax rate reconciliation</h2>
          <p className="muted">{formatDate(latest.start)} to {formatDate(latest.end)} at {Number(latest.rate)}%</p>
          <table><tbody>
            <tr><td>Profit before tax</td><td className="num">{money(latest.profit_before_tax)}</td></tr>
            <tr><td>Tax at {Number(latest.rate)}%</td><td className="num">{money(latest.tax_at_rate)}</td></tr>
            <tr><td>Non-deductible expenses ({money(latest.non_deductible)})</td><td className="num">{money(latest.non_deductible_effect)}</td></tr>
            <tr><td>Exempt income ({money(latest.exempt_income)})</td><td className="num">{money(latest.exempt_effect)}</td></tr>
            {Number(latest.loss_unrelieved_effect) !== 0 && <tr><td>Tax loss for the period ({money(latest.loss_incurred)}) carried forward</td><td className="num">{money(latest.loss_unrelieved_effect)}</td></tr>}
            {Number(latest.loss_utilised_effect) !== 0 && <tr><td>Earlier tax losses used ({money(latest.losses_utilised)})</td><td className="num">{money(latest.loss_utilised_effect)}</td></tr>}
            {Number(latest.other_effect) !== 0 && <tr><td>Rounding and other</td><td className="num">{money(latest.other_effect)}</td></tr>}
            <tr><td><strong>Current tax expense</strong></td><td className="num"><strong>{money(latest.current_tax)}</strong></td></tr>
            <tr><td>Effective rate (current tax)</td><td className="num">{pct(latest.effective_rate)}</td></tr>
            <tr><td>Deferred tax in the period</td><td className="num">{money(latest.deferred_tax)}</td></tr>
            <tr><td><strong>Total tax expense</strong> · effective {pct(latest.total_effective_rate)}</td><td className="num"><strong>{money(Number(latest.current_tax) + Number(latest.deferred_tax))}</strong></td></tr>
          </tbody></table>
          {Number(latest.ledger_profit_now) !== Number(latest.profit_before_tax) && (
            <FieldError block>The ledger profit for this period is now {money(latest.ledger_profit_now)}. Run the period again to true up.</FieldError>
          )}
        </div>
      )}

      <div className="card table-wrap">
        <h2>Tax losses</h2>
        <p className="muted">A period with a taxable loss pays no tax and adds the loss here. Later profits use losses first, oldest first, skipping any that have expired by the period end. Unused losses now: <strong>{money(data.balances.unused_losses)}</strong>.</p>
        <form onSubmit={saveCarry}>
          <div className="form-grid">
            <label>Losses carry forward for (years, blank = no limit)<input type="number" min="1" max="100" step="1" value={carry} onChange={(e) => setCarry(e.target.value)} /></label>
          </div>
          <div className="form-actions">
            <button type="button" className="ghost" onClick={() => setLoss({ id: null, source: 'manual', year: String(Number(today().slice(0, 4)) - 1), amount: '', expiry: '', note: '' })}>Add brought-forward loss</button>
            <button disabled={busy || r === null}>{r === null ? 'Set a rate first' : 'Save carry-forward period'}</button>
          </div>
        </form>
        {loss && (
          <form onSubmit={saveLoss}>
            <div className="form-grid">
              <label>Year incurred<input required type="number" min="1900" max={today().slice(0, 4)} disabled={loss.source === 'period'} value={loss.year} onChange={(e) => setLoss({ ...loss, year: e.target.value })} /></label>
              <label>Loss amount<input required type="number" min="0.01" step="0.01" disabled={loss.source === 'period'} value={loss.amount} onChange={(e) => setLoss({ ...loss, amount: e.target.value })} /></label>
              <label>Expires on<input type="date" value={loss.expiry} onChange={(e) => setLoss({ ...loss, expiry: e.target.value })} /></label>
              <label>Note<input maxLength={500} value={loss.note} onChange={(e) => setLoss({ ...loss, note: e.target.value })} /></label>
            </div>
            <div className="form-actions">
              <button type="button" onClick={() => setLoss(null)}>Cancel</button>
              <button className="primary" disabled={busy}>Save loss</button>
            </div>
          </form>
        )}
        {data.tax_losses.length === 0 ? (
          <p className="muted">No tax losses.</p>
        ) : (
          <table>
            <thead><tr><th>Year</th><th className="num">Loss</th><th className="num">Used</th><th className="num">Remaining</th><th>Expires</th><th /></tr></thead>
            <tbody>
              {data.tax_losses.map((l) => (
                <tr key={l.id}>
                  <td>{l.year} <span className="muted">{l.source === 'manual' ? 'brought forward' : `period to ${formatDate(l.incurred_on)}`}</span>{l.note && <div className="muted">{l.note}</div>}</td>
                  <td className="num">{money(l.amount)}</td>
                  <td className="num">{money(l.utilised)}</td>
                  <td className="num">{money(l.remaining)}</td>
                  <td>{l.expiry_date ? formatDate(l.expiry_date) : 'Never'}{l.expired && <FieldError> expired</FieldError>}</td>
                  <td className="num">
                    <button type="button" className="ghost small" onClick={() => setLoss({ id: l.id, source: l.source, year: String(l.year), amount: String(l.amount), expiry: l.expiry_date || '', note: l.note || '' })}>Edit</button>
                    {l.source === 'manual' && Number(l.utilised) === 0 && <button type="button" className="ghost small" onClick={() => removeLoss(l)}>Remove</button>}
                  </td>
                </tr>
              ))}
            </tbody>
          </table>
        )}
        <form onSubmit={runLossDta}>
          <h3>Deferred tax asset on unused losses</h3>
          <p className="muted">
            {r !== null && <>Unused losses {money(data.balances.unused_losses)} → asset {money(data.balances.unused_losses * r / 100)}. </>}
            Recognised now {money(data.balances.dta_losses)}. Recognise it only if future taxable profit is probable (IAS 12.34).
          </p>
          <div className="form-grid">
            <label>As at<input required type="date" max={today()} value={ldt.date} onChange={(e) => setLdt({ ...ldt, date: e.target.value })} /></label>
            <label><span><input type="checkbox" checked={ldt.probable} onChange={(e) => setLdt({ ...ldt, probable: e.target.checked })} /> Future taxable profit is probable, so recognise the deferred tax asset on losses</span></label>
          </div>
          <div className="form-actions"><button disabled={busy || r === null}>Run deferred tax on losses</button></div>
        </form>
        {data.loss_runs.length > 0 && (
          <table>
            <thead><tr><th>Loss DTA run</th><th className="num">Unused losses</th><th className="num">Asset</th><th className="num">Not recognised</th><th className="num">Expense (credit)</th></tr></thead>
            <tbody>{data.loss_runs.map((x) => (
              <tr key={x.id}>
                <td>{formatDate(x.date)} at {Number(x.rate)}% {!x.posted && <span className="muted">no change</span>}</td>
                <td className="num">{money(x.unused_losses)}</td>
                <td className="num">{money(x.dta)}</td>
                <td className="num">{Number(x.dta_full) - Number(x.dta) ? money(Number(x.dta_full) - Number(x.dta)) : '—'}</td>
                <td className="num">{money(x.expense)}</td>
              </tr>
            ))}</tbody>
          </table>
        )}
      </div>

      <div className="card table-wrap">
        <h2>Temporary differences</h2>
        <p className="muted">For an asset, a carrying amount above its tax base is a taxable difference (deferred tax liability); below it, a deductible one (deferred tax asset). For a liability it is the other way round.</p>
        <div className="form-actions">
          <button type="button" onClick={() => setDiff({ id: null, name: '', kind: 'asset', carrying: '', base: '', as_at: today(), asset: null })}>Add difference</button>
        </div>
        {data.asset_suggestions.length > 0 && (
          <p className="muted">From fixed assets:{' '}
            {data.asset_suggestions.map((s) => (
              <button key={s.asset_id} type="button" className="ghost small"
                onClick={() => setDiff({ id: null, name: s.name, kind: 'asset', carrying: String(s.book_value), base: '', as_at: today(), asset: s.asset_id })}>
                {s.name} ({money(s.book_value)})
              </button>
            ))}
          </p>
        )}
        {diff && (
          <form onSubmit={saveDiff}>
            <div className="form-grid">
              <label>Item<input required maxLength={120} value={diff.name} onChange={(e) => setDiff({ ...diff, name: e.target.value })} /></label>
              <label>Asset or liability
                <select value={diff.kind} onChange={(e) => setDiff({ ...diff, kind: e.target.value })}>
                  <option value="asset">Asset</option>
                  <option value="liability">Liability</option>
                </select>
              </label>
              <label>Carrying amount (books)<input required type="number" step="0.01" value={diff.carrying} onChange={(e) => setDiff({ ...diff, carrying: e.target.value })} /></label>
              <label>Tax base<input required type="number" step="0.01" value={diff.base} onChange={(e) => setDiff({ ...diff, base: e.target.value })} /></label>
              <label>As at<input required type="date" value={diff.as_at} onChange={(e) => setDiff({ ...diff, as_at: e.target.value })} /></label>
            </div>
            <div className="form-actions">
              <button type="button" onClick={() => setDiff(null)}>Cancel</button>
              <button className="primary" disabled={busy}>Save</button>
            </div>
          </form>
        )}
        {data.differences.length === 0 ? (
          <EmptyState compact icon="money" title="No temporary differences" line="Add items where book value and tax value differ, such as fixed assets with faster tax depreciation." />
        ) : (
          <table className={styles.collapse}>
            <thead><tr><th>Item</th><th className={styles.lo}>As at</th><th className={`num ${styles.lo}`}>Carrying</th><th className={`num ${styles.lo}`}>Tax base</th><th className="num">Difference</th><th className="num">Deferred tax</th><th /></tr></thead>
            <tbody>
              {data.differences.map((d) => (
                <tr key={d.id}>
                  <td><strong>{d.name}</strong> <span className="muted">{d.kind === 'asset' ? 'Asset' : 'Liability'}</span></td>
                  <td className={styles.lo}>{formatDate(d.as_at)}</td>
                  <td className={`num ${styles.lo}`}>{money(d.carrying_amount)}</td>
                  <td className={`num ${styles.lo}`}>{money(d.tax_base)}</td>
                  <td className="num">{money(Math.abs(d.difference))} <span className="muted">{Number(d.difference) >= 0 ? 'taxable' : 'deductible'}</span></td>
                  <td className="num">{d.deferred_tax === null ? '—' : `${money(Math.abs(d.deferred_tax))} ${Number(d.deferred_tax) >= 0 ? 'DTL' : 'DTA'}`}</td>
                  <td className="num">
                    <button type="button" className="ghost small" onClick={() => setDiff({ id: d.id, name: d.name, kind: d.kind, carrying: String(d.carrying_amount), base: String(d.tax_base), as_at: d.as_at, asset: d.asset_id })}>Edit</button>
                    <button type="button" className="ghost small" onClick={() => removeDiff(d)}>Remove</button>
                  </td>
                </tr>
              ))}
            </tbody>
          </table>
        )}
      </div>

      <form className="card" onSubmit={runDeferred}>
        <h2>Deferred tax run</h2>
        <p className="muted">
          Taxable differences {money(taxable)}{r !== null && <> → liability {money(taxable * r / 100)}</>} · deductible differences {money(deductible)}{r !== null && <> → asset {money(deductible * r / 100)}</>}.
          The run moves Deferred Tax Asset and Deferred Tax Liability to these amounts through Income Tax Expense.
        </p>
        <div className="form-grid">
          <label>As at<input required type="date" max={today()} value={dt.date} onChange={(e) => setDt({ ...dt, date: e.target.value })} /></label>
          <label><span><input type="checkbox" checked={dt.probable} onChange={(e) => setDt({ ...dt, probable: e.target.checked })} /> Future taxable profit is probable, so recognise the deferred tax asset</span></label>
        </div>
        <div className="form-actions"><button disabled={busy || r === null}>Run deferred tax</button></div>
      </form>

      <div className="card table-wrap">
        <h2>History</h2>
        {data.periods.length === 0 && data.runs.length === 0 && data.payments.length === 0 ? (
          <p className="muted">Nothing run yet.</p>
        ) : (
          <>
            {data.periods.length > 0 && (
              <table>
                <thead><tr><th>Current tax period</th><th className="num">Profit before tax</th><th className="num">Taxable profit</th><th className="num">Losses used</th><th className="num">Rate</th><th className="num">Tax</th><th className="num">Effective</th></tr></thead>
                <tbody>{data.periods.map((p) => (
                  <tr key={p.id}>
                    <td>{formatDate(p.start)} to {formatDate(p.end)} {p.runs > 1 && <span className="muted">run {p.runs} times</span>}{p.note && <div className="muted">{p.note}</div>}</td>
                    <td className="num">{money(p.profit_before_tax)}</td>
                    <td className="num">{money(p.taxable_profit)}</td>
                    <td className="num">{Number(p.losses_utilised) ? money(p.losses_utilised) : '—'}</td>
                    <td className="num">{Number(p.rate)}%</td>
                    <td className="num">{money(p.current_tax)}</td>
                    <td className="num">{pct(p.effective_rate)}</td>
                  </tr>
                ))}</tbody>
              </table>
            )}
            {data.runs.length > 0 && (
              <table>
                <thead><tr><th>Deferred tax run</th><th className="num">Liability</th><th className="num">Asset</th><th className="num">Not recognised</th><th className="num">Expense (credit)</th></tr></thead>
                <tbody>{data.runs.map((x) => (
                  <tr key={x.id}>
                    <td>{formatDate(x.date)} at {Number(x.rate)}% {!x.posted && <span className="muted">no change</span>}</td>
                    <td className="num">{money(x.dtl)}</td>
                    <td className="num">{money(x.dta)}</td>
                    <td className="num">{Number(x.dta_unrecognised) ? money(x.dta_unrecognised) : '—'}</td>
                    <td className="num">{money(x.expense)}</td>
                  </tr>
                ))}</tbody>
              </table>
            )}
            {data.payments.length > 0 && (
              <table>
                <thead><tr><th>Tax payment</th><th>From</th><th className="num">Amount</th></tr></thead>
                <tbody>{data.payments.map((x) => (
                  <tr key={x.id}><td>{formatDate(x.date)}{x.note && <span className="muted"> {x.note}</span>}</td><td>{x.account}</td><td className="num">{money(x.amount)}</td></tr>
                ))}</tbody>
              </table>
            )}
          </>
        )}
      </div>
    </div>
  );
}
