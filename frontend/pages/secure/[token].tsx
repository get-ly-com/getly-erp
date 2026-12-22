import Head from 'next/head';
import { useRouter } from 'next/router';
import { FormEvent, ReactNode, useCallback, useEffect, useRef, useState } from 'react';
import Icon from '@/components/Icon';
import { keyFromHash, openerFor, readerId } from '@/lib/secureMessage';
import useSubmit from '@/lib/useSubmit';
import p from '@/styles/public.module.css';

// Where someone reads a secure message: /secure/<token>#<key> (migration 8790, /api/secure). No login.
// Loading the page changes nothing, so mail scanners and link previews can't use a message up. The text is only
// fetched when the reader presses Show message, and is unscrambled here with the key from the address.

type Look = {
  state: string; company?: string; sender?: string; logo?: string | null; has_password?: boolean; burn?: boolean;
  expires_at?: string | null; salt?: string;
};
type Take = { ok: boolean; state?: string; tries_left?: number; ciphertext?: string; iv?: string; burned?: boolean };

const GONE: Record<string, [string, string]> = {
  read: ['This message has already been read', 'It was deleted after it was read. If that wasn’t you, tell the sender, so they can change whatever was in it.'],
  expired: ['This message has run out', 'Its time was up, so it was deleted. Ask the sender for a new one.'],
  deleted: ['This message was deleted', 'The sender’s company removed it. Ask them for a new one.'],
  none: ['We can’t find this message', 'Check that you have the whole link, or ask the sender for a new one.'],
  key: ['This link isn’t complete', 'The end of the link, after the # sign, is the key to this message, and it is missing or wrong. Copy the whole link and open it again. The message is still safe.']
};

async function ask<T>(body: Record<string, unknown>): Promise<T> {
  const response = await fetch('/api/secure', { method: 'POST', headers: { 'Content-Type': 'application/json' }, body: JSON.stringify(body) });
  const out = await response.json().catch(() => null);
  if (!response.ok || !out) throw new Error(out?.error || 'Something went wrong. Please try again.');
  return out as T;
}

