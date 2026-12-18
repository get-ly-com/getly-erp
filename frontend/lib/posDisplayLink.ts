// Live link between the till and a paired customer display (migration 7101).
// Sends go over Supabase Realtime broadcast, and also over BroadcastChannel so a second
// screen in the same browser still works if the network drops.
import { getSupabase } from './supabase';
import { buildDisplaySnapshot, DISPLAY_EVENT_HELLO, DISPLAY_EVENT_SNAPSHOT, displayChannelName, DisplayDraft, DisplaySnapshot } from './posDisplay';

type Envelope = { event: string; payload: unknown };

const localChannel = (name: string): BroadcastChannel | null =>
  typeof BroadcastChannel === 'undefined' ? null : new BroadcastChannel(name);

export type TillLink = {
  send: (draft: DisplayDraft) => void;
  close: () => void;
};

// The till side. onHello fires when the paired screen says it has joined.
export function openTillLink(channelKey: string, onHello: () => void, firstSeq: number): TillLink {
  const name = displayChannelName(channelKey);
  const supabase = getSupabase();
  const channel = supabase.channel(name, { config: { broadcast: { self: false } } });
  const local = localChannel(name);
  let ready = false;
  let latest: DisplaySnapshot | null = null;
  let seq = firstSeq;

  const handleLocal = (message: MessageEvent<Envelope>) => {
    if (message.data?.event === DISPLAY_EVENT_HELLO) onHello();
  };

  channel.on('broadcast', { event: DISPLAY_EVENT_HELLO }, () => onHello());
  channel.subscribe((status) => {
    if (status !== 'SUBSCRIBED') return;
    ready = true;
    if (latest) channel.send({ type: 'broadcast', event: DISPLAY_EVENT_SNAPSHOT, payload: latest });
  });
  local?.addEventListener('message', handleLocal);

  return {
    send(draft) {
      seq += 1;
      latest = buildDisplaySnapshot(draft, seq);
      if (ready) channel.send({ type: 'broadcast', event: DISPLAY_EVENT_SNAPSHOT, payload: latest });
      local?.postMessage({ event: DISPLAY_EVENT_SNAPSHOT, payload: latest } satisfies Envelope);
    },
    close() {
      local?.removeEventListener('message', handleLocal);
      local?.close();
      supabase.removeChannel(channel);
    },
  };
}

// The display side. onEvent gets every snapshot from the till, from either channel.
export function joinDisplay(channelKey: string, onEvent: (event: string, payload: unknown) => void): () => void {
  const name = displayChannelName(channelKey);
  const supabase = getSupabase();
  const channel = supabase.channel(name, { config: { broadcast: { self: false } } });
  const local = localChannel(name);

  channel.on('broadcast', { event: DISPLAY_EVENT_SNAPSHOT }, ({ payload }) => onEvent(DISPLAY_EVENT_SNAPSHOT, payload));
  channel.subscribe((status) => {
    if (status === 'SUBSCRIBED') channel.send({ type: 'broadcast', event: DISPLAY_EVENT_HELLO, payload: {} });
  });

  const handleLocal = (message: MessageEvent<Envelope>) => {
    if (message.data?.event) onEvent(message.data.event, message.data.payload);
  };
  local?.addEventListener('message', handleLocal);
  local?.postMessage({ event: DISPLAY_EVENT_HELLO, payload: {} } satisfies Envelope);

  return () => {
    local?.removeEventListener('message', handleLocal);
    local?.close();
    supabase.removeChannel(channel);
  };
}
