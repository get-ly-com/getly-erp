import { useEffect, useState } from 'react';
import { toast } from '@/components/Toast';
import { dateTimeText } from '@/components/ClinicKit';
import { MethodSelect } from '@/components/SectorKit';
import { money } from '@/lib/api';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';
import { confirmDialog } from '@/components/ConfirmDialog';

// The parts of an inpatient stay added in migration 300: medicine orders and doses, vital trends with
// early-warning scores, deposits, insurance, pharmacy stock, theatre bookings and lab results.

const call = <T,>(name: string, params: Record<string, unknown>) => rpc<T>('scheduler', `hosp_${name}`, params);

export type News2 = { score: number; band: 'none' | 'low' | 'low-medium' | 'medium' | 'high'; complete: boolean; advice: string };
type Vital = { at: string; pulse: number | null; resp_rate: number | null; spo2: number | null; temp_c: number | null; bp_sys: number | null; news2: News2 };
export type Dose = { order_id: string; stay_id: string; stay_number: string; patient: string; bed: string | null; drug: string; dose: string; route: string | null;
  instructions: string | null; due_at: string; given_at: string | null; given_note: string | null; given_by: string | null; state: 'given' | 'not_given' | 'due' | 'overdue' };
type Extra = {
  time_zone: string; vitals: Vital[];
  orders: { id: string; drug: string; dose: string; route: string | null; every_hours: number | null; first_due_at: string; until_at: string | null; instructions: string | null;
    prescriber: string | null; status: 'active' | 'stopped' }[];
  doses: Dose[];
  deposits: { id: string; kind: 'receive' | 'apply' | 'refund'; amount: number; method: string; note: string | null; at: string }[];
  deposit_held: number;
  insurance: { insurer_id: string; insurer: string; policy_no: string | null; member_no: string | null; preauth_ref: string | null; requested_amount: number | null;
    approved_amount: number | null; covers_pct: number; status: 'requested' | 'approved' | 'declined'; note: string | null; insurer_amount: number | null; insurer_invoice_number: string | null } | null;
  insurers: { id: string; name: string }[];
  stock: { id: string; name: string; price: number | null; quantity: number; unit: string | null }[];
  theatre: { id: string; theatre: string; procedure: string; surgeon: string | null; starts_at: string; ends_at: string; status: string }[];
  results: { id: string; name: string; code: string | null; value: string | null; unit: string | null; ref_range: string | null; flag: string | null; observed_at: string; source: string }[];
};

export const BAND: Record<string, { label: string; badge: string }> = {
  none: { label: 'No risk', badge: 'active' }, low: { label: 'Low', badge: 'active' }, 'low-medium': { label: 'Low, one reading far off', badge: 'pending' },
  medium: { label: 'Medium', badge: 'overdue' }, high: { label: 'High', badge: 'overdue' }
};
export const DOSE_STATE: Record<string, { label: string; badge: string }> = {
  given: { label: 'Given', badge: 'paid' }, not_given: { label: 'Not given', badge: 'closed' }, due: { label: 'Due', badge: 'pending' }, overdue: { label: 'Overdue', badge: 'overdue' }
};
const DEPOSIT_KIND: Record<string, string> = { receive: 'Deposit taken', apply: 'Used on the bill', refund: 'Refunded' };
// datetime-local fields hold the user's local time; send them as exact instants
export const iso = (v?: string) => (v ? new Date(v).toISOString() : '');
const everyText =(h: number | null) => (h === null ? 'once' : Number(h) === 24 ? 'once a day' : `every ${Number(h)} hours`);

export function Trend({ points, label, max }: { points: { at: string; v: number | null }[]; label: string; max?: number }) {
  const pts = points.filter((p) => p.v !== null) as { at: string; v: number }[];
  if (pts.length < 2) return null;
  const w = 320; const h = 70; const vals = pts.map((p) => p.v);
  const lo = Math.min(...vals, 0); const hi = Math.max(...vals, max ?? 0, lo + 1);
  const path = pts.map((p, i) => `${(i / (pts.length - 1)) * (w - 10) + 5},${h - 5 - ((p.v - lo) / (hi - lo)) * (h - 10)}`).join(' ');
  return (
    <figure style={{ margin: 0 }}>
      <figcaption className="muted small">{label}: {pts[0].v} to {pts[pts.length - 1].v}</figcaption>
      <svg viewBox={`0 0 ${w} ${h}`} width="100%" height={h} role="img" aria-label={`${label} trend`}>
        <polyline points={path} fill="none" stroke="currentColor" strokeWidth="2" />
      </svg>
    </figure>
  );
}

