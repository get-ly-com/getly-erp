import { FormEvent, useState } from 'react';
import Modal from '@/components/Modal';
import { toast } from '@/components/Toast';
import { STAGE_LABEL, ShipmentStage } from '@/components/OrderTrack';
import { downloadCsv, parseCsv } from '@/lib/csv';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';

// Owner side of the shipment timeline (migration 6972): move a parcel along, change its expected date,
// paste a courier's status file, and set a courier's tracking link and usual delivery days.

// Stages an owner can set by hand. "Delivered" stays on its own button because it settles cash on delivery.
const MANUAL_STAGES: ShipmentStage[] = ['picked_up', 'in_transit', 'out_for_delivery', 'failed'];
const MAX_ROWS = 2000;

export function stageBadge(s: { status: string; stage?: ShipmentStage; late?: boolean }): [string, string] {
  if (s.status !== 'booked') return [s.status === 'delivered' ? 'paid' : s.status === 'returned' ? 'void' : 'cancelled', STAGE_LABEL[s.status as ShipmentStage] || s.status];
  if (s.stage === 'failed') return ['cancelled', STAGE_LABEL.failed];
  if (s.late) return ['cancelled', `Late · ${STAGE_LABEL[s.stage || 'booked']}`];
  return ['pending', STAGE_LABEL[s.stage || 'booked']];
}

export function UpdateShipment({ shipment, onClose, onDone }: { shipment: any; onClose: () => void; onDone: () => void }) {
  const [form, setForm] = useState({ stage: 'in_transit' as ShipmentStage, note: '', location: '', expected: shipment.expected_date || '' });
  const [problem, setProblem] = useState('');
  const { busy, run } = useSubmit();
  const submit = (e: FormEvent) => {
    e.preventDefault();
    return run(async () => {
      try {
        await rpc('commerce', 'shipment_update', { p_id: shipment.id, p_stage: form.stage, p_data: { note: form.note, location: form.location } });
        if (form.expected && form.expected !== shipment.expected_date) {
          await rpc('commerce', 'shipment_set_expected', { p_id: shipment.id, p_date: form.expected });
        }
        toast.success(`${shipment.awb}: ${STAGE_LABEL[form.stage]}`);
        onDone();
      } catch (err: any) { setProblem(err.message); }
    });
  };
  const events: any[] = shipment.events || [];
  return (
    <Modal title={`Update ${shipment.awb}`} onClose={onClose}>
      <form onSubmit={submit}>
        <p className="muted small">The shopper sees this on their tracking page.</p>
        <div className="form-grid">
          <label>What happened
            <select value={form.stage} onChange={(e) => setForm({ ...form, stage: e.target.value as ShipmentStage })}>
              {MANUAL_STAGES.map((k) => <option key={k} value={k}>{STAGE_LABEL[k]}</option>)}
            </select>
          </label>
          <label>Where<input value={form.location} onChange={(e) => setForm({ ...form, location: e.target.value })} maxLength={80} placeholder="Optional, e.g. Dubai hub" /></label>
          <label>{form.stage === 'failed' ? 'Why it failed' : 'Note for the shopper'}
            <input value={form.note} onChange={(e) => setForm({ ...form, note: e.target.value })} maxLength={200} required={form.stage === 'failed'} placeholder={form.stage === 'failed' ? 'e.g. No one home' : 'Optional'} />
          </label>
          <label>Expected by<input type="date" value={form.expected} onChange={(e) => setForm({ ...form, expected: e.target.value })} /></label>
        </div>
        {events.length > 0 && (
          <ol className="small muted" style={{ paddingLeft: 18 }}>
            {events.map((x, n) => <li key={n}>{STAGE_LABEL[x.stage as ShipmentStage] || x.stage} · {new Date(x.at).toLocaleString()}{x.location ? ` · ${x.location}` : ''}{x.note ? ` · ${x.note}` : ''}</li>)}
          </ol>
        )}
        {problem && <p className="error">{problem}</p>}
        <div className="form-actions"><button type="submit" className="primary" disabled={busy}>{busy ? 'Saving…' : 'Save update'}</button><button type="button" onClick={onClose}>Cancel</button></div>
      </form>
    </Modal>
  );
}

