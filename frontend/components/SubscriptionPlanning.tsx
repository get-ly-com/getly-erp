import { CSSProperties, FormEvent, useEffect, useState } from 'react';
import { toast } from '@/components/Toast';
import { formatDate, money } from '@/lib/api';
import { rpc } from '@/lib/db';
import SubscriptionPrepaid from '@/components/SubscriptionPrepaid';

// On the subscription screen (migration 6972):
//   Planned changes - on a future date the plans, quantities or a coupon change by themselves (run each morning)
//   Bill usage early - an invoice goes out as soon as unbilled usage reaches an amount
//   What's included  - features and limits from the plans (the customer's app reads the same list)
//   Test clock       - what will happen over the coming months, from today's plans, coupons and planned changes

const SECTION_STYLE: CSSProperties = { display: 'grid', gap: 12 };
const TITLE_STYLE: CSSProperties = { margin: 0, fontSize: 'var(--text-md)' };
const STATUS: Record<string, string> = { pending: 'Planned', applied: 'Done', failed: 'Didn’t work' };

type Line = { plan_id: string; quantity: number };

export default function SubscriptionPlanning({ subId, canEdit }: { subId: string; canEdit?: boolean }) {
  const [info, setInfo] = useState<any>(null);
  const [plans, setPlans] = useState<any[]>([]);
  const [adding, setAdding] = useState(false);
  const [date, setDate] = useState('');
  const [lines, setLines] = useState<Line[]>([]);
  const [coupon, setCoupon] = useState('');
  const [note, setNote] = useState('');
  const [threshold, setThreshold] = useState('');
  const [clock, setClock] = useState<any>(null);
  const [months, setMonths] = useState(12);
  const [busy, setBusy] = useState(false);

  const load = () => rpc<any>('billing', 'usage_threshold_info', { p_sub: subId }).then((d) => {
    setInfo(d); setThreshold(d?.threshold == null ? '' : String(d.threshold));
  }, () => setInfo(null));
  useEffect(() => {
    load();
    rpc<any[]>('billing', 'plan_features_list').then((p) => setPlans(p || []), () => setPlans([]));
  }, [subId]);

  const run = async (fn: () => Promise<any>, ok: string) => {
    setBusy(true);
    try { await fn(); toast.success(ok); await load(); return true; } catch (err: any) { toast.error('That didn’t work', { detail: err.message }); return false; } finally { setBusy(false); }
  };

  const addChange = async (e: FormEvent) => {
    e.preventDefault();
    const done = await run(() => rpc('billing', 'schedule_add', {
      p_sub: subId, p_date: date, p_lines: lines.length ? lines : null, p_coupon: coupon || null, p_note: note || null
    }), 'Change planned');
    if (done) { setAdding(false); setDate(''); setLines([]); setCoupon(''); setNote(''); setClock(null); }
  };

  const showClock = async () => {
    setBusy(true);
    try { setClock(await rpc<any>('billing', 'test_clock', { p_sub: subId, p_months: months })); } catch (err: any) { toast.error('That didn’t work', { detail: err.message }); } finally { setBusy(false); }
  };

  if (!info) return null;
  const cur = info.currency;
  const schedule: any[] = info.schedule || [];
  const features: any[] = info.features || [];
  return (
    <>
      <section className="card" aria-labelledby="plan-title" style={SECTION_STYLE}>
        <h2 id="plan-title" style={TITLE_STYLE}>Planned changes</h2>
        {schedule.length === 0 && !adding && <p className="muted small" style={{ margin: 0 }}>Nothing planned. Plan a price rise, a move to another plan or a coupon on a future date.</p>}
        {schedule.map((f) => (
          <div key={f.id} className="small" style={{ display: 'flex', gap: 8, justifyContent: 'space-between', alignItems: 'start' }}>
            <div>
              <strong>{formatDate(f.starts_on)}</strong> · <span className={`badge ${f.status === 'failed' ? 'danger' : f.status === 'applied' ? 'active' : 'pending'}`}>{STATUS[f.status] || f.status}</span>
              <div>{[f.lines ? f.lines.map((l: any) => `${l.name}${l.quantity > 1 ? ` × ${l.quantity}` : ''}`).join(', ') : '', f.coupon_code ? `coupon ${f.coupon_code}` : ''].filter(Boolean).join(' and ')}</div>
              {f.note && <div className="muted">{f.note}</div>}
              {f.error && <div role="alert">{f.error}</div>}
            </div>
            {canEdit && f.status !== 'applied' && (
              <button type="button" className="small" disabled={busy} onClick={() => run(() => rpc('billing', 'schedule_remove', { p_phase: f.id }), 'Planned change removed')}>Remove</button>
            )}
          </div>
        ))}
        {canEdit && !adding && <div><button type="button" className="small" onClick={() => { setAdding(true); setLines([{ plan_id: plans[0]?.id || '', quantity: 1 }]); }}>Plan a change</button></div>}
        {adding && (
          <form className="stack" onSubmit={addChange}>
            <label>On<input type="date" required value={date} min={new Date(Date.now() + 864e5).toISOString().slice(0, 10)} onChange={(e) => setDate(e.target.value)} /></label>
            <fieldset>
              <legend>Plans from that date (leave empty to keep them)</legend>
              {lines.map((l, i) => (
                <div key={i} style={{ display: 'flex', gap: 8 }}>
                  <select value={l.plan_id} onChange={(e) => setLines(lines.map((x, j) => (j === i ? { ...x, plan_id: e.target.value } : x)))}>
                    {plans.map((p) => <option key={p.id} value={p.id}>{p.name}</option>)}
                  </select>
                  <input type="number" min={1} max={10000} style={{ width: 90 }} aria-label="Quantity" value={l.quantity}
                    onChange={(e) => setLines(lines.map((x, j) => (j === i ? { ...x, quantity: Number(e.target.value) || 1 } : x)))} />
                  <button type="button" className="small" onClick={() => setLines(lines.filter((_, j) => j !== i))}>Remove</button>
                </div>
              ))}
              <button type="button" className="small" onClick={() => setLines([...lines, { plan_id: plans[0]?.id || '', quantity: 1 }])}>Add a plan</button>
            </fieldset>
            <label>Coupon code from that date (optional)<input maxLength={40} value={coupon} onChange={(e) => setCoupon(e.target.value.toUpperCase())} /></label>
            <label>Note (optional)<input maxLength={300} value={note} onChange={(e) => setNote(e.target.value)} placeholder="For example: year-two price" /></label>
            <div className="form-actions">
              <button className="primary small" disabled={busy || !date}>Plan it</button>
              <button type="button" className="small" onClick={() => setAdding(false)}>Cancel</button>
            </div>
          </form>
        )}
      </section>

      {info.has_usage && (
        <section className="card" aria-labelledby="early-title" style={SECTION_STYLE}>
          <h2 id="early-title" style={TITLE_STYLE}>Bill usage early</h2>
          <p className="small" style={{ margin: 0 }}>Usage not billed yet: <strong>{money(info.unbilled, cur)}</strong></p>
          <p className="muted small" style={{ margin: 0 }}>When it reaches this amount, a bill goes out straight away instead of at the end of the period.</p>
          {canEdit && (
            <div style={{ display: 'flex', gap: 8, alignItems: 'end' }}>
              <label style={{ flex: 1 }}>Amount ({cur})<input type="number" min="0.01" step="0.01" value={threshold} onChange={(e) => setThreshold(e.target.value)} placeholder="No limit" /></label>
              <button type="button" className="small" disabled={busy} onClick={() => run(() => rpc('billing', 'usage_threshold_set', { p_sub: subId, p_amount: threshold === '' ? null : Number(threshold) }), threshold === '' ? 'Bills at the end of the period' : 'Saved')}>Save</button>
            </div>
          )}
        </section>
      )}

      {info.has_usage && <SubscriptionPrepaid subId={subId} currency={cur} canEdit={canEdit} />}

      {features.length > 0 && (
        <section className="card" aria-labelledby="incl-title" style={SECTION_STYLE}>
          <h2 id="incl-title" style={TITLE_STYLE}>What’s included</h2>
          <ul className="small" style={{ margin: 0, paddingLeft: 18 }}>
            {features.map((f) => <li key={f.key}>{f.label}{f.limit != null ? `: up to ${Number(f.limit).toLocaleString()}` : ''} <span className="muted">({f.key})</span></li>)}
          </ul>
        </section>
      )}

      <section className="card" aria-labelledby="clock-title" style={SECTION_STYLE}>
        <h2 id="clock-title" style={TITLE_STYLE}>Test clock</h2>
        <p className="muted small" style={{ margin: 0 }}>See what will happen to this subscription, month by month. Nothing is billed or changed.</p>
        <div style={{ display: 'flex', gap: 8, alignItems: 'end' }}>
          <label>Look ahead
            <select value={months} onChange={(e) => setMonths(Number(e.target.value))}>
              {[3, 6, 12, 24, 36].map((m) => <option key={m} value={m}>{m} months</option>)}
            </select>
          </label>
          <button type="button" className="small" disabled={busy} onClick={showClock}>Run the clock</button>
        </div>
        {clock && (
          <>
            {clock.steps.length === 0 ? <p className="small" style={{ margin: 0 }}>{clock.note}</p> : (
              <ol className="small" style={{ margin: 0, paddingLeft: 18 }}>
                {clock.steps.map((s: any, i: number) => <li key={i}><strong>{formatDate(s.on)}</strong>: {s.text}</li>)}
              </ol>
            )}
            {clock.steps.length > 0 && <p className="small" style={{ margin: 0 }}>Total billed by {formatDate(clock.until)}: <strong>{money(clock.total, cur)}</strong></p>}
            <p className="muted small" style={{ margin: 0 }}>{clock.note}</p>
          </>
        )}
      </section>
    </>
  );
}
