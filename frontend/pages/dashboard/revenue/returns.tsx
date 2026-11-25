import Link from 'next/link';
import { FormEvent, useCallback, useEffect, useMemo, useState } from 'react';
import AppShell, { useAccount } from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import Modal from '@/components/Modal';
import RevenueNav from '@/components/RevenueNav';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { rpc } from '@/lib/db';
import { cur, day, errorText } from '@/lib/revenue';
import useSubmit from '@/lib/useSubmit';
import r from '@/styles/revenue.module.css';
import { confirmDialog } from '@/components/ConfirmDialog';

export default function Returns() {
  return <AppShell><ReturnsApp /></AppShell>;
}

type Returnable = { delivery_line_id: string; delivery_id: string; delivery: string; order: string; customer: string; currency: string;
  invoice_number: string; description: string; unit_price: number; can_return: number; delivered_on: string };
type Rma = { id: string; number: string; status: string; reason: string; notes: string | null; requested_on: string; received_on: string | null;
  location: string | null; restock_value: number; credit_amount: number | null; credit_note_id: string | null; delivery: string; order: string;
  currency: string; customer: string; invoice_id: string | null; invoice_number: string | null;
  lines: { description: string; quantity: number; unit_price: number; condition: string; cost: number }[] };
type Place = { id: string; name: string; is_main: boolean };

const n = (v: number | string | null | undefined) => Number(v || 0).toLocaleString(undefined, { maximumFractionDigits: 2 });
const today = () => new Date().toISOString().slice(0, 10);
const RMA_STATUS: Record<string, [string, string]> = {
  requested: ['pending', 'Awaiting goods'], received: ['approved', 'Received'], credited: ['posted', 'Credited'], cancelled: ['cancelled', 'Cancelled']
};

