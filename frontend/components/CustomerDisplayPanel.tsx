// Till side of the customer display (migration 7101). Makes a 6-digit code, then keeps the
// paired screen up to date with the sale on the till. Shows nothing to the customer itself.
import { useEffect, useRef, useState } from 'react';
import { rpc } from '@/lib/db';
import { DisplayDraft } from '@/lib/posDisplay';
import { openTillLink, TillLink } from '@/lib/posDisplayLink';

type Pairing = { code: string; expiresAt: string };

export default function CustomerDisplayPanel({ shiftId, draft }: { shiftId: string; draft: DisplayDraft }) {
  const [pairing, setPairing] = useState<Pairing | null>(null);
  const [connected, setConnected] = useState(false);
  const [busy, setBusy] = useState(false);
  const [problem, setProblem] = useState('');
  const link = useRef<TillLink | null>(null);

  // The draft is a new object on every render, so compare its JSON instead.
  const draftKey = JSON.stringify(draft);

  useEffect(() => {
    if (pairing && link.current) link.current.send(JSON.parse(draftKey));
  }, [pairing, connected, draftKey]);

  useEffect(() => () => { link.current?.close(); link.current = null; }, []);

  async function connect() {
    setBusy(true);
    setProblem('');
    try {
      const made = await rpc<{ code: string; expires_at: string; channel_key: string }>('commerce', 'pos_display_start', { p_shift: shiftId });
      link.current?.close();
      link.current = openTillLink(made.channel_key, () => setConnected(true), Date.now());
      setConnected(false);
      setPairing({ code: made.code, expiresAt: made.expires_at });
    } catch (err: any) {
      setProblem(err.message || 'The customer display could not start');
    } finally {
      setBusy(false);
    }
  }

  function stop() {
    link.current?.close();
    link.current = null;
    setPairing(null);
    setConnected(false);
  }

  if (!pairing) {
    return (
      <span className="stack" style={{ gap: 4 }}>
        <button type="button" className="ghost" onClick={connect} disabled={busy}>Customer display</button>
        {problem && <span className="muted small" role="alert">{problem}</span>}
      </span>
    );
  }

  if (connected) {
    return (
      <span className="row" style={{ gap: 8, alignItems: 'center' }}>
        <span className="small">Customer display connected</span>
        <button type="button" className="ghost small" onClick={stop}>Stop</button>
      </span>
    );
  }

  return (
    <div className="card stack" style={{ gap: 6 }} aria-live="polite">
      <span className="small">Type this code on the customer screen</span>
      <strong style={{ fontSize: 28, letterSpacing: 6 }}>{pairing.code}</strong>
      <span className="muted small">Valid until {new Date(pairing.expiresAt).toLocaleTimeString([], { hour: '2-digit', minute: '2-digit' })}</span>
      <button type="button" className="ghost small" onClick={stop}>Cancel</button>
    </div>
  );
}
