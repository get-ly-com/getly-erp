import { FormEvent, useEffect, useState } from 'react';
import Modal from '@/components/Modal';
import { toast } from '@/components/Toast';
import { rpc } from '@/lib/db';
import { CLASS_LABEL, addDays, cur, errorText } from '@/lib/revenue';
import { today } from '@/lib/api';
import useSubmit from '@/lib/useSubmit';
import r from '@/styles/revenue.module.css';

// A trip request with its estimate. The policy check runs in the database as you type,
// so what you see here is exactly what the approver sees.

export type Estimate = {
  ready: boolean; currency: string; days: number; nights: number; tier: number; tier_listed: boolean; hotel_cap: number; hotel_total: number;
  per_diem_rate: number | null; per_diem_place: string | null; per_diem_full_days: number | null; per_diem_travel_days: number | null;
  travel_day_percent: number; per_diem_total: number; allowed_class: string | null; lead_days: number; est_total: number;
  flags: { code: string; reason: string }[]; notes: { code: string; reason: string }[];
};

export function EstimateBox({ est, compact }: { est: Estimate | null; compact?: boolean }) {
  if (!est || !est.ready) return <p className="muted small">Choose the dates to see the estimate and the policy check.</p>;
  const c = est.currency;
  return (
    <div className={r.stack}>
      <ul className={r.flags}>
        {est.flags.length === 0 && <li className={r.ok}>Within the travel policy.</li>}
        {est.flags.map((f) => <li key={f.code}>{f.reason}</li>)}
        {est.notes.map((n) => <li key={n.code} className={r.note}>{n.reason}</li>)}
      </ul>
      {!compact && (
        <p className={r.maths}>
          {est.days} {est.days === 1 ? 'day' : 'days'}, {est.nights} {est.nights === 1 ? 'night' : 'nights'}. Hotel cap {cur(est.hotel_cap, c)} a night (tier {est.tier}{est.tier_listed ? '' : ', city not listed'}).
          {est.per_diem_rate !== null && <> Per diem for {est.per_diem_place}: <code>{cur(est.per_diem_rate, c)} × {est.per_diem_full_days} full {est.per_diem_full_days === 1 ? 'day' : 'days'}
            + {cur(est.per_diem_rate, c)} × {est.per_diem_travel_days} travel {est.per_diem_travel_days === 1 ? 'day' : 'days'} × {est.travel_day_percent}%</code> = <strong>{cur(est.per_diem_total, c)}</strong>.</>}
          {' '}Estimated total <strong>{cur(est.est_total, c)}</strong>.
        </p>
      )}
    </div>
  );
}

