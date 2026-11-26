import Head from 'next/head';
import Link from 'next/link';
import { useRouter } from 'next/router';
import { useEffect, useState } from 'react';
import p from '@/styles/public.module.css';

// Where the company's gateway sends a visitor after saving a card for their booking. Checks the setup with the gateway and saves it.
export default function CardSaved() {
  const router = useRouter();
  const token = typeof router.query.token === 'string' ? router.query.token : '';
  const session = typeof router.query.session === 'string' ? router.query.session : '';
  const [info, setInfo] = useState<any>(null);
  const [error, setError] = useState('');

  useEffect(() => {
    if (!router.isReady) return;
    if (!/^[0-9a-f]{64}$/.test(token) || !session) {
      setError('This link is not complete.');
      return;
    }
    fetch(`/api/savecard/${token}?session=${encodeURIComponent(session)}`)
      .then(async (r) => {
        const out = await r.json().catch(() => null);
        if (!r.ok) throw new Error(out?.error || 'The card couldn’t be saved.');
        setInfo(out);
      })
      .catch((err) => setError(err.message));
  }, [router.isReady, token, session]);

  const card = info?.saved;
  return (
    <>
      <Head><title>Card saved</title><meta name="robots" content="noindex" /></Head>
      <main className={p.page}>
        <div className={p.panel}>
          <div className={p.done}>
            {error ? (
              <>
                <h1>Card not saved</h1>
                <p>{error}</p>
              </>
            ) : !info ? (
              <p role="status">Checking with the payment provider…</p>
            ) : (
              <>
                <h1>Card saved</h1>
                <p>{card ? `${String(card.brand || 'Card').replace(/^\w/, (c: string) => c.toUpperCase())} ending ${card.last4 || '····'}` : 'Your card'} is saved for
                  this booking. It is only charged for a no-show or a late cancellation, under the company&apos;s cancellation policy.</p>
              </>
            )}
            {token && <p><Link href={`/book/cancel/${token}`}>Back to your booking</Link></p>}
          </div>
        </div>
      </main>
    </>
  );
}
