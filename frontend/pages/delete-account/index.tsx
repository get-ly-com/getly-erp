import Head from 'next/head';
import { FormEvent, useState } from 'react';

// "Delete my account" for people who can't sign in (same flow as https://get-ly.com/delete-account/ and
// Settings > Delete my account). We email a link to confirm; nothing is deleted until it is used.
export default function RequestAccountDeletion() {
  const [email, setEmail] = useState('');
  const [state, setState] = useState<'ready' | 'busy' | 'sent' | 'error'>('ready');
  const [message, setMessage] = useState('');

  const submit = async (e: FormEvent) => {
    e.preventDefault();
    setState('busy');
    try {
      const response = await fetch('/api/account/delete-request', { method: 'POST', headers: { 'Content-Type': 'application/json' }, body: JSON.stringify({ email }) });
      const body = await response.json().catch(() => ({}));
      if (!response.ok) throw new Error(body.error || 'That didn’t work. Please try again.');
      setState('sent');
    } catch (err: any) {
      setMessage(err.message);
      setState('error');
    }
  };

  return (
    <main style={{ maxWidth: 560, margin: '64px auto', padding: '0 16px', lineHeight: 1.55 }}>
      <Head><title>Delete your Get-ly account</title></Head>
      <div className="card" style={{ display: 'grid', gap: 14 }}>
        <h1 style={{ margin: 0 }}>Delete your Get-ly account</h1>
        {state === 'sent' ? (
          <p role="status" style={{ margin: 0 }}><strong>Check your email.</strong> If {email} has a Get-ly account, we sent it a link to confirm. It works for 24 hours. Nothing is deleted until you use it.</p>
        ) : (
          <form onSubmit={submit} style={{ display: 'grid', gap: 12 }}>
            <p style={{ margin: 0 }}>Type the email you sign in with. We will email you a link to confirm, then delete your account and personal data within 30 days.</p>
            <label style={{ display: 'grid', gap: 4 }}>Email<input type="email" required autoComplete="email" value={email} onChange={(e) => setEmail(e.target.value)} /></label>
            {state === 'error' && <p role="alert" style={{ margin: 0, color: 'var(--danger)' }}>{message}</p>}
            <div><button className="danger primary" disabled={state === 'busy'}>{state === 'busy' ? 'Sending…' : 'Email me the link'}</button></div>
            <p className="muted" style={{ margin: 0 }}>Signed in? You can also do this from Team and settings. <a href="https://get-ly.com/privacy/#delete">How deletion works</a></p>
          </form>
        )}
      </div>
    </main>
  );
}
