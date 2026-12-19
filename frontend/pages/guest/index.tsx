import Head from 'next/head';
import Link from 'next/link';
import { FormEvent, ReactNode, useEffect, useRef, useState } from 'react';
import { toast } from '@/components/Toast';
import { getSupabase } from '@/lib/supabase';
import s from '@/styles/discuss.module.css';

// Guests: people from outside a company who were invited into one team chat channel.
// A standalone page (no company shell), because a guest belongs to no company here.
// Every call goes to a guest function that works from the channel itself.

type Invite = { id: string; channel: string; topic: string | null; invited_at: string };
type GuestChannel = { id: string; name: string; topic: string | null; tenant_id: string; joined_at: string };
type GuestMessage = { id: number; name: string; body: string; deleted: boolean; created_at: string; mine: boolean };

const POLL_MS = 15000;

const call = async <T,>(name: string, params: Record<string, unknown> = {}): Promise<T> => {
  const { data, error } = await getSupabase().schema('discuss').rpc(name, params);
  if (error) throw new Error(error.message || 'That didn’t work. Please try again.');
  return data as T;
};

export default function GuestChat() {
  const [signedIn, setSignedIn] = useState<boolean | null>(null);
  const [invites, setInvites] = useState<Invite[]>([]);
  const [channels, setChannels] = useState<GuestChannel[]>([]);
  const [open, setOpen] = useState<GuestChannel | null>(null);
  const [messages, setMessages] = useState<GuestMessage[]>([]);
  const [draft, setDraft] = useState('');
  const [busy, setBusy] = useState(false);
  const listEnd = useRef<HTMLDivElement | null>(null);

  const loadLists = async () => {
    const [i, c] = await Promise.all([call<Invite[]>('guest_invites_for_me'), call<GuestChannel[]>('guest_channels')]);
    setInvites(i || []);
    setChannels(c || []);
  };

  useEffect(() => {
    getSupabase().auth.getSession().then(({ data }) => {
      const ok = !!data.session;
      setSignedIn(ok);
      if (ok) loadLists().catch((e) => toast.error('Couldn’t load your invitations', { detail: e.message }));
    });
  }, []);

  const loadMessages = async (channelId: string) => {
    try {
      setMessages(await call<GuestMessage[]>('guest_messages', { p_channel: channelId, p_before: null, p_limit: 100 }) as GuestMessage[]);
    } catch (err: any) {
      toast.error('That conversation didn’t open', { detail: err.message });
    }
  };

  useEffect(() => {
    if (!open) return;
    loadMessages(open.id);
    const t = window.setInterval(() => loadMessages(open.id), POLL_MS);
    return () => window.clearInterval(t);
  }, [open?.id]);

  useEffect(() => { listEnd.current?.scrollIntoView({ block: 'end' }); }, [messages.length]);

  const accept = async (inviteId: string) => {
    setBusy(true);
    try {
      const r = await call<{ channel_id: string }>('guest_accept', { p_invite: inviteId });
      await loadLists();
      toast.success('You’re in. Only messages from today on are visible.');
      const joined = (await call<GuestChannel[]>('guest_channels')).find((c) => c.id === r.channel_id);
      if (joined) setOpen(joined);
    } catch (err: any) {
      toast.error('That invitation didn’t work', { detail: err.message });
    } finally {
      setBusy(false);
    }
  };

  const send = async (e: FormEvent) => {
    e.preventDefault();
    if (!open || !draft.trim()) return;
    setBusy(true);
    try {
      await call('guest_post', { p_channel: open.id, p_body: draft });
      setDraft('');
      await loadMessages(open.id);
    } catch (err: any) {
      toast.error('Your message wasn’t sent', { detail: err.message });
    } finally {
      setBusy(false);
    }
  };

  const shell = (children: ReactNode) => (
    <main style={{ maxWidth: 760, margin: '0 auto', padding: 20, display: 'grid', gap: 16 }}>
      <Head><title>Guest chat • ErpJoy</title></Head>
      <header style={{ display: 'flex', justifyContent: 'space-between', alignItems: 'center' }}>
        <strong>Guest chat</strong>
        {open && <button type="button" className="ghost small" onClick={() => setOpen(null)}>← All channels</button>}
      </header>
      {children}
    </main>
  );

  if (signedIn === null) return shell(<p className="muted" role="status">Loading…</p>);
  if (!signedIn) {
    return shell(
      <section className="card" style={{ display: 'grid', gap: 10 }}>
        <p>Sign in with the email address that was invited to see your channels.</p>
        <Link href="/login?next=/guest" className="primary">Sign in</Link>
      </section>
    );
  }

  if (open) {
    return shell(
      <section style={{ display: 'grid', gap: 12 }}>
        <div>
          <h1 style={{ margin: 0 }}>#{open.name}</h1>
          {open.topic && <p className="muted small" style={{ margin: 0 }}>{open.topic}</p>}
        </div>
        <div style={{ display: 'grid', gap: 10, maxHeight: '60vh', overflowY: 'auto' }}>
          {!messages.length && <p className="muted">No messages yet.</p>}
          {messages.map((m) => (
            <div key={m.id} className={s.guestMsg}>
              <div className="small muted"><strong>{m.mine ? 'You' : m.name}</strong> · {new Date(m.created_at).toLocaleString()}</div>
              <div style={{ whiteSpace: 'pre-wrap' }}>{m.deleted ? <em className="muted">Message deleted</em> : m.body}</div>
            </div>
          ))}
          <div ref={listEnd} />
        </div>
        <form onSubmit={send} style={{ display: 'flex', gap: 8 }}>
          <textarea aria-label="Message" rows={2} maxLength={4000} value={draft} onChange={(e) => setDraft(e.target.value)}
            placeholder="Write a message" style={{ flex: 1 }} />
          <button type="submit" className="primary" disabled={busy || !draft.trim()}>Send</button>
        </form>
      </section>
    );
  }

  return shell(
    <>
      {invites.length > 0 && (
        <section className="card" style={{ display: 'grid', gap: 10 }}>
          <h2 style={{ margin: 0 }}>Invitations</h2>
          {invites.map((i) => (
            <div key={i.id} className={s.botRow}>
              <div><strong>#{i.channel}</strong>{i.topic && <div className="small muted">{i.topic}</div>}</div>
              <button type="button" className="primary small" disabled={busy} onClick={() => accept(i.id)}>Accept</button>
            </div>
          ))}
        </section>
      )}
      <section className="card" style={{ display: 'grid', gap: 10 }}>
        <h2 style={{ margin: 0 }}>Your channels</h2>
        {!channels.length && <p className="muted">No channels yet. When someone invites you, it appears here after you accept.</p>}
        {channels.map((c) => (
          <button key={c.id} type="button" className="ghost" style={{ textAlign: 'left' }} onClick={() => setOpen(c)}>
            <strong>#{c.name}</strong>{c.topic && <span className="muted small"> · {c.topic}</span>}
          </button>
        ))}
      </section>
    </>
  );
}
