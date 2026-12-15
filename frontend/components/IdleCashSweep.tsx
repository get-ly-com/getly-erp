import NewTag from '@/components/NewTag';
import { FormEvent, useCallback, useEffect, useState } from 'react';
import { toast } from '@/components/Toast';
import { rpc } from '@/lib/db';
import { money } from '@/lib/treasury';
import useSubmit from '@/lib/useSubmit';

// Idle cash sweep (migration 6060): cash above what the next 13 weeks need, which accounts hold it and what it could earn on
// deposit. Owners, admins and accountants only; for anyone else, or before 6060 is applied, nothing is drawn.
// marketRate is today's US 3-month Treasury yield from the Treasury market feed (the server only uses it for USD companies).

type Account = { code: string; name: string; kind: 'current' | 'earning' | 'till'; balance: number; idle_here: number };
type Sweep = {
  currency: string; status: 'idle' | 'none' | 'no_forecast'; sentence: string; idle: number; moveable: number; opening_cash: number;
  lowest: { amount: number | null; start: string | null };
  buffer: { amount: number; basis: 'fixed_costs' | 'min_cash' | 'none'; fixed_monthly: number; months: number; months_source: 'saved' | 'default' };
  tax_owed: number; dividends_payable: number;
  rate: { percent: number; source: 'saved' | 'market' | 'default'; default: number };
  interest: { yearly: number; monthly: number };
  accounts: Account[]; notes: string[];
  debt_alternative: { name: string; rate: number; yearly_interest: number } | null;
};

const KIND_LABEL: Record<Account['kind'], string> = { current: 'Can be moved', earning: 'Already earns interest', till: 'Till or petty cash' };
const RATE_LABEL: Record<Sweep['rate']['source'], string> = { saved: 'Your rate', market: 'Today’s US 3-month Treasury yield', default: 'Assumed rate' };

export default function IdleCashSweep({ tenant, marketRate, sofr }: { tenant: string; marketRate: number | null; sofr: number | null }) {
  const [r, setR] = useState<Sweep | null>(null);
  const [editing, setEditing] = useState(false);
  const [rate, setRate] = useState('');
  const [months, setMonths] = useState('');
  const { busy, run } = useSubmit();

  const load = useCallback(() => {
    let live = true;
    rpc<Sweep>('analytics', 'idle_cash_sweep', { p_market_rate: marketRate, p_sofr: sofr }).then((d) => live && setR(d)).catch(() => live && setR(null));
    return () => { live = false; };
  }, [marketRate, sofr]);

  useEffect(() => { setR(null); return load(); }, [tenant, load]);

  if (!r || r.status === 'no_forecast') return null;
  const m = (v: number | null | undefined) => money(Number(v) || 0, r.currency);

  const startEdit = () => {
    setRate(r.rate.source === 'saved' ? String(r.rate.percent) : '');
    setMonths(r.buffer.months_source === 'saved' ? String(r.buffer.months) : '');
    setEditing(true);
  };
  const save = (e: FormEvent) => {
    e.preventDefault();
    run(async () => {
      try {
        await rpc('analytics', 'idle_cash_set', {
          p_rate: rate.trim() === '' ? null : Number(rate),
          p_buffer_months: months.trim() === '' ? null : Number(months)
        });
        toast.success('Saved', { detail: 'The idle cash figure now uses your rate and buffer.' });
        setEditing(false);
        load();
      } catch (err: any) { toast.error('Not saved', { detail: err.message }); }
    });
  };

  const bufferLabel = r.buffer.basis === 'min_cash' ? 'Minimum cash (Finance)' : `Safety buffer (${r.buffer.months} ${r.buffer.months === 1 ? 'month' : 'months'} of fixed costs)`;
  const idle = r.status === 'idle';

  return (
    <section className="card stack" id="idle-cash" aria-label="Idle cash sweep">
      <span><NewTag /><span className="muted">Idle cash sweep</span></span>
      <strong style={{ fontSize: 28 }}>{idle ? m(r.idle) : 'None idle'}</strong>
      <p style={{ margin: 0 }}>{r.sentence}</p>
      <table className="table small" aria-label="How idle cash is worked out">
        <tbody>
          <tr><td>Lowest cash in the next 13 weeks{r.lowest.start ? ` (week of ${r.lowest.start})` : ''}</td><td className="num">{m(r.lowest.amount ?? 0)}</td></tr>
          <tr><td>{bufferLabel}</td><td className="num">- {m(r.buffer.amount)}</td></tr>
          <tr><td>Tax owed</td><td className="num">- {m(r.tax_owed)}</td></tr>
          <tr><td>Dividends declared, not paid</td><td className="num">- {m(r.dividends_payable)}</td></tr>
          <tr><td><strong>Idle cash</strong></td><td className="num"><strong>{m(r.idle)}</strong></td></tr>
        </tbody>
      </table>
      {idle && (
        <>
          <p style={{ margin: 0 }}>
            On deposit at {Number(r.rate.percent)}% a year ({RATE_LABEL[r.rate.source].toLowerCase()}), {m(r.moveable)} could earn about{' '}
            <strong>{m(r.interest.yearly)} a year</strong> ({m(r.interest.monthly)} a month), before tax.
          </p>
          {!!r.accounts.length && (
            <table className="table small" aria-label="Accounts that hold the cash">
              <thead><tr><th>Account</th><th>Type</th><th className="num">Balance</th><th className="num">Idle here</th></tr></thead>
              <tbody>
                {r.accounts.map((a) => (
                  <tr key={a.code}><td>{a.name}</td><td>{KIND_LABEL[a.kind]}</td><td className="num">{m(a.balance)}</td><td className="num">{a.idle_here > 0 ? m(a.idle_here) : '-'}</td></tr>
                ))}
              </tbody>
            </table>
          )}
          {r.debt_alternative && (
            <p style={{ margin: 0 }}>
              You owe {r.debt_alternative.name} at {r.debt_alternative.rate}%. Using the idle cash to pay it down would save about {m(r.debt_alternative.yearly_interest)} a year, more than a deposit.
            </p>
          )}
        </>
      )}
      {r.notes.map((n) => <p key={n} className="muted" style={{ margin: 0 }}>{n}</p>)}
      {!editing && <button className="small" onClick={startEdit} style={{ alignSelf: 'flex-start' }}>Change deposit rate or buffer</button>}
      {editing && (
        <form onSubmit={save} className="stack">
          <div className="form-grid">
            <label>Deposit rate, % a year (empty uses {r.rate.default}%)
              <input type="number" min="0" max="50" step="0.01" inputMode="decimal" value={rate} onChange={(e) => setRate(e.target.value)} />
            </label>
            <label>Buffer, months of fixed costs (empty uses 1)
              <input type="number" min="0" max="12" step="0.5" inputMode="decimal" value={months} onChange={(e) => setMonths(e.target.value)} />
            </label>
          </div>
          <div className="form-actions">
            <button className="primary" disabled={busy}>Save</button>
            <button type="button" onClick={() => setEditing(false)}>Cancel</button>
          </div>
        </form>
      )}
    </section>
  );
}
