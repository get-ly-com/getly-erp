// Hosted terms page: /t/<public key>. Shows the live version and lets someone accept it with their email
// (migration 8550). Also what the "read the terms" link in the website snippet opens.
import Head from 'next/head';
import { useRouter } from 'next/router';
import { FormEvent, useEffect, useState } from 'react';
import p from '@/styles/public.module.css';

type Terms = { company: string; name: string; version: number; version_id: string; sha256: string; published_at: string; summary: string | null; body: string };
type Receipt = { receipt: string; version: number; sha256: string; accepted_at: string };

async function call<T>(body: Record<string, unknown>): Promise<T> {
  const r = await fetch('/api/docs/clickwrap', { method: 'POST', headers: { 'Content-Type': 'application/json' }, body: JSON.stringify(body) });
  const out = await r.json().catch(() => ({}));
  if (!r.ok) throw new Error(out?.error || 'Something went wrong. Please try again.');
  return out as T;
}

export default function TermsPage() {
  const { query, isReady } = useRouter();
  const key = typeof query.key === 'string' ? query.key : '';
  const [terms, setTerms] = useState<Terms | null>(null);
  const [error, setError] = useState('');
  const [email, setEmail] = useState('');
  const [name, setName] = useState('');
  const [agree, setAgree] = useState(false);
  const [busy, setBusy] = useState(false);
  const [done, setDone] = useState<Receipt | null>(null);

  useEffect(() => {
    if (!isReady) return;
    call<Terms>({ action: 'get', key }).then(setTerms).catch((e) => setError(e.message));
  }, [isReady, key]);

  const accept = async (e: FormEvent) => {
    e.preventDefault();
    if (!terms || !agree) return;
    setBusy(true); setError('');
    try { setDone(await call<Receipt>({ action: 'accept', key, version_id: terms.version_id, email, name })); }
    catch (err) { setError((err as Error).message); }
    setBusy(false);
  };

  const shell = (inner: React.ReactNode) => (
    <div className={p.page}>
      <Head><title>{terms ? `${terms.name} – ${terms.company}` : 'Terms'}</title><meta name="robots" content="noindex" /></Head>
      <main className={p.main} style={{ maxWidth: 820, margin: '0 auto', padding: 16 }}>{inner}</main>
    </div>
  );

  if (!terms) return shell(<div className={p.panel} role={error ? 'alert' : 'status'}>{error ? <><h1>These terms can’t be opened</h1><p>{error}</p></> : <p>Opening the terms…</p>}</div>);

  return shell(
    <>
      <div className={p.panel}>
        <p className="muted small" style={{ margin: 0 }}>{terms.company}</p>
        <h1 style={{ marginTop: 4 }}>{terms.name}</h1>
        <p className="muted small">Version {terms.version}, published {new Date(terms.published_at).toLocaleDateString()}{terms.summary ? ` · ${terms.summary}` : ''}</p>
        <div style={{ whiteSpace: 'pre-wrap', lineHeight: 1.6, maxHeight: '60vh', overflow: 'auto', border: '1px solid var(--border, #ddd)', borderRadius: 8, padding: 16 }}>{terms.body}</div>
      </div>
      <div className={p.panel}>
        {done ? (
          <div role="status">
            <h2>Thank you, you accepted version {done.version}</h2>
            <p className="small">Receipt {done.receipt} · {new Date(done.accepted_at).toLocaleString()}</p>
            <p className="muted small">Wording fingerprint (sha256): <code style={{ wordBreak: 'break-all' }}>{done.sha256}</code></p>
          </div>
        ) : (
          <form onSubmit={accept} className={p.form}>
            <label>Your email<input type="email" required maxLength={254} value={email} onChange={(e) => setEmail(e.target.value)} autoComplete="email" /></label>
            <label>Your name (optional)<input maxLength={200} value={name} onChange={(e) => setName(e.target.value)} autoComplete="name" /></label>
            <label style={{ display: 'flex', gap: 8, alignItems: 'flex-start' }}>
              <input type="checkbox" checked={agree} onChange={(e) => setAgree(e.target.checked)} required style={{ width: 'auto', marginTop: 4 }} />
              <span>I have read and agree to the {terms.name} (version {terms.version}).</span>
            </label>
            {error && <p role="alert" className="small" style={{ color: 'var(--danger, #b00020)' }}>{error}</p>}
            <button className="primary" disabled={!agree || busy}>{busy ? 'Saving…' : 'I agree'}</button>
            <p className="muted small">We keep a record of this acceptance: the version, the time, and the address and browser it came from.</p>
          </form>
        )}
      </div>
    </>
  );
}
