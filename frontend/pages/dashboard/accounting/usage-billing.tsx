import { type FormEvent, useState } from 'react';
import { PageHead } from '@/components/AccountingKit';
import AccountingNav from '@/components/AccountingNav';
import AppShell from '@/components/AppShell';
import ErrorNotice from '@/components/ErrorNotice';
import EmptyState from '@/components/EmptyState';
import { toast } from '@/components/Toast';
import { api, money, today } from '@/lib/api';
import useSubmit from '@/lib/useSubmit';

// Two calculators: what to bill for metered use (with price steps), and what a mid-month plan
// change costs. Nothing is saved; these only work out the numbers.
const BASE = '/api/accounting/billing-usage';

type Tier = { from_quantity: string; unit_price: string };
type ChargeResult = { mode: string; quantity: number; amount: number };
type ProrateResult = { cycleDays: number; usedDays: number; remainingDays: number; usedOld: number; credit: number; charge: number; net: number; periodTotal: number };

const MODES: [string, string, string][] = [
  ['flat', 'One price for every unit', 'Every unit costs the same.'],
  ['graduated', 'Price steps, each unit at its step', 'The first units are billed at the first price, the next at the next price, and so on.'],
  ['volume', 'Price steps, all units at the reached step', 'Once usage reaches a step, every unit is billed at that step’s price.']
];

export default function UsageBilling() {
  return <AppShell><UsageBillingApp /></AppShell>;
}

function UsageBillingApp() {
  return (
    <div className="stack">
      <AccountingNav />
      <PageHead title="Usage billing" line="Work out what to charge for metered use, and what a customer owes when they change plan part-way through a month." />
      <ChargeCalculator />
      <ProrateCalculator />
    </div>
  );
}

function ChargeCalculator() {
  const [mode, setMode] = useState('graduated');
  const [quantity, setQuantity] = useState('');
  const [flatPrice, setFlatPrice] = useState('');
  const [tiers, setTiers] = useState<Tier[]>([{ from_quantity: '0', unit_price: '' }, { from_quantity: '1000', unit_price: '' }]);
  const [result, setResult] = useState<ChargeResult | null>(null);
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();

  const setTier = (i: number, field: keyof Tier, value: string) => setTiers(tiers.map((t, j) => (j === i ? { ...t, [field]: value } : t)));

  const checkTiers = () => run(async () => {
    try {
      await api.post(`${BASE}/validate-tiers`, { tiers });
      setError('');
      toast.success('Price steps look right');
    } catch (err: any) {
      setError(err.message);
    }
  });

  const calculate = (event: FormEvent) => {
    event.preventDefault();
    run(async () => {
      try {
        const body = mode === 'flat' ? { mode, quantity, flat_price: flatPrice } : { mode, quantity, tiers };
        setResult(await api.post(`${BASE}/charge`, body));
        setError('');
      } catch (err: any) {
        setResult(null);
        setError(err.message);
      }
    });
  };

  return (
    <form className="card" onSubmit={calculate}>
      <h2>Charge for usage</h2>
      {error && <ErrorNotice message={error} />}
      <div className="report-filters">
        <label>How to price<select value={mode} onChange={(e) => setMode(e.target.value)}>
          {MODES.map(([v, l]) => <option key={v} value={v}>{l}</option>)}</select></label>
        <label>Units used<input type="number" min="0" step="any" required value={quantity} onChange={(e) => setQuantity(e.target.value)} /></label>
        {mode === 'flat' && <label>Price per unit<input type="number" min="0" step="any" required value={flatPrice} onChange={(e) => setFlatPrice(e.target.value)} /></label>}
      </div>
      <p className="muted">{MODES.find(([v]) => v === mode)?.[2]}</p>

      {mode !== 'flat' && (
        <>
          <h3>Price steps</h3>
          <p className="muted">The first step must start at 0. Each step applies from its starting unit until the next step begins.</p>
          {tiers.map((t, i) => (
            <div className="report-filters" key={i}>
              <label>From unit<input type="number" min="0" step="any" required value={t.from_quantity} onChange={(e) => setTier(i, 'from_quantity', e.target.value)} /></label>
              <label>Price per unit<input type="number" min="0" step="any" required value={t.unit_price} onChange={(e) => setTier(i, 'unit_price', e.target.value)} /></label>
              {tiers.length > 1 && <button type="button" className="link" onClick={() => setTiers(tiers.filter((_, j) => j !== i))}>Remove</button>}
            </div>
          ))}
          <div className="form-actions">
            <button type="button" className="link" onClick={() => setTiers([...tiers, { from_quantity: '', unit_price: '' }])}>Add step</button>
            <button type="button" disabled={busy} onClick={checkTiers}>Check steps</button>
          </div>
        </>
      )}

      <div className="form-actions"><button className="primary" disabled={busy}>Work it out</button></div>

      <div aria-live="polite">
        {result ? (
          <div className="card">
            <h3>Amount to charge</h3>
            <p style={{ fontSize: 28, fontWeight: 650, margin: 0 }}>{money(result.amount)}</p>
            <p className="muted">{result.quantity} units, {MODES.find(([v]) => v === result.mode)?.[1].toLowerCase()}.</p>
          </div>
        ) : <EmptyState compact icon="calculator" title="No result yet" line="Fill in the usage and press “Work it out”." />}
      </div>
    </form>
  );
}

