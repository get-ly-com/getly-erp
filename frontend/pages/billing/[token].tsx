import { FormEvent, useState } from 'react';
import { fmtDate, fmtMoney, publicRpc, PublicShell, usePublicData } from '@/components/PublicPage';
import { lookProps, useShopLook } from '@/lib/shopLook';

// Public: a customer's own subscription page, opened from the link the company shares (billing.portal_link).
// Cancelling asks why first; if the company has a save offer for that reason, it is shown before anything ends.
export default function SubscriptionPage() {
  const { token, data, error, reload } = usePublicData<any>('sub_portal_cancel_info');
  // A subscription bought in the web shop wears the shop's theme
  const look = useShopLook({ kind: 'billing', token: typeof token === 'string' ? token : '' });
  const [step, setStep] = useState<'' | 'reason' | 'offer' | 'done'>('');
  const [reason, setReason] = useState('');
  const [note, setNote] = useState('');
  const [offer, setOffer] = useState<any>(null);
  const [message, setMessage] = useState('');
  const [problem, setProblem] = useState('');
  const [busy, setBusy] = useState(false);

  const every = (d: any) => (d.interval_count === 1 ? d.interval_unit : `${d.interval_count} ${d.interval_unit}s`);

  const pickReason = async (e: FormEvent) => {
    e.preventDefault();
    setProblem(''); setBusy(true);
    try {
      const found = await publicRpc('sub_portal_cancel_offer', { p_token: token, p_reason: reason });
      if (found) { setOffer(found); setStep('offer'); } else { await answer(false, null); }
    } catch (err: any) { setProblem(err.message); } finally { setBusy(false); }
  };

  const answer = async (accept: boolean, offerId: string | null) => {
    setProblem(''); setBusy(true);
    try {
      const r: any = await publicRpc('sub_portal_cancel_respond', { p_token: token, p_offer: offerId, p_reason: reason, p_accept: accept, p_note: note || null });
      setMessage(r.message); setStep('done');
      await reload();
    } catch (err: any) { setProblem(err.message); } finally { setBusy(false); }
  };

  return (
    <div {...lookProps(look)} style={{ minHeight: '100vh', ...(lookProps(look).style || {}) }}>
    <PublicShell title={data ? `${data.company}: your subscription` : 'Your subscription'} error={error} loading={!data}>
      {data && (
        <div className="stack">
          <header><p className="muted small">{data.company}</p><h1>Your subscription {data.number}</h1></header>
          <div className="card">
            <p style={{ marginTop: 0 }}><strong>{fmtMoney(data.period_amount, data.currency)}</strong> every {every(data)}</p>
            {data.lines.map((l: any, i: number) => <p key={i} className="small" style={{ margin: '4px 0' }}>{l.name}{l.quantity > 1 ? ` × ${l.quantity}` : ''}</p>)}
            <p className="muted small">
              {data.status === 'paused' ? 'Paused. ' : data.status === 'cancelled' ? 'Cancelled. ' : ''}
              {data.cancel_at_period_end ? `Ends on ${fmtDate(data.next_billing_date)}.` : data.status !== 'cancelled' && data.status !== 'paused' && data.next_billing_date ? `Next bill on ${fmtDate(data.next_billing_date)}.` : ''}
            </p>
          </div>

          {step === 'done' && <div className="card" role="status"><p style={{ margin: 0 }}>{message}</p></div>}

          {step === '' && data.can_cancel && (
            <button type="button" onClick={() => setStep('reason')}>Cancel my subscription</button>
          )}

          {step === 'reason' && (
            <form className="card" onSubmit={pickReason}>
              <h2>Before you go, why are you leaving?</h2>
              <div className="stack" style={{ gap: 6 }}>
                {data.reasons.map((r: any) => (
                  <label key={r.value} className="check"><input type="radio" name="reason" value={r.value} checked={reason === r.value} onChange={() => setReason(r.value)} required /> {r.label}</label>
                ))}
              </div>
              <label>Anything else? (optional)<textarea rows={2} maxLength={500} value={note} onChange={(e) => setNote(e.target.value)} /></label>
              {problem && <p className="small" role="alert">{problem}</p>}
              <div className="form-actions">
                <button className="primary" disabled={busy || !reason}>Continue</button>
                <button type="button" onClick={() => setStep('')}>Keep my subscription</button>
              </div>
            </form>
          )}

          {step === 'offer' && offer && (
            <div className="card">
              <h2>{offer.headline}</h2>
              {offer.message && <p>{offer.message}</p>}
              {offer.type === 'discount' && <p>Pay {fmtMoney(offer.new_amount, offer.currency)} instead of {fmtMoney(offer.current_amount, offer.currency)} for your next {offer.bills} {offer.bills === 1 ? 'bill' : 'bills'}.</p>}
              {offer.type === 'pause' && <p>Pause for {offer.months} {offer.months === 1 ? 'month' : 'months'}. Nothing is billed and it starts again on {fmtDate(offer.resume_on)}.</p>}
              {offer.type === 'downgrade' && <p>Switch to {offer.plan_name} for {fmtMoney(offer.new_amount, offer.currency)} instead of {fmtMoney(offer.current_amount, offer.currency)}.</p>}
              {problem && <p className="small" role="alert">{problem}</p>}
              <div className="form-actions">
                <button type="button" className="primary" disabled={busy} onClick={() => answer(true, offer.id)}>Yes, I’ll stay</button>
                <button type="button" disabled={busy} onClick={() => answer(false, offer.id)}>No thanks, cancel</button>
              </div>
            </div>
          )}

          <p className="muted small">Keep this link private. Anyone with it can manage this subscription.</p>
        </div>
      )}
    </PublicShell>
    </div>
  );
}
