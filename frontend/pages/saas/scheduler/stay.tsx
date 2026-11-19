import Link from 'next/link';
import { useRouter } from 'next/router';
import { useEffect, useState } from 'react';
import AppShell from '@/components/AppShell';
import Modal from '@/components/Modal';
import SchedulerNav from '@/components/SchedulerNav';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { ageText, dateTimeText } from '@/components/ClinicKit';
import HospitalExtra from '@/components/HospitalExtra';
import { money, queryId } from '@/lib/api';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';

// One inpatient stay: nursing chart (vitals, medicines given, notes), charges, bed transfers and discharge.
// Opening this page is logged against the patient, like every clinical record.
export default function Stay() {
  return <AppShell><StayApp /></AppShell>;
}

type Chart = { id: string; kind: 'vitals' | 'medication' | 'note'; at: string; temp_c: number | null; pulse: number | null; resp_rate: number | null;
  bp_sys: number | null; bp_dia: number | null; spo2: number | null; pain: number | null; drug: string | null; dose: string | null; route: string | null; note: string | null; by: string | null };
type Data = {
  can_write: boolean; currency: string;
  stay: { id: string; number: string; status: 'admitted' | 'discharged'; admitted_at: string; reason: string | null; doctor: string | null; discharged_at: string | null;
    discharge_note: string | null; invoice_id: string | null; invoice_number: string | null; invoice_amount: number | null };
  patient: { id: string; name: string; date_of_birth: string | null; sex: string | null; allergies: string | null; conditions: string | null; medications: string | null;
    contact_id: string | null; contact_name: string | null; contact_phone: string | null };
  bed: { bed_id: string; label: string; ward: string; daily_rate: number; since: string } | null;
  moves: { id: string; ward: string; bed: string; daily_rate: number; from_at: string; to_at: string | null; note: string | null; by: string | null }[];
  chart: Chart[];
  charges: { id: string; kind: 'bed' | 'service' | 'hours' | 'theatre' | 'pharmacy'; charge_day: string | null; description: string; quantity: number; unit_price: number; total: number }[];
  charged_total: number; pending_bed_days: number; pending_bed_amount: number;
  free_beds: { id: string; label: string; ward: string; daily_rate: number }[] | null;
};

const call = <T,>(name: string, params: Record<string, unknown>) => rpc<T>('scheduler', `hosp_${name}`, params);

