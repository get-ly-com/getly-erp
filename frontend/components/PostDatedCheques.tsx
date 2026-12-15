import NewTag from '@/components/NewTag';
import { FormEvent, useCallback, useEffect, useState } from 'react';
import { rpc } from '@/lib/db';
import { compactMoney } from '@/lib/format';
import { toast } from '@/components/Toast';

// Post-dated cheque tracker (migration 6190): maturity calendar, cheques past their date, bounced cheques and the cash impact
// against the 13-week forecast. Owners, admins and accountants only; for anyone else, or before 6190 is applied, nothing is drawn.

type Cheque = { id: string; direction: 'received' | 'issued'; cheque_number: string; bank_name: string | null; party: string; amount: number; cheque_date: string; status: string; days_until?: number; days_past?: number };
type Week = { week: number; start: string; end: string; in: number; out: number; net: number };
type Impact = { week: number; start: string; change: number; forecast_closing: number; adjusted_closing: number; forecast_below_min: boolean; adjusted_below_min: boolean };
type Tracker = {
  currency: string; sentence: string;
  open: { received_count: number; received_amount: number; issued_count: number; issued_amount: number };
  next_60: { in: number; out: number; net: number };
  weeks: Week[]; upcoming: Cheque[];
  past_maturity: { count: number; amount: number; items: Cheque[] };
  bounced: { count: number; amount: number; items: (Cheque & { bounced_on: string; reason: string | null })[];
    parties: { party: string; bounces_12m: number; unsettled: number; unsettled_amount: number; still_holding: number; still_holding_amount: number }[] };
  cash_impact: { sentence: string; weeks: Impact[] } | null;
};

const day = (d: string) => new Date(`${d}T00:00:00`).toLocaleDateString(undefined, { day: 'numeric', month: 'short' });
const EMPTY = { direction: 'received', cheque_number: '', party_name: '', bank_name: '', amount: '', cheque_date: '' };

