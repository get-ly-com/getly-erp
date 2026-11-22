import { FormEvent, useEffect, useState } from 'react';
import ErrorNotice from '@/components/ErrorNotice';
import k from '@/styles/accounting.module.css';
import AccountingNav from '@/components/AccountingNav';
import { PageHead } from '@/components/AccountingKit';
import AppShell from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { formatDate, money, today } from '@/lib/api';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';

export default function Provisions() {
  return <AppShell><ProvisionsApp /></AppShell>;
}

type Movement = { kind: string; amount: number; date: string; note: string | null };
type Provision = { id: string; name: string; category: string; recognised: boolean; estimate: number; expected_settlement: string | null;
  basis: string; status: string; balance: number; current: boolean; movements: Movement[];
  discount_rate: number | null; unwind_due: number | null };
type Option = { id: string; name: string };
type Data = { provisions: Provision[]; expense_accounts: Option[]; cash_accounts: Option[]; default_expense: string };

const CATEGORY: Record<string, string> = { warranty: 'Warranty', legal: 'Legal claim', restructuring: 'Restructuring',
  onerous_contract: 'Onerous contract', decommissioning: 'Decommissioning', other: 'Other' };
const MOVE: Record<string, string> = { recognise: 'Recognised', increase: 'Increased', use: 'Used (paid)', release: 'Released', unwind: 'Discount unwound' };

