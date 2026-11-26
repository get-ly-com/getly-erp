import { useCallback, useEffect, useRef, useState } from 'react';
import Icon from '@/components/Icon';
import { toast } from '@/components/Toast';
import { rpc } from '@/lib/db';
import { confirmDialog } from '@/components/ConfirmDialog';

// Team chat huddles: a quick video/voice call in a Jitsi room (meet.jit.si, as meetings use).
// Starting one posts "Huddle started — join" in the conversation; the card under that message shows
// who is in it (counted from people who joined from here, refreshed every 15 seconds) and when it ended.

export type Huddle = {
  id: string; channel_id: string; message_id: number | null; url: string; started_by: string; started_at: string;
  ended_at: string | null; ended_by: string | null; peak: number; participants: string[];
};

const POLL_MS = 15000;
const PING_MS = 30000;

export function useHuddles(channelId: string, me: string) {
  const [huddles, setHuddles] = useState<Huddle[]>([]);
  const [joined, setJoined] = useState<string | null>(null);
  const [starting, setStarting] = useState(false);

  const load = useCallback(async () => {
    try {
      setHuddles(await rpc('discuss', 'channel_huddles', { p_channel: channelId }));
    } catch {
      // Huddles are extra; the conversation still works without them
    }
  }, [channelId]);

  useEffect(() => {
    setHuddles([]);
    setJoined(null);
    load();
    const timer = window.setInterval(() => { if (!document.hidden) load(); }, POLL_MS);
    return () => window.clearInterval(timer);
  }, [load]);

  const merge = (h: Huddle) => setHuddles((list) => [h, ...list.filter((x) => x.id !== h.id)].sort((a, b) => b.started_at.localeCompare(a.started_at)));

  // While someone is in the huddle, this page tells the server every 30 seconds
  const joinedRef = useRef<string | null>(null);
  joinedRef.current = joined;
  useEffect(() => {
    if (!joined) return;
    const timer = window.setInterval(() => {
      rpc('discuss', 'huddle_ping', { p_huddle: joined, p_here: true }).then((h: Huddle) => {
        merge(h);
        if (h.ended_at) setJoined(null);
      }).catch(() => undefined);
    }, PING_MS);
    return () => window.clearInterval(timer);
  }, [joined]);
  useEffect(() => () => {
    if (joinedRef.current) rpc('discuss', 'huddle_ping', { p_huddle: joinedRef.current, p_here: false }).catch(() => undefined);
  }, [channelId]);

  const join = async (h: Huddle) => {
    window.open(h.url, '_blank', 'noopener,noreferrer');
    setJoined(h.id);
    try { merge(await rpc('discuss', 'huddle_ping', { p_huddle: h.id, p_here: true })); } catch { /* the room still opens */ }
  };
  const leave = async (h: Huddle) => {
    setJoined(null);
    try { merge(await rpc('discuss', 'huddle_ping', { p_huddle: h.id, p_here: false })); } catch { /* ignore */ }
  };
  const end = async (h: Huddle) => {
    if (!(await confirmDialog('End this huddle for everyone? People still in the call are told it ended.'))) return;
    try {
      merge(await rpc('discuss', 'end_huddle', { p_huddle: h.id }));
      setJoined(null);
      toast.success('Huddle ended');
    } catch (err: any) {
      toast.error('The huddle didn’t end', { detail: err.message });
    }
  };
  const start = async () => {
    if (starting) return;
    setStarting(true);
    try {
      const h: Huddle = await rpc('discuss', 'start_huddle', { p_channel: channelId });
      merge(h);
      window.open(h.url, '_blank', 'noopener,noreferrer');
      setJoined(h.id);
    } catch (err: any) {
      toast.error('The huddle didn’t start', { detail: err.message });
    } finally {
      setStarting(false);
    }
  };

  const live = huddles.find((h) => !h.ended_at) || null;
  const byMessage = new Map<number, Huddle>();
  huddles.forEach((h) => { if (h.message_id) byMessage.set(h.message_id, h); });
  return { live, byMessage, joined, starting, start, join, leave, end, me };
}

export function HuddleButton({ huddles, disabled }: { huddles: ReturnType<typeof useHuddles>; disabled?: boolean }) {
  const { live, joined, starting, start, join } = huddles;
  if (live) {
    return (
      <button type="button" className="small always" onClick={() => join(live)} disabled={disabled || joined === live.id}
        aria-label={`Join the huddle, ${live.participants.length} in it`}>
        <Icon name="meetings" size={15} /> {joined === live.id ? 'In huddle' : 'Join huddle'} · {live.participants.length}
      </button>
    );
  }
  return (
    <button type="button" className="ghost small" onClick={start} disabled={disabled || starting} aria-busy={starting || undefined} title="Start a quick call in this conversation">
      <Icon name="meetings" size={15} /> {starting ? 'Starting…' : 'Start huddle'}
    </button>
  );
}

const minutesBetween = (from: string, to: string) => Math.max(1, Math.round((new Date(to).getTime() - new Date(from).getTime()) / 60000));

export function HuddleCard({ huddle: h, huddles, nameOf }: { huddle: Huddle; huddles: ReturnType<typeof useHuddles>; nameOf: (id: string) => string }) {
  const { joined, join, leave, end } = huddles;
  const box = { display: 'flex', flexWrap: 'wrap' as const, gap: 8, alignItems: 'center', margin: '4px 0 8px 48px', padding: '8px 12px',
    border: '1px solid var(--border)', borderRadius: 10, background: 'var(--surface-2, transparent)', maxWidth: 520 };
  if (h.ended_at) {
    return (
      <div style={box}>
        <span aria-hidden="true"><Icon name="meetings" size={15} /></span>
        <span className="muted">Huddle ended · {minutesBetween(h.started_at, h.ended_at)} min{h.peak > 1 ? ` · up to ${h.peak} people` : ''}</span>
      </div>
    );
  }
  const names = h.participants.map(nameOf);
  const inIt = joined === h.id;
  return (
    <div style={box}>
      <span aria-hidden="true"><Icon name="meetings" size={15} /></span>
      <strong>Huddle live</strong>
      <span className="muted">
        {names.length === 0 ? 'Nobody in it right now' : `${names.length} in it: ${names.slice(0, 4).join(', ')}${names.length > 4 ? ` and ${names.length - 4} more` : ''}`}
      </span>
      <span style={{ display: 'flex', gap: 6, marginLeft: 'auto' }}>
        {inIt
          ? <button type="button" className="small" onClick={() => leave(h)}>Leave</button>
          : <button type="button" className="small always" onClick={() => join(h)} aria-label="Join the huddle (opens in a new tab)">Join</button>}
        <button type="button" className="small ghost" onClick={() => end(h)}>End for everyone</button>
      </span>
    </div>
  );
}