export default function PostDatedCheques({ tenant }: { tenant: string }) {
  const [t, setT] = useState<Tracker | null>(null);
  const [form, setForm] = useState<typeof EMPTY | null>(null);
  const [busy, setBusy] = useState(false);

  const load = useCallback(() => rpc<Tracker>('analytics', 'pdc_tracker').then(setT).catch(() => setT(null)), []);
  useEffect(() => { setT(null); load(); }, [tenant, load]);

  const act = async (id: string, action: string, data: Record<string, unknown> = {}) => {
    setBusy(true);
    try { await rpc('accounting', 'pdc_update', { p_id: id, p_action: action, p_data: data }); await load(); }
    catch (e: any) { toast.error('Could not update the cheque', { detail: e.message }); }
    setBusy(false);
  };
  const bounce = (c: Cheque) => { const reason = window.prompt('Why did it bounce? (optional)'); if (reason !== null) act(c.id, 'bounce', { reason }); };
  const add = async (e: FormEvent) => {
    e.preventDefault();
    if (!form) return;
    setBusy(true);
    try { await rpc('accounting', 'pdc_add', { p_data: form }); setForm(null); await load(); }
    catch (err: any) { toast.error('Could not save the cheque', { detail: err.message }); }
    setBusy(false);
  };

  if (!t) return null;
  const m = (v: number) => compactMoney(Number(v) || 0, t.currency);
  const peak = Math.max(1, ...t.weeks.map((w) => Math.max(w.in, w.out)));
  const empty = !t.open.received_count && !t.open.issued_count && !t.bounced.count;
  const buttons = (c: Cheque) => (
    <span style={{ display: 'inline-flex', gap: 6 }}>
      {c.direction === 'received' && c.status === 'held' && <button disabled={busy} onClick={() => act(c.id, 'deposit')}>Deposited</button>}
      <button disabled={busy} onClick={() => act(c.id, 'clear')}>Cleared</button>
      <button disabled={busy} onClick={() => bounce(c)}>Bounced</button>
    </span>
  );
  const line = (c: Cheque, extra: string) => (
    <li key={c.id} style={{ display: 'flex', justifyContent: 'space-between', gap: 8, flexWrap: 'wrap' }}>
      <span>{c.direction === 'received' ? 'From' : 'To'} {c.party} · {c.cheque_number}{c.bank_name ? ` (${c.bank_name})` : ''} · {m(c.amount)} · {day(c.cheque_date)} {extra}</span>
      {buttons(c)}
    </li>
  );

  return (
    <section className="card stack" id="pdc" aria-label="Post-dated cheques">
      <div style={{ display: 'flex', justifyContent: 'space-between', alignItems: 'center' }}>
        <strong>Post-dated cheques</strong>
        <button onClick={() => setForm(form ? null : { ...EMPTY })}>{form ? 'Close' : 'Add a cheque'}</button>
      </div>
      {form && (
        <form className="stack" onSubmit={add}>
          <div className="form-grid">
            <label>Which way<select value={form.direction} onChange={(e) => setForm({ ...form, direction: e.target.value })}>
              <option value="received">Received from a customer</option><option value="issued">Issued to a supplier</option></select></label>
            <label>{form.direction === 'received' ? 'From' : 'To'}<input required value={form.party_name} onChange={(e) => setForm({ ...form, party_name: e.target.value })} /></label>
            <label>Cheque number<input required value={form.cheque_number} onChange={(e) => setForm({ ...form, cheque_number: e.target.value })} /></label>
            <label>Bank<input value={form.bank_name} onChange={(e) => setForm({ ...form, bank_name: e.target.value })} /></label>
            <label>Amount<input required type="number" min="0.01" step="0.01" value={form.amount} onChange={(e) => setForm({ ...form, amount: e.target.value })} /></label>
            <label>Date on the cheque<input required type="date" value={form.cheque_date} onChange={(e) => setForm({ ...form, cheque_date: e.target.value })} /></label>
          </div>
          <div className="form-actions"><button className="primary" disabled={busy}>Save</button></div>
        </form>
      )}
      {empty ? <p className="muted" style={{ margin: 0 }}>No post-dated cheques recorded yet. Add the ones you hold or have issued to see when the money moves.</p> : (
        <>
          <p style={{ margin: 0 }}>{t.sentence}</p>
          <p className="muted" style={{ margin: 0 }}>
            Holding {t.open.received_count} received ({m(t.open.received_amount)}) · {t.open.issued_count} issued, not cleared ({m(t.open.issued_amount)})
          </p>
          <div aria-label="Cheques maturing per week, next 60 days" style={{ display: 'grid', gridTemplateColumns: 'repeat(9, 1fr)', gap: 4, alignItems: 'end', height: 90 }}>
            {t.weeks.map((w) => (
              <div key={w.week} title={`${day(w.start)} to ${day(w.end)}: in ${m(w.in)}, out ${m(w.out)}`} style={{ display: 'flex', flexDirection: 'column', justifyContent: 'flex-end', height: '100%', fontSize: 11, textAlign: 'center' }}>
                <div style={{ height: `${Math.round((w.in / peak) * 60)}px`, background: 'var(--ok, #067647)' }} />
                <div style={{ height: `${Math.round((w.out / peak) * 60)}px`, background: 'var(--warn, #b54708)' }} />
                <span><NewTag /><span className="muted">{day(w.start)}</span></span>
              </div>
            ))}
          </div>
          <p className="muted" style={{ margin: 0 }}>Green comes in, orange goes out, per week.</p>
        </>
      )}
      {t.past_maturity.count > 0 && (
        <div role="note"><strong>Past their date ({t.past_maturity.count}, {m(t.past_maturity.amount)})</strong>
          <ul>{t.past_maturity.items.slice(0, 8).map((c) => line(c, `· ${c.days_past} days ago`))}</ul></div>
      )}
      {t.bounced.count > 0 && (
        <div role="note"><strong>Bounced and not settled ({t.bounced.count}, {m(t.bounced.amount)})</strong>
          <ul>{t.bounced.items.slice(0, 8).map((c) => (
            <li key={c.id} style={{ display: 'flex', justifyContent: 'space-between', gap: 8, flexWrap: 'wrap' }}>
              <span>{c.party} · {c.cheque_number} · {m(c.amount)} · bounced {day(c.bounced_on)}{c.reason ? ` (${c.reason})` : ''}</span>
              <button disabled={busy} onClick={() => act(c.id, 'resolve')}>Mark settled</button>
            </li>))}</ul>
          {t.bounced.parties.filter((p) => p.still_holding > 0).map((p) => (
            <p key={p.party} className="muted" style={{ margin: 0 }}>{p.party}: {p.bounces_12m} bounced in 12 months, and you still hold {p.still_holding} of their cheques ({m(p.still_holding_amount)}).</p>
          ))}
        </div>
      )}
      {t.upcoming.length > 0 && (
        <div><strong>Next 60 days</strong><ul>{t.upcoming.slice(0, 10).map((c) => line(c, `· in ${c.days_until} days`))}</ul></div>
      )}
      {t.cash_impact && t.cash_impact.weeks.length > 0 && (
        <div>
          <strong>Against the 13-week forecast</strong>
          <p style={{ margin: 0 }}>{t.cash_impact.sentence}</p>
          <p className="muted" style={{ margin: 0 }}>
            {t.cash_impact.weeks.filter((w) => w.change !== 0).slice(0, 6)
              .map((w) => `${day(w.start)}: ${w.change > 0 ? '+' : ''}${m(w.change)} (closing ${m(w.adjusted_closing)} instead of ${m(w.forecast_closing)})`).join(' · ') || 'No week changes.'}
          </p>
          {t.cash_impact.weeks.some((w) => w.adjusted_below_min && !w.forecast_below_min) && (
            <p style={{ margin: 0, color: 'var(--danger, #b42318)' }}>
              With your cheques counted on their dates, cash gets tight from the week of {day(t.cash_impact.weeks.find((w) => w.adjusted_below_min && !w.forecast_below_min)!.start)}.
            </p>
          )}
        </div>
      )}
    </section>
  );
}
