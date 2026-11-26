import { useEffect, useState } from 'react';
import p from '@/styles/public.module.css';

// On a visitor's booking: save a card for no-show and late-cancel fees on the company's own gateway page
// (Stripe, Adyen, Tap or Mollie; migration 1040). Shows nothing unless the service has such a fee and the
// company's gateway can save cards. The card number goes to the gateway only.
export default function SaveCardOffer({ token }: { token: string }) {
  const [info, setInfo] = useState<any>(null);
  const [agree, setAgree] = useState(false);
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState('');

  useEffect(() => {
    if (!token) return;
    fetch(`/api/savecard/${encodeURIComponent(token)}`).then((r) => (r.ok ? r.json() : null)).then(setInfo).catch(() => setInfo(null));
  }, [token]);

  if (!info || (!info.offer && !info.saved)) return null;

  if (info.saved) {
    return (
      <div className={p.keep}>
        <p><strong>Card saved.</strong> {info.saved.brand ? String(info.saved.brand).replace(/^\w/, (c: string) => c.toUpperCase()) : 'Card'} ending {info.saved.last4 || '····'}
          {info.saved.exp ? `, expires ${info.saved.exp}` : ''}. It is only charged for a no-show or a late cancellation. Ask the company to remove it at any time.</p>
      </div>
    );
  }

  const gateway = String(info.gateway || 'Stripe');

  const save = async () => {
    setBusy(true);
    setError('');
    try {
      const r = await fetch(`/api/savecard/${encodeURIComponent(token)}`, {
        method: 'POST', headers: { 'Content-Type': 'application/json' }, body: JSON.stringify({ agree: true })
      });
      const out = await r.json().catch(() => null);
      if (!r.ok || !out?.url) throw new Error(out?.error || 'The card page couldn’t be opened. Please try again.');
      window.location.href = out.url;
    } catch (err: any) {
      setError(err.message);
      setBusy(false);
    }
  };

  return (
    <div className={p.keep}>
      <p><strong>Save a card for this booking.</strong> {info.hold
          ? 'Nothing is charged now. Your bank may show a small hold for a card check, which is released automatically.'
          : 'Nothing is charged now.'} You type your card on {gateway}&apos;s secure page; we never see the number.
        {info.test_mode ? ` (Test mode: use a ${gateway} test card.)` : ''}</p>
      <label style={{ display: 'flex', gap: 8, alignItems: 'flex-start' }}>
        <input type="checkbox" checked={agree} onChange={(e) => setAgree(e.target.checked)} style={{ marginTop: 4 }} />
        <span>{info.consent}</span>
      </label>
      {error && <p className="error" role="alert">{error}</p>}
      <p><button type="button" className="primary" disabled={!agree || busy} onClick={save}>{busy ? 'Opening…' : `Save card with ${gateway}`}</button></p>
    </div>
  );
}
