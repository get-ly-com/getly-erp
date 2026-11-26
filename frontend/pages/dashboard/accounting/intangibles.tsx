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
import { confirmDialog } from '@/components/ConfirmDialog';

export default function Intangibles() {
  return <AppShell><IntangiblesApp /></AppShell>;
}

type Test = { date: string; carrying: number; recoverable: number; loss: number };
type Intangible = { id: string; name: string; kind: string; cost: number; residual: number; life_months: number | null;
  start_date: string; end_date: string | null; status: string; last_tested: string | null; disposed_on: string | null;
  proceeds: number | null; amortised: number; impaired: number; carrying: number; months_posted: number; months_due: number;
  test_due: boolean; tests: Test[]; criteria_met_date: string | null; expensed_cost: number };
type Option = { id: string; name: string };
type Data = { intangibles: Intangible[]; cash_accounts: Option[]; credit_accounts: Option[] };

const KIND: Record<string, string> = { software: 'Software', licence: 'Licence', patent: 'Patent', trademark: 'Trademark',
  development: 'Development costs', customer_list: 'Customer list', other: 'Other' };
const CRITERIA: [string, string][] = [
  ['technical_feasibility', 'Technically feasible to complete'],
  ['intention', 'You intend to complete and use or sell it'],
  ['ability', 'You are able to use or sell it'],
  ['future_benefits', 'It will generate probable future economic benefits'],
  ['resources', 'Technical, financial and other resources are available to finish it'],
  ['measurement', 'The development spend can be measured reliably']
];

type Form = { name: string; kind: string; cost: string; residual: string; indefinite: boolean; life: string; start: string;
  account: string; note: string; criteria: Record<string, boolean>; split: boolean; metDate: string; before: string };