function ReturnsApp() {
  const canEdit = useAccount()?.canEdit !== false;
  const [data, setData] = useState<{ returns: Rma[]; returnable: Returnable[]; locations: Place[] } | null>(null);
  const [error, setError] = useState('');
  const [raising, setRaising] = useState(false);
  const [receiving, setReceiving] = useState<Rma | null>(null);
  const { busy, run } = useSubmit();

  const load = useCallback(async () => {
    try { setData(await rpc('revenue', 'returns_list')); setError(''); } catch (err) { setError(errorText(err)); }
  }, []);
  useEffect(() => { load(); }, [load]);

  const act = (fn: string, args: Record<string, unknown>, done: string, detail: string) => run(async () => {
    try { await rpc('revenue', fn, args); toast.success(done, { detail }); await load(); }
    catch (err) { toast.error('That didn’t work', { detail: errorText(err) }); }
  });

  const head = (
    <div className="page-head">
      <div>
        <h1>Customer returns</h1>
        <p className="muted">Raise a return (RMA) against a delivery note, receive the goods back into stock, then credit the customer on the delivery’s invoice.</p>
      </div>
      {canEdit && <button className="primary" disabled={!data?.returnable.length} onClick={() => setRaising(true)}>New return</button>}
    </div>
  );

  if (error && !data) return <div className="stack"><RevenueNav />{head}<ErrorNotice title="Returns didn’t load" message={error} onRetry={load} /></div>;
  if (!data) return <div className="stack"><RevenueNav />{head}<SkeletonTable rows={4} columns={7} /></div>;

  const waiting = data.returns.filter((x) => x.status === 'requested').length;
  const toCredit = data.returns.filter((x) => x.status === 'received').length;

  return (
    <div className="stack">
      <RevenueNav />
      {head}
      <div className="stats">
        <div className="card"><div className="stat-label">Awaiting goods</div><div className="stat-value">{waiting}</div><span className="muted">returns not yet back</span></div>
        <div className="card"><div className="stat-label">To credit</div><div className="stat-value">{toCredit}</div><span className="muted">received, no credit note yet</span></div>
      </div>
      {data.returns.length === 0 ? (
        <div className="card"><EmptyState icon="quote" title="No returns yet" line="Returns are raised against a delivered, invoiced delivery note." action={{ label: 'Go to fulfilment', href: '/dashboard/revenue/fulfilment' }} /></div>
      ) : (
        <div className="card table-wrap">
          <table className={r.collapse}>
            <thead><tr><th>Return</th><th>Customer</th><th>Goods</th><th className={r.lo}>From</th><th className="num">Restocked</th><th>Credit</th><th>Status</th><th /></tr></thead>
            <tbody>
              {data.returns.map((x) => {
                const [cls, label] = RMA_STATUS[x.status] || ['', x.status];
                return (
                  <tr key={x.id}>
                    <td><strong>{x.number}</strong><span className="muted small" style={{ display: 'block' }}>{day(x.requested_on)}</span></td>
                    <td className="wrap">{x.customer}<span className="muted small" style={{ display: 'block' }}>{x.reason}</span></td>
                    <td className="wrap">{x.lines.map((l) => `${n(l.quantity)} × ${l.description}${l.condition === 'damaged' ? ' (damaged)' : ''}`).join(', ')}</td>
                    <td className={r.lo}>{x.order} · {x.delivery}{x.invoice_id && <> · <Link href={`/dashboard/accounting/invoice/${x.invoice_id}`}>{x.invoice_number}</Link></>}</td>
                    <td className="num">{x.status === 'requested' ? '-' : cur(x.restock_value, x.currency)}</td>
                    <td>{x.credit_amount != null ? cur(x.credit_amount, x.currency) : <span className="muted">Not yet</span>}</td>
                    <td><span className={`badge ${cls}`}>{label}</span></td>
                    <td>
                      {canEdit && (
                        <div className="row-actions">
                          {x.status === 'requested' && <>
                            <button className="small primary" disabled={busy} onClick={() => setReceiving(x)}>Receive</button>
                            <button className="small danger" disabled={busy} onClick={async () => { if ((await confirmDialog(`Cancel ${x.number}?`))) act('cancel_return', { p_return: x.id }, 'Return cancelled', x.number); }}>Cancel</button>
                          </>}
                          {x.status === 'received' && (
                            <button className="small" disabled={busy} onClick={() => act('credit_return', { p_return: x.id, p_date: today() }, 'Credit note issued', `${x.number} credited on ${x.invoice_number}`)}>Issue credit note</button>
                          )}
                        </div>
                      )}
                    </td>
                  </tr>
                );
              })}
            </tbody>
          </table>
        </div>
      )}
      {raising && <RaiseModal rows={data.returnable} onClose={() => setRaising(false)} onDone={async (num) => { setRaising(false); toast.success('Return raised', { detail: num }); await load(); }} />}
      {receiving && <ReceiveModal rma={receiving} places={data.locations} onClose={() => setReceiving(null)} onDone={async () => { const num = receiving.number; setReceiving(null); toast.success('Goods received', { detail: `${num}: resellable stock is back on the shelf` }); await load(); }} />}
    </div>
  );
}

