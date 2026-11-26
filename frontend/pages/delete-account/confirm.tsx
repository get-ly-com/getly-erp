import Head from 'next/head';
import { useRouter } from 'next/router';
import { useState } from 'react';

// Opened from the "Confirm you want to delete your Get-ly account" email (migration 1010).
// Opening the page does nothing; only the button files the request.
export default function ConfirmAccountDeletion() {
  const router = useRouter();
  const token = typeof router.query.token === 'string' ? router.query.token : '';
  const [state, setState] = useState<'ready' | 'busy' | 'done' | 'error'>('ready');
  const [message, setMessage] = useState('');
  const [number, setNumber] = useState<number | null>(null);

  const confirm = async () => {
    setState('busy');
    try {
      const response = await fetch('/api/account/delete-confirm', { method: 'POST', headers: { 'Content-Type': 'application/json' }, body: JSON.stringify({ token }) });
      const body = await response.json().catch(() => ({}));
      if (!response.ok) throw new Error(body.error || 'That didn’t work. Please try again.');
      setNumber(body.number ?? null);
      setState('done');
    } catch (err: any) {
      setMessage(err.message);
      setState('error');
    }
  };

  return (
    <main style={{ maxWidth: 560, margin: '64px auto', padding: '0 16px', lineHeight: 1.55 }}>
      <Head><title>Delete your Get-ly account</title><meta name="robots" content="noindex" /></Head>
      <div className="card" style={{ display: 'grid', gap: 14 }}>
        <h1 style={{ margin: 0 }}>Delete your Get-ly account</h1>
        {state === 'done' ? (
          <>
            <p role="status" style={{ margin: 0 }}><strong>Done. Your request is in{number ? ` (reference #${number})` : ''}.</strong></p>
            <p className="muted" style={{ margin: 0 }}>We will delete your account and personal data within 30 days and email you when it is finished. If you are the only owner of a company, we will first ask whether to hand it over or close it. Changed your mind? Email support@get-ly.com before then.</p>
          </>
        ) : !token ? (
          <p style={{ margin: 0 }}>This link isn’t complete. Open it straight from the email, or ask again at <a href="https://get-ly.com/delete-account/">get-ly.com/delete-account</a>.</p>
        ) : (
          <>
            <p style={{ margin: 0 }}>Press the button to confirm you want Get-ly to delete your account and personal data. We do it within 30 days and email you when it is done.</p>
            <p className="muted" style={{ margin: 0 }}>Records the law makes us keep, such as invoices, may stay for as long as tax rules require. <a href="https://get-ly.com/privacy/#delete">How deletion works</a></p>
            {state === 'error' && <p role="alert" style={{ margin: 0, color: 'var(--danger)' }}>{message}</p>}
            <div><button className="danger primary" disabled={state === 'busy'} onClick={confirm}>{state === 'busy' ? 'Sending…' : 'Yes, delete my account'}</button></div>
          </>
        )}
      </div>
    </main>
  );
}