function IntangiblesApp() {
  const [data, setData] = useState<Data | null>(null);
  const [form, setForm] = useState<Form | null>(null);
  const [action, setAction] = useState<null | { a: Intangible; kind: 'test' | 'dispose'; amount: string; date: string; cash: string }>(null);
  const [through, setThrough] = useState(today());
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();

  const load = async () => {
    try {
      setData(await rpc<Data>('accounting', 'intangibles_overview'));
      setError('');
    } catch (err: any) {
      setError(err.message);
    }
  };

  useEffect(() => { load(); }, []);

  const allMet = (f: Form) => CRITERIA.every(([k]) => f.criteria[k]);

  const create = (event: FormEvent) => {
    event.preventDefault();
    if (!form) return;
    return run(async () => {
      try {
        if (form.kind === 'development' && allMet(form) && form.split) {
          await rpc('accounting', 'create_development_split', {
            p_name: form.name, p_criteria_met_date: form.metDate, p_cost_before: Number(form.before || 0), p_cost_after: Number(form.cost),
            p_residual: Number(form.residual || 0), p_life_months: form.indefinite ? null : Number(form.life), p_start: form.start,
            p_credit_account: form.account, p_criteria: form.criteria, p_note: form.note
          });
          toast.success('Development project split', { detail: `${money(Number(form.before || 0))} expensed to Research Expense, ${money(Number(form.cost))} capitalised` });
          setForm(null);
          await load();
          return;
        }
        await rpc('accounting', 'create_intangible', {
          p_name: form.name, p_kind: form.kind, p_cost: Number(form.cost), p_residual: Number(form.residual || 0),
          p_life_months: form.indefinite ? null : Number(form.life), p_start: form.start, p_credit_account: form.account,
          p_criteria: form.kind === 'development' ? form.criteria : null, p_note: form.note
        });
        toast.success(form.kind === 'development' && !allMet(form) ? 'Development costs expensed' : 'Intangible asset added',
          { detail: form.kind === 'development' && !allMet(form) ? 'IAS 38.57 not met, posted to Research Expense' : 'Posted to Intangible Assets' });
        setForm(null);
        await load();
      } catch (err: any) {
        setError(err.message);
      }
    });
  };

  const amortise = () => run(async () => {
    try {
      const n = await rpc<number>('accounting', 'run_amortisation', { p_through: through });
      toast.success(n ? `Posted ${n} month${n === 1 ? '' : 's'} of amortisation` : 'Amortisation is up to date');
      await load();
    } catch (err: any) {
      setError(err.message);
    }
  });

  const saveAction = async (event: FormEvent) => {
    event.preventDefault();
    if (!action) return;
    if (action.kind === 'dispose' && !(await confirmDialog(`Dispose of ${action.a.name}? This posts the gain or loss to your books.`))) return;
    return run(async () => {
      try {
        if (action.kind === 'test') {
          const loss = await rpc<number>('accounting', 'test_intangible', {
            p_id: action.a.id, p_date: action.date, p_recoverable: Number(action.amount), p_note: null });
          toast.success(Number(loss) > 0 ? `Impairment loss ${money(loss)} posted` : 'No impairment: recoverable amount covers the carrying amount');
        } else {
          const gain = await rpc<number>('accounting', 'dispose_intangible', {
            p_id: action.a.id, p_date: action.date, p_proceeds: Number(action.amount || 0), p_cash_account: Number(action.amount) > 0 ? action.cash : null });
          toast.success(`Disposed: ${Number(gain) >= 0 ? 'gain' : 'loss'} ${money(Math.abs(Number(gain)))}`);
        }
        setAction(null);
        await load();
      } catch (err: any) {
        setError(err.message);
      }
    });
  };

  const remove = (a: Intangible) => run(async () => {
    if (!(await confirmDialog(`Delete ${a.name}? This can't be undone.`))) return;
    try {
      await rpc('accounting', 'delete_intangible', { p_id: a.id });
      toast.success('Deleted');
      await load();
    } catch (err: any) {
      setError(err.message);
    }
  });

  if (!data) {
    return <div className="stack"><AccountingNav />{error ? <ErrorNotice title="Could not load this page" message={error} onRetry={() => { load(); }} /> : <SkeletonTable rows={4} columns={6} />}</div>;
  }

  const held = data.intangibles.filter((a) => a.status === 'active');
  const other = data.intangibles.filter((a) => a.status !== 'active');
  const due = held.reduce((s, a) => s + Number(a.months_due), 0);
  const testsDue = held.filter((a) => a.test_due);

  return (
    <div className="stack">
      <AccountingNav />
      <PageHead title="Intangible assets" line="IAS 38: software, licences, patents, brands and qualifying development costs. Finite-life assets are amortised straight-line; indefinite-life assets are tested for impairment every year.">
        <button className="primary" onClick={() => setForm({ name: '', kind: 'software', cost: '', residual: '0', indefinite: false, life: '36',
          start: today(), account: data.credit_accounts[0]?.id || '', note: '', criteria: {}, split: false, metDate: today(), before: '0' })}>Add</button>
      </PageHead>

      <ErrorNotice message={error} onRetry={() => { load(); }} />

      {(testsDue.length > 0 || due > 0) && (
        <div className={`card ${k.attention}`} role="note" aria-label="Needs attention">
          <strong>Needs attention</strong>
          <ul>
            {due > 0 && <li>{due} month{due === 1 ? '' : 's'} of amortisation not posted yet. Run amortisation below.</li>}
            {testsDue.length > 0 && <li>{testsDue.length} yearly impairment test{testsDue.length === 1 ? '' : 's'} due: {testsDue.map((a) => a.name).join(', ')}</li>}
          </ul>
        </div>
      )}

      <div className="card">
        <p>Cost <strong>{money(held.reduce((s, a) => s + Number(a.cost), 0))}</strong> · accumulated amortisation and impairment{' '}
          <strong>{money(held.reduce((s, a) => s + Number(a.amortised) + Number(a.impaired), 0))}</strong> · carrying amount{' '}
          <strong>{money(held.reduce((s, a) => s + Number(a.carrying), 0))}</strong></p>
        <div className="report-filters">
          <label>Amortise through<input type="date" max={today()} value={through} onChange={(e) => setThrough(e.target.value)} /></label>
          <button className="primary" disabled={busy} onClick={amortise}>Run amortisation{due ? ` (${due} due)` : ''}</button>
        </div>
      </div>

      {form && (
        <form className="card" onSubmit={create}>
          <h2>Add an intangible asset</h2>
          <div className="form-grid">
            <label>Name<input required maxLength={120} placeholder="ERP licence" value={form.name} onChange={(e) => setForm({ ...form, name: e.target.value })} /></label>
            <label>Kind
              <select value={form.kind} onChange={(e) => setForm({ ...form, kind: e.target.value })}>
                {Object.entries(KIND).map(([k, v]) => <option key={k} value={k}>{v}</option>)}
              </select>
            </label>
            <label>{form.kind === 'development' && allMet(form) && form.split ? 'Costs from the criteria date (capitalised)' : 'Cost'}<input required type="number" min="0.01" step="0.01" value={form.cost} onChange={(e) => setForm({ ...form, cost: e.target.value })} /></label>
            <label>Residual value<input type="number" min="0" step="0.01" value={form.residual} onChange={(e) => setForm({ ...form, residual: e.target.value })} /></label>
            <label>Useful life
              <select value={form.indefinite ? 'indefinite' : 'finite'} onChange={(e) => setForm({ ...form, indefinite: e.target.value === 'indefinite' })}>
                <option value="finite">Finite: amortise straight-line</option>
                <option value="indefinite">Indefinite: no amortisation, test yearly</option>
              </select>
            </label>
            {!form.indefinite && <label>Life in months<input required type="number" min="1" max="1200" step="1" value={form.life} onChange={(e) => setForm({ ...form, life: e.target.value })} /></label>}
            <label>Available for use from<input required type="date" max={today()} value={form.start} onChange={(e) => setForm({ ...form, start: e.target.value })} /></label>
            <label>Paid from
              <select required value={form.account} onChange={(e) => setForm({ ...form, account: e.target.value })}>
                {data.credit_accounts.map((a) => <option key={a.id} value={a.id}>{a.name}</option>)}
              </select>
            </label>
            <label>Note<input maxLength={500} value={form.note} onChange={(e) => setForm({ ...form, note: e.target.value })} /></label>
          </div>
          {form.kind === 'development' && (
            <div>
              <h3>IAS 38.57 capitalisation criteria</h3>
              {CRITERIA.map(([k, label]) => (
                <label key={k}><input type="checkbox" checked={!!form.criteria[k]}
                  onChange={(e) => setForm({ ...form, criteria: { ...form.criteria, [k]: e.target.checked } })} /> {label}</label>
              ))}
              {allMet(form) && (
                <div className="form-grid">
                  <label><span><input type="checkbox" checked={form.split} onChange={(e) => setForm({ ...form, split: e.target.checked })} /> The criteria were only met part-way through the project</span></label>
                  {form.split && <>
                    <label>Date all six criteria were met<input required type="date" max={form.start} value={form.metDate} onChange={(e) => setForm({ ...form, metDate: e.target.value })} /></label>
                    <label>Costs before that date (expensed)<input required type="number" min="0" step="0.01" value={form.before} onChange={(e) => setForm({ ...form, before: e.target.value })} /></label>
                  </>}
                </div>
              )}
              <p className="muted">{!allMet(form) ? 'Not all criteria are met: the cost is expensed to Research Expense.'
                : form.split ? 'IAS 38.65: only costs incurred from the date the criteria were met are capitalised; earlier costs stay in Research Expense and are not reinstated.'
                : 'All criteria met: the cost is capitalised as an intangible asset.'}</p>
            </div>
          )}
          <div className="form-actions">
            <button type="button" onClick={() => setForm(null)}>Cancel</button>
            <button className="primary" disabled={busy}>Save</button>
          </div>
        </form>
      )}

      {action && (
        <form className="card" onSubmit={saveAction}>
          <h2>{action.kind === 'test' ? 'Impairment test' : 'Dispose'}: {action.a.name}</h2>
          <p className="muted">Carrying amount {money(action.a.carrying)}{action.kind === 'test' ? ' (before amortisation up to the test date)' : ''}</p>
          <div className="form-grid">
            <label>{action.kind === 'test' ? 'Recoverable amount' : 'Proceeds'}
              <input required={action.kind === 'test'} type="number" min="0" step="0.01" value={action.amount} onChange={(e) => setAction({ ...action, amount: e.target.value })} /></label>
            <label>Date<input required type="date" max={today()} value={action.date} onChange={(e) => setAction({ ...action, date: e.target.value })} /></label>
            {action.kind === 'dispose' && Number(action.amount) > 0 && (
              <label>Received into
                <select required value={action.cash} onChange={(e) => setAction({ ...action, cash: e.target.value })}>
                  {data.cash_accounts.map((a) => <option key={a.id} value={a.id}>{a.name}</option>)}
                </select>
              </label>
            )}
          </div>
          <p className="muted">{action.kind === 'test'
            ? 'Recoverable amount is the higher of fair value less costs of disposal and value in use. Any shortfall is posted to Impairment Losses.'
            : 'Amortisation is brought up to the disposal date first; the gain or loss goes to Gain or Loss on Disposal.'}</p>
          <div className="form-actions">
            <button type="button" onClick={() => setAction(null)}>Cancel</button>
            <button className="primary" disabled={busy}>Post</button>
          </div>
        </form>
      )}

      <div className="card table-wrap" aria-live="polite">
        <h2>Register</h2>
        {held.length === 0 ? (
          <EmptyState compact icon="money" title="No intangible assets" line="Software, licences, patents and capitalised development costs show here." />
        ) : (
          <table className={k.collapse}>
            <thead><tr><th>Asset</th><th className={k.lo}>Life</th><th className="num">Cost</th><th className={`num ${k.lo}`}>Amortised</th><th className={`num ${k.lo}`}>Impaired</th><th className="num">Carrying</th><th /></tr></thead>
            <tbody>{held.map((a) => (
              <tr key={a.id}>
                <td><strong>{a.name}</strong> <span className="muted">{KIND[a.kind]}</span>
                  {a.criteria_met_date && <div className="muted">Criteria met {formatDate(a.criteria_met_date)}{Number(a.expensed_cost) > 0 ? ` · ${money(a.expensed_cost)} expensed before` : ''}</div>}
                  <div className="muted">From {formatDate(a.start_date)}{a.test_due ? ' · impairment test due' : a.last_tested ? ` · tested ${formatDate(a.last_tested)}` : ''}</div></td>
                <td className={k.lo}>{a.life_months ? <>{a.life_months} months<div className="muted">to {formatDate(a.end_date!)} · {a.months_posted}/{a.life_months} posted</div></> : 'Indefinite'}</td>
                <td className="num">{money(a.cost)}</td>
                <td className={`num ${k.lo}`}>{money(a.amortised)}</td>
                <td className={`num ${k.lo}`}>{money(a.impaired)}</td>
                <td className="num"><strong>{money(a.carrying)}</strong></td>
                <td className="num">
                  <button type="button" className="ghost small" onClick={() => setAction({ a, kind: 'test', amount: '', date: today(), cash: '' })}>Test</button>
                  <button type="button" className="ghost small" onClick={() => setAction({ a, kind: 'dispose', amount: '0', date: today(), cash: data.cash_accounts[0]?.id || '' })}>Dispose</button>
                  {Number(a.amortised) === 0 && Number(a.impaired) === 0 && <button type="button" className="ghost small" disabled={busy} onClick={() => remove(a)}>Delete</button>}
                </td>
              </tr>
            ))}</tbody>
          </table>
        )}
      </div>

      {other.length > 0 && (
        <div className="card table-wrap">
          <h2>Disposed and expensed</h2>
          <table>
            <thead><tr><th>Item</th><th>Status</th><th className="num">Cost</th><th className="num">Proceeds</th></tr></thead>
            <tbody>{other.map((a) => (
              <tr key={a.id} className="muted">
                <td>{a.name} <span className="muted">{KIND[a.kind]}</span></td>
                <td>{a.status === 'disposed' ? `Disposed ${formatDate(a.disposed_on!)}` : 'Expensed (IAS 38.57 not met)'}</td>
                <td className="num">{money(a.cost)}</td>
                <td className="num">{a.proceeds != null ? money(a.proceeds) : '—'}</td>
              </tr>
            ))}</tbody>
          </table>
        </div>
      )}
    </div>
  );
}
