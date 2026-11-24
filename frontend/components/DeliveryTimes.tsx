import { FormEvent, useEffect, useState } from 'react';
import { useAccount } from '@/components/AppShell';
import ErrorNotice from '@/components/ErrorNotice';
import { toast } from '@/components/Toast';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';
import s from '@/styles/shop.module.css';

// Delivery times (migration 1509): the product page turns these into "Arrives Thu 27 Nov to Mon 1 Dec"
// and "Order in 2h 10m and we send it today". 40% of shoppers won't buy without a delivery date (Narvar 2025).
export default function DeliveryTimes() {
  const account = useAccount();
  const canEdit = !!account?.isManager;
  const [form, setForm] = useState<any>(null);
  const [problem, setProblem] = useState('');
  const { busy, run } = useSubmit();
  const toForm = (d: any) => ({ dispatch_days: d?.dispatch_days ?? '', transit_days_min: d?.transit_days_min ?? '', transit_days_max: d?.transit_days_max ?? '', cutoff_hour: d?.cutoff_hour ?? '' });
  useEffect(() => { rpc('commerce', 'get_delivery_promise').then((d) => setForm(toForm(d))).catch((err: any) => setProblem(err.message)); }, []);
  if (!form) return problem ? <ErrorNotice message={problem} /> : null;
  const set = (k: string, v: string) => setForm((f: any) => ({ ...f, [k]: v }));
  const save = (e: FormEvent) => {
    e.preventDefault();
    return run(async () => {
      setProblem('');
      try {
        setForm(toForm(await rpc('commerce', 'save_delivery_promise', { p_data: form })));
        toast.success('Delivery times saved', { detail: 'Product pages show the arrival date now' });
      } catch (err: any) { setProblem(err.message); }
    });
  };
  return (
    <form onSubmit={save}>
      <section className="card" aria-labelledby="dt-h">
        <h3 id="dt-h" className={s.title}>Delivery times <span className="muted small">shown as an arrival date on every product</span></h3>
        <fieldset disabled={!canEdit} style={{ border: 0, padding: 0, margin: 0 }}>
          <div className="form-grid">
            <label>Days to send<input type="number" min="0" max="30" value={form.dispatch_days} onChange={(e) => set('dispatch_days', e.target.value)} placeholder="e.g. 0 for same day" />
              <span className="muted small">Working days before the parcel leaves</span></label>
            <label>Same-day cut-off<select value={form.cutoff_hour} onChange={(e) => set('cutoff_hour', e.target.value)}>
              <option value="">No cut-off</option>
              {Array.from({ length: 24 }, (_, h) => <option key={h} value={h}>{`${String(h).padStart(2, '0')}:00`}</option>)}
            </select><span className="muted small">Orders before this time count from today</span></label>
            <label>Courier takes, at least<input type="number" min="0" max="60" value={form.transit_days_min} onChange={(e) => set('transit_days_min', e.target.value)} placeholder="e.g. 1" />
              <span className="muted small">Working days</span></label>
            <label>Courier takes, at most<input type="number" min="0" max="60" value={form.transit_days_max} onChange={(e) => set('transit_days_max', e.target.value)} placeholder="e.g. 3" /></label>
          </div>
          <ErrorNotice message={problem} />
          {canEdit && <div className="form-actions"><button className="primary" disabled={busy}>Save delivery times</button></div>}
        </fieldset>
      </section>
    </form>
  );
}
