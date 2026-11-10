import { FormEvent, useState } from 'react';
import AppShell from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
import { SkeletonTable } from '@/components/Skeleton';
import SpendNav from '@/components/SpendNav';
import { toast } from '@/components/Toast';
import { money, today } from '@/lib/api';
import { rpc } from '@/lib/db';
import { Card, useSpend } from '@/lib/spend';
import useSubmit from '@/lib/useSubmit';

export default function Spend() {
  return <AppShell><Cards /></AppShell>;
}

const BLANK = { id: '', employee_id: '', name: '', last4: '', network: 'visa', card_limit: '' };

function Cards() {
  const { data, error, setError, load } = useSpend();
  const [form, setForm] = useState<typeof BLANK | null>(null);
  const [paying, setPaying] = useState<Card | null>(null);
  const [pay, setPay] = useState({ amount: '', date: today(), from: '', note: '' });
  const { busy, run } = useSubmit();

  const save = (event: FormEvent) => {
    event.preventDefault();
    if (!form) return;
    return run(async () => {
      try {
        await rpc('spend', 'save_card', {
          p_card: form.id || null, p_employee: form.employee_id || null, p_name: form.name, p_last4: form.last4,
          p_network: form.network, p_limit: form.card_limit ? Number(form.card_limit) : null, p_active: true
        });
        toast.success(form.id ? 'Card updated' : 'Card added');
        setForm(null);
        await load();
      } catch (err: any) {
        setError(err.message);
      }
    });
  };

  const setActive = (card: Card, active: boolean) => run(async () => {
    try {
      await rpc('spend', 'save_card', {
        p_card: card.id, p_employee: card.employee_id, p_name: card.name, p_last4: card.last4,
        p_network: card.network, p_limit: card.card_limit, p_active: active
      });
      toast.success(active ? 'Card turned on' : 'Card turned off');
      await load();
    } catch (err: any) {
      setError(err.message);
    }
  });

  const payCard = (event: FormEvent) => {
    event.preventDefault();
    if (!paying) return;
    return run(async () => {
      try {
        await rpc('spend', 'pay_card', {
          p_card: paying.id, p_amount: Number(pay.amount), p_date: pay.date, p_from: pay.from, p_note: pay.note
        });
        toast.success('Card payment recorded', { detail: `${money(Number(pay.amount))} paid towards ${paying.name}` });
        setPaying(null);
        await load();
      } catch (err: any) {
        setError(err.message);
      }
    });
  };

  if (!data) {
    return <div className="stack"><SpendNav />{error ? <p className="error">{error}</p> : <SkeletonTable rows={3} columns={5} />}</div>;
  }

  return (
    <div className="stack">
      <SpendNav />
      <div className="page-head">
        <div>
          <h1>Company cards</h1>
          <p className="muted">Each card's spending posts to its card account when you review it. Paying the bill clears the balance.</p>
        </div>
        <button className="primary" onClick={() => setForm({ ...BLANK, employee_id: data.employees[0]?.id || '' })}>Add card</button>
      </div>

      {error && <p className="error">{error}</p>}

      {form && (
        <form className="card" onSubmit={save}>
          <h2>{form.id ? 'Edit card' : 'Add a card'}</h2>
          {data.employees.length === 0 ? (
            <p className="muted">Add the employee who holds the card in HR first.</p>
          ) : (
            <div className="form-grid">
              <label>Card holder
                <select required value={form.employee_id} onChange={(e) => setForm({ ...form, employee_id: e.target.value })}>
                  {data.employees.map((e) => <option key={e.id} value={e.id}>{e.name}</option>)}
                </select>
              </label>
              <label>Name<input required maxLength={60} placeholder="Sales team Visa" value={form.name} onChange={(e) => setForm({ ...form, name: e.target.value })} /></label>
              <label>Last 4 digits<input required inputMode="numeric" pattern="[0-9]{4}" maxLength={4} value={form.last4} onChange={(e) => setForm({ ...form, last4: e.target.value.replace(/\D/g, '') })} /></label>
              <label>Network
                <select value={form.network} onChange={(e) => setForm({ ...form, network: e.target.value })}>
                  <option value="visa">Visa</option><option value="mastercard">Mastercard</option><option value="amex">Amex</option><option value="other">Other</option>
                </select>
              </label>
              <label>Limit (optional)<input type="number" min="1" step="any" value={form.card_limit} onChange={(e) => setForm({ ...form, card_limit: e.target.value })} /></label>
            </div>
          )}
          <div className="form-actions">
            <button type="button" onClick={() => setForm(null)}>Cancel</button>
            <button className="primary" disabled={busy || data.employees.length === 0}>Save card</button>
          </div>
        </form>
      )}

      {paying && (
        <form className="card" onSubmit={payCard}>
          <h2>Pay {paying.name} ••{paying.last4}</h2>
          <p className="muted">Balance owed: {money(paying.posted - paying.paid)}</p>
          <div className="form-grid">
            <label>Amount<input required type="number" min="0.01" step="0.01" value={pay.amount} onChange={(e) => setPay({ ...pay, amount: e.target.value })} /></label>
            <label>Date<input required type="date" max={today()} value={pay.date} onChange={(e) => setPay({ ...pay, date: e.target.value })} /></label>
            <label>Paid from
              <select required value={pay.from} onChange={(e) => setPay({ ...pay, from: e.target.value })}>
                <option value="">Choose an account</option>
                {data.cash_accounts.map((a) => <option key={a.id} value={a.id}>{a.name}</option>)}
              </select>
            </label>
            <label>Note<input maxLength={300} value={pay.note} onChange={(e) => setPay({ ...pay, note: e.target.value })} /></label>
          </div>
          <div className="form-actions">
            <button type="button" onClick={() => setPaying(null)}>Cancel</button>
            <button className="primary" disabled={busy}>Record payment</button>
          </div>
        </form>
      )}

      <div className="card table-wrap">
        {data.cards.length === 0 ? (
          <EmptyState compact icon="money" title="No company cards yet" line="Add a card, then import its statement on Transactions." />
        ) : (
          <table>
            <thead><tr><th>Card</th><th>Holder</th><th className="num">To review</th><th className="num">Balance owed</th><th className="num">Limit</th><th /></tr></thead>
            <tbody>
              {data.cards.map((c) => (
                <tr key={c.id} className={c.is_active ? '' : 'muted'}>
                  <td>{c.name} <span className="muted">{c.network} ••{c.last4}</span>{!c.is_active && ' (off)'}</td>
                  <td>{c.holder}</td>
                  <td className="num">{c.to_review}</td>
                  <td className="num">{money(c.posted - c.paid)}</td>
                  <td className="num">{c.card_limit ? money(c.card_limit) : '—'}</td>
                  <td className="num">
                    <button type="button" className="ghost small" onClick={() => { setPaying(c); setPay({ amount: String(Math.max(c.posted - c.paid, 0) || ''), date: today(), from: data.cash_accounts[0]?.id || '', note: '' }); }}>Pay</button>
                    <button type="button" className="ghost small" onClick={() => setForm({ id: c.id, employee_id: c.employee_id, name: c.name, last4: c.last4, network: c.network, card_limit: c.card_limit ? String(c.card_limit) : '' })}>Edit</button>
                    <button type="button" className="ghost small" disabled={busy} onClick={() => setActive(c, !c.is_active)}>{c.is_active ? 'Turn off' : 'Turn on'}</button>
                  </td>
                </tr>
              ))}
            </tbody>
          </table>
        )}
      </div>
    </div>
  );
}
