import Head from 'next/head';
import { useRouter } from 'next/router';
import { useEffect, useRef, useState } from 'react';
import p from '@/styles/public.module.css';

// The page a signer opens from their signing link. It talks to the Supabase Edge Function "esign", which checks the
// link, records the signer's real IP and browser, and (when the last person signs) makes the signed PDF with its
// certificate of completion. Nothing here needs an ErpJoy login.

const FN = `${process.env.NEXT_PUBLIC_SUPABASE_URL}/functions/v1/esign`;
async function esign<T = any>(body: Record<string, unknown>): Promise<T> {
  const res = await fetch(FN, {
    method: 'POST',
    headers: { 'Content-Type': 'application/json', apikey: String(process.env.NEXT_PUBLIC_SUPABASE_ANON_KEY || '') },
    body: JSON.stringify(body)
  });
  const out = await res.json().catch(() => ({}));
  if (!res.ok) throw new Error(out.error || 'Something went wrong. Please try again.');
  return out as T;
}

// The signed copy comes through the same service, which refuses to hand it over if a single byte has changed
async function downloadCopy(token: string, title: string, proof: string) {
  const res = await fetch(FN, {
    method: 'POST',
    headers: { 'Content-Type': 'application/json', apikey: String(process.env.NEXT_PUBLIC_SUPABASE_ANON_KEY || '') },
    body: JSON.stringify({ action: 'download', token, proof })
  });
  if (!res.ok) throw new Error((await res.json().catch(() => ({}))).error || 'The signed copy could not be downloaded.');
  const url = URL.createObjectURL(await res.blob());
  const a = document.createElement('a');
  a.href = url; a.download = `${title} (signed).pdf`; a.click();
  setTimeout(() => URL.revokeObjectURL(url), 10000);
}

// Built-in PDF letters are Western only, so a name typed in Arabic, Chinese and so on is kept as a picture of it
function typedInk(value: string): string {
  if (!/[^\x20-\x7e\xa0-\xff]/.test(value)) return value;
  const canvas = document.createElement('canvas');
  const font = 'italic 64px Georgia, serif';
  const g = canvas.getContext('2d')!;
  g.font = font;
  canvas.width = Math.min(1600, Math.ceil(g.measureText(value).width) + 24);
  canvas.height = 110;
  g.font = font; g.fillStyle = '#13235a'; g.textBaseline = 'middle';
  g.fillText(value, 12, 55, canvas.width - 24);
  return canvas.toDataURL('image/png');
}
const proofKey = (token: string) => `sign-proof-${token.slice(0, 16)}`;

type Field = { id: string; kind: string; page: number; label: string; required: boolean; value: string | null };
type Info = {
  state: 'verify' | 'copy' | 'ready' | 'waiting' | 'signed' | 'expired' | 'cancelled' | 'declined';
  title: string; message: string | null; company: string; expires_at: string | null; document_url: string | null; can_download?: boolean; destination?: string; code_active?: boolean; signed?: boolean;
  signer: { name: string; email: string; signed_at: string | null }; waiting_for: string | null;
  signers: { name: string; status: string; me: boolean }[]; fields: Field[];
};

const today = () => new Date().toLocaleDateString(undefined, { day: 'numeric', month: 'long', year: 'numeric' });

// A small drawing pad for the signature; returns a PNG data URL
function SignaturePad({ onChange, label }: { onChange: (png: string | null) => void; label: string }) {
  const ref = useRef<HTMLCanvasElement>(null);
  const drawing = useRef(false);
  const drawn = useRef(false);
  useEffect(() => {
    const c = ref.current!; const ratio = window.devicePixelRatio || 1;
    c.width = c.offsetWidth * ratio; c.height = c.offsetHeight * ratio;
    const g = c.getContext('2d')!; g.scale(ratio, ratio); g.lineWidth = 2.2; g.lineCap = 'round'; g.lineJoin = 'round'; g.strokeStyle = '#13235a';
  }, []);
  const at = (e: React.PointerEvent) => { const r = ref.current!.getBoundingClientRect(); return [e.clientX - r.left, e.clientY - r.top]; };
  const down = (e: React.PointerEvent) => { drawing.current = true; ref.current!.setPointerCapture(e.pointerId); const g = ref.current!.getContext('2d')!; const [x, y] = at(e); g.beginPath(); g.moveTo(x, y); };
  const move = (e: React.PointerEvent) => { if (!drawing.current) return; const g = ref.current!.getContext('2d')!; const [x, y] = at(e); g.lineTo(x, y); g.stroke(); drawn.current = true; };
  const up = () => { if (!drawing.current) return; drawing.current = false; onChange(drawn.current ? ref.current!.toDataURL('image/png') : null); };
  const clear = () => { const c = ref.current!; c.getContext('2d')!.clearRect(0, 0, c.width, c.height); drawn.current = false; onChange(null); };
  return (
    <div>
      <canvas ref={ref} aria-label={label} onPointerDown={down} onPointerMove={move} onPointerUp={up} onPointerLeave={up}
        style={{ width: '100%', height: 140, border: '1px dashed #9ca3af', borderRadius: 8, touchAction: 'none', background: '#fff' }} />
      <button type="button" className="ghost small" onClick={clear}>Clear</button>
    </div>
  );
}