function ProvisionsApp() {
  const [data, setData] = useState<Data | null>(null);
  const [form, setForm] = useState<null | { name: string; category: string; recognised: boolean; amount: string; date: string; account: string; settle: string; basis: string }>(null);
  const [move, setMove] = useState<null | { p: Provision; kind: string; amount: string; date: string; cash: string; note: string }>(null);
  const [error, setError] = useState('');
  const [unwindTo, setUnwindTo] = useState(today());
  const { busy, run } = useSubmit();

  const setRate = (p: Provision) => {
    const answer = window.prompt(`Discount rate for ${p.name} (% a year, blank for none)`, p.discount_rate === null ? '' : String(Number(p.discount_rate)));
    if (answer === null) return;
    return run(async () => {
      try {
        await rpc('accounting', 'set_provision_discount_rate', { p_provision: p.id, p_rate: answer.trim() === '' ? null : Number(answer) });
        toast.success(answer.trim() === '' ? 'Discount rate removed' : `Discount rate set to ${Number(answer)}%`);
        await load();
      } catch (err: any) {
        setError(err.message);
      }
    });
  };

  const unwindAll = () => run(async () => {
    try {
      const result = await rpc<{ total: number; posted: unknown[] }>('accounting', 'run_provision_unwinding', { p_date: unwindTo, p_provision: null });
      toast.success(result.posted.length ? `Unwinding posted: ${money(result.total)}` : 'Nothing to unwind',
        { detail: result.posted.length ? `${result.posted.length} provisions, charged to Interest Expense` : undefined });
      await load();
    } catch (err: any) {
      setError(err.message);
    }
  });

  const load = async () => {
    try {
      setData(await rpc<Data>('accounting', 'provisions_overview'));
      setError('');
    } catch (err: any) {
      setError(err.message);
    }
  };

  useEffect(() => { load(); }, []);

  const create = (event: FormEvent) => {
    event.preventDefault();
    if (!form) return;
    return run(async () => {
      try {
        await rpc('accounting', 'create_provision', {
          p_name: form.name, p_category: form.category, p_recognised: form.recognised, p_amount: Number(form.amount),
          p_date: form.date, p_expense_account: form.account || null, p_expected_settlement: form.settle || null, p_basis: form.basis
        });
        toast.success(form.recognised ? 'Provision recognised' : 'Contingent liability recorded', { detail: form.recognised ? 'Posted to Provisions' : 'Disclosed only, nothing posted' });
        setForm(null);
        await load();
      } catch (err: any) {
        setError(err.message);
      }
    });
  };

  const saveMove = (event: FormEvent) => {
    event.preventDefault();
    if (!move) return;
    return run(async () => {
      try {
        await rpc('accounting', 'move_provision', {
          p_provision: move.p.id, p_kind: move.kind, p_amount: Number(move.amount), p_date: move.date,
          p_cash_account: move.kind === 'use' ? move.cash : null, p_note: move.note
        });
        toast.success(`${MOVE[move.kind]}: ${money(Number(move.amount))}`);
        setMove(null);
        await load();
      } catch (err: any) {
        setError(err.message);
      }
    });
  };

  if (!data) {
    return <div className="stack"><AccountingNav />{error ? <ErrorNotice title="Provisions didn’t load" message={error} onRetry={() => { load(); }} /> : <SkeletonTable rows={4} columns={5} />}</div>;
  }

  const open = data.provisions.filter((p) => p.status === 'open');
  const recognised = open.filter((p) => p.recognised);
  const contingent = open.filter((p) => !p.recognised);
  const total = recognised.reduce((s, p) => s + Number(p.balance), 0);
  const current = recognised.filter((p) => p.current).reduce((s, p) => s + Number(p.balance), 0);

  const unwindDue = recognised.filter((p) => Number(p.unwind_due) > 0);
  const pastSettle = open.filter((p) => p.expected_settlement && p.expected_settlement < today());

  const startMove = (p: Provision, kind: string) =>
    setMove({ p, kind, amount: kind === 'recognise' ? String(p.estimate) : '', date: today(), cash: data.cash_accounts[0]?.id || '', note: '' });

  const row = (p: Provision) => (
    <tr key={p.id} className={p.status === 'open' ? '' : 'muted'}>
      <td><strong>{p.name}</strong> <span className="muted">{CATEGORY[p.category]}</span><div className="muted">{p.basis}</div>
        {p.recognised && p.discount_rate !== null && <div className="muted">Discounted at {Number(p.discount_rate)}%{Number(p.unwind_due) > 0 && `, ${money(Number(p.unwind_due))} unwinding due to today`}</div>}</td>
      <td className={k.lo}>{p.expected_settlement ? formatDate(p.expected_settlement) : '—'}{p.status === 'open' && p.expected_settlement && p.expected_settlement < today() && <div className="small"><strong>Past date</strong></div>}</td>
      <td className="num">{p.recognised ? money(p.balance) : <span className="muted">est. {money(p.estimate)}</span>}</td>
      <td className={`muted ${k.lo}`}>{p.movements.map((m, i) => <div key={i}>{formatDate(m.date)} {MOVE[m.kind]} {money(m.amount)}</div>)}</td>
      <td className="num">
        {p.status === 'open' && (p.recognised ? (
          <>
            <button type="button" className="ghost small" aria-label={`Pay ${p.name}`} onClick={() => startMove(p, 'use')}>Pay</button>
            <button type="button" className="ghost small" aria-label={`Increase ${p.name}`} onClick={() => startMove(p, 'increase')}>Increase</button>
            <button type="button" className="ghost small" aria-label={`Release ${p.name}`} onClick={() => startMove(p, 'release')}>Release</button>
            <button type="button" className="ghost small" aria-label={`Unwind ${p.name}`} onClick={() => startMove(p, 'unwind')}>Unwind</button>
            <button type="button" className="ghost small" disabled={busy} aria-label={`Discount rate for ${p.name}`} onClick={() => setRate(p)}>Rate</button>
          </>
        ) : <button type="button" className="ghost small" aria-label={`Recognise ${p.name}`} onClick={() => startMove(p, 'recognise')}>Recognise</button>)}
      </td>
    </tr>
  );

  return (
    <div className="stack">
      <AccountingNav />
      <PageHead title="Provisions" line="IAS 37: book a provision when a past event creates an obligation, payment is probable and you can estimate it. Possible obligations are contingent liabilities: disclosed, not booked.">
        <button className="primary" onClick={() => setForm({ name: '', category: 'warranty', recognised: true, amount: '', date: today(), account: data.default_expense, settle: '', basis: '' })}>Add</button>
      </PageHead>

      <ErrorNotice message={error} onRetry={() => { load(); }} />

      {(unwindDue.length > 0 || pastSettle.length > 0) && (
        <div className={`card ${k.attention}`} role="note" aria-label="Needs attention">
          <strong>Needs attention</strong>
          <ul>
            {unwindDue.length > 0 && <li><b>{unwindDue.length}</b> discounted {unwindDue.length === 1 ? 'provision has' : 'provisions have'} {money(unwindDue.reduce((s, p) => s + Number(p.unwind_due), 0))} of unwinding due. <button type="button" className="link" disabled={busy} onClick={unwindAll}>Post unwinding</button></li>}
            {pastSettle.length > 0 && <li><b>{pastSettle.length}</b> open {pastSettle.length === 1 ? 'item is' : 'items are'} past the expected settlement date: {pastSettle.slice(0, 3).map((p) => p.name).join(', ')}. Pay, release or update the estimate.</li>}
          </ul>
        </div>
      )}

      <div className="card">
        <p>Provisions <strong>{money(total)}</strong> (current {money(current)}, non-current {money(total - current)}) · contingent liabilities disclosed <strong>{contingent.length}</strong>, estimated {money(contingent.reduce((s, p) => s + Number(p.estimate), 0))}</p>
        {recognised.some((p) => p.discount_rate !== null) && (
          <div className="report-filters">
            <label>Unwind discounts to<input type="date" max={today()} value={unwindTo} onChange={(e) => setUnwindTo(e.target.value)} /></label>
            <button className="small" disabled={busy} onClick={unwindAll}>Post unwinding</button>
            <span className="muted">Balance × rate × days / 365 since the last unwind or recognition, for every discounted provision.</span>
          </div>
        )}
      </div>

      {form && (
        <form className="card" onSubmit={create}>
          <h2>Add a provision or contingent liability</h2>
          <div className="form-grid">
            <label>Name<input required maxLength={120} placeholder="2026 product warranties" value={form.name} onChange={(e) => setForm({ ...form, name: e.target.value })} /></label>
            <label>Type
              <select value={form.category} onChange={(e) => setForm({ ...form, category: e.target.value })}>
                {Object.entries(CATEGORY).map(([k, v]) => <option key={k} value={k}>{v}</option>)}
              </select>
            </label>
            <label>Is payment probable?
              <select value={form.recognised ? 'yes' : 'no'} onChange={(e) => setForm({ ...form, recognised: e.target.value === 'yes' })}>
                <option value="yes">Yes, more likely than not: book a provision</option>
                <option value="no">Only possible: disclose as a contingent liability</option>
              </select>
            </label>
            <label>Best estimate<input required type="number" min="0" step="0.01" value={form.amount} onChange={(e) => setForm({ ...form, amount: e.target.value })} /></label>
            {form.recognised && <label>Date<input required type="date" max={today()} value={form.date} onChange={(e) => setForm({ ...form, date: e.target.value })} /></label>}
            {form.recognised && (
              <label>Expense account
                <select value={form.account} onChange={(e) => setForm({ ...form, account: e.target.value })}>
                  {data.expense_accounts.map((a) => <option key={a.id} value={a.id}>{a.name}</option>)}
                </select>
              </label>
            )}
            <label>Expected settlement<input type="date" value={form.settle} onChange={(e) => setForm({ ...form, settle: e.target.value })} /></label>
            <label>Past event and how you estimated it<input required maxLength={1000} placeholder="e.g. 2% of 2026 sales, from 3 years of claims" value={form.basis} onChange={(e) => setForm({ ...form, basis: e.target.value })} /></label>
          </div>
          <div className="form-actions">
            <button type="button" onClick={() => setForm(null)}>Cancel</button>
            <button className="primary" disabled={busy}>Save</button>
          </div>
        </form>
      )}

      {move && (
        <form className="card" onSubmit={saveMove}>
          <h2>{MOVE[move.kind]}: {move.p.name}</h2>
          {move.p.recognised && <p className="muted">Balance {money(move.p.balance)}</p>}
          <div className="form-grid">
            <label>Amount<input required type="number" min="0.01" step="0.01" value={move.amount} onChange={(e) => setMove({ ...move, amount: e.target.value })} /></label>
            <label>Date<input required type="date" max={today()} value={move.date} onChange={(e) => setMove({ ...move, date: e.target.value })} /></label>
            {move.kind === 'use' && (
              <label>Paid from
                <select required value={move.cash} onChange={(e) => setMove({ ...move, cash: e.target.value })}>
                  {data.cash_accounts.map((a) => <option key={a.id} value={a.id}>{a.name}</option>)}
                </select>
              </label>
            )}
            <label>Note<input maxLength={500} value={move.note} onChange={(e) => setMove({ ...move, note: e.target.value })} /></label>
          </div>
          <p className="muted">
            {move.kind === 'use' && 'Paying a claim reduces the provision and the bank account.'}
            {move.kind === 'increase' && 'An increase is charged to the provision\'s expense account.'}
            {move.kind === 'release' && 'A release reverses the part no longer needed back through the expense account.'}
            {move.kind === 'unwind' && 'Unwinding the discount on a long-term provision is charged to Interest Expense.'}
            {move.kind === 'recognise' && 'Payment is now probable, so the obligation is booked as a provision.'}
          </p>
          <div className="form-actions">
            <button type="button" onClick={() => setMove(null)}>Cancel</button>
            <button className="primary" disabled={busy}>Post</button>
          </div>
        </form>
      )}

      <div className="card table-wrap" aria-live="polite">
        <h2>Provisions</h2>
        {recognised.length === 0 ? (
          <EmptyState compact icon="money" title="No open provisions" line="Warranties, legal claims and restructurings you expect to pay show here." />
        ) : (
          <table className={k.collapse}><thead><tr><th>Provision</th><th className={k.lo}>Settles</th><th className="num">Balance</th><th className={k.lo}>Movements</th><th /></tr></thead><tbody>{recognised.map(row)}</tbody></table>
        )}
      </div>

      <div className="card table-wrap">
        <h2>Contingent liabilities</h2>
        {contingent.length === 0 ? (
          <p className="muted">None. Add possible obligations here so they appear in your disclosures.</p>
        ) : (
          <table className={k.collapse}><thead><tr><th>Item</th><th className={k.lo}>Settles</th><th className="num">Estimate</th><th className={k.lo} /><th /></tr></thead><tbody>{contingent.map(row)}</tbody></table>
        )}
      </div>

      {data.provisions.some((p) => p.status === 'closed') && (
        <div className="card table-wrap">
          <h2>Closed</h2>
          <table className={k.collapse}><thead><tr><th>Provision</th><th className={k.lo}>Settles</th><th className="num">Balance</th><th className={k.lo}>Movements</th><th /></tr></thead>
            <tbody>{data.provisions.filter((p) => p.status === 'closed').map(row)}</tbody></table>
        </div>
      )}
    </div>
  );
}
