import NewTag from '@/components/NewTag';
import { useEffect, useMemo, useState } from 'react';
import Modal from '@/components/Modal';
import { toast } from '@/components/Toast';
import { formatDate, money } from '@/lib/api';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';

// Payment plans (migration 5900): offer a customer an instalment plan on overdue invoices, then see each
// instalment as kept, late or broken as their payments arrive. A broken instalment is flagged here and the
// owners are notified. Renders nothing when the plan functions are not there, so the page stays as it was.

type Item = { seq: number; due_date: string; amount: number; paid: number; status: 'open' | 'kept' | 'late' | 'broken'; settled_on: string | null };
type Plan = {
  id: string; customer_id: string; customer: string; status: 'active' | 'kept' | 'broken' | 'cancelled'; total: number; paid: number;
  grace_days: number; note: string | null; invoices: string[]; items: Item[];
};
type Listing = { currency: string; can_manage: boolean; broken_items: number; plans: Plan[] };
type ChaseInvoice = { id: string; invoice_number: string; due_date: string; base_balance: number; days: number; disputed: boolean };
type ChaseRow = { customer_id: string; name: string; invoices: ChaseInvoice[] };

const ITEM_LABEL: Record<Item['status'], string> = { open: 'Waiting', kept: 'Kept', late: 'Paid late', broken: 'Broken' };
const PLAN_LABEL: Record<Plan['status'], string> = { active: 'On track', kept: 'Kept', broken: 'Broken', cancelled: 'Cancelled' };
const MAX_INSTALMENTS = 24;

const toIso = (d: Date) => `${d.getFullYear()}-${String(d.getMonth() + 1).padStart(2, '0')}-${String(d.getDate()).padStart(2, '0')}`;
const addDays = (iso: string, n: number) => { const d = new Date(`${iso}T00:00:00`); d.setDate(d.getDate() + n); return toIso(d); };

// Equal instalments in cents; the first ones take any leftover cent
export function splitEvenly(total: number, count: number): number[] {
  const cents = Math.round(total * 100);
  const base = Math.floor(cents / count);
  const extra = cents - base * count;
  return Array.from({ length: count }, (_, i) => (base + (i < extra ? 1 : 0)) / 100);
}

export default function PaymentPlans({ rows }: { rows: ChaseRow[] }) {
  const [data, setData] = useState<Listing | null>(null);
  const [offering, setOffering] = useState(false);
  const busy = useSubmit();

  const load = () => rpc<Listing>('accounting', 'pp_list').then(setData).catch(() => setData(null));
  useEffect(() => { load(); }, []);

  if (!data) return null;
  const cur = data.currency;
  if (!data.plans.length && !data.can_manage) return null;

  const cancel = (p: Plan) => {
    if (!window.confirm(`Cancel the payment plan for ${p.customer}? Normal chasing resumes.`)) return;
    busy.run(async () => {
      try { await rpc('accounting', 'pp_cancel', { p_plan: p.id }); toast.success('Plan cancelled'); await load(); }
      catch (e: any) { toast.error(e.message); }
    });
  };

  return (
    <section className="card stack" id="payment-plans" aria-label="Payment plans">
      <div style={{ display: 'flex', justifyContent: 'space-between', alignItems: 'center', gap: 8 }}>
        <strong>Payment plans</strong>
        {data.can_manage && <button onClick={() => setOffering(true)} disabled={!rows.length}>Offer a plan</button>}
      </div>
      {data.broken_items > 0 && (
        <p role="alert" style={{ margin: 0, color: 'var(--danger, #b42318)' }}>
          {data.broken_items} instalment{data.broken_items === 1 ? ' is' : 's are'} past the date and unpaid. Follow up today.
        </p>
      )}
      {!data.plans.length && <p className="muted" style={{ margin: 0 }}>No payment plans yet. Offer one to a customer who cannot pay an overdue invoice in one go.</p>}
      {data.plans.map((p) => (
        <div key={p.id} className="stack" style={{ borderTop: '1px solid var(--border, #e4e7ec)', paddingTop: 8 }}>
          <div style={{ display: 'flex', justifyContent: 'space-between', gap: 8, flexWrap: 'wrap' }}>
            <span><strong>{p.customer}</strong> <span><NewTag /><span className="muted">{p.invoices.join(', ')}</span></span></span>
            <span style={{ color: p.status === 'broken' ? 'var(--danger, #b42318)' : undefined }}>
              {PLAN_LABEL[p.status]} · {money(p.paid, cur)} of {money(p.total, cur)}
            </span>
          </div>
          <ul style={{ margin: 0, paddingLeft: 18 }}>
            {p.items.map((i) => (
              <li key={i.seq} style={{ color: i.status === 'broken' ? 'var(--danger, #b42318)' : undefined }}>
                {formatDate(i.due_date)}: {money(i.amount, cur)} · {ITEM_LABEL[i.status]}
                {i.status === 'open' && i.paid > 0 ? ` (${money(i.paid, cur)} received)` : ''}
                {i.settled_on && i.status !== 'open' ? ` (${formatDate(i.settled_on)})` : ''}
              </li>
            ))}
          </ul>
          {data.can_manage && (p.status === 'active' || p.status === 'broken') && (
            <div><button className="small" disabled={busy.busy} onClick={() => cancel(p)}>Cancel plan</button></div>
          )}
        </div>
      ))}
      {offering && <OfferModal rows={rows} currency={cur} onClose={() => setOffering(false)} onDone={() => { setOffering(false); load(); }} />}
    </section>
  );
}

