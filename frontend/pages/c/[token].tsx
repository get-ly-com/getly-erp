import Head from 'next/head';
import { useRouter } from 'next/router';
import { useCallback, useEffect, useRef, useState } from 'react';
import p from '@/styles/public.module.css';
import { toCodePoints } from '@/lib/redline';

// The page the other side of a contract opens from the link we email them (migration 8510, /api/docs/share).
// No ErpJoy login. They read the contract as it was when it was shared. To comment, suggest new wording or say
// they're ready to sign, they first confirm their email with a 6-digit code; the browser then keeps a session
// secret for 12 hours (this tab only).

type Comment = {
  id: string; kind: 'comment' | 'suggestion'; anchor: string | null; anchor_at: number | null; suggestion: string | null; body: string;
  author_kind: 'internal' | 'external'; author_name: string; resolved: boolean; status: 'open' | 'accepted' | 'rejected'; created_at: string;
};
const STATUS: Record<Comment['status'], string> = { open: 'waiting for their answer', accepted: 'accepted', rejected: 'not taken' };
type Info = {
  title: string; body: string; version: number; company: string; number: number | null; message: string | null; name: string | null;
  email_hint: string; expires_at: string; can_comment: boolean; can_suggest: boolean; can_sign: boolean;
  signed_in: boolean; ready_at: string | null; comments: Comment[];
};

async function call<T = any>(action: string, token: string, extra: Record<string, unknown> = {}): Promise<T> {
  const res = await fetch('/api/docs/share', {
    method: 'POST', headers: { 'Content-Type': 'application/json' }, body: JSON.stringify({ action, token, ...extra })
  });
  const out = await res.json().catch(() => ({}));
  if (!res.ok) throw new Error(out.error || 'Something went wrong. Please try again.');
  return out as T;
}

const when = (iso: string) => new Date(iso).toLocaleString(undefined, { day: 'numeric', month: 'short', hour: '2-digit', minute: '2-digit' });
const sessionKey = (token: string) => `contract-share:${token.slice(0, 12)}`;

