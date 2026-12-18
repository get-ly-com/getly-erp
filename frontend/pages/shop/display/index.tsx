import Head from 'next/head';
import { CSSProperties, FormEvent, useEffect, useState } from 'react';
import { getSupabase } from '@/lib/supabase';
import {
  DisplaySnapshot, emptySnapshot, formatDisplayAmount, isDisplayCode, newerSnapshot, DISPLAY_EVENT_SNAPSHOT,
} from '@/lib/posDisplay';
import { joinDisplay } from '@/lib/posDisplayLink';

// Customer display (migration 7101). A tablet on the counter: type the 6-digit code shown on the till,
// then it shows the sale as the till rings it up. Public page, no company data beyond the sale itself.
export default function CustomerDisplay() {
  const [code, setCode] = useState('');
  const [channelKey, setChannelKey] = useState<string | null>(null);
  const [snapshot, setSnapshot] = useState<DisplaySnapshot | null>(null);
  const [problem, setProblem] = useState('');
  const [busy, setBusy] = useState(false);

  useEffect(() => {
    if (!channelKey) return undefined;
    return joinDisplay(channelKey, (event, payload) => {
      if (event === DISPLAY_EVENT_SNAPSHOT) setSnapshot((current) => newerSnapshot(current, payload as DisplaySnapshot));
    });
  }, [channelKey]);

  async function pair(event: FormEvent) {
    event.preventDefault();
    if (!isDisplayCode(code)) { setProblem('Type the 6 digits shown on the till'); return; }
    setBusy(true);
    setProblem('');
    const { data, error } = await getSupabase().schema('commerce').rpc('pos_display_pair', { p_code: code.trim() });
    setBusy(false);
    if (error || !data?.channel_key) {
      setProblem(error?.message?.includes('expired') ? 'That code has expired. Make a new one on the till' : 'That code is not right. Check the till and try again');
      return;
    }
    setSnapshot(null);
    setChannelKey(data.channel_key);
  }

  if (!channelKey) {
    return (
      <main style={pageStyle}>
        <Head><title>Customer display</title><meta name="robots" content="noindex" /></Head>
        <form onSubmit={pair} style={{ display: 'grid', gap: 20, textAlign: 'center', width: 'min(520px, 100%)' }}>
          <h1 style={{ margin: 0, fontSize: 36 }}>Connect this screen</h1>
          <p style={{ margin: 0, fontSize: 20, opacity: 0.8 }}>Type the 6-digit code shown on the till</p>
          <input
            inputMode="numeric"
            autoComplete="one-time-code"
            maxLength={6}
            value={code}
            onChange={(e) => setCode(e.target.value.replace(/\D/g, ''))}
            aria-label="Code from the till"
            style={{ fontSize: 48, letterSpacing: 12, textAlign: 'center', padding: 12, borderRadius: 12, border: '2px solid #888' }}
          />
          <button type="submit" disabled={busy || code.length !== 6} style={{ fontSize: 24, padding: '14px 20px', borderRadius: 12 }}>
            {busy ? 'Connecting…' : 'Connect'}
          </button>
          {problem && <p role="alert" style={{ margin: 0, fontSize: 18, color: '#b00020' }}>{problem}</p>}
        </form>
      </main>
    );
  }

  return (
    <main style={pageStyle}>
      <Head><title>Your order</title><meta name="robots" content="noindex" /></Head>
      <DisplayScreen snapshot={snapshot} />
    </main>
  );
}

function DisplayScreen({ snapshot }: { snapshot: DisplaySnapshot | null }) {
  const view = snapshot ?? emptySnapshot('');
  if (view.phase === 'done') {
    return (
      <section style={{ textAlign: 'center', display: 'grid', gap: 16 }}>
        <h1 style={{ margin: 0, fontSize: 48 }}>Thank you</h1>
        <p style={{ margin: 0, fontSize: 28 }}>Paid {formatDisplayAmount(view.total, view.currency)}</p>
        {view.change > 0 && <p style={{ margin: 0, fontSize: 28 }}>Change {formatDisplayAmount(view.change, view.currency)}</p>}
      </section>
    );
  }
  if (view.phase === 'sale') {
    return (
      <section style={{ width: 'min(720px, 100%)', display: 'grid', gap: 16 }}>
        <ul style={{ listStyle: 'none', margin: 0, padding: 0, display: 'grid', gap: 10 }}>
          {view.lines.map((line, index) => (
            <li key={`${index}-${line.name}`} style={{ display: 'flex', justifyContent: 'space-between', fontSize: 26 }}>
              <span>{line.quantity} × {line.name}</span>
              <span>{formatDisplayAmount(line.total, view.currency)}</span>
            </li>
          ))}
        </ul>
        <div style={{ borderTop: '2px solid #888', paddingTop: 16, display: 'grid', gap: 6, fontSize: 22 }}>
          <div style={{ display: 'flex', justifyContent: 'space-between' }}><span>Subtotal</span><span>{formatDisplayAmount(view.subtotal, view.currency)}</span></div>
          <div style={{ display: 'flex', justifyContent: 'space-between' }}><span>Tax</span><span>{formatDisplayAmount(view.tax, view.currency)}</span></div>
          <div style={{ display: 'flex', justifyContent: 'space-between', fontSize: 40, fontWeight: 700 }}><span>Total</span><span>{formatDisplayAmount(view.total, view.currency)}</span></div>
        </div>
      </section>
    );
  }
  return <h1 style={{ margin: 0, fontSize: 56 }}>Welcome</h1>;
}

const pageStyle: CSSProperties = {
  minHeight: '100vh',
  display: 'grid',
  placeItems: 'center',
  padding: 24,
  boxSizing: 'border-box',
  fontFamily: 'system-ui, sans-serif',
  background: '#fff',
  color: '#111',
};
