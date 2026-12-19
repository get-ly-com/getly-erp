import { FormEvent, useEffect, useState } from 'react';
import { useRouter } from 'next/router';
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

          {typeof token === 'string' && <PaymentCard token={token} />}
          {typeof token === 'string' && <Included token={token} />}
          {typeof token === 'string' && <SwitchPlan token={token} currency={data.currency} onDone={reload} />}
          {typeof token === 'string' && <Account token={token} onChanged={reload} />}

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

// The card subscription payments are charged to, on the company's own gateway (migration 6970)
function PaymentCard({ token }: { token: string }) {
  const router = useRouter();
  const [info, setInfo] = useState<any>(null);
  const [agree, setAgree] = useState(false);
  const [busy, setBusy] = useState(false);
  const [problem, setProblem] = useState('');
  const [saved, setSaved] = useState(false);

  const call = async (method: string, query = '', body?: unknown) => {
    const r = await fetch(`/api/billing/card/${token}${query}`, {
      method, headers: body ? { 'Content-Type': 'application/json' } : undefined, body: body ? JSON.stringify(body) : undefined
    });
    const json = await r.json().catch(() => ({}));
    if (!r.ok) throw new Error(json?.error || 'That didn’t work. Please try again.');
    return json;
  };

  useEffect(() => {
    if (!router.isReady) return;
    const session = typeof router.query.session === 'string' ? router.query.session : '';
    (async () => {
      try {
        if (session) {
          setInfo(await call('GET', `?${new URLSearchParams(router.query as Record<string, string>).toString()}`));
          setSaved(true);
          router.replace(`/billing/${token}`, undefined, { shallow: true });
        } else {
          setInfo(await call('GET'));
        }
      } catch (err: any) {
        setProblem(err.message);
      }
    })();
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [router.isReady, token]);

  const add = async () => {
    setProblem(''); setBusy(true);
    try { window.location.href = (await call('POST', '', { agree: true })).url; } catch (err: any) { setProblem(err.message); setBusy(false); }
  };
  const remove = async () => {
    if (!window.confirm('Remove this card? Your bills will then come as invoices to pay by link.')) return;
    setProblem(''); setBusy(true);
    try { setInfo(await call('DELETE')); setSaved(false); } catch (err: any) { setProblem(err.message); } finally { setBusy(false); }
  };

  if (!info) return problem ? <p className="small" role="alert">{problem}</p> : null;
  if (!info.offer && !info.saved) return null;
  const card = info.saved;
  return (
    <div className="card">
      <h2 style={{ marginTop: 0 }}>Payment card</h2>
      {saved && card && <p role="status" className="small">Card saved. {Number(info.open_balance) > 0 ? 'Your open bill will be charged to it shortly.' : ''}</p>}
      {card ? (
        <p>{(card.brand || 'Card').toUpperCase()} ending {card.last4 || '····'}{card.exp ? `, expires ${card.exp}` : ''}
          {!info.saved_usable && <span className="muted small"> (this company changed its payment provider, so please add your card again)</span>}
        </p>
      ) : (
        <p className="muted">No card saved. {info.trial_end && new Date(info.trial_end) >= new Date() ? `Add one before your trial ends on ${fmtDate(info.trial_end)} so your subscription carries on.` : 'Each bill comes as an invoice to pay by link.'}</p>
      )}
      {Number(info.open_balance) > 0 && !card && <p className="small">You have an unpaid bill. Adding a card pays it automatically.</p>}
      {info.offer && (
        <>
          <label className="check small"><input type="checkbox" checked={agree} onChange={(e) => setAgree(e.target.checked)} /> {info.consent}</label>
          {info.test_mode && <p className="muted small">Test mode: use a test card, no real money moves.</p>}
          <p className="muted small">Your card is entered on {info.gateway}’s secure page. This company never sees your card number.</p>
        </>
      )}
      {problem && <p className="small" role="alert">{problem}</p>}
      <div className="form-actions">
        {info.offer && <button type="button" className="primary" disabled={busy || !agree} onClick={add}>{card ? 'Use a different card' : 'Add a card'}</button>}
        {card && <button type="button" disabled={busy} onClick={remove}>Remove card</button>}
      </div>
    </div>
  );
}

// What the subscription includes (migration 6972): features and limits from the company's plans
function Included({ token }: { token: string }) {
  const [features, setFeatures] = useState<any[]>([]);
  useEffect(() => {
    publicRpc('sub_portal_features', { p_token: token }).then((r: any) => setFeatures(r?.features || []), () => setFeatures([]));
  }, [token]);
  if (features.length === 0) return null;
  return (
    <div className="card">
      <h2 style={{ marginTop: 0 }}>What’s included</h2>
      <ul style={{ margin: 0, paddingLeft: 18 }}>
        {features.map((f) => <li key={f.key}>{f.label}{f.limit !== null && f.limit !== undefined ? `: up to ${Number(f.limit).toLocaleString()}` : ''}</li>)}
      </ul>
    </div>
  );
}

// Change plan without asking the company (migration 6972): only plans the company marked as open to switching.
// The price difference for the rest of this period is shown before anything changes.
function SwitchPlan({ token, currency, onDone }: { token: string; currency: string; onDone: () => Promise<any> | void }) {
  const [lines, setLines] = useState<any[]>([]);
  const [line, setLine] = useState('');
  const [plan, setPlan] = useState('');
  const [preview, setPreview] = useState<any>(null);
  const [busy, setBusy] = useState(false);
  const [problem, setProblem] = useState('');
  const [done, setDone] = useState('');

  const load = () => publicRpc('sub_portal_switch_options', { p_token: token }).then((r: any) => setLines((r || []).filter((l: any) => l.options?.length)), () => setLines([]));
  useEffect(() => { load(); }, [token]);

  const pick = async (lineId: string, planId: string) => {
    setLine(lineId); setPlan(planId); setPreview(null); setProblem(''); setDone('');
    if (!planId) return;
    try { setPreview(await publicRpc('sub_portal_switch', { p_token: token, p_line: lineId, p_plan: planId, p_preview: true })); } catch (err: any) { setProblem(err.message); }
  };
  const confirm = async () => {
    setBusy(true); setProblem('');
    try {
      await publicRpc('sub_portal_switch', { p_token: token, p_line: line, p_plan: plan, p_preview: false });
      setDone('Your plan has changed.'); setPreview(null); setPlan('');
      await onDone(); await load();
    } catch (err: any) { setProblem(err.message); } finally { setBusy(false); }
  };

  if (lines.length === 0 && !done) return null;
  return (
    <div className="card">
      <h2 style={{ marginTop: 0 }}>Change plan</h2>
      {done && <p role="status" className="small">{done}</p>}
      {lines.map((l) => (
        <label key={l.line_id}>Instead of {l.from}
          <select value={line === l.line_id ? plan : ''} onChange={(e) => pick(l.line_id, e.target.value)}>
            <option value="">Choose a plan</option>
            {l.options.map((o: any) => <option key={o.plan_id} value={o.plan_id}>{o.name}: {fmtMoney(o.unit_price, currency)}</option>)}
          </select>
        </label>
      ))}
      {preview && (
        <p className="small">
          {Number(preview.net) > 0 ? `You pay ${fmtMoney(preview.net, currency)} now for the rest of this period. ` : Number(preview.net) < 0 ? `${fmtMoney(-preview.net, currency)} credit comes off your next bill. ` : ''}
          From your next bill you pay {fmtMoney(preview.new_amount, currency)}.
        </p>
      )}
      {problem && <p className="small" role="alert">{problem}</p>}
      {preview && <div className="form-actions"><button type="button" className="primary" disabled={busy} onClick={confirm}>Change my plan</button></div>}
    </div>
  );
}

// Self-service (migration 6973): billing details, bills to view, print or pay, and pause when the company allows it
function Account({ token, onChanged }: { token: string; onChanged: () => Promise<any> | void }) {
  const [acc, setAcc] = useState<any>(null);
  const [editing, setEditing] = useState(false);
  const [form, setForm] = useState({ name: '', email: '', address: '', tax_number: '' });
  const [busy, setBusy] = useState(false);
  const [problem, setProblem] = useState('');
  const [done, setDone] = useState('');

  const load = () => publicRpc('sub_portal_account', { p_token: token }).then((r: any) => setAcc(r), () => setAcc(null));
  useEffect(() => { load(); }, [token]);

  const save = async (e: FormEvent) => {
    e.preventDefault();
    setBusy(true); setProblem('');
    try {
      setAcc(await publicRpc('sub_portal_update_details', { p_token: token, p_name: form.name, p_email: form.email, p_address: form.address, p_tax_number: form.tax_number }));
      setEditing(false); setDone('Your details are saved.');
    } catch (err: any) { setProblem(err.message); } finally { setBusy(false); }
  };
  const pause = async (on: boolean) => {
    if (on && !window.confirm('Pause your subscription? Nothing is billed while it is paused. You can start it again here.')) return;
    setBusy(true); setProblem('');
    try {
      setAcc(await publicRpc('sub_portal_pause', { p_token: token, p_pause: on }));
      setDone(on ? 'Your subscription is paused.' : 'Your subscription is running again.');
      await onChanged();
    } catch (err: any) { setProblem(err.message); } finally { setBusy(false); }
  };

  if (!acc) return null;
  const d = acc.details || {};
  const bills: any[] = acc.bills || [];
  return (
    <>
      <div className="card">
        <h2 style={{ marginTop: 0 }}>Billing details</h2>
        {done && <p role="status" className="small">{done}</p>}
        {!editing ? (
          <>
            <p className="small" style={{ margin: '4px 0' }}><strong>{d.name}</strong></p>
            <p className="small" style={{ margin: '4px 0' }}>{d.email || 'No email address'}</p>
            {d.address && <p className="small" style={{ margin: '4px 0', whiteSpace: 'pre-line' }}>{d.address}</p>}
            {d.tax_number && <p className="small" style={{ margin: '4px 0' }}>Tax number {d.tax_number}</p>}
            {acc.can_edit && <div className="form-actions"><button type="button" onClick={() => { setForm({ name: d.name || '', email: d.email || '', address: d.address || '', tax_number: d.tax_number || '' }); setEditing(true); setDone(''); }}>Change details</button></div>}
          </>
        ) : (
          <form onSubmit={save}>
            <label>Name or company<input required maxLength={160} value={form.name} onChange={(e) => setForm({ ...form, name: e.target.value })} /></label>
            <label>Email for bills<input required type="email" maxLength={254} value={form.email} onChange={(e) => setForm({ ...form, email: e.target.value })} /></label>
            <label>Address<textarea rows={3} maxLength={600} value={form.address} onChange={(e) => setForm({ ...form, address: e.target.value })} /></label>
            <label>Tax number (optional)<input maxLength={40} value={form.tax_number} onChange={(e) => setForm({ ...form, tax_number: e.target.value })} /></label>
            <div className="form-actions">
              <button className="primary" disabled={busy}>Save</button>
              <button type="button" onClick={() => setEditing(false)}>Cancel</button>
            </div>
          </form>
        )}
        {problem && <p className="small" role="alert">{problem}</p>}
      </div>

      {bills.length > 0 && (
        <div className="card">
          <h2 style={{ marginTop: 0 }}>Your bills</h2>
          <div className="table-wrap">
            <table>
              <thead><tr><th>Bill</th><th>Date</th><th className="num">Amount</th><th>Status</th><th></th></tr></thead>
              <tbody>
                {bills.map((b) => (
                  <tr key={b.id}>
                    <td>{b.number}</td>
                    <td>{fmtDate(b.date)}</td>
                    <td className="num">{fmtMoney(b.amount, b.currency)}</td>
                    <td>{b.status === 'paid' ? 'Paid' : Number(b.balance) > 0 ? `${fmtMoney(b.balance, b.currency)} to pay` : b.status}</td>
                    <td>
                      <a href={`/billing/${token}/bill/${b.id}`}>View or print</a>
                      {b.pay_token && <> · <a href={`/pay/${b.pay_token}`}>Pay</a></>}
                    </td>
                  </tr>
                ))}
              </tbody>
            </table>
          </div>
        </div>
      )}

      {acc.can_pause && (
        <div className="card">
          <h2 style={{ marginTop: 0 }}>{acc.status === 'paused' ? 'Paused' : 'Take a break'}</h2>
          <p className="small">{acc.status === 'paused' ? 'Nothing is billed while your subscription is paused.' : 'Pause your subscription and nothing is billed until you start it again.'}</p>
          <div className="form-actions">
            {acc.status === 'paused'
              ? <button type="button" className="primary" disabled={busy} onClick={() => pause(false)}>Start my subscription again</button>
              : <button type="button" disabled={busy} onClick={() => pause(true)}>Pause my subscription</button>}
          </div>
        </div>
      )}
    </>
  );
}