function RaiseModal({ rows, onClose, onDone }: { rows: Returnable[]; onClose: () => void; onDone: (num: string) => void }) {
  const deliveries = useMemo(() => Array.from(new Map(rows.map((x) => [x.delivery_id, x])).values()), [rows]);
  const [dn, setDn] = useState(deliveries[0]?.delivery_id || '');
  const [reason, setReason] = useState('');
  const [notes, setNotes] = useState('');
  const [lines, setLines] = useState<Record<string, { quantity: string; condition: string }>>({});
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  const mine = rows.filter((x) => x.delivery_id === dn);
  const submit = (e: FormEvent) => {
    e.preventDefault();
    setError('');
    run(async () => {
      try {
        const res = await rpc<{ number: string }>('revenue', 'create_return', { p_data: { delivery_id: dn, reason, notes, requested_on: today(),
          lines: mine.map((x) => ({ delivery_line_id: x.delivery_line_id, quantity: Number(lines[x.delivery_line_id]?.quantity || 0), condition: lines[x.delivery_line_id]?.condition || 'resell' })) } });
        onDone(res.number);
      } catch (err) { setError(errorText(err)); }
    });
  };
  return (
    <Modal title="New customer return" onClose={onClose}>
      <form onSubmit={submit}>
        <div className="form-grid">
          <label>Delivery note
            <select value={dn} onChange={(e) => { setDn(e.target.value); setLines({}); }}>
              {deliveries.map((d) => <option key={d.delivery_id} value={d.delivery_id}>{d.delivery} · {d.order} · {d.customer} ({d.invoice_number})</option>)}
            </select>
          </label>
          <label>Reason<input required maxLength={300} placeholder="Wrong size, damaged in transit, ordered too many" value={reason} onChange={(e) => setReason(e.target.value)} /></label>
          <label>Notes<input maxLength={500} placeholder="Customer reference, collection details" value={notes} onChange={(e) => setNotes(e.target.value)} /></label>
        </div>
        <div className="table-wrap" style={{ marginTop: 'var(--s-3)' }}>
          <table>
            <thead><tr><th>Line</th><th className="num">Can return</th><th className="num">Coming back</th><th>Condition</th></tr></thead>
            <tbody>
              {mine.map((x) => (
                <tr key={x.delivery_line_id}>
                  <td className="wrap">{x.description}<span className="muted small" style={{ display: 'block' }}>{cur(x.unit_price, x.currency)} each</span></td>
                  <td className="num">{n(x.can_return)}</td>
                  <td className="num"><input aria-label={`Returning of ${x.description}`} type="number" min="0" max={x.can_return} style={{ width: 90 }}
                    value={lines[x.delivery_line_id]?.quantity || ''} onChange={(e) => setLines({ ...lines, [x.delivery_line_id]: { condition: 'resell', ...lines[x.delivery_line_id], quantity: e.target.value } })} /></td>
                  <td><select aria-label={`Condition of ${x.description}`} value={lines[x.delivery_line_id]?.condition || 'resell'}
                    onChange={(e) => setLines({ ...lines, [x.delivery_line_id]: { quantity: '', ...lines[x.delivery_line_id], condition: e.target.value } })}>
                    <option value="resell">Resellable, restock</option><option value="damaged">Damaged, no restock</option></select></td>
                </tr>
              ))}
            </tbody>
          </table>
        </div>
        <ErrorNotice message={error} />
        <div className="form-actions">
          <button className="primary" disabled={busy} aria-busy={busy || undefined}>{busy ? 'Saving…' : 'Raise return'}</button>
          <button type="button" onClick={onClose}>Cancel</button>
        </div>
      </form>
    </Modal>
  );
}

function ReceiveModal({ rma, places, onClose, onDone }: { rma: Rma; places: Place[]; onClose: () => void; onDone: () => void }) {
  const [date, setDate] = useState(today());
  const [place, setPlace] = useState(places.find((p) => p.is_main)?.id || places[0]?.id || '');
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  const submit = (e: FormEvent) => {
    e.preventDefault();
    setError('');
    run(async () => {
      try { await rpc('revenue', 'receive_return', { p_return: rma.id, p_data: { received_on: date, location_id: place } }); onDone(); }
      catch (err) { setError(errorText(err)); }
    });
  };
  return (
    <Modal title={`Receive ${rma.number} from ${rma.customer}`} onClose={onClose}>
      <form onSubmit={submit}>
        <p className="muted small">Resellable lines go back into stock at what they cost when delivered. Damaged lines are credited but not restocked.</p>
        <div className="form-grid">
          <label>Back in<select value={place} onChange={(e) => setPlace(e.target.value)}>{places.map((p) => <option key={p.id} value={p.id}>{p.name}</option>)}</select></label>
          <label>Received on<input type="date" required min={rma.requested_on} max={today()} value={date} onChange={(e) => setDate(e.target.value)} /></label>
        </div>
        <ErrorNotice message={error} />
        <div className="form-actions">
          <button className="primary" disabled={busy} aria-busy={busy || undefined}>{busy ? 'Recording…' : 'Receive goods'}</button>
          <button type="button" onClick={onClose}>Cancel</button>
        </div>
      </form>
    </Modal>
  );
}
