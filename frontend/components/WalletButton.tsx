import { useEffect, useRef, useState } from 'react';
import { minorUnits } from '@/lib/walletMoney';

// Express checkout in the shop: Apple Pay, Google Pay or Link, through the company's own Stripe account
// (migration 6978). The wallet sheet collects the shopper's name, email, phone and address, the order is
// placed like any card order (commerce.shop_checkout), and the payment is confirmed on the pay link the
// order returns. The invoice is only marked paid after Stripe says so (/api/paylink/<token>?check=1).

export type WalletAddress = { name: string; email: string; phone: string; line1: string; line2: string; city: string; postcode: string; country: string };
export type WalletRate = { id: string; label: string; amount: number };

type Props = {
  slug: string;
  publishableKey: string;
  currency: string;
  country: string | null;                 // the Stripe account's country, if known
  label: string;                          // shown on the sheet, the shop's name
  goods: number;                          // order total before delivery
  delivery: boolean;                      // false when collecting in store
  ratesFor: (country: string, postcode: string) => Promise<{ rates: WalletRate[]; country: string }>;
  placeOrder: (address: WalletAddress, rateId: string, total: number) => Promise<string>;   // returns the pay link token
  onError: (message: string) => void;
};

declare global { interface Window { Stripe?: any } }

let loader: Promise<any> | null = null;
const loadStripe = () => {
  if (typeof window === 'undefined') return Promise.resolve(null);
  if (window.Stripe) return Promise.resolve(window.Stripe);
  loader = loader || new Promise((resolve, reject) => {
    const el = document.createElement('script');
    el.src = 'https://js.stripe.com/v3/';
    el.async = true;
    el.onload = () => resolve(window.Stripe);
    el.onerror = () => { loader = null; reject(new Error('Could not load the wallet')); };
    document.head.appendChild(el);
  });
  return loader;
};

export default function WalletButton(props: Props) {
  const box = useRef<HTMLDivElement>(null);
  const live = useRef(props);
  live.current = props;
  const request = useRef<any>(null);
  const [ready, setReady] = useState(false);
  const rate = useRef<WalletRate | null>(null);
  const placeCountry = useRef('');

  const totalWith = (r: WalletRate | null) => Math.round((live.current.goods + (live.current.delivery && r ? r.amount : 0)) * 100) / 100;

  // Build the wallet sheet once per shop and key; amounts are updated below as the cart changes
  useEffect(() => {
    let gone = false;
    let button: any = null;
    (async () => {
      try {
        // Register this web address on the merchant's Stripe account (Apple Pay needs it); best effort
        await fetch('/api/shop/wallet', { method: 'POST', headers: { 'Content-Type': 'application/json' }, body: JSON.stringify({ slug: props.slug }) }).catch(() => undefined);
        const StripeJs = await loadStripe();
        if (gone || !StripeJs) return;
        const stripe = StripeJs(props.publishableKey);
        const pr = stripe.paymentRequest({
          country: props.country || 'GB',
          currency: props.currency.toLowerCase(),
          total: { label: props.label.slice(0, 60) || 'Order', amount: minorUnits(totalWith(null), props.currency) },
          requestPayerName: true, requestPayerEmail: true, requestPayerPhone: true,
          requestShipping: props.delivery
        });
        const can = await pr.canMakePayment();
        if (gone || !can || !box.current) return;

        pr.on('shippingaddresschange', async (ev: any) => {
          const a = ev.shippingAddress || {};
          try {
            const out = await live.current.ratesFor(String(a.country || ''), String(a.postalCode || ''));
            placeCountry.current = out.country;
            if (!out.rates.length) { ev.updateWith({ status: 'invalid_shipping_address' }); return; }
            rate.current = out.rates[0];
            ev.updateWith({
              status: 'success',
              shippingOptions: out.rates.map((r) => ({ id: r.id, label: r.label.slice(0, 60), detail: '', amount: minorUnits(r.amount, live.current.currency) })),
              total: { label: live.current.label.slice(0, 60) || 'Order', amount: minorUnits(totalWith(rate.current), live.current.currency) }
            });
          } catch {
            ev.updateWith({ status: 'fail' });
          }
        });
        pr.on('shippingoptionchange', (ev: any) => {
          rate.current = { id: ev.shippingOption.id, label: ev.shippingOption.label, amount: ev.shippingOption.amount / (minorUnits(1, live.current.currency)) };
          ev.updateWith({ status: 'success', total: { label: live.current.label.slice(0, 60) || 'Order', amount: minorUnits(totalWith(rate.current), live.current.currency) } });
        });
        pr.on('paymentmethod', async (ev: any) => {
          const p = live.current;
          try {
            const a = ev.shippingAddress || {};
            const lines: string[] = Array.isArray(a.addressLine) ? a.addressLine : [];
            const address: WalletAddress = {
              name: String(ev.payerName || a.recipient || '').slice(0, 120),
              email: String(ev.payerEmail || ''), phone: String(ev.payerPhone || a.phone || '').slice(0, 40),
              line1: String(lines[0] || ''), line2: String(lines.slice(1).join(', ')), city: String(a.city || ''),
              postcode: String(a.postalCode || ''), country: placeCountry.current || String(a.country || '')
            };
            const total = totalWith(rate.current);
            const token = await p.placeOrder(address, p.delivery ? rate.current?.id || '' : '', total);
            const r = await fetch(`/api/paylink/${token}`, { method: 'POST', headers: { 'Content-Type': 'application/json' }, body: JSON.stringify({ wallet: true }) });
            const started = await r.json().catch(() => ({}));
            if (!r.ok || !started.client_secret) throw new Error(started.error || 'The payment didn’t start. Your order is saved: use the pay link in your email.');
            const first = await stripe.confirmCardPayment(started.client_secret, { payment_method: ev.paymentMethod.id }, { handleActions: false });
            if (first.error) { ev.complete('fail'); throw new Error(first.error.message || 'The payment didn’t go through'); }
            ev.complete('success');
            if (first.paymentIntent?.status === 'requires_action') {
              const second = await stripe.confirmCardPayment(started.client_secret);
              if (second.error) throw new Error(second.error.message || 'The payment didn’t go through');
            }
            // The pay page asks Stripe and records the payment, then shows the receipt
            window.location.assign(`/pay/${token}?paid=1`);
          } catch (err: any) {
            try { ev.complete('fail'); } catch { /* already completed */ }
            p.onError(err?.message || 'The payment didn’t go through');
          }
        });

        request.current = pr;
        button = stripe.elements().create('paymentRequestButton', { paymentRequest: pr, style: { paymentRequestButton: { type: 'buy', height: '48px' } } });
        button.mount(box.current);
        setReady(true);
      } catch {
        setReady(false);
      }
    })();
    return () => { gone = true; try { button?.destroy(); } catch { /* not mounted */ } request.current = null; setReady(false); };
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [props.slug, props.publishableKey, props.currency, props.delivery]);

  // Keep the amount on the sheet in step with the cart
  useEffect(() => {
    if (!request.current) return;
    try {
      request.current.update({ total: { label: props.label.slice(0, 60) || 'Order', amount: minorUnits(totalWith(rate.current), props.currency) } });
    } catch { /* the sheet is open; it uses the amounts from the address step */ }
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [props.goods, props.label, props.currency]);

  return (
    <div style={{ display: ready ? 'block' : 'none', marginBottom: 16 }}>
      <div ref={box} />
      <p className="muted small" style={{ textAlign: 'center', margin: '8px 0 0' }}>or fill in your details below</p>
    </div>
  );
}
