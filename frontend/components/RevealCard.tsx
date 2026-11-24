import { RefObject, useEffect, useRef, useState } from 'react';
import Modal from '@/components/Modal';
import { partnerPost } from '@/lib/partnerApi';

// Shows an issued company card's full number, expiry and CVC with Stripe's Issuing Elements.
// The details are drawn by Stripe inside its own iframes: they never reach Get-ly's page code or server.
// Steps: get the publishable key and Stripe card id (checked: cardholder or owner/admin), let Stripe.js make
// a nonce, swap it on the server for a short-lived ephemeral key (this is logged), then mount the elements.
// The details hide themselves after a minute.

declare global { interface Window { Stripe?: any } }

const HIDE_AFTER = 60;
let stripeJs: Promise<void> | null = null;
function loadStripeJs() {
  if (window.Stripe) return Promise.resolve();
  if (!stripeJs) {
    stripeJs = new Promise((resolve, reject) => {
      const tag = document.createElement('script');
      tag.src = 'https://js.stripe.com/v3/';
      tag.async = true;
      tag.onload = () => resolve();
      tag.onerror = () => { stripeJs = null; reject(new Error('Stripe’s secure card display couldn’t be loaded. Check your connection and try again.')); };
      document.head.appendChild(tag);
    });
  }
  return stripeJs;
}

const STYLE = { base: { fontSize: '18px', fontFamily: 'ui-monospace, SFMono-Regular, Menlo, Consolas, monospace', letterSpacing: '0.04em', color: '#111827' } };

export default function RevealCard({ card, onClose }: { card: { id: string; name: string; last4: string }; onClose: () => void }) {
  const number = useRef<HTMLDivElement>(null), expiry = useRef<HTMLDivElement>(null), cvc = useRef<HTMLDivElement>(null);
  const copyNumber = useRef<HTMLDivElement>(null), copyCvc = useRef<HTMLDivElement>(null);
  const [state, setState] = useState<'loading' | 'shown' | 'hidden' | 'error'>('loading');
  const [error, setError] = useState('');
  const [left, setLeft] = useState(HIDE_AFTER);
  const [mode, setMode] = useState('');
  const mountedRef = useRef<any[]>([]);
  const wipe = () => { mountedRef.current.forEach((el) => { try { el.destroy(); } catch { /* already gone */ } }); mountedRef.current = []; };

  useEffect(() => {
    let cancelled = false;
    (async () => {
      try {
        const start = await partnerPost<any>('/api/spend/issuing', { action: 'reveal_start', card: card.id });
        setMode(start.mode);
        await loadStripeJs();
        if (cancelled) return;
        const stripe = window.Stripe(start.publishable_key);
        const made = await stripe.createEphemeralKeyNonce({ issuingCard: start.provider_card_id });
        if (made.error || !made.nonce) throw new Error(made.error?.message || 'Stripe couldn’t start the secure display');
        const key = await partnerPost<any>('/api/spend/issuing', { action: 'reveal', card: card.id, nonce: made.nonce });
        if (cancelled) return;
        const elements = stripe.elements();
        const opts = { issuingCard: key.provider_card_id, nonce: made.nonce, ephemeralKeySecret: key.ephemeral_key_secret, style: STYLE };
        const parts: [string, RefObject<HTMLDivElement | null>, any?][] = [
          ['issuingCardNumberDisplay', number], ['issuingCardExpiryDisplay', expiry], ['issuingCardCvcDisplay', cvc],
          ['issuingCardCopyButton', copyNumber, { toCopy: 'number' }], ['issuingCardCopyButton', copyCvc, { toCopy: 'cvc' }]
        ];
        for (const [type, ref, extra] of parts) {
          if (!ref.current) continue;
          const el = elements.create(type, type === 'issuingCardCopyButton' ? { ...extra, style: { base: { fontSize: '14px' } } } : opts);
          el.mount(ref.current);
          mountedRef.current.push(el);
        }
        setState('shown');
      } catch (err: any) {
        if (!cancelled) { setError(err.message || 'The card couldn’t be shown'); setState('error'); }
      }
    })();
    return () => { cancelled = true; wipe(); };
  }, [card.id]);

  // Hide the details after a minute
  useEffect(() => {
    if (state !== 'shown') return;
    const t = setInterval(() => setLeft((n) => (n <= 1 ? 0 : n - 1)), 1000);
    return () => clearInterval(t);
  }, [state]);
  // When time is up, remove Stripe's frames entirely, not just hide them
  useEffect(() => { if (state === 'shown' && left === 0) { wipe(); setState('hidden'); } }, [left, state]);

  return (
    <Modal title={`${card.name} ••${card.last4}`} onClose={onClose}>
      <div className="stack" style={{ gap: 12 }}>
        {state === 'loading' && <p className="muted" role="status">Opening Stripe’s secure card display…</p>}
        {state === 'error' && <p className="notice" role="alert">{error}</p>}
        {state === 'hidden' && <p className="muted" role="status">The card details are hidden again. Close and choose Reveal to see them once more.</p>}
        <div style={{ display: state === 'shown' ? 'grid' : 'none', gap: 12 }} aria-live="polite">
          <div>
            <div className="muted small">Card number</div>
            <div style={{ display: 'flex', gap: 8, alignItems: 'center' }}><div ref={number} style={{ minWidth: 220, minHeight: 26 }} /><div ref={copyNumber} style={{ width: 24, height: 24 }} title="Copy the number" /></div>
          </div>
          <div style={{ display: 'flex', gap: 24, flexWrap: 'wrap' }}>
            <div><div className="muted small">Expires</div><div ref={expiry} style={{ minWidth: 80, minHeight: 26 }} /></div>
            <div><div className="muted small">CVC</div><div style={{ display: 'flex', gap: 8, alignItems: 'center' }}><div ref={cvc} style={{ minWidth: 50, minHeight: 26 }} /><div ref={copyCvc} style={{ width: 24, height: 24 }} title="Copy the CVC" /></div></div>
          </div>
          <p className="muted small" style={{ margin: 0 }}>
            Shown by Stripe{mode === 'test' ? ' (test mode)' : ''}; Get-ly never sees these details. They hide in {left} s. This reveal is recorded.
          </p>
        </div>
        <div className="form-actions"><button type="button" onClick={onClose}>Close</button></div>
      </div>
    </Modal>
  );
}