export default function TripForm({ employees, row, onClose, onSaved }: {
  employees: { id: string; name: string; is_me: boolean }[]; row?: any; onClose: () => void; onSaved: (id: string) => void;
}) {
  const me = employees.find((e) => e.is_me);
  const start = addDays(today(), 21);
  const [form, setForm] = useState<any>({
    employee_id: row?.employee_id || me?.id || '', purpose: row?.purpose || '', origin_city: row?.origin_city || '', destination_city: row?.destination_city || '',
    destination_country: row?.destination_country || '', depart_date: row?.depart_date || start, return_date: row?.return_date || addDays(start, 2),
    travel_mode: row?.travel_mode || 'flight', flight_class: row?.flight_class || 'economy', flight_hours: row?.flight_hours ?? '',
    est_transport: row?.est_transport ?? '', hotel_nightly: row?.hotel_nightly ?? '', est_ground: row?.est_ground ?? '', est_other: row?.est_other ?? '',
    justification: row?.justification || ''
  });
  const [est, setEst] = useState<Estimate | null>(null);
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  const set = (k: string, v: any) => setForm((f: any) => ({ ...f, [k]: v }));

  useEffect(() => {
    const timer = setTimeout(() => {
      rpc<Estimate>('revenue', 'trip_estimate_preview', { p_data: form }).then(setEst).catch(() => setEst(null));
    }, 250);
    return () => clearTimeout(timer);
  }, [form]);

  const save = (submit: boolean) => run(async () => {
    try {
      const id = await rpc<string>('revenue', 'save_trip', { p_id: row?.id || null, p_data: form });
      if (submit) await rpc('revenue', 'trip_action', { p_id: id, p_action: 'submit', p_data: {} });
      toast.success(submit ? 'Sent for approval' : 'Trip saved', { detail: submit ? 'The approver gets an alert' : 'Send it for approval when ready' });
      await onSaved(id);
      onClose();
    } catch (err) { setError(errorText(err)); }
  });
  const submit = (e: FormEvent) => { e.preventDefault(); save(true); };
  const flagged = (est?.flags.length || 0) > 0;

  return (
    <Modal title={row ? 'Change trip request' : 'New trip request'} onClose={onClose}>
      <form onSubmit={submit}>
        <div className="form-grid">
          <label>Who is travelling
            <select required value={form.employee_id} onChange={(e) => set('employee_id', e.target.value)}>
              <option value="">Choose a person</option>
              {employees.map((e) => <option key={e.id} value={e.id}>{e.name}{e.is_me ? ' (you)' : ''}</option>)}
            </select>
          </label>
          <label>What for<input required maxLength={300} value={form.purpose} onChange={(e) => set('purpose', e.target.value)} placeholder="Trade show and buyer meetings" /></label>
          <label>From (city)<input required maxLength={100} value={form.origin_city} onChange={(e) => set('origin_city', e.target.value)} /></label>
          <label>To (city)<input required maxLength={100} value={form.destination_city} onChange={(e) => set('destination_city', e.target.value)} /></label>
          <label>Country code<input required maxLength={2} value={form.destination_country} onChange={(e) => set('destination_country', e.target.value.toUpperCase())} placeholder="US, GB, CO" /></label>
          <label>Leave<input required type="date" value={form.depart_date} onChange={(e) => set('depart_date', e.target.value)} /></label>
          <label>Back<input required type="date" min={form.depart_date} value={form.return_date} onChange={(e) => set('return_date', e.target.value)} /></label>
          <label>Travel by
            <select value={form.travel_mode} onChange={(e) => set('travel_mode', e.target.value)}>
              <option value="flight">Plane</option><option value="train">Train</option><option value="car">Car</option><option value="other">Other</option>
            </select>
          </label>
          {form.travel_mode === 'flight' && <>
            <label>Class
              <select value={form.flight_class} onChange={(e) => set('flight_class', e.target.value)}>
                {Object.entries(CLASS_LABEL).map(([k, v]) => <option key={k} value={k}>{v}</option>)}
              </select>
            </label>
            <label>Longest flight (hours)<input type="number" min="0.1" max="30" step="0.1" value={form.flight_hours} onChange={(e) => set('flight_hours', e.target.value)} /></label>
          </>}
        </div>
        <h4 className={r.title} style={{ marginTop: 'var(--s-3)' }}>Estimated costs <span className="muted small">{est?.currency}</span></h4>
        <div className="form-grid">
          <label>{form.travel_mode === 'flight' ? 'Flights' : 'Tickets or mileage'}<input type="number" min="0" step="0.01" value={form.est_transport} onChange={(e) => set('est_transport', e.target.value)} /></label>
          <label>Hotel, per night<input type="number" min="0" step="0.01" value={form.hotel_nightly} onChange={(e) => set('hotel_nightly', e.target.value)} />
            {est?.ready && <span className="muted small">Cap {cur(est.hotel_cap, est.currency)}; {est.nights} {est.nights === 1 ? 'night' : 'nights'} = {cur(est.hotel_total, est.currency)}</span>}</label>
          <label>Taxis and local travel<input type="number" min="0" step="0.01" value={form.est_ground} onChange={(e) => set('est_ground', e.target.value)} /></label>
          <label>Other (fees, visas)<input type="number" min="0" step="0.01" value={form.est_other} onChange={(e) => set('est_other', e.target.value)} /></label>
        </div>
        <EstimateBox est={est} />
        {(flagged || form.justification) && (
          <label>Why the trip needs this{flagged ? ' (needed to send it)' : ''}<textarea rows={2} maxLength={1000} value={form.justification} onChange={(e) => set('justification', e.target.value)} /></label>
        )}
        <p className="muted small">Booking is done with your usual travel site or agent. After approval, add the booking reference to the trip.</p>
        {error && <p className="error">{error}</p>}
        <div className="form-actions">
          <button className="primary" disabled={busy}>Send for approval</button>
          <button type="button" disabled={busy} onClick={() => save(false)}>Save draft</button>
          <button type="button" onClick={onClose}>Cancel</button>
        </div>
      </form>
    </Modal>
  );
}