function ProrateCalculator() {
  const month = today().slice(0, 7);
  const [form, setForm] = useState({ period_start: `${month}-01`, period_end: '', change_date: today(), old_amount: '', new_amount: '' });
  const [result, setResult] = useState<ProrateResult | null>(null);
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  const set = (field: string, value: string) => setForm({ ...form, [field]: value });

  const calculate = (event: FormEvent) => {
    event.preventDefault();
    run(async () => {
      try {
        setResult(await api.post(`${BASE}/prorate`, form));
        setError('');
      } catch (err: any) {
        setResult(null);
        setError(err.message);
      }
    });
  };

  return (
    <form className="card" onSubmit={calculate}>
      <h2>Plan change part-way through</h2>
      <p className="muted">The customer gets credit for the unused days on the old plan and pays for the same days on the new one. The billing period ends on the day the next one starts.</p>
      {error && <ErrorNotice message={error} />}
      <div className="report-filters">
        <label>Period starts<input type="date" required value={form.period_start} onChange={(e) => set('period_start', e.target.value)} /></label>
        <label>Next period starts<input type="date" required value={form.period_end} onChange={(e) => set('period_end', e.target.value)} /></label>
        <label>Plan changed on<input type="date" required value={form.change_date} onChange={(e) => set('change_date', e.target.value)} /></label>
        <label>Old plan price<input type="number" min="0" step="0.01" required value={form.old_amount} onChange={(e) => set('old_amount', e.target.value)} /></label>
        <label>New plan price<input type="number" min="0" step="0.01" required value={form.new_amount} onChange={(e) => set('new_amount', e.target.value)} /></label>
      </div>
      <div className="form-actions"><button className="primary" disabled={busy}>Work it out</button></div>

      <div aria-live="polite">
        {result ? (
          <div className="card">
            <h3>{result.net >= 0 ? `Extra to charge: ${money(result.net)}` : `To refund or credit: ${money(-result.net)}`}</h3>
            <table>
              <tbody>
                <tr><td>Days in period</td><td>{result.cycleDays}</td></tr>
                <tr><td>Days on old plan</td><td>{result.usedDays}</td></tr>
                <tr><td>Days on new plan</td><td>{result.remainingDays}</td></tr>
                <tr><td>Used on old plan</td><td>{money(result.usedOld)}</td></tr>
                <tr><td>Credit for unused old plan</td><td>−{money(result.credit)}</td></tr>
                <tr><td>Charge for new plan</td><td>{money(result.charge)}</td></tr>
                <tr><td><strong>Total for this period</strong></td><td><strong>{money(result.periodTotal)}</strong></td></tr>
              </tbody>
            </table>
          </div>
        ) : <EmptyState compact icon="calculator" title="No result yet" line="Enter the dates and both prices." />}
      </div>
    </form>
  );
}