function OfferModal({ rows, currency, onClose, onDone }: { rows: ChaseRow[]; currency: string; onClose: () => void; onDone: () => void }) {
  const todayIso = toIso(new Date());
  const [customerId, setCustomerId] = useState(rows[0]?.customer_id || '');
  const [picked, setPicked] = useState<string[]>([]);
  const [count, setCount] = useState(3);
  const [first, setFirst] = useState(addDays(todayIso, 14));
  const [every, setEvery] = useState(30);
  const [grace, setGrace] = useState(2);
  const [note, setNote] = useState('');
  const [amounts, setAmounts] = useState<number[] | null>(null);
  const busy = useSubmit();

  const row = rows.find((r) => r.customer_id === customerId);
  const invoices = useMemo(() => (row?.invoices || []).filter((i) => i.days > 0 && !i.disputed), [row]);
  useEffect(() => { setPicked(invoices.map((i) => i.id)); setAmounts(null); }, [customerId]); // eslint-disable-line react-hooks/exhaustive-deps

  const owed = invoices.filter((i) => picked.includes(i.id)).reduce((s, i) => s + Number(i.base_balance || 0), 0);
  const n = Math.min(MAX_INSTALMENTS, Math.max(1, Math.floor(count) || 1));
  const shown = amounts && amounts.length === n ? amounts : splitEvenly(owed, n);
  const dates = shown.map((_, i) => addDays(first, i * Math.max(1, every)));
  const sum = Math.round(shown.reduce((s, a) => s + a, 0) * 100) / 100;
  const problem = !picked.length ? 'Pick at least one invoice.'
    : shown.some((a) => !(a > 0)) ? 'Every instalment needs an amount above zero.'
    : sum > owed + 0.01 ? `The instalments add up to ${money(sum, currency)}, more than the ${money(owed, currency)} owed.`
    : first < todayIso ? 'The first date cannot be in the past.' : '';

  const save = () => busy.run(async () => {
    try {
      await rpc('accounting', 'pp_create', {
        p_customer: customerId, p_invoice_ids: picked,
        p_items: shown.map((a, i) => ({ due_date: dates[i], amount: a })), p_grace: grace, p_note: note || null,
      });
      toast.success('Payment plan saved');
      onDone();
    } catch (e: any) { toast.error(e.message); }
  });

  return (
    <Modal title="Offer a payment plan" onClose={onClose} wide>
      <div className="form-group">
        <label htmlFor="pp-customer">Customer</label>
        <select id="pp-customer" value={customerId} onChange={(e) => setCustomerId(e.target.value)}>
          {rows.map((r) => <option key={r.customer_id} value={r.customer_id}>{r.name}</option>)}
        </select>
      </div>
      <div className="form-group">
        <label>Overdue invoices in the plan</label>
        {!invoices.length && <p className="muted">No overdue, undisputed invoices for this customer.</p>}
        {invoices.map((i) => (
          <label key={i.id} style={{ display: 'block' }}>
            <input type="checkbox" checked={picked.includes(i.id)}
              onChange={(e) => { setAmounts(null); setPicked((p) => e.target.checked ? [...p, i.id] : p.filter((x) => x !== i.id)); }} />
            {' '}{i.invoice_number} · {money(i.base_balance, currency)} · {i.days} days late
          </label>
        ))}
      </div>
      <div style={{ display: 'flex', gap: 12, flexWrap: 'wrap' }}>
        <div className="form-group"><label htmlFor="pp-count">Instalments</label>
          <input id="pp-count" type="number" min={1} max={MAX_INSTALMENTS} value={count} onChange={(e) => { setAmounts(null); setCount(Number(e.target.value)); }} /></div>
        <div className="form-group"><label htmlFor="pp-first">First date</label>
          <input id="pp-first" type="date" min={todayIso} value={first} onChange={(e) => setFirst(e.target.value)} /></div>
        <div className="form-group"><label htmlFor="pp-every">Days between</label>
          <input id="pp-every" type="number" min={1} value={every} onChange={(e) => setEvery(Number(e.target.value))} /></div>
        <div className="form-group"><label htmlFor="pp-grace">Grace days before it counts as broken</label>
          <input id="pp-grace" type="number" min={0} max={30} value={grace} onChange={(e) => setGrace(Number(e.target.value))} /></div>
      </div>
      <div className="form-group">
        <label>Schedule (you can change the amounts)</label>
        {shown.map((a, i) => (
          <div key={i} style={{ display: 'flex', gap: 8, alignItems: 'center', marginBottom: 4 }}>
            <span style={{ minWidth: 100 }}>{formatDate(dates[i])}</span>
            <input aria-label={`Instalment ${i + 1} amount`} type="number" step="0.01" min={0} value={a}
              onChange={(e) => { const next = [...shown]; next[i] = Number(e.target.value); setAmounts(next); }} />
          </div>
        ))}
        <p className="muted">Total {money(sum, currency)} of {money(owed, currency)} owed.</p>
      </div>
      <div className="form-group"><label htmlFor="pp-note">Note (optional)</label>
        <input id="pp-note" maxLength={1000} value={note} onChange={(e) => setNote(e.target.value)} /></div>
      {problem && <p role="alert" style={{ color: 'var(--danger, #b42318)' }}>{problem}</p>}
      <div style={{ display: 'flex', gap: '0.5rem', marginTop: '1rem' }}>
        <button className="primary" disabled={busy.busy || !!problem} onClick={save}>Save plan</button>
        <button className="secondary" onClick={onClose}>Cancel</button>
      </div>
    </Modal>
  );
}