export default function SecureMessagePage() {
  const router = useRouter();
  const token = typeof router.query.token === 'string' ? router.query.token : '';
  const [look, setLook] = useState<Look | null>(null);
  const [password, setPassword] = useState('');
  const [text, setText] = useState<string | null>(null);
  const [burned, setBurned] = useState(false);
  const [error, setError] = useState('');
  const [copied, setCopied] = useState('');
  const reader = useRef(''); // stands for this browser, so it can ask again if the answer gets lost on the way
  const { busy, run } = useSubmit();

  const load = useCallback(async () => {
    if (!token) return;
    setError('');
    try {
      const found = await ask<Look>({ action: 'look', token });
      setLook(found.state === 'active' && !keyFromHash(window.location.hash) ? { state: 'key' } : found);
    } catch (err: any) { setError(err.message); }
  }, [token]);
  useEffect(() => { load(); }, [load]);
  // Pasting the whole link over a cut-off one only changes the part after '#', which doesn't reload the page
  useEffect(() => {
    window.addEventListener('hashchange', load);
    return () => window.removeEventListener('hashchange', load);
  }, [load]);

  const show = (event: FormEvent) => {
    event.preventDefault();
    run(async () => {
      setError('');
      const key = keyFromHash(window.location.hash);
      if (!key || !look?.salt) { setLook({ state: 'key' }); return; }
      try {
        const opener = await openerFor(key, look.salt, look.has_password ? password : '');
        reader.current = reader.current || readerId();
        const out = await ask<Take>({ action: 'take', token, proof: opener.proof, password_proof: opener.passwordProof, reader: reader.current });
        if (out.ok && out.ciphertext && out.iv) {
          setText(await opener.open(out.ciphertext, out.iv));
          setBurned(Boolean(out.burned));
          setPassword('');
          if (out.burned) {
            // It arrived: have the server's copy removed now rather than in two minutes, and take the key out of the
            // address bar and this tab's history
            ask({ action: 'done', token, reader: reader.current }).catch(() => undefined);
            const path = window.location.pathname;
            window.history.replaceState({ ...window.history.state, url: path, as: path }, '', path);
          }
          return;
        }
        if (out.state === 'locked') setError('Too many wrong tries. Wait 15 minutes, then try again.');
        else if (out.state === 'wrong') setError(`That password isn’t right. ${out.tries_left} ${out.tries_left === 1 ? 'try' : 'tries'} left before a 15 minute wait.`);
        else if (out.state === 'badkey') setLook({ state: 'key' });
        else setLook({ state: out.state || 'none' });
      } catch (err: any) { setError(`${err.message || 'The message couldn’t be opened.'} Keep this page open and press Show message again within two minutes.`); }
    });
  };

  const copy = async () => {
    try { await navigator.clipboard.writeText(text || ''); setCopied('yes'); } catch { setCopied('no'); }
  };

  const shell = (body: ReactNode) => (
    <div className={p.page}>
      <Head>
        <title>Secure message</title>
        <meta name="robots" content="noindex, nofollow, noarchive" />
        <meta name="referrer" content="no-referrer" />
      </Head>
      <main className={p.narrow}>
        {look?.company && (
          <div className={p.brand}>
            {look.logo
              // eslint-disable-next-line @next/next/no-img-element
              ? <img src={look.logo} alt="" referrerPolicy="no-referrer" style={{ height: 40, maxWidth: 160, objectFit: 'contain' }} />
              : <div className={p.logo} aria-hidden="true">{look.company.charAt(0).toUpperCase()}</div>}
            <div><div className={p.brandName}>{look.company}</div><div className={p.brandLine}>Secure message from {look.sender}</div></div>
          </div>
        )}
        <div className={p.panel}><div className={p.main}>{body}</div></div>
        <p className={p.foot}><Icon name="lock" size={14} /> Encrypted in the sender’s browser and opened in yours</p>
      </main>
    </div>
  );

  if (text !== null) {
    return shell(
      <>
        <h2>Your message</h2>
        <pre tabIndex={0} aria-label="Message" style={{ margin: 0, padding: 16, background: 'var(--sunken)', borderRadius: 'var(--r-md)', whiteSpace: 'pre-wrap', overflowWrap: 'anywhere', fontFamily: 'var(--font-mono)', maxHeight: '60vh', overflow: 'auto' }}>{text}</pre>
        <p className="muted small" style={{ margin: 0 }}>
          {burned ? 'This message has been deleted. Once you close or reload this page you won’t see it again, so save what you need now.' : 'You can open this link again until it runs out.'}
        </p>
        <div><button type="button" className="primary" onClick={copy}><Icon name={copied === 'yes' ? 'check' : 'copy'} size={16} />{copied === 'yes' ? 'Copied' : 'Copy message'}</button></div>
        {copied === 'no' && <p className="error" role="alert" style={{ margin: 0 }}>Your browser didn’t allow copying. Select the text and copy it yourself.</p>}
      </>
    );
  }
  if (!look) {
    return shell(error
      ? <><h2>This didn’t load</h2><p className="error" role="alert" style={{ margin: 0 }}>{error}</p><div><button type="button" onClick={load}>Try again</button></div></>
      : <p role="status" style={{ margin: 0 }}>Checking the link…</p>);
  }
  if (look.state !== 'active') {
    const [title, line] = GONE[look.state] || GONE.none;
    return shell(<><h2>{title}</h2><p style={{ margin: 0 }}>{line}</p></>);
  }
  return shell(
    <form onSubmit={show} className={p.form}>
      <h2>{look.sender} sent you a secure message</h2>
      <p style={{ margin: 0 }}>
        {look.burn ? 'You can read it once. After that it is deleted, so be ready to save what you need.' : 'You can read it until the link runs out.'}
        {look.expires_at ? ` The link works until ${new Date(look.expires_at).toLocaleString(undefined, { day: 'numeric', month: 'long', hour: '2-digit', minute: '2-digit' })}.` : ''}
      </p>
      {look.has_password && (
        <label>Password
          <input type="password" required value={password} onChange={(e) => setPassword(e.target.value)} autoComplete="off" autoFocus />
          <span className="muted small">The sender gives you this separately.</span>
        </label>
      )}
      {error && <p className="error" role="alert" style={{ margin: 0 }}>{error}</p>}
      <button className="primary" disabled={busy} aria-busy={busy || undefined}>{busy ? 'Opening…' : 'Show message'}</button>
    </form>
  );
}