export default function SignPage() {
  const router = useRouter();
  const token = typeof router.query.token === 'string' ? router.query.token : '';
  const [info, setInfo] = useState<Info | null>(null);
  const [error, setError] = useState('');
  const [values, setValues] = useState<Record<string, string>>({});
  const [mode, setMode] = useState<'drawn' | 'typed'>('drawn');
  const [consent, setConsent] = useState(false);
  const [busy, setBusy] = useState(false);
  const [done, setDone] = useState<'' | 'signed' | 'declined'>('');
  const [declining, setDeclining] = useState(false);
  const [reason, setReason] = useState('');
  const [proof, setProof] = useState('');
  const [code, setCode] = useState('');
  const [codeSent, setCodeSent] = useState(false);

  const open = (key: string) => esign<Info>({ action: 'open', token, proof: key }).then((d) => {
    setInfo(d);
    setProof(key);
    const start: Record<string, string> = {};
    for (const f of d.fields || []) {
      if (f.kind === 'date') start[f.id] = f.value || today();
      else if (f.kind === 'text' && /name/i.test(f.label) && !f.value) start[f.id] = d.signer.name;
      else if (f.value) start[f.id] = f.value;
    }
    setValues(start);
  }).catch((e) => setError(e.message));
  useEffect(() => {
    if (!token) return;
    let saved = '';
    try { saved = sessionStorage.getItem(proofKey(token)) || ''; } catch { /* private window: ask for the code again */ }
    open(saved);
  }, [token]);

  const act = async (task: () => Promise<unknown>) => {
    setBusy(true); setError('');
    try { await task(); } catch (e: any) { setError(e.message); }
    setBusy(false);
  };
  const sendCode = () => act(async () => { await esign({ action: 'code', token }); setCodeSent(true); setCode(''); });
  const checkCode = () => act(async () => {
    const out = await esign<{ ok: boolean; proof?: string; error?: string }>({ action: 'check', token, code: code.trim() });
    if (!out.ok || !out.proof) throw new Error(out.error || 'That code is not right.');
    try { sessionStorage.setItem(proofKey(token), out.proof); } catch { /* works for this visit anyway */ }
    await open(out.proof);
  });
  const download = () => act(() => downloadCopy(token, info?.title || 'Document', proof));

  const set = (id: string, v: string | null) => setValues((cur) => { const next = { ...cur }; if (v) next[id] = v; else delete next[id]; return next; });
  const sigFields = (info?.fields || []).filter((f) => f.kind === 'signature' || f.kind === 'initials');
  const otherFields = (info?.fields || []).filter((f) => f.kind !== 'signature' && f.kind !== 'initials');
  const missing = (info?.fields || []).filter((f) => f.required && !values[f.id]);

  const submit = () => act(async () => {
    const typed = mode === 'typed' ? Object.fromEntries(sigFields.filter((f) => values[f.id]).map((f) => [f.id, typedInk(values[f.id])])) : {};
    await esign({ action: 'submit', token, proof, values: { ...values, ...typed }, kind: mode, consent });
    setDone('signed');
  });
  const decline = () => act(async () => { await esign({ action: 'decline', token, proof, reason }); setDone('declined'); });

  const shell = (body: React.ReactNode) => (
    <div className={p.page}>
      <Head><title>{info ? `Sign: ${info.title}` : 'Sign a document'} • ErpJoy</title><meta name="robots" content="noindex" /></Head>
      <main className={p.main} style={{ maxWidth: 860, margin: '0 auto', padding: 16 }}>{body}</main>
    </div>
  );

  if (error && !info) return shell(<div className={`${p.panel} ${p.pad}`}><h1>This link can’t be opened</h1><p>{error}</p></div>);
  if (!info) return shell(<div className={`${p.panel} ${p.pad}`} role="status"><p>Opening the document…</p></div>);
  if (done === 'signed') return shell(<div className={`${p.panel} ${p.pad}`}><h1>Thank you, you’ve signed</h1><p>{info.company} has been told. Once everyone has signed, you can get the signed copy with its certificate from this same link. If we have your email address, we will send it to you.</p></div>);
  if (done === 'declined') return shell(<div className={`${p.panel} ${p.pad}`}><h1>You declined to sign</h1><p>{info.company} has been told and given your reason.</p></div>);
  const copyButton = (
    <>
      {error && <p className="error" role="alert">{error}</p>}
      <button type="button" className="primary" disabled={busy} onClick={download}>{busy ? 'Checking the file…' : 'Download the signed copy'}</button>
      <p className="muted small">The file is checked against the signed original before you get it.</p>
    </>
  );
  if (info.state === 'copy') return shell(<div className={`${p.panel} ${p.pad}`}><h1>{info.title}</h1><p>Everyone has signed. {info.company} asked for you to get a copy.</p>{copyButton}</div>);
  if (info.state === 'verify') {
    const sent = codeSent || info.code_active;
    return shell(
      <div className={`${p.panel} ${p.pad}`}>
        <h1>Confirm it is you</h1>
        <p>{info.signed ? `You signed “${info.title}” for ${info.company}.` : `${info.company} asks you to sign “${info.title}”.`} Before it opens, we send a 6-digit code to {info.destination}.</p>
        {sent && (
          <form onSubmit={(e) => { e.preventDefault(); checkCode(); }}>
            <label>Code from the email<input value={code} onChange={(e) => setCode(e.target.value.replace(/\D/g, ''))} inputMode="numeric" autoComplete="one-time-code" maxLength={6} style={{ width: '100%', fontSize: 22, letterSpacing: 4 }} /></label>
            <button className="primary" disabled={busy || code.length !== 6} style={{ marginTop: 8 }}>{busy ? 'Checking…' : 'Open the document'}</button>
          </form>
        )}
        {error && <p className="error" role="alert">{error}</p>}
        <p><button type="button" className={sent ? 'ghost small' : 'primary'} disabled={busy} onClick={sendCode}>{sent ? 'Send a new code' : 'Email me the code'}</button></p>
      </div>
    );
  }
  const closed: Record<string, [string, string]> = {
    signed: ['You’ve already signed', 'Nothing else is needed from you.'],
    expired: ['This signing link has run out', `Ask ${info.company} to send a new one.`],
    cancelled: ['This request was cancelled', `${info.company} cancelled it, so it can’t be signed.`],
    declined: ['This request was declined', 'Someone declined to sign, so it is closed.'],
    waiting: ['It isn’t your turn yet', `${info.waiting_for || 'Someone else'} signs first. Open this link again when it’s your turn.`]
  };
  if (info.state !== 'ready') return shell(<div className={`${p.panel} ${p.pad}`}><h1>{closed[info.state][0]}</h1><p>{closed[info.state][1]}</p>{info.can_download && copyButton}</div>);

  return shell(
    <>
      <div className={`${p.panel} ${p.pad}`}>
        <p className="muted small" style={{ margin: 0 }}>{info.company} asks you to sign</p>
        <h1 style={{ margin: '4px 0' }}>{info.title}</h1>
        {info.message && <p style={{ whiteSpace: 'pre-wrap' }}>{info.message}</p>}
        <p className="muted small">Signing as <strong>{info.signer.name}</strong>{info.signer.email ? ` (${info.signer.email})` : ''}.{info.expires_at ? ` Link works until ${new Date(info.expires_at).toLocaleDateString()}.` : ''}</p>
      </div>

      <div className={`${p.panel} ${p.pad}`}>
        <h2 style={{ marginTop: 0 }}>Read the document</h2>
        {info.document_url
          ? <><iframe title={`Document: ${info.title}`} src={info.document_url} style={{ width: '100%', height: '70vh', border: '1px solid #e5e7eb', borderRadius: 8 }} />
              <p className="small"><a href={info.document_url} target="_blank" rel="noopener noreferrer">Open the document in a new tab</a></p></>
          : <p>The document couldn’t be loaded. Refresh the page to try again.</p>}
      </div>

      <div className={`${p.panel} ${p.pad}`}>
        <h2 style={{ marginTop: 0 }}>Your signature</h2>
        <div role="radiogroup" aria-label="How to sign" style={{ display: 'flex', gap: 16, marginBottom: 8 }}>
          <label><input type="radio" checked={mode === 'drawn'} onChange={() => { setMode('drawn'); sigFields.forEach((f) => set(f.id, null)); }} /> Draw</label>
          <label><input type="radio" checked={mode === 'typed'} onChange={() => { setMode('typed'); sigFields.forEach((f) => set(f.id, null)); }} /> Type</label>
        </div>
        {sigFields.map((f) => (
          <div key={f.id} style={{ marginBottom: 12 }}>
            <div className="small"><strong>{f.kind === 'initials' ? 'Initials' : 'Signature'}</strong>{f.label && f.label !== 'Signature' ? ` · ${f.label}` : ''} (page {f.page})</div>
            {mode === 'drawn'
              ? <SignaturePad label={`Draw your ${f.kind}`} onChange={(png) => set(f.id, png)} />
              : <input value={values[f.id] || ''} maxLength={80} onChange={(e) => set(f.id, e.target.value)} placeholder={f.kind === 'initials' ? 'Your initials' : info.signer.name}
                  style={{ width: '100%', fontSize: 24, fontStyle: 'italic', fontFamily: 'Georgia, serif' }} aria-label={`Type your ${f.kind}`} />}
          </div>
        ))}
        {otherFields.map((f) => (
          <label key={f.id} style={{ display: 'block', marginBottom: 10 }}>
            <span className="small"><strong>{f.label || (f.kind === 'date' ? 'Date' : 'Answer')}</strong>{f.required ? '' : ' (optional)'} · page {f.page}</span>
            {f.kind === 'checkbox'
              ? <div><input type="checkbox" checked={values[f.id] === 'true'} onChange={(e) => set(f.id, e.target.checked ? 'true' : null)} /> Yes</div>
              : <input value={values[f.id] || ''} maxLength={500} onChange={(e) => set(f.id, e.target.value)} style={{ width: '100%' }} />}
          </label>
        ))}
        <label style={{ display: 'flex', gap: 8, alignItems: 'flex-start', margin: '12px 0' }}>
          <input type="checkbox" checked={consent} onChange={(e) => setConsent(e.target.checked)} style={{ marginTop: 3 }} />
          <span className="small">I agree to use electronic records and signatures for this document, and that my electronic signature is as binding as signing on paper.</span>
        </label>
        {error && <p className="error" role="alert">{error}</p>}
        <div style={{ display: 'flex', gap: 8, flexWrap: 'wrap' }}>
          <button type="button" className="primary" disabled={busy || !consent || missing.length > 0} aria-busy={busy || undefined} onClick={submit}>
            {busy ? 'Signing…' : 'Sign the document'}
          </button>
          <button type="button" className="ghost" disabled={busy} onClick={() => setDeclining((d) => !d)}>Decline to sign</button>
        </div>
        {missing.length > 0 && <p className="muted small">Still to fill in: {missing.map((f) => f.label || f.kind).join(', ')}.</p>}
        {declining && (
          <div style={{ marginTop: 12 }}>
            <label className="small">Why are you declining? {info.company} will see this.
              <textarea value={reason} maxLength={500} onChange={(e) => setReason(e.target.value)} style={{ width: '100%' }} rows={3} />
            </label>
            <button type="button" className="danger" disabled={busy || reason.trim().length < 2} onClick={decline}>Decline</button>
          </div>
        )}
        <p className="muted small" style={{ marginTop: 12 }}>
          When you sign, the time, your IP address and your browser are recorded with your signature and shown on the certificate of completion.
        </p>
      </div>
    </>
  );
}