export default function SharedContractPage() {
  const router = useRouter();
  const token = typeof router.query.token === 'string' ? router.query.token : '';
  const [info, setInfo] = useState<Info | null>(null);
  const [error, setError] = useState('');
  const [session, setSession] = useState<string | null>(null);
  const [stage, setStage] = useState<'idle' | 'code'>('idle');
  const [code, setCode] = useState('');
  const [busy, setBusy] = useState(false);
  const [note, setNote] = useState('');
  const [anchor, setAnchor] = useState('');
  const [anchorAt, setAnchorAt] = useState<number | null>(null);
  const [suggestion, setSuggestion] = useState('');
  const [comment, setComment] = useState('');
  const paper = useRef<HTMLPreElement>(null);

  const load = useCallback(async (sess: string | null) => {
    try {
      const d = await call<Info>('open', token, { session: sess });
      setInfo(d);
      if (!d.signed_in && sess) { sessionStorage.removeItem(sessionKey(token)); setSession(null); }
    } catch (e: any) { setError(e.message); }
  }, [token]);

  useEffect(() => {
    if (!token) return;
    const saved = sessionStorage.getItem(sessionKey(token));
    setSession(saved);
    load(saved);
  }, [token, load]);

  const run = async (fn: () => Promise<void>) => {
    setBusy(true); setNote('');
    try { await fn(); } catch (e: any) { setNote(e.message); }
    setBusy(false);
  };

  const sendCode = () => run(async () => {
    const out = await call<{ email_hint: string }>('send_code', token);
    setStage('code');
    setNote(`We emailed a code to ${out.email_hint}.`);
  });
  const verify = () => run(async () => {
    const out = await call<{ ok: boolean; session?: string; error?: string; tries_left?: number }>('verify', token, { code: code.trim() });
    if (!out.ok || !out.session) { setNote(`${out.error || 'That code isn’t right.'}${out.tries_left !== undefined ? ` ${out.tries_left} tries left.` : ''}`); return; }
    sessionStorage.setItem(sessionKey(token), out.session);
    setSession(out.session); setStage('idle'); setCode('');
    await load(out.session);
  });
  const send = () => run(async () => {
    if (anchor) await call('suggest', token, { session, anchor, at: anchorAt, suggestion, note: comment });
    else await call('comment', token, { session, body: comment });
    setComment(''); setSuggestion(''); setAnchor(''); setAnchorAt(null);
    await load(session);
  });
  const ready = () => run(async () => {
    await call('ready', token, { session });
    await load(session);
  });

  // Picks up words selected inside the contract text, for a suggested change
  const pick = () => {
    if (!info?.can_suggest) return;
    const sel = window.getSelection();
    const text = sel?.toString().trim() || '';
    if (!text || !sel?.anchorNode || !paper.current?.contains(sel.anchorNode) || !info) return;
    if (text.length > 1000) { setNote('Select a shorter passage (up to 1,000 characters).'); return; }
    const range = sel.getRangeAt(0);
    const before = document.createRange();
    before.selectNodeContents(paper.current);
    before.setEnd(range.startContainer, range.startOffset);
    const raw = range.toString();
    const start = before.toString().length + (raw.length - raw.trimStart().length);
    const exact = info.body.slice(start, start + text.length) === text;
    setAnchor(text); setSuggestion(text); setAnchorAt(exact ? toCodePoints(info.body, start) : null);
  };

  const shell = (body: React.ReactNode) => (
    <div className={p.page}>
      <Head><title>{info ? `Review: ${info.title}` : 'Review a contract'} • ErpJoy</title><meta name="robots" content="noindex" /><meta name="referrer" content="no-referrer" /></Head>
      <main className={p.main} style={{ maxWidth: 900, margin: '0 auto', padding: 16 }}>{body}</main>
    </div>
  );

  if (error && !info) return shell(<div className={p.panel}><h1>This link can’t be opened</h1><p>{error}</p><p className="muted small">Ask the person who sent it for a new one.</p></div>);
  if (!info) return shell(<div className={p.panel} role="status"><p>Opening the contract…</p></div>);

  const signedIn = info.signed_in && !!session;
  const canWrite = info.can_comment || info.can_suggest || info.can_sign;

  return shell(
    <>
      <div className={p.panel}>
        <p className="muted small" style={{ margin: 0 }}>{info.company} shared this contract with you{info.name ? `, ${info.name}` : ''}</p>
        <h1 style={{ margin: '4px 0' }}>{info.title}</h1>
        {info.message && <p style={{ whiteSpace: 'pre-wrap' }}>{info.message}</p>}
        <p className="muted small">Link works until {new Date(info.expires_at).toLocaleDateString()}. Please don’t forward it.</p>
        {info.ready_at && <p><span className="badge paid">You said you’re ready to sign</span> {info.company} will send it for signature.</p>}
      </div>

      <div className={p.panel}>
        <h2 style={{ marginTop: 0 }}>The contract</h2>
        {info.can_suggest && signedIn && <p className="muted small">To suggest new wording, select the words in the text below.</p>}
        <pre ref={paper} onMouseUp={pick} onKeyUp={pick} tabIndex={0} aria-label="Contract text"
          style={{ whiteSpace: 'pre-wrap', fontFamily: 'Georgia, serif', fontSize: 15, lineHeight: 1.6, maxHeight: '70vh', overflow: 'auto', border: '1px solid var(--border, #e5e7eb)', borderRadius: 8, padding: 16 }}>
          {info.body}
        </pre>
      </div>

      {canWrite && (
        <div className={p.panel}>
          <h2 style={{ marginTop: 0 }}>Comment or suggest a change</h2>
          {!signedIn ? (
            stage === 'idle' ? (
              <>
                <p>First confirm it’s you: we’ll email a 6-digit code to {info.email_hint}.</p>
                <button type="button" className="primary" disabled={busy} aria-busy={busy || undefined} onClick={sendCode}>{busy ? 'Sending…' : 'Email me a code'}</button>
              </>
            ) : (
              <form onSubmit={(e) => { e.preventDefault(); verify(); }} style={{ display: 'flex', gap: 8, alignItems: 'flex-end', flexWrap: 'wrap' }}>
                <label className="small">Code from the email
                  <input value={code} onChange={(e) => setCode(e.target.value.replace(/\D/g, '').slice(0, 6))} inputMode="numeric" autoComplete="one-time-code" style={{ display: 'block', fontSize: 20, letterSpacing: 4, width: 140 }} />
                </label>
                <button type="submit" className="primary" disabled={busy || code.length !== 6}>Confirm</button>
                <button type="button" className="ghost" disabled={busy} onClick={sendCode}>Send a new code</button>
              </form>
            )
          ) : (
            <form onSubmit={(e) => { e.preventDefault(); send(); }}>
              {anchor && (
                <div style={{ marginBottom: 8 }}>
                  <div className="small"><strong>Change:</strong> <q>{anchor.length > 200 ? `${anchor.slice(0, 200)}…` : anchor}</q> <button type="button" className="ghost small" onClick={() => { setAnchor(''); setSuggestion(''); setAnchorAt(null); }}>Clear</button></div>
                  <label className="small">To (leave empty to delete)
                    <textarea value={suggestion} maxLength={4000} rows={3} onChange={(e) => setSuggestion(e.target.value)} style={{ width: '100%' }} />
                  </label>
                </div>
              )}
              {(info.can_comment || anchor) && (
                <label className="small">{anchor ? 'Why (optional)' : 'Your comment'}
                  <textarea value={comment} maxLength={4000} rows={3} onChange={(e) => setComment(e.target.value)} style={{ width: '100%' }} />
                </label>
              )}
              <div style={{ display: 'flex', gap: 8, flexWrap: 'wrap', marginTop: 8 }}>
                {(info.can_comment || anchor) && (
                  <button type="submit" className="primary" disabled={busy || (anchor ? suggestion === anchor : !comment.trim())}>
                    {anchor ? 'Send suggestion' : 'Send comment'}
                  </button>
                )}
                {info.can_sign && !info.ready_at && (
                  <button type="button" disabled={busy} onClick={ready}>I’m ready to sign</button>
                )}
              </div>
            </form>
          )}
          {note && <p className="small" role="status" style={{ marginTop: 8 }}>{note}</p>}
        </div>
      )}

      {info.comments.length > 0 && (
        <div className={p.panel}>
          <h2 style={{ marginTop: 0 }}>Conversation</h2>
          {info.comments.map((c) => (
            <div key={c.id} style={{ borderTop: '1px solid var(--border, #e5e7eb)', padding: '10px 0', opacity: c.resolved ? 0.6 : 1 }}>
              <div className="small"><strong>{c.author_name}</strong> <span className="muted">· {when(c.created_at)}{c.resolved ? ' · resolved' : ''}</span></div>
              {c.kind === 'suggestion' && (
                <div className="small" style={{ margin: '4px 0' }}>
                  <del>{c.anchor}</del> → <ins>{c.suggestion || '(delete)'}</ins> <span className="muted">· {STATUS[c.status || 'open']}</span>
                </div>
              )}
              {c.kind === 'comment' && c.anchor && <div className="muted small">On: <q>{c.anchor}</q></div>}
              {c.body && <p style={{ margin: '4px 0', whiteSpace: 'pre-wrap' }}>{c.body}</p>}
            </div>
          ))}
        </div>
      )}
    </>
  );
}