export default function HospitalExtra({ stayId, writable, currency, onChange }: { stayId: string; writable: boolean; currency: string; onChange: () => void }) {
  const [x, setX] = useState<Extra | null>(null);
  const [error, setError] = useState('');
  const [order, setOrder] = useState<Record<string, string>>({ every_hours: '8' });
  const [deposit, setDeposit] = useState({ amount: '', method: 'cash', note: '' });
  const [refund, setRefund] = useState({ amount: '', method: 'cash' });
  const [ins, setIns] = useState<Record<string, string> | null>(null);
  const [disp, setDisp] = useState({ item: '', qty: '1', price: '' });
  const { busy, run } = useSubmit();

  const load = () => call<Extra>('stay_extra', { p_stay: stayId }).then((d) => { setX(d); setError(''); }).catch((e) => setError(e.message));
  useEffect(() => { load(); }, [stayId]);
  const act = (task: () => Promise<unknown>, done: string, fail: string, after?: () => void) => run(async () => {
    try { await task(); toast.success(done); after?.(); await load(); onChange(); } catch (err: any) { toast.error(fail, { detail: err.message }); }
  });

  if (error) return <p className="error">{error}</p>;
  if (!x) return null;
  const last = x.vitals[x.vitals.length - 1];
  const giveDose = (d: Dose, given: boolean) => {
    const note = given ? '' : window.prompt('Why was this dose not given?') || '';
    if (!given && !note) return;
    act(() => call('med_give', { p_order: d.order_id, p_due_at: d.due_at, p_given: given, p_note: note }), given ? 'Dose recorded as given' : 'Dose recorded as not given', 'Could not record the dose');
  };

  return (
    <>
      <section className="card stack">
        <h2>Vital signs and early warning</h2>
        {last ? (
          <p>
            Latest early-warning score (NEWS2): <strong>{last.news2.score}</strong> <span className={`badge ${BAND[last.news2.band].badge}`}>{BAND[last.news2.band].label}</span>
            {!last.news2.complete && <span className="muted small"> (not every reading was taken, so the score may be low)</span>}
            <br /><span className="muted">{last.news2.advice}</span>
          </p>
        ) : <p className="muted">No vital signs charted yet. Add them in the nursing chart above to see trends and the early-warning score.</p>}
        {x.vitals.length > 1 && (
          <div className="form-grid">
            <Trend label="Early-warning score" points={x.vitals.map((v) => ({ at: v.at, v: v.news2.score }))} max={7} />
            <Trend label="Pulse" points={x.vitals.map((v) => ({ at: v.at, v: v.pulse }))} />
            <Trend label="Breaths a minute" points={x.vitals.map((v) => ({ at: v.at, v: v.resp_rate }))} />
            <Trend label="Oxygen %" points={x.vitals.map((v) => ({ at: v.at, v: v.spo2 }))} />
            <Trend label="Temperature °C" points={x.vitals.map((v) => ({ at: v.at, v: v.temp_c === null ? null : Number(v.temp_c) }))} />
            <Trend label="Blood pressure (top)" points={x.vitals.map((v) => ({ at: v.at, v: v.bp_sys }))} />
          </div>
        )}
      </section>

      <section className="card stack">
        <h2>Medicines prescribed</h2>
        <p className="muted small">Each order makes a schedule of doses. Nurses tick each dose on the drug round, so you can see what was prescribed and what was given.</p>
        {x.orders.length > 0 && (
          <div className="table-wrap"><table>
            <thead><tr><th>Medicine</th><th>How often</th><th>From</th><th>Prescribed by</th><th /></tr></thead>
            <tbody>{x.orders.map((o) => (
              <tr key={o.id}>
                <td>{o.drug}, {o.dose}{o.route ? `, ${o.route}` : ''}{o.instructions && <div className="muted small">{o.instructions}</div>}</td>
                <td>{everyText(o.every_hours)}{o.until_at && <div className="muted small">until {dateTimeText(o.until_at)}</div>}</td>
                <td>{dateTimeText(o.first_due_at)}</td><td>{o.prescriber || '—'}</td>
                <td>{o.status === 'active' ? (writable && <button className="ghost small" disabled={busy} onClick={() => act(() => call('med_order_stop', { p_order: o.id }), 'Medicine stopped', 'Could not stop it')}>Stop</button>) : <span className="badge closed">Stopped</span>}</td>
              </tr>
            ))}</tbody>
          </table></div>
        )}
        {writable && (
          <form className="form-grid" onSubmit={(e) => { e.preventDefault(); act(() => call('med_order_save', { p_stay: stayId, p_data: { ...order, first_due_at: iso(order.first_due_at), until_at: iso(order.until_at) } }), 'Medicine prescribed', 'Could not save the order', () => setOrder({ every_hours: '8' })); }}>
            <label>Medicine<input required value={order.drug || ''} onChange={(e) => setOrder({ ...order, drug: e.target.value })} /></label>
            <label>Dose<input required value={order.dose || ''} onChange={(e) => setOrder({ ...order, dose: e.target.value })} placeholder="500 mg" /></label>
            <label>How given<input value={order.route || ''} onChange={(e) => setOrder({ ...order, route: e.target.value })} placeholder="By mouth, IV…" /></label>
            <label>How often
              <select value={order.every_hours} onChange={(e) => setOrder({ ...order, every_hours: e.target.value })}>
                <option value="">Once only</option><option value="4">Every 4 hours</option><option value="6">Every 6 hours</option><option value="8">Every 8 hours</option>
                <option value="12">Every 12 hours</option><option value="24">Once a day</option>
              </select>
            </label>
            <label>First dose<input type="datetime-local" value={order.first_due_at || ''} onChange={(e) => setOrder({ ...order, first_due_at: e.target.value })} /></label>
            <label>Stop after<input type="datetime-local" value={order.until_at || ''} onChange={(e) => setOrder({ ...order, until_at: e.target.value })} /></label>
            <label>Prescribed by<input value={order.prescriber || ''} onChange={(e) => setOrder({ ...order, prescriber: e.target.value })} placeholder="Doctor's name" /></label>
            <label>Instructions<input value={order.instructions || ''} onChange={(e) => setOrder({ ...order, instructions: e.target.value })} placeholder="After food" /></label>
            <div className="actions"><button disabled={busy}>Prescribe</button></div>
          </form>
        )}
        {x.doses.length > 0 && (
          <div className="table-wrap"><table>
            <thead><tr><th>Due</th><th>Medicine</th><th>Status</th><th /></tr></thead>
            <tbody>{x.doses.map((d) => (
              <tr key={d.order_id + d.due_at}>
                <td>{dateTimeText(d.due_at)}</td><td>{d.drug}, {d.dose}</td>
                <td><span className={`badge ${DOSE_STATE[d.state].badge}`}>{DOSE_STATE[d.state].label}</span>{d.given_at && <div className="muted small">{dateTimeText(d.given_at)} {d.given_by || ''} {d.given_note || ''}</div>}</td>
                <td>{writable && (d.state === 'due' || d.state === 'overdue') && <div className="row-actions">
                  <button className="small" disabled={busy} onClick={() => giveDose(d, true)}>Given</button>
                  <button className="ghost small" disabled={busy} onClick={() => giveDose(d, false)}>Not given</button></div>}</td>
              </tr>
            ))}</tbody>
          </table></div>
        )}
      </section>

      <section className="card stack">
        <h2>Deposits</h2>
        <p className="muted small">A deposit is held for the patient (not counted as income) until discharge, when it pays the patient&rsquo;s share of the bill. Anything left over can be refunded.</p>
        <p>Held now: <strong>{money(x.deposit_held, currency)}</strong></p>
        {x.deposits.length > 0 && (
          <div className="table-wrap"><table>
            <thead><tr><th>When</th><th>What</th><th>Paid by</th><th className="num">Amount</th></tr></thead>
            <tbody>{x.deposits.map((d) => <tr key={d.id}><td>{dateTimeText(d.at)}</td><td>{DEPOSIT_KIND[d.kind]}{d.note && <div className="muted small">{d.note}</div>}</td><td>{d.method}</td><td className="num">{money(d.amount, currency)}</td></tr>)}</tbody>
          </table></div>
        )}
        {writable && (
          <form className="form-grid" onSubmit={(e) => { e.preventDefault(); act(() => call('deposit_take', { p_stay: stayId, p_amount: Number(deposit.amount), p_method: deposit.method, p_note: deposit.note }), 'Deposit taken', 'Could not take the deposit', () => setDeposit({ amount: '', method: 'cash', note: '' })); }}>
            <label>Amount<input type="number" min="0.01" step="0.01" required value={deposit.amount} onChange={(e) => setDeposit({ ...deposit, amount: e.target.value })} /></label>
            <MethodSelect value={deposit.method} onChange={(v) => setDeposit({ ...deposit, method: v })} />
            <label>Note<input value={deposit.note} onChange={(e) => setDeposit({ ...deposit, note: e.target.value })} placeholder="Receipt number" /></label>
            <div className="actions"><button disabled={busy}>Take deposit</button></div>
          </form>
        )}
        {Number(x.deposit_held) > 0 && (
          <form className="form-grid" onSubmit={async (e) => { e.preventDefault(); if ((await confirmDialog(`Refund ${money(Number(refund.amount), currency)} to the patient? This posts to the books.`))) act(() => call('deposit_refund', { p_stay: stayId, p_amount: Number(refund.amount), p_method: refund.method }), 'Deposit refunded', 'Could not refund', () => setRefund({ amount: '', method: 'cash' })); }}>
            <label>Refund amount<input type="number" min="0.01" step="0.01" max={x.deposit_held} required value={refund.amount} onChange={(e) => setRefund({ ...refund, amount: e.target.value })} /></label>
            <MethodSelect label="Refund by" value={refund.method} onChange={(v) => setRefund({ ...refund, method: v })} />
            <div className="actions"><button className="ghost" disabled={busy}>Refund (owners and admins)</button></div>
          </form>
        )}
      </section>

      <section className="card stack">
        <h2>Insurance</h2>
        {x.insurance ? (
          <p>
            {x.insurance.insurer}{x.insurance.policy_no && `, policy ${x.insurance.policy_no}`}. Pre-authorisation <span className={`badge ${x.insurance.status === 'approved' ? 'paid' : x.insurance.status === 'declined' ? 'overdue' : 'pending'}`}>{x.insurance.status}</span>
            {x.insurance.status === 'approved' && <> {x.insurance.preauth_ref}: pays {Number(x.insurance.covers_pct)}% up to {money(x.insurance.approved_amount, currency)}.</>}
            {x.insurance.insurer_invoice_number && <> Billed to the insurer on {x.insurance.insurer_invoice_number} ({money(x.insurance.insurer_amount, currency)}).</>}
          </p>
        ) : <p className="muted">No insurance on this stay. The whole bill goes to the patient.</p>}
        <p className="muted small">At discharge, the insurer gets its own invoice for its share (the approved percentage, capped at the approved amount) and the patient&rsquo;s invoice is reduced by the same amount with a credit note.</p>
        {writable && !ins && <div className="actions"><button className="ghost" onClick={() => setIns(x.insurance ? Object.fromEntries(Object.entries(x.insurance).map(([k, v]) => [k, v === null ? '' : String(v)])) : { status: 'requested', covers_pct: '100' })}>{x.insurance ? 'Update insurance' : 'Add insurance'}</button></div>}
        {ins && (
          <form className="form-grid" onSubmit={(e) => { e.preventDefault(); act(() => call('insurance_save', { p_stay: stayId, p_data: ins }), 'Insurance saved', 'Could not save the insurance', () => setIns(null)); }}>
            <label>Insurer
              <select required value={ins.insurer_id || ''} onChange={(e) => setIns({ ...ins, insurer_id: e.target.value })}>
                <option value="">Choose (add insurers as customers)</option>{x.insurers.map((c) => <option key={c.id} value={c.id}>{c.name}</option>)}
              </select>
            </label>
            <label>Policy number<input value={ins.policy_no || ''} onChange={(e) => setIns({ ...ins, policy_no: e.target.value })} /></label>
            <label>Member number<input value={ins.member_no || ''} onChange={(e) => setIns({ ...ins, member_no: e.target.value })} /></label>
            <label>Amount asked for<input type="number" min="0" step="0.01" value={ins.requested_amount || ''} onChange={(e) => setIns({ ...ins, requested_amount: e.target.value })} /></label>
            <label>Answer
              <select value={ins.status} onChange={(e) => setIns({ ...ins, status: e.target.value })}>
                <option value="requested">Waiting for the insurer</option><option value="approved">Approved</option><option value="declined">Declined</option>
              </select>
            </label>
            <label>Pre-authorisation number<input value={ins.preauth_ref || ''} onChange={(e) => setIns({ ...ins, preauth_ref: e.target.value })} /></label>
            <label>Approved amount<input type="number" min="0" step="0.01" value={ins.approved_amount || ''} onChange={(e) => setIns({ ...ins, approved_amount: e.target.value })} /></label>
            <label>Insurer pays (%)<input type="number" min="0" max="100" step="0.01" value={ins.covers_pct || ''} onChange={(e) => setIns({ ...ins, covers_pct: e.target.value })} /></label>
            <div className="actions">
              <button className="primary" disabled={busy}>Save</button>
              {x.insurance && <button type="button" className="ghost" disabled={busy} onClick={() => act(() => call('insurance_save', { p_stay: stayId, p_data: { remove: 'true' } }), 'Insurance removed', 'Could not remove it', () => setIns(null))}>Remove insurance</button>}
              <button type="button" className="ghost" onClick={() => setIns(null)}>Cancel</button>
            </div>
          </form>
        )}
      </section>

      {writable && (
        <section className="card stack">
          <h2>Pharmacy</h2>
          <p className="muted small">Medicines and supplies issued to this patient come off stock now and are added to the bill. Removing the charge puts them back on the shelf.</p>
          {x.stock.length === 0 ? <p className="muted">Nothing in stock. Add medicines in Inventory first.</p> : (
            <form className="form-grid" onSubmit={(e) => { e.preventDefault(); act(() => call('dispense', { p_stay: stayId, p_item: disp.item, p_quantity: Number(disp.qty), p_unit_price: disp.price === '' ? null : Number(disp.price) }), 'Issued and charged', 'Could not issue it', () => setDisp({ item: '', qty: '1', price: '' })); }}>
              <label>Item
                <select required value={disp.item} onChange={(e) => setDisp({ ...disp, item: e.target.value })}>
                  <option value="">Choose</option>{x.stock.map((s) => <option key={s.id} value={s.id}>{s.name} ({s.quantity} in stock{s.price !== null ? `, ${money(s.price, currency)}` : ''})</option>)}
                </select>
              </label>
              <label>Quantity<input type="number" min="1" step="1" required value={disp.qty} onChange={(e) => setDisp({ ...disp, qty: e.target.value })} /></label>
              <label>Price each<input type="number" min="0" step="0.01" value={disp.price} onChange={(e) => setDisp({ ...disp, price: e.target.value })} placeholder="Item's price" /></label>
              <div className="actions"><button disabled={busy}>Issue to patient</button></div>
            </form>
          )}
        </section>
      )}

      {(x.theatre.length > 0 || x.results.length > 0) && (
        <section className="card stack">
          <h2>Operations and test results</h2>
          {x.theatre.map((b) => <p key={b.id}><strong>{b.procedure}</strong> in {b.theatre}, {dateTimeText(b.starts_at)}{b.surgeon ? ` with ${b.surgeon}` : ''} <span className="badge">{b.status}</span></p>)}
          {x.results.length > 0 && (
            <div className="table-wrap"><table>
              <thead><tr><th>When</th><th>Test</th><th>Result</th><th>Normal range</th><th>Flag</th></tr></thead>
              <tbody>{x.results.map((r) => <tr key={r.id}><td>{dateTimeText(r.observed_at)}</td><td>{r.name}</td><td>{r.value} {r.unit || ''}</td><td>{r.ref_range || ''}</td><td>{r.flag && <span className="badge overdue">{r.flag}</span>}</td></tr>)}</tbody>
            </table></div>
          )}
        </section>
      )}
    </>
  );
}