export function ImportTracking({ couriers, onClose, onDone }: { couriers: any[]; onClose: () => void; onDone: () => void }) {
  const [courier, setCourier] = useState(couriers[0]?.id || '');
  const [lines, setLines] = useState<any[] | null>(null);
  const [result, setResult] = useState<any>(null);
  const [problem, setProblem] = useState('');
  const { busy, run } = useSubmit();
  const readFile = async (file: File) => {
    setProblem(''); setResult(null);
    const table = parseCsv(await file.text()).filter((r) => r.some((c) => c.trim()));
    const head = (table[0] || []).map((h) => h.trim().toLowerCase().replace(/[^a-z]+/g, '_'));
    const find = (...names: string[]) => head.findIndex((h) => names.some((n) => h === n || h.includes(n)));
    const awb = find('awb', 'tracking', 'cn', 'consignment');
    const stage = find('status', 'stage', 'event');
    const at = find('date', 'time', 'at');
    const where = find('location', 'city', 'hub', 'where');
    const note = find('note', 'remark', 'reason', 'comment');
    if (awb < 0 || stage < 0) { setProblem('The file needs a tracking number (awb) column and a status column.'); return; }
    const found = table.slice(1).map((r) => ({
      awb: (r[awb] || '').trim(), stage: (r[stage] || '').trim(),
      at: at >= 0 ? (r[at] || '').trim() : '', location: where >= 0 ? (r[where] || '').trim() : '', note: note >= 0 ? (r[note] || '').trim() : ''
    })).filter((l) => l.awb);
    if (found.length > MAX_ROWS) { setProblem(`Up to ${MAX_ROWS.toLocaleString()} rows at a time. Split the file.`); return; }
    setLines(found);
  };
  const submit = (e: FormEvent) => {
    e.preventDefault();
    if (!lines?.length) return;
    return run(async () => {
      try { const res = await rpc('commerce', 'shipment_import_events', { p_courier: courier, p_rows: lines }); setResult(res); toast.success(`${res.updated} updates added`); }
      catch (err: any) { setProblem(err.message); }
    });
  };
  return (
    <Modal title="Import courier tracking" onClose={result ? onDone : onClose}>
      <form onSubmit={submit}>
        <p className="muted small">Use the status file your courier sends. Common words like “out for delivery”, “OFD”, “undelivered” and “POD” are understood. “Delivered” settles cash on delivery the same way as the Delivered button.</p>
        <div className="form-grid">
          <label>Courier<select value={courier} onChange={(e) => setCourier(e.target.value)}>{couriers.map((c) => <option key={c.id} value={c.id}>{c.name}</option>)}</select></label>
        </div>
        <div className="form-actions"><button type="button" className="small" onClick={() => downloadCsv('tracking-template.csv', [['awb', 'status', 'date', 'location', 'note'], ['TCS100001', 'Out for delivery', '2026-12-18 09:30', 'Karachi', '']])}>Download template</button></div>
        <label>CSV file<input type="file" accept=".csv,text/csv" onChange={(e) => e.target.files?.[0] && readFile(e.target.files[0])} /></label>
        {lines && !result && <p>{lines.length} rows found.</p>}
        {result && (
          <div className="stack small">
            <p style={{ margin: 0 }}><strong>{result.updated}</strong> added · {result.already_had} already there · {result.problems.length} not used</p>
            {result.problems.length > 0 && (
              <ul style={{ margin: 0, paddingLeft: 18, maxHeight: 200, overflowY: 'auto' }}>
                {result.problems.map((p: any) => <li key={p.row}>Row {p.row} {p.awb && <code>{p.awb}</code>}: {p.problem}</li>)}
              </ul>
            )}
          </div>
        )}
        {problem && <p className="error">{problem}</p>}
        <div className="form-actions">
          {!result && <button type="submit" className="primary" disabled={busy || !lines?.length}>{busy ? 'Importing…' : 'Add to timelines'}</button>}
          <button type="button" onClick={result ? onDone : onClose}>{result ? 'Done' : 'Cancel'}</button>
        </div>
      </form>
    </Modal>
  );
}

export function CourierTrackingFields({ value, onChange }: { value: { tracking_url: string; default_days: string }; onChange: (v: { tracking_url: string; default_days: string }) => void }) {
  return (
    <>
      <label>Tracking link<input value={value.tracking_url} onChange={(e) => onChange({ ...value, tracking_url: e.target.value })} maxLength={300} placeholder="https://courier.com/track?n={awb}" /></label>
      <label>Usual delivery days<input type="number" min={0} max={60} value={value.default_days} onChange={(e) => onChange({ ...value, default_days: e.target.value })} /></label>
    </>
  );
}

export function EditCourier({ courier, onClose, onDone }: { courier: any; onClose: () => void; onDone: () => void }) {
  const [form, setForm] = useState({
    name: courier.name, account_number: courier.account_number || '', awb_prefix: courier.awb_prefix,
    tracking_url: courier.tracking_url || '', default_days: String(courier.default_days ?? 3)
  });
  const [problem, setProblem] = useState('');
  const { busy, run } = useSubmit();
  const submit = (e: FormEvent) => {
    e.preventDefault();
    return run(async () => {
      try { await rpc('commerce', 'save_courier', { p_id: courier.id, p_data: form }); toast.success('Courier saved'); onDone(); }
      catch (err: any) { setProblem(err.message); }
    });
  };
  return (
    <Modal title={`Edit ${courier.name}`} onClose={onClose}>
      <form onSubmit={submit}>
        <div className="form-grid">
          <label>Name<input value={form.name} onChange={(e) => setForm({ ...form, name: e.target.value })} required maxLength={80} /></label>
          <label>Your account number<input value={form.account_number} onChange={(e) => setForm({ ...form, account_number: e.target.value })} maxLength={60} /></label>
          <label>Tracking prefix<input value={form.awb_prefix} onChange={(e) => setForm({ ...form, awb_prefix: e.target.value.toUpperCase() })} maxLength={8} /></label>
          <CourierTrackingFields value={form} onChange={(v) => setForm({ ...form, ...v })} />
        </div>
        <p className="muted small">Put <code>{'{awb}'}</code> where the tracking number goes. Shoppers get a button to the courier’s own page.</p>
        {problem && <p className="error">{problem}</p>}
        <div className="form-actions"><button type="submit" className="primary" disabled={busy}>{busy ? 'Saving…' : 'Save'}</button><button type="button" onClick={onClose}>Cancel</button></div>
      </form>
    </Modal>
  );
}