function StayApp() {
  const router = useRouter();
  const id = queryId(router.query.id);
  const [data, setData] = useState<Data | null>(null);
  const [error, setError] = useState('');
  const [entry, setEntry] = useState<Record<string, string>>({ kind: 'vitals' });
  const [charge, setCharge] = useState({ description: '', quantity: '1', unit_price: '' });
  const [moving, setMoving] = useState(false);
  const [moveTo, setMoveTo] = useState('');
  const [moveNote, setMoveNote] = useState('');
  const [discharging, setDischarging] = useState(false);
  const [dischargeNote, setDischargeNote] = useState('');
  const { busy, run } = useSubmit();

  const load = () => id && call<Data>('stay_get', { p_stay: id }).then((d) => { setData(d); setError(''); }).catch((err) => setError(err.message));
  useEffect(() => { load(); }, [id]);

  const act = (task: () => Promise<unknown>, done: string, fail: string, after?: () => void) => run(async () => {
    try { await task(); toast.success(done); after?.(); await load(); } catch (err: any) { toast.error(fail, { detail: err.message }); }
  });

  const addEntry = () => act(() => call('chart_add', { p_stay: id, p_entry: entry }), 'Added to the chart', 'Could not add to the chart', () => setEntry({ kind: entry.kind }));
  const addCharge = () => act(() => call('charge_add', { p_stay: id, p_description: charge.description, p_quantity: Number(charge.quantity), p_unit_price: Number(charge.unit_price) }),
    'Charge added', 'Could not add the charge', () => setCharge({ description: '', quantity: '1', unit_price: '' }));
  const removeCharge = (chargeId: string) => act(() => call('charge_remove', { p_charge: chargeId }), 'Charge removed', 'Could not remove the charge');
  const move = () => act(() => call('transfer', { p_stay: id, p_bed: moveTo, p_note: moveNote }), 'Patient moved. The old bed is marked for cleaning.', 'Could not move the patient', () => setMoving(false));
  const discharge = () => run(async () => {
    try {
      const r = await call<{ invoice_number: string; total: number; insurer_amount: number; insurer_invoice_number: string | null; deposit_applied: number; deposit_left: number }>('discharge', { p_stay: id, p_confirm: true, p_note: dischargeNote });
      toast.success(`Discharged. Invoice ${r.invoice_number} issued`, { detail: [`${money(r.total, data?.currency)} for the whole stay.`,
        r.insurer_invoice_number && `${money(r.insurer_amount, data?.currency)} billed to the insurer on ${r.insurer_invoice_number}.`,
        Number(r.deposit_applied) > 0 && `${money(r.deposit_applied, data?.currency)} paid from the deposit.`,
        Number(r.deposit_left) > 0 && `${money(r.deposit_left, data?.currency)} of the deposit is left to refund.`].filter(Boolean).join(' ') });
      setDischarging(false);
      await load();
    } catch (err: any) { toast.error('Could not discharge', { detail: err.message }); }
  });

  if (error) return <div className="stack"><SchedulerNav /><p className="error">{error}</p><Link href="/saas/scheduler/wards">Back to wards</Link></div>;
  if (router.isReady && !id) return <div className="stack"><SchedulerNav /><p className="error">Open a stay from the Hotel page.</p></div>;
  if (!data) return <div className="stack"><SchedulerNav /><div className="card"><SkeletonTable rows={6} columns={4} /></div></div>;

  const { stay, patient } = data;
  const open = stay.status === 'admitted';
  const writable = open && data.can_write;
  const vitals = data.chart.filter((c) => c.kind === 'vitals');
  const estimate = Number(data.charged_total) + Number(data.pending_bed_amount);

  return (
    <div className="stack">
      <SchedulerNav />
      <Link href="/saas/scheduler/wards" className="small">Back to wards</Link>
      <div className="page-head">
        <div>
          <h1>{patient.name} <span className={`badge ${open ? 'active' : 'closed'}`}>{open ? 'Admitted' : 'Discharged'}</span></h1>
          <p className="muted">
            {[`Stay ${stay.number}`, data.bed && `${data.bed.ward}, bed ${data.bed.label}`, `admitted ${dateTimeText(stay.admitted_at)}`, stay.doctor && `under ${stay.doctor}`,
              ageText(patient.date_of_birth), patient.sex].filter(Boolean).join(' · ')}
          </p>
          {stay.reason && <p>Reason: {stay.reason}</p>}
          {patient.allergies && <p><span className="badge overdue">Allergies</span> {patient.allergies}</p>}
        </div>
        <div className="row-actions">
          <Link className="button ghost" href={`/saas/scheduler/patient?id=${patient.id}`}>Full patient record</Link>
          {writable && <button onClick={() => { setMoving(true); setMoveTo(''); }}>Move to another bed</button>}
          {writable && <button className="primary" onClick={() => setDischarging(true)}>Discharge and bill</button>}
        </div>
      </div>

      {!open && (
        <div className="card">
          <p>Discharged {dateTimeText(stay.discharged_at)}. {stay.invoice_id && <>Invoice <Link href={`/saas/accounting/invoice/${stay.invoice_id}`}>{stay.invoice_number}</Link> for {money(stay.invoice_amount, data.currency)}.</>}</p>
          {stay.discharge_note && <p className="muted">{stay.discharge_note}</p>}
        </div>
      )}

      <div className="stats">
        <div className="card"><div className="stat-label">Charged so far</div><div className="stat-value">{money(data.charged_total, data.currency)}</div></div>
        {open && <div className="card"><div className="stat-label">Bed days not posted yet</div><div className="stat-value">{data.pending_bed_days}</div><div className="muted small">{money(data.pending_bed_amount, data.currency)}</div></div>}
        {open && <div className="card"><div className="stat-label">Bill if discharged today</div><div className="stat-value">{money(estimate, data.currency)}</div></div>}
        <div className="card"><div className="stat-label">Last vitals</div><div className="stat-value small">{vitals[0] ? vitalsText(vitals[0]) : '—'}</div></div>
      </div>

      <section className="card stack">
        <h2>Nursing chart</h2>
        {writable && (
          <form className="stack" onSubmit={(e) => { e.preventDefault(); addEntry(); }}>
            <div className="row-actions" role="radiogroup" aria-label="Kind of entry">
              {(['vitals', 'medication', 'note'] as const).map((k) => (
                <button type="button" key={k} className={entry.kind === k ? 'primary' : 'ghost'} onClick={() => setEntry({ kind: k })}>
                  {k === 'vitals' ? 'Vitals' : k === 'medication' ? 'Medicine given' : 'Note'}
                </button>
              ))}
            </div>
            <div className="form-grid">
              {entry.kind === 'vitals' && <>
                <Field label="Temperature °C" k="temp_c" step="0.1" entry={entry} setEntry={setEntry} />
                <Field label="Pulse" k="pulse" entry={entry} setEntry={setEntry} />
                <Field label="Breaths a minute" k="resp_rate" entry={entry} setEntry={setEntry} />
                <Field label="Blood pressure (top)" k="bp_sys" entry={entry} setEntry={setEntry} />
                <Field label="Blood pressure (bottom)" k="bp_dia" entry={entry} setEntry={setEntry} />
                <Field label="Oxygen %" k="spo2" entry={entry} setEntry={setEntry} />
                <Field label="Pain (0 to 10)" k="pain" entry={entry} setEntry={setEntry} />
                <label>How alert
                  <select value={entry.consciousness || ''} onChange={(e) => setEntry({ ...entry, consciousness: e.target.value })}>
                    <option value="">Not checked</option><option value="A">Alert</option><option value="C">Newly confused</option>
                    <option value="V">Responds to voice</option><option value="P">Responds to pain</option><option value="U">Unresponsive</option>
                  </select>
                </label>
                <label className="checkbox"><input type="checkbox" checked={entry.on_oxygen === 'true'} onChange={(e) => setEntry({ ...entry, on_oxygen: e.target.checked ? 'true' : 'false' })} />On extra oxygen</label>
              </>}
              {entry.kind === 'medication' && <>
                <label>Medicine<input required value={entry.drug || ''} onChange={(e) => setEntry({ ...entry, drug: e.target.value })} /></label>
                <label>Dose<input required value={entry.dose || ''} onChange={(e) => setEntry({ ...entry, dose: e.target.value })} placeholder="500 mg" /></label>
                <label>How given<input value={entry.route || ''} onChange={(e) => setEntry({ ...entry, route: e.target.value })} placeholder="By mouth, IV…" /></label>
              </>}
              <label>{entry.kind === 'note' ? 'Note' : 'Comment'}<textarea rows={2} required={entry.kind === 'note'} value={entry.note || ''} onChange={(e) => setEntry({ ...entry, note: e.target.value })} /></label>
            </div>
            <div className="actions"><button className="primary" disabled={busy}>Add to chart</button></div>
          </form>
        )}
        {data.chart.length === 0 ? <p className="muted">Nothing charted yet.</p> : (
          <div className="table-wrap">
            <table>
              <thead><tr><th>When</th><th>Entry</th><th>By</th></tr></thead>
              <tbody>
                {data.chart.map((c) => (
                  <tr key={c.id}>
                    <td>{dateTimeText(c.at)}</td>
                    <td className="wrap">
                      {c.kind === 'vitals' && <><strong>Vitals</strong> {vitalsText(c)}</>}
                      {c.kind === 'medication' && <><strong>Given</strong> {c.drug}, {c.dose}{c.route ? `, ${c.route}` : ''}</>}
                      {c.kind === 'note' && <strong>Note</strong>}
                      {c.note && <div>{c.note}</div>}
                    </td>
                    <td className="muted">{c.by || '—'}</td>
                  </tr>
                ))}
              </tbody>
            </table>
          </div>
        )}
      </section>

      <HospitalExtra stayId={stay.id} writable={writable} currency={data.currency} onChange={load} />

      <section className="card stack">
        <h2>Charges on this stay</h2>
        <p className="muted small">Each day (in the hospital's time zone, set in Scheduler settings) from admission up to the day before discharge is charged at the rate of the bed the patient was in at the end of that day. Wards billed by the hour charge each started hour instead. Services are added here as they happen.</p>
        <div className="table-wrap">
          <table>
            <thead><tr><th>Charge</th><th>Qty</th><th>Price</th><th>Total</th><th /></tr></thead>
            <tbody>
              {data.charges.length === 0 && <tr><td colSpan={5} className="muted">No charges posted yet.</td></tr>}
              {data.charges.map((c) => (
                <tr key={c.id}>
                  <td>{c.description}</td><td>{Number(c.quantity)}</td><td>{money(c.unit_price, data.currency)}</td><td>{money(c.total, data.currency)}</td>
                  <td>{writable && ['service', 'pharmacy', 'theatre'].includes(c.kind) && <button className="ghost small" disabled={busy} onClick={() => removeCharge(c.id)}>Remove</button>}</td>
                </tr>
              ))}
            </tbody>
          </table>
        </div>
        {writable && (
          <form className="form-grid" onSubmit={(e) => { e.preventDefault(); addCharge(); }}>
            <label>Service<input required value={charge.description} onChange={(e) => setCharge({ ...charge, description: e.target.value })} placeholder="X-ray, lab test, theatre…" /></label>
            <label>Quantity<input type="number" min="0.01" step="any" required value={charge.quantity} onChange={(e) => setCharge({ ...charge, quantity: e.target.value })} /></label>
            <label>Price each<input type="number" min="0" step="0.01" required value={charge.unit_price} onChange={(e) => setCharge({ ...charge, unit_price: e.target.value })} /></label>
            <div className="actions"><button disabled={busy}>Add charge</button></div>
          </form>
        )}
      </section>

      <section className="card stack">
        <h2>Beds during this stay</h2>
        <div className="table-wrap">
          <table>
            <thead><tr><th>Ward and bed</th><th>Rate a day</th><th>From</th><th>To</th><th>Note</th></tr></thead>
            <tbody>
              {data.moves.map((m) => (
                <tr key={m.id}><td>{m.ward}, bed {m.bed}</td><td>{money(m.daily_rate, data.currency)}</td><td>{dateTimeText(m.from_at)}</td><td>{m.to_at ? dateTimeText(m.to_at) : 'Now'}</td><td className="muted">{m.note || ''}</td></tr>
              ))}
            </tbody>
          </table>
        </div>
      </section>

      {moving && (
        <Modal title="Move to another bed" onClose={() => setMoving(false)}>
          <form className="stack" onSubmit={(e) => { e.preventDefault(); if (moveTo) move(); }}>
            {(data.free_beds || []).length === 0 ? <p className="muted">There are no free, clean beds right now.</p> : (
              <label>New bed
                <select required value={moveTo} onChange={(e) => setMoveTo(e.target.value)}>
                  <option value="">Choose a bed</option>
                  {(data.free_beds || []).map((b) => <option key={b.id} value={b.id}>{b.ward}, bed {b.label} ({money(b.daily_rate, data.currency)} a day)</option>)}
                </select>
              </label>
            )}
            <label>Why<input value={moveNote} onChange={(e) => setMoveNote(e.target.value)} placeholder="Optional" /></label>
            <div className="actions"><button className="primary" disabled={busy || !moveTo}>Move patient</button><button type="button" className="ghost" onClick={() => setMoving(false)}>Cancel</button></div>
          </form>
        </Modal>
      )}

      {discharging && (
        <Modal title={`Discharge ${patient.name}`} onClose={() => setDischarging(false)}>
          <div className="stack">
            <p>This posts the remaining bed days, frees the bed for cleaning, closes the chart, applies any deposit, bills the insurer's approved share separately, and issues <strong>one invoice of about {money(estimate, data.currency)}</strong> to {patient.contact_name || 'the linked contact'}. The invoice goes straight into the books and can&rsquo;t be undone here, only voided in Invoicing.</p>
            {!patient.contact_id && <p className="error">This patient has no linked contact. Link one on the patient record first.</p>}
            <label>Discharge note<textarea rows={3} value={dischargeNote} onChange={(e) => setDischargeNote(e.target.value)} placeholder="Instructions, follow-up, medicines to take home" /></label>
            <div className="actions">
              <button className="primary" disabled={busy || !patient.contact_id} onClick={discharge}>{busy ? 'Discharging…' : 'Yes, discharge and issue the invoice'}</button>
              <button className="ghost" onClick={() => setDischarging(false)}>Cancel</button>
            </div>
          </div>
        </Modal>
      )}
    </div>
  );
}

function Field({ label, k, step, entry, setEntry }: { label: string; k: string; step?: string; entry: Record<string, string>; setEntry: (e: Record<string, string>) => void }) {
  return <label>{label}<input type="number" step={step || '1'} value={entry[k] || ''} onChange={(e) => setEntry({ ...entry, [k]: e.target.value })} /></label>;
}

function vitalsText(c: Chart) {
  return [c.temp_c !== null && `${Number(c.temp_c)} °C`, c.pulse !== null && `pulse ${c.pulse}`, c.resp_rate !== null && `breaths ${c.resp_rate}`,
    c.bp_sys !== null && `BP ${c.bp_sys}/${c.bp_dia ?? '?'}`, c.spo2 !== null && `O₂ ${c.spo2}%`, c.pain !== null && `pain ${c.pain}/10`].filter(Boolean).join(', ');
}
