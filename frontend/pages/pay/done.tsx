import Head from 'next/head';

// Where a customer lands after paying from the till's QR code. The till sees the payment by itself.
export default function PaidDone() {
  return (
    <main style={{ maxWidth: 520, margin: '0 auto', paddingBlock: 64, paddingLeft: 'max(16px, env(safe-area-inset-left, 0px))', paddingRight: 'max(16px, env(safe-area-inset-right, 0px))', textAlign: 'center' }}>
      <Head><title>Payment received</title><meta name="robots" content="noindex" /></Head>
      <h1>Payment received</h1>
      <p className="muted">Thank you. The till has your payment, so you can close this page.</p>
    </main>
  );
}
