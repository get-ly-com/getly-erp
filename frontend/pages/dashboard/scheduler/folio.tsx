import { FormEvent, useEffect, useState } from 'react';
import Link from 'next/link';
import { useRouter } from 'next/router';
import AppShell, { useAccount } from '@/components/AppShell';
import Icon from '@/components/Icon';
import Modal from '@/components/Modal';
import { SkeletonTable } from '@/components/Skeleton';
import SchedulerNav, { dayLabel } from '@/components/SchedulerNav';
import { toast } from '@/components/Toast';
import { money, queryId, today } from '@/lib/api';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import Stat from '@/components/ui/Stat';
import sc from '@/styles/scheduler.module.css';
import { confirmDialog } from '@/components/ConfirmDialog';

export default function Folio() {
  return <AppShell><FolioApp /></AppShell>;
}

const STATUS: Record<string, string> = { booked: 'Booked', checked_in: 'In house', checked_out: 'Checked out', cancelled: 'Cancelled', no_show: 'No-show' };
const BADGE: Record<string, string> = { booked: 'booked', checked_in: 'in_progress', checked_out: 'completed', cancelled: 'cancelled', no_show: 'no_show' };

function FolioApp() {
  const router = useRouter();
  const id = queryId(router.query.id);
  const account = useAccount();
  const canEdit = !!account?.canEdit;
  const isManager = !!account?.isManager;
  const { busy, run } = useSubmit();
  const [folio, setFolio] = useState<any>(null);
  const [error, setError] = useState('');
  const [room, setRoom] = useState('');
  const [extra, setExtra] = useState({ description: '', quantity: '1', unit_price: '' });
  const [paying, setPaying] = useState<'deposit' | 'payment' | null>(null);
  const [leaving, setLeaving] = useState(false);

  const load = async () => {
    if (!id) return;
    try {
      const f = await rpc('scheduler', 'hotel_folio', { p_id: id });
      setFolio(f);
      setRoom(f.reservation.room_id || f.rooms_free[0]?.id || '');
      setError('');
    } catch (err: any) { setError(err.message); }
  };
  useEffect(() => { load(); }, [id]);

  const act = (task: () => Promise<any>, done: string) => run(async () => {
    try {
      const out = await task();
      if (out?.reservation) setFolio(out); else await load();
      toast.success(done);
      setError('');
    } catch (err: any) { setError(err.message); toast.error(err.message); }
  });

  if (!id) return <div className="stack"><SchedulerNav /><EmptyState icon="scheduler" title="No stay picked" line="Open a stay from the Hotel page to see its folio." action={{ label: 'Go to Hotel', href: '/dashboard/scheduler/hotel' }} /></div>;
  if (!folio) return <div className="stack"><SchedulerNav />{error ? <ErrorNotice title="Could not load this folio" message={error} onRetry={() => { setError(''); load(); }} /> : <div role="status" aria-label="Loading folio"><SkeletonTable rows={6} columns={4} /></div>}</div>;

  const r = folio.reservation;
  const open = r.status === 'checked_in';
  const cur = folio.currency;
  const owing = r.status === 'booked' ? Number(folio.expected) - Number(folio.paid) : Number(folio.balance);
  const depositShort = r.status === 'booked' && Number(r.deposit_due) > 0 && Number(folio.paid) < Number(r.deposit_due);
  const noRoom = r.status === 'booked' && !folio.rooms_free.length;
  const leavingToday = open && r.check_out <= today();

  const addExtra = (e: FormEvent) => {
    e.preventDefault();
    act(() => rpc('scheduler', 'hotel_add_extra', { p_id: r.id, p_description: extra.description, p_quantity: Number(extra.quantity), p_unit_price: Number(extra.unit_price) }), `${extra.description} added`)
      .then(() => setExtra({ description: '', quantity: '1', unit_price: '' }));
  };

  return (
    <div className="stack">
      <SchedulerNav />
      <p><Link href="/dashboard/scheduler/hotel"><Icon name="chevron-left" size={14} /> Hotel</Link></p>
      <div className="page-head">
        <div>
          <h1>{r.guest_name} <span className={`badge ${BADGE[r.status]}`}>{STATUS[r.status]}</span></h1>
          <p className="muted">
            Stay #{r.number} · {r.room_number ? `Room ${r.room_number}` : `${r.room_type}, no room yet`} · {dayLabel(r.check_in, true)} to {dayLabel(r.check_out, true)} · {r.nights} night{r.nights === 1 ? '' : 's'}
            {r.channel && <> · {r.channel} {r.external_ref}</>}
          </p>
        </div>
        <div style={{ display: 'flex', gap: 8, flexWrap: 'wrap' }}>
          {canEdit && r.status === 'booked' && (
            <>
              <button onClick={() => setPaying('deposit')}>Take a deposit</button>
              <button className="primary" disabled={busy || !room} aria-busy={busy} onClick={() => act(() => rpc('scheduler', 'hotel_check_in', { p_id: r.id, p_room: room || null }), `${r.guest_name} is checked in`)}>Check in</button>
            </>
          )}
          {canEdit && open && <button className="primary" onClick={() => setLeaving(true)}>Check out</button>}
          {r.invoice_id && <Link className="button" href={`/dashboard/accounting/invoice/${r.invoice_id}`}>Invoice {r.invoice_number}</Link>}
        </div>
      </div>
      {error && <p className="error" role="alert">{error}</p>}

      {(noRoom || depositShort || leavingToday) && canEdit && (
        <section className={`${sc.attention} ${noRoom ? sc.danger : ''}`} aria-labelledby="folio-attention">
          <h2 id="folio-attention"><Icon name="warn" size={16} />Needs attention</h2>
          <ul>
            {noRoom && <li>No {r.room_type} room is free for every night of this stay.</li>}
            {depositShort && <li>Deposit of <span className={sc.num}>{money(r.deposit_due, cur)}</span> not fully taken yet.</li>}
            {leavingToday && <li>Due to check out{owing > 0 ? <>, with <span className={sc.num}>{money(owing, cur)}</span> still to pay</> : ''}.</li>}
          </ul>
        </section>
      )}

      <p className={sc.headline}>
        {owing > 0 ? <><span className={sc.num}>{money(owing, cur)}</span> {r.status === 'checked_out' ? 'left to pay on the invoice' : 'still to pay'}.</> : owing < 0 ? <>Overpaid by <span className={sc.num}>{money(-owing, cur)}</span>.</> : 'Fully paid.'}
      </p>

      <div className="stats">
        <Stat label={r.status === 'booked' ? 'Expected bill' : 'Charges'} value={<span className={sc.num}>{money(r.status === 'booked' ? folio.expected : folio.charges, cur)}</span>} note={`${money(r.nightly_rate, cur)} a night${r.rate_plan ? `, ${r.rate_plan}` : ''}`} />
        <Stat label="Paid" value={<span className={sc.num}>{money(folio.paid, cur)}</span>} note={Number(r.deposit_due) > 0 ? `Deposit asked: ${money(r.deposit_due, cur)}` : 'Deposits and payments'} />
        <Stat label={r.status === 'checked_out' ? 'Left to pay on the invoice' : 'Balance'} value={<span className={sc.num}>{money(owing, cur)}</span>} note={r.guest_email || r.guest_phone || ''} tone={owing > 0 ? 'warn' : owing < 0 ? 'bad' : 'good'} />
      </div>

      {r.status === 'booked' && canEdit && (
        <div className="card stack">
          <h2>Room</h2>
          {folio.rooms_free.length ? (
            <label style={{ maxWidth: 260 }} className={sc.phoneTargets}>Room for this stay
              <select value={room} onChange={(e) => setRoom(e.target.value)}>
                {folio.rooms_free.map((x: any) => <option key={x.id} value={x.id}>{x.number}</option>)}
              </select>
            </label>
          ) : <p className="error" role="alert">No {r.room_type} room is free for all these nights. Move another stay, or change this one's dates or type on the Hotel page.</p>}
          {isManager || canEdit ? (
            <div className={sc.phoneTargets} style={{ display: 'flex', gap: 8, flexWrap: 'wrap' }}>
              <button className="small danger" disabled={busy} onClick={async () => (await confirmDialog(`Cancel ${r.guest_name}'s booking?`)) && act(() => rpc('scheduler', 'hotel_set_status', { p_id: r.id, p_status: 'cancelled' }), 'Booking cancelled')}>Cancel booking</button>
              <button className="small danger" disabled={busy} onClick={async () => (await confirmDialog(`Mark ${r.guest_name} as a no-show?`)) && act(() => rpc('scheduler', 'hotel_set_status', { p_id: r.id, p_status: 'no_show' }), 'Marked as no-show')}>No-show</button>
            </div>
          ) : null}
        </div>
      )}

      <div className="card stack">
        <h2>Folio</h2>
        <div className="table-wrap"><table>
          <thead><tr><th>Charge</th><th className={sc.hidePhone} style={{ textAlign: 'right' }}>Qty</th><th className={sc.hidePhone} style={{ textAlign: 'right' }}>Price</th><th style={{ textAlign: 'right' }}>Total</th><th><span className="sr-only">Actions</span></th></tr></thead>
          <tbody>
            {folio.lines.map((l: any) => (
              <tr key={l.id}>
                <td>{l.description}</td>
                <td className={`${sc.hidePhone} ${sc.num}`} style={{ textAlign: 'right' }}>{Number(l.quantity)}</td>
                <td className={`${sc.hidePhone} ${sc.num}`} style={{ textAlign: 'right' }}>{money(l.unit_price, cur)}</td>
                <td className={sc.num} style={{ textAlign: 'right' }}>{money(l.total, cur)}</td>
                <td style={{ textAlign: 'right' }}>
                  {open && canEdit && (l.kind === 'extra' || isManager) && (
                    <button className="small" disabled={busy} aria-label={`Remove ${l.description}`}
                      onClick={async () => (await confirmDialog(l.kind === 'room' ? 'Waive this night? It comes off the bill.' : `Remove ${l.description}?`)) && act(() => rpc('scheduler', 'hotel_remove_line', { p_line: l.id }), 'Charge removed')}>Remove</button>
                  )}
                </td>
              </tr>
            ))}
            {folio.lines.length === 0 && <tr><td colSpan={5} className="muted" style={{ whiteSpace: 'normal' }}>{r.status === 'booked' ? 'Room nights go on the folio at check-in.' : 'No charges.'}</td></tr>}
          </tbody>
          {folio.lines.length > 0 && <tfoot><tr><th>Total</th><th className={sc.hidePhone} /><th className={sc.hidePhone} /><th className={sc.num} style={{ textAlign: 'right' }}>{money(folio.charges, cur)}</th><th /></tr></tfoot>}
        </table></div>
        {open && canEdit && (
          <form onSubmit={addExtra} className={`form-grid ${sc.phoneTargets}`} style={{ alignItems: 'end' }}>
            <label>Extra<input required maxLength={300} value={extra.description} onChange={(e) => setExtra({ ...extra, description: e.target.value })} placeholder="Minibar, laundry, dinner" /></label>
            <label>Qty<input type="number" required min="0.01" step="0.01" value={extra.quantity} onChange={(e) => setExtra({ ...extra, quantity: e.target.value })} /></label>
            <label>Price<input type="number" required min="0" step="0.01" value={extra.unit_price} onChange={(e) => setExtra({ ...extra, unit_price: e.target.value })} /></label>
            <button disabled={busy} aria-busy={busy}>{busy ? 'Adding…' : 'Add to folio'}</button>
          </form>
        )}
      </div>

      <div className="card stack">
        <div style={{ display: 'flex', alignItems: 'center' }}>
          <h2 style={{ marginRight: 'auto' }}>Payments</h2>
          {canEdit && open && <button className="small" onClick={() => setPaying('payment')}>Take a payment</button>}
        </div>
        <div className="table-wrap"><table>
          <thead><tr><th>Date</th><th>Kind</th><th className={sc.hidePhone}>Into</th><th className={sc.hidePhone}>Reference</th><th style={{ textAlign: 'right' }}>Amount</th><th><span className="sr-only">Actions</span></th></tr></thead>
          <tbody>
            {folio.payments.map((p: any) => (
              <tr key={p.id}>
                <td>{p.paid_on}</td><td>{p.kind === 'deposit' ? 'Deposit' : 'Payment'}</td><td className={sc.hidePhone}>{p.account}</td><td className={sc.hidePhone}>{p.reference || ''}</td>
                <td className={sc.num} style={{ textAlign: 'right' }}>{money(p.amount, cur)}</td>
                <td style={{ textAlign: 'right' }}>
                  {p.ledger_payment_id ? <span className="badge posted">In the books</span> : isManager && ['booked', 'checked_in'].includes(r.status) && (
                    <button className="small danger" disabled={busy} aria-label={`Remove payment of ${money(p.amount, cur)}`} onClick={async () => (await confirmDialog('Remove this payment? Only do this if the money was given back or never arrived.')) && act(() => rpc('scheduler', 'hotel_remove_payment', { p_payment: p.id }), 'Payment removed')}>Remove</button>
                  )}
                </td>
              </tr>
            ))}
            {folio.payments.length === 0 && <tr><td colSpan={6}><EmptyState compact icon="money" title="Nothing paid yet" action={canEdit && (open || r.status === 'booked') ? { label: open ? 'Take a payment' : 'Take a deposit', onClick: () => setPaying(open ? 'payment' : 'deposit') } : undefined} /></td></tr>}
          </tbody>
        </table></div>
        <p className="muted" style={{ fontSize: 13 }}>Deposits and payments are held on the folio. At check-out they are recorded against the guest's invoice, so the books show one invoice, fully settled.</p>
      </div>

      {paying && <PaymentForm kind={paying} folio={folio} onClose={() => setPaying(null)} onSaved={(f) => { setPaying(null); setFolio(f); }} />}
      {leaving && <CheckOutForm folio={folio} onClose={() => setLeaving(false)} onDone={(f) => { setLeaving(false); setFolio(f); }} />}
    </div>
  );
}

function PaymentForm({ kind, folio, onClose, onSaved }: { kind: 'deposit' | 'payment'; folio: any; onClose: () => void; onSaved: (f: any) => void }) {
  const { busy, run } = useSubmit();
  const r = folio.reservation;
  const owed = r.status === 'booked' ? (Number(r.deposit_due) || Number(folio.expected)) - Number(folio.paid) : Number(folio.balance);
  const [form, setForm] = useState({ amount: owed > 0 ? owed.toFixed(2) : '', account: folio.cash_accounts[0]?.id || '', reference: '', date: today() });
  const [error, setError] = useState('');
  const submit = (e: FormEvent) => {
    e.preventDefault();
    run(async () => {
      try {
        const f = await rpc('scheduler', 'hotel_add_payment', { p_id: r.id, p_kind: kind, p_amount: Number(form.amount), p_account: form.account, p_reference: form.reference, p_date: form.date });
        toast.success(`${money(form.amount, folio.currency)} ${kind === 'deposit' ? 'deposit' : 'payment'} taken`);
        onSaved(f);
      } catch (err: any) { setError(err.message); }
    });
  };
  return (
    <Modal title={kind === 'deposit' ? 'Take a deposit' : 'Take a payment'} onClose={onClose}>
      <form onSubmit={submit}>
        {folio.cash_accounts.length === 0 ? <p className="error">Add a cash or bank account under Accounting first, so the money has somewhere to go.</p> : (
          <div className="form-grid">
            <label>Amount<input type="number" required min="0.01" step="0.01" value={form.amount} onChange={(e) => setForm({ ...form, amount: e.target.value })} /></label>
            <label>Paid into<select value={form.account} onChange={(e) => setForm({ ...form, account: e.target.value })}>{folio.cash_accounts.map((a: any) => <option key={a.id} value={a.id}>{a.code} {a.name}</option>)}</select></label>
            <label>Date<input type="date" required max={today()} value={form.date} onChange={(e) => setForm({ ...form, date: e.target.value })} /></label>
            <label>Reference<input maxLength={120} value={form.reference} onChange={(e) => setForm({ ...form, reference: e.target.value })} placeholder="Card ending 4242" /></label>
          </div>
        )}
        {error && <p className="error" role="alert">{error}</p>}
        <div className="form-actions"><button disabled={busy || !folio.cash_accounts.length} aria-busy={busy} className="primary">{busy ? 'Saving…' : `Record ${kind}`}</button><button type="button" onClick={onClose}>Cancel</button></div>
      </form>
    </Modal>
  );
}

function CheckOutForm({ folio, onClose, onDone }: { folio: any; onClose: () => void; onDone: (f: any) => void }) {
  const { busy, run } = useSubmit();
  const r = folio.reservation;
  const balance = Number(folio.balance);
  const [onAccount, setOnAccount] = useState(false);
  const [error, setError] = useState('');
  const submit = () => run(async () => {
    try {
      const f = await rpc('scheduler', 'hotel_check_out', { p_id: r.id, p_confirm: true, p_on_account: onAccount });
      toast.success(`${r.guest_name} checked out`, { detail: `Invoice ${f.reservation.invoice_number} for ${money(f.charges, folio.currency)}` });
      onDone(f);
    } catch (err: any) { setError(err.message); }
  });
  return (
    <Modal title={`Check out ${r.guest_name}`} onClose={onClose}>
      <div className="stack">
        <p>This sends an invoice for <strong>{money(folio.charges, folio.currency)}</strong> ({folio.lines.length} charges) and records <strong>{money(folio.paid, folio.currency)}</strong> paid against it. The folio then closes and can't be changed.</p>
        {balance > 0 && (
          <>
            <p className="error">{money(balance, folio.currency)} is still unpaid.</p>
            <label className="check"><input type="checkbox" checked={onAccount} onChange={(e) => setOnAccount(e.target.checked)} /> Bill the rest to the guest's account (it stays on the invoice as owed)</label>
          </>
        )}
        {balance < 0 && <p className="error">The guest has paid {money(-balance, folio.currency)} more than the bill. Remove the extra payment first.</p>}
        {error && <p className="error" role="alert">{error}</p>}
        <div className="form-actions">
          <button className="primary" disabled={busy || balance < 0 || (balance > 0 && !onAccount)} aria-busy={busy} onClick={submit}>{busy ? 'Checking out…' : 'Check out and send invoice'}</button>
          <button type="button" onClick={onClose}>Not yet</button>
        </div>
      </div>
    </Modal>
  );
}
