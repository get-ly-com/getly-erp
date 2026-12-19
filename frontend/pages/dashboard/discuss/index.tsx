import Link from 'next/link';
import { useRouter } from 'next/router';
import { ReactNode, useCallback, useEffect, useLayoutEffect, useMemo, useRef, useState } from 'react';
import ErrorNotice from '@/components/ErrorNotice';
import AppShell, { useAccount } from '@/components/AppShell';
import Drawer from '@/components/Drawer';
import EmptyState from '@/components/EmptyState';
import { HuddleButton, HuddleCard, useHuddles } from '@/components/Huddle';
import Icon from '@/components/Icon';
import Modal from '@/components/Modal';
import { Avatar } from '@/components/ProjectForms';
import Skeleton from '@/components/Skeleton';
import Segmented from '@/components/ui/Segmented';
import { toast } from '@/components/Toast';
import Composer from '@/components/DiscussComposer';
import { FileList, FileRef } from '@/components/DiscussFiles';
import Thread from '@/components/DiscussThread';
import { RemindButton, reminderTime } from '@/components/DiscussRemind';
import StatusButton, { StatusBadge } from '@/components/DiscussStatus';
import { GuestsDialog } from '@/components/DiscussGuests';
import { BotsDialog, CanvasDialog, PhoneAlertsLink, SlashHelp, runSlash } from '@/components/DiscussTools';
import { ApprovalsStrip, CatchUpButton, MessageLinks, TaskDialog } from '@/components/DiscussWork';
import { ForwardDialog, ForwardedCard, HistoryDialog, LinkPreview, PollCard, PollDialog } from '@/components/DiscussExtras';
import {
  Body, BrowseChannels, Channel, ChannelDetails, Glyph, Home, Message, NewChannel, NewDirect, Person, QUICK_EMOJI,
  channelTitle, dayLabel, fullTime, nameOf, sameDay, timeLabel, toDisplay, toWire
} from '@/components/DiscussParts';
import { queryId } from '@/lib/api';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';
import s from '@/styles/discuss.module.css';

// Team chat: channels and direct messages for the people in this company.
// Live updates: every few seconds, while the tab is visible, the page asks for the change counter
// (discuss.current_seq) and, when it moved, fetches only what changed (discuss.changes).

const POLL_MS = 3500;
const PAGE = 50;
// Messages from one person this close together share one header
const GROUP_MS = 5 * 60 * 1000;
const NO_CHANNEL = '00000000-0000-0000-0000-000000000000';

export default function DiscussPage() {
  return <AppShell><DiscussApp /></AppShell>;
}

type Stream = { channelId: string; list: Message[]; hasMore: boolean; hasLater: boolean; loading: boolean };

const isWide = () => typeof window !== 'undefined' && window.matchMedia('(min-width: 721px)').matches;
const newClientId = () => (typeof crypto !== 'undefined' && 'randomUUID' in crypto ? crypto.randomUUID() : `${Date.now()}-${Math.random()}`);

// Put messages in id order, newer copies winning, deleted ones left out
const merge = (list: Message[], incoming: Message[]) => {
  const byId = new Map<number, Message>(list.map((m) => [m.id, m]));
  incoming.forEach((m) => {
    const old = byId.get(m.id);
    if (!old || (m.seq || 0) >= (old.seq || 0)) byId.set(m.id, m);
  });
  // A sent message replaces its stand-in
  const clientIds = new Set(incoming.map((m) => m.client_id).filter(Boolean));
  return Array.from(byId.values())
    .filter((m) => !(m.pending && m.client_id && clientIds.has(m.client_id) && m.id < 0))
    .filter((m) => !m.deleted)
    .sort((a, b) => (a.id < 0 ? Infinity : a.id) - (b.id < 0 ? Infinity : b.id));
};

function DiscussApp() {
  const router = useRouter();
  const account = useAccount();
  const activeId = router.isReady ? queryId(router.query.c as string | undefined) : undefined;

  const [home, setHome] = useState<Home | null>(null);
  const [error, setError] = useState('');
  const [stream, setStream] = useState<Stream | null>(null);
  const [pinned, setPinned] = useState<Message[]>([]);
  const [dialog, setDialog] = useState<'browse' | 'create' | 'direct' | 'details' | null>(null);
  const [showPins, setShowPins] = useState(false);
  const [threadId, setThreadId] = useState<number | null>(null);
  const [threadIncoming, setThreadIncoming] = useState<Message[]>([]);
  const threadRef = useRef<number | null>(null);
  threadRef.current = threadId;
  const [filter, setFilter] = useState('');
  const [view, setView] = useState<'all' | 'unread' | 'mentions'>('all');
  const seqRef = useRef(0);
  const homeTimer = useRef<ReturnType<typeof setTimeout>>(undefined);

  const people = useMemo(() => new Map<string, Person>((home?.people || []).map((p) => [p.user_id, p])), [home?.people]);
  const me = home?.me || '';
  const companyRole = home?.role || account?.role || 'member';
  const active = home?.channels.find((c) => c.id === activeId) || null;

  const loadHome = useCallback(async () => {
    try {
      const next = await rpc<Home>('discuss', 'home');
      setHome(next);
      if (!seqRef.current) seqRef.current = next.seq;
      setError('');
    } catch (err: any) {
      setError(err.message);
    }
  }, []);

  // The list is fetched again shortly after changes, at most once per burst
  const refreshHome = useCallback(() => {
    clearTimeout(homeTimer.current);
    homeTimer.current = setTimeout(loadHome, 250);
  }, [loadHome]);

  // Unread count in the browser tab, e.g. "(3) Team chat", so it shows from other tabs too
  useEffect(() => {
    if (!home) return;
    const count = home.channels.filter((c) => !c.archived).reduce((sum, c) => sum + (c.muted ? c.mentions : c.unread), 0);
    document.title = `${count > 0 ? `(${count > 99 ? '99+' : count}) ` : ''}Team chat • ErpJoy`;
  }, [home]);
  useEffect(() => () => { document.title = 'ErpJoy'; }, []);

  useEffect(() => {
    rpc('discuss', 'ensure_general').catch(() => undefined).finally(loadHome);
    return () => clearTimeout(homeTimer.current);
  }, [loadHome]);

  // On a wide screen, open #general when no conversation is chosen. On a phone the list is the first screen.
  useEffect(() => {
    if (!home || !router.isReady || activeId || !isWide()) return;
    const first = home.channels.find((c) => c.is_default) || home.channels[0];
    if (first) router.replace(`/dashboard/discuss?c=${first.id}`, undefined, { shallow: true });
  }, [home, activeId, router.isReady]);

  const open = (id: string) => {
    setDialog(null);
    router.push(`/dashboard/discuss?c=${id}`, undefined, { shallow: true });
  };

  // ---------- Messages of the open conversation ----------

  const readMark = useRef(0);

  const loadLatest = useCallback(async (channelId: string) => {
    setStream((cur) => (cur?.channelId === channelId ? { ...cur, loading: true } : { channelId, list: [], hasMore: false, hasLater: false, loading: true }));
    try {
      const page = await rpc<any>('discuss', 'messages', { p_channel: channelId, p_parent: null, p_before: null, p_around: null, p_limit: PAGE });
      setStream({ channelId, list: merge([], page.messages), hasMore: page.has_more, hasLater: false, loading: false });
    } catch (err: any) {
      setStream({ channelId, list: [], hasMore: false, hasLater: false, loading: false });
      toast.error('Could not open the conversation', { detail: err.message });
    }
  }, []);

  const activeKnown = !!active;
  useEffect(() => {
    if (!activeId || activeId === NO_CHANNEL || !activeKnown) {
      setStream(null);
      setPinned([]);
      return;
    }
    readMark.current = home?.channels.find((c) => c.id === activeId)?.last_read_id || 0;
    setShowPins(false);
    setThreadId(null);
    loadLatest(activeId);
    rpc<Message[]>('discuss', 'pinned', { p_channel: activeId }).then(setPinned).catch(() => setPinned([]));
  }, [activeId, activeKnown]);

  const loadOlder = async () => {
    if (!stream || !stream.hasMore || stream.loading) return;
    const first = stream.list.find((m) => m.id > 0);
    if (!first) return;
    setStream({ ...stream, loading: true });
    try {
      const page = await rpc<any>('discuss', 'messages', { p_channel: stream.channelId, p_parent: null, p_before: first.id, p_around: null, p_limit: PAGE });
      setStream((cur) => cur && cur.channelId === stream.channelId
        ? { ...cur, list: merge(cur.list, page.messages), hasMore: page.has_more, loading: false } : cur);
    } catch (err: any) {
      setStream((cur) => cur && { ...cur, loading: false });
      toast.error('Could not load earlier messages', { detail: err.message });
    }
  };

  const [flash, setFlash] = useState<number | null>(null);
  const jumpTo = async (id: number) => {
    if (!stream) return;
    setShowPins(false);
    if (!stream.list.some((m) => m.id === id)) {
      try {
        const page = await rpc<any>('discuss', 'messages', { p_channel: stream.channelId, p_parent: null, p_before: null, p_around: id, p_limit: PAGE });
        setStream({ channelId: stream.channelId, list: merge([], page.messages), hasMore: page.has_more, hasLater: page.has_later, loading: false });
      } catch (err: any) {
        toast.error('Could not find that message', { detail: err.message });
        return;
      }
    }
    setFlash(id);
    setTimeout(() => setFlash(null), 2200);
  };

  // ?m=<message id> (from Mentions and Search) opens the conversation at that message, once
  const jumped = useRef<number | null>(null);
  useEffect(() => {
    const id = Number(router.query.m);
    if (!id || jumped.current === id || !stream || stream.loading || stream.channelId !== activeId) return;
    jumped.current = id;
    jumpTo(id);
  }, [stream, router.query.m, activeId]);

  // ?t=<thread id> (from a reply or reminder alert) also opens that thread, once its message is loaded
  const openedThread = useRef<number | null>(null);
  useEffect(() => {
    const id = Number(router.query.t);
    if (!id || openedThread.current === id || !stream || stream.channelId !== activeId) return;
    if (!stream.list.some((m) => m.id === id)) return;
    openedThread.current = id;
    setThreadIncoming([]);
    setThreadId(id);
  }, [stream, router.query.t, activeId]);

  const replaceMessage = (message: Message) => {
    setStream((cur) => (cur && cur.channelId === message.channel_id ? { ...cur, list: merge(cur.list, [message]) } : cur));
    setPinned((list) => {
      const rest = list.filter((m) => m.id !== message.id);
      return message.pinned && !message.deleted ? [message, ...rest] : rest;
    });
  };

  // ---------- Live updates ----------

  const activeRef = useRef(activeId);
  activeRef.current = activeId;
  const laterRef = useRef(false);
  laterRef.current = !!stream?.hasLater;

  useEffect(() => {
    if (!home) return;
    let stopped = false;
    let busy = false;
    const poll = async () => {
      if (busy || stopped || document.hidden) return;
      busy = true;
      try {
        const now = await rpc<number>('discuss', 'current_seq', {}, false);
        if (Number(now) > seqRef.current) {
          let more = true;
          let touched = false;
          while (more && !stopped) {
            const change = await rpc<any>('discuss', 'changes', { p_since: seqRef.current });
            seqRef.current = Number(change.seq);
            more = !!change.more;
            const mine = (change.messages as Message[]).filter((m) => m.channel_id === activeRef.current && !m.parent_id);
            const replies = (change.messages as Message[]).filter((m) => threadRef.current && m.parent_id === threadRef.current);
            if (replies.length) setThreadIncoming(replies);
            if (mine.length && !laterRef.current) {
              setStream((cur) => (cur && cur.channelId === activeRef.current ? { ...cur, list: merge(cur.list, mine) } : cur));
            }
            if (mine.length) {
              setPinned((list) => {
                let next = list;
                mine.forEach((m) => {
                  next = next.filter((p) => p.id !== m.id);
                  if (m.pinned && !m.deleted) next = [m, ...next];
                });
                return next;
              });
            }
            if (change.messages.length || change.channels.length) touched = true;
          }
          if (touched) refreshHome();
        }
      } catch {
        // A missed poll is fine; the next one catches up
      } finally {
        busy = false;
      }
    };
    const timer = setInterval(poll, POLL_MS);
    const onVisible = () => {
      rpc('discuss', 'heartbeat', { p_state: document.hidden ? 'away' : 'online' }).catch(() => undefined);
      if (!document.hidden) poll();
    };
    document.addEventListener('visibilitychange', onVisible);
    const beat = setInterval(() => { if (!document.hidden) rpc('discuss', 'heartbeat', { p_state: 'online' }).catch(() => undefined); }, 60000);
    rpc('discuss', 'heartbeat', { p_state: 'online' }).catch(() => undefined);
    return () => {
      stopped = true;
      clearInterval(timer);
      clearInterval(beat);
      document.removeEventListener('visibilitychange', onVisible);
    };
  }, [!!home]);

  // Seen messages count as read
  const lastId = stream && stream.channelId === activeId && !stream.hasLater
    ? stream.list.reduce((max, m) => (m.id > max ? m.id : max), 0) : 0;
  useEffect(() => {
    if (!active || !lastId || lastId <= active.last_read_id || document.hidden) return;
    rpc('discuss', 'mark_read', { p_channel: active.id, p_message: lastId }).catch(() => undefined);
    setHome((cur) => cur && {
      ...cur,
      channels: cur.channels.map((c) => (c.id === active.id ? { ...c, unread: 0, mentions: 0, last_read_id: Math.max(c.last_read_id, lastId) } : c))
    });
  }, [active?.id, lastId]);

  // ---------- Sending ----------

  const send = async (channel: Channel, text: string, files: FileRef[] = []) => {
    const body = toWire(text, home?.people || []);
    const clientId = newClientId();
    const stub: Message = {
      id: -Date.now(), channel_id: channel.id, parent_id: null, user_id: me, kind: 'text', body, attachments: files, mentions: [],
      client_id: clientId, created_at: new Date().toISOString(), edited_at: null, deleted: false, pinned: false, pinned_by: null,
      reply_count: 0, seq: 0, reactions: [], pending: true
    };
    if (stream?.hasLater) await loadLatest(channel.id);
    setStream((cur) => (cur && cur.channelId === channel.id ? { ...cur, list: [...cur.list, stub] } : cur));
    try {
      const saved = await rpc<Message>('discuss', 'post_message', {
        p_channel: channel.id, p_body: body, p_parent: null, p_attachments: files, p_client_id: clientId
      });
      setStream((cur) => (cur && cur.channelId === channel.id ? { ...cur, list: merge(cur.list.filter((m) => m.client_id !== clientId), [saved]) } : cur));
      refreshHome();
    } catch (err: any) {
      setStream((cur) => cur && { ...cur, list: cur.list.map((m) => (m.client_id === clientId ? { ...m, pending: false, failed: true } : m)) });
      toast.error('Your message wasn’t sent', { detail: err.message });
    }
  };

  const schedule = async (channel: Channel, text: string, files: FileRef[], at: string) => {
    try {
      await rpc('discuss', 'schedule_message', {
        p_channel: channel.id, p_body: toWire(text, home?.people || []), p_parent: null, p_attachments: files, p_send_at: at
      });
      toast.success(`Scheduled for ${reminderTime(at)}`, { action: { label: 'See scheduled', onClick: () => { router.push('/dashboard/discuss/activity?tab=scheduled'); } } });
      return true;
    } catch (err: any) {
      toast.error('That wasn’t scheduled', { detail: err.message });
      return false;
    }
  };

  const retry = (message: Message) => {
    if (!active) return;
    setStream((cur) => cur && { ...cur, list: cur.list.filter((m) => m.client_id !== message.client_id) });
    send(active, toDisplay(message.body, people), (message.attachments || []) as FileRef[]);
  };

  // ---------- Layout ----------

  if (!home) {
    return (
      <div className="stack">
        <Head onCreate={() => undefined} />
        {error ? <ErrorNotice message={error} onRetry={() => { setError(''); loadHome(); }} /> : (
          <div className={s.frame} aria-busy="true" aria-label="Loading Team chat">
            <aside className={s.side}>
              <div className={s.sideBody}>{[70, 55, 62, 48].map((w, i) => <Skeleton key={i} width={`${w}%`} height={14} style={{ margin: '10px 12px' }} />)}</div>
            </aside>
            <section className={s.pane}><div style={{ padding: 20, display: 'grid', gap: 18 }}>{[1, 2, 3].map((i) => <Skeleton key={i} height={40} />)}</div></section>
          </div>
        )}
      </div>
    );
  }

  const channels = home.channels.filter((c) => c.kind === 'channel' && !c.archived).sort((a, b) => (a.name || '').localeCompare(b.name || ''));
  const archived = home.channels.filter((c) => c.kind === 'channel' && c.archived);
  const directs = home.channels.filter((c) => c.kind !== 'channel');
  const q = filter.trim().toLowerCase().replace(/^#/, '');
  const unreadOf = (c: Channel) => (c.muted ? 0 : c.unread);
  const inView = (c: Channel) => view === 'all' || (view === 'unread' ? unreadOf(c) > 0 || c.mentions > 0 : c.mentions > 0);
  const match = (c: Channel) => inView(c) && (!q || channelTitle(c, people, me).toLowerCase().includes(q));
  const live = home.channels.filter((c) => !c.archived);
  const unreadChats = live.filter((c) => unreadOf(c) > 0 || c.mentions > 0);
  const unreadTotal = live.reduce((sum, c) => sum + unreadOf(c), 0);
  const mentionChats = live.filter((c) => c.mentions > 0);
  const mentionTotal = mentionChats.reduce((sum, c) => sum + c.mentions, 0);
  const filtering = view !== 'all' || !!q;
  const clearFilters = () => { setView('all'); setFilter(''); };
  const nothingShown = filtering && !home.channels.some(match);
  // Mentions first, then the conversation with the most unread
  const nextUp = [...unreadChats].sort((a, b) => (b.mentions - a.mentions) || (unreadOf(b) - unreadOf(a)))[0];
  const title = active ? channelTitle(active, people, me) : '';
  const showingConversation = !!activeId;

  return (
    <div className="stack">
      <Head onCreate={() => setDialog('create')} status={<StatusButton me={people.get(me)} onChanged={loadHome} />} />
      <p className={s.summary} role="status" aria-live="polite" aria-atomic="true">
        <span>
          <strong>{unreadChats.length === 0 ? 'You are all caught up' : `${unreadTotal} unread in ${unreadChats.length} ${unreadChats.length === 1 ? 'conversation' : 'conversations'}`}</strong>
          {mentionTotal > 0 && <> · {mentionTotal} {mentionTotal === 1 ? 'mention' : 'mentions'} of you</>}
        </span>
        {nextUp && nextUp.id !== activeId && (
          <span className={s.summaryLinks}>
            <button type="button" className="small" onClick={() => open(nextUp.id)}>
              Open {nextUp.kind === 'channel' ? '#' : ''}{channelTitle(nextUp, people, me)}{nextUp.mentions ? ` (${nextUp.mentions} @)` : ''}
            </button>
          </span>
        )}
        {unreadChats.length > 1 && (
          <button type="button" className="small ghost" onClick={async () => {
            try { await rpc('discuss', 'mark_all_read', {}); await loadHome(); toast.success('All caught up'); }
            catch (err: any) { toast.error('That didn’t work', { detail: err.message }); }
          }}>Mark all read</button>
        )}
      </p>
      <div className={`${s.frame} ${showingConversation ? s.isOpen : ''}`}>
        <aside className={s.side} aria-label="Conversations">
          <div className={s.sideTop}>
            <input type="search" aria-label="Find a conversation" placeholder="Find a conversation" value={filter} onChange={(e) => setFilter(e.target.value)} />
          </div>
          <ApprovalsStrip />
          <div className={s.sideHint}><PhoneAlertsLink /></div>
          <div className={s.sideFilter}>
            <Segmented label="Show conversations" value={view} onChange={setView} size="sm"
              options={[
                { value: 'all', label: `All ${live.length}` },
                { value: 'unread', label: `Unread ${unreadChats.length}` },
                { value: 'mentions', label: `@ ${mentionChats.length}` }
              ]} />
          </div>
          <nav className={s.sideBody} aria-label="Channels and direct messages">
            {nothingShown && (
              <div className={s.sideEmpty}>
                <span>{view === 'all' ? 'No conversation has that name.' : view === 'unread' ? 'Nothing unread here.' : 'Nobody has mentioned you.'}</span>
                <button type="button" className="small" onClick={clearFilters}>Clear filters</button>
              </div>
            )}
            <SideGroup label="Channels" action={{ label: 'Browse channels', onClick: () => setDialog('browse') }}>
              {channels.filter(match).map((c) => <SideRow key={c.id} channel={c} title={c.name || ''} active={c.id === activeId} people={people} me={me} />)}
              <li><button type="button" className={s.sideAdd} onClick={() => setDialog('browse')}><Icon name="plus" size={14} /> Browse channels</button></li>
            </SideGroup>
            <SideGroup label="Direct messages" action={{ label: 'New message', onClick: () => setDialog('direct') }}>
              {directs.filter(match).map((c) => <SideRow key={c.id} channel={c} title={channelTitle(c, people, me)} active={c.id === activeId} people={people} me={me} />)}
              <li><button type="button" className={s.sideAdd} onClick={() => setDialog('direct')}><Icon name="plus" size={14} /> Message a teammate</button></li>
            </SideGroup>
            {archived.length > 0 && (
              <SideGroup label="Archived">
                {archived.filter(match).map((c) => <SideRow key={c.id} channel={c} title={c.name || ''} active={c.id === activeId} people={people} me={me} />)}
              </SideGroup>
            )}
          </nav>
        </aside>

        <section className={s.pane} aria-label={active ? `Conversation: ${active.kind === 'channel' ? '#' : ''}${title}` : 'Conversation'}>
          {active ? (
            <Conversation
              key={active.id}
              channel={active}
              title={title}
              stream={stream?.channelId === active.id ? stream : null}
              pinned={pinned}
              people={people}
              me={me}
              companyRole={companyRole}
              readMark={readMark.current}
              flash={flash}
              onBack={() => router.push('/dashboard/discuss', undefined, { shallow: true })}
              onOlder={loadOlder}
              onLatest={() => loadLatest(active.id)}
              onSend={(text, files) => send(active, text, files)}
              onSchedule={(text, files, at) => schedule(active, text, files, at)}
              channels={home.channels}
              onThread={(m) => { setThreadIncoming([]); setThreadId(m.id); }}
              onRetry={retry}
              onReplace={replaceMessage}
              onPins={() => setShowPins(true)}
              onDetails={() => setDialog('details')}
              onUnarchived={loadHome}
            />
          ) : activeId && activeId !== NO_CHANNEL ? (
            <NotJoined channelId={activeId} onBack={() => router.push('/dashboard/discuss', undefined, { shallow: true })} onJoined={async () => { await loadHome(); }} />
          ) : (
            <div className={s.center}>
              <EmptyState icon="chat" title="Pick a conversation" line="Choose a channel on the left, or start a new one for your team."
                action={{ label: 'New channel', onClick: () => setDialog('create') }} secondary={{ label: 'Browse channels', onClick: () => setDialog('browse') }} />
            </div>
          )}
        </section>
      </div>

      {dialog === 'browse' && <BrowseChannels onClose={() => setDialog(null)} onCreate={() => setDialog('create')} onOpen={async (id) => { await loadHome(); open(id); }} />}
      {dialog === 'create' && <NewChannel people={home.people} me={me} onClose={() => setDialog(null)} onCreated={async (c) => { await loadHome(); open(c.id); }} />}
      {dialog === 'direct' && <NewDirect people={home.people} me={me} onClose={() => setDialog(null)} onOpened={async (c) => { await loadHome(); open(c.id); }} />}
      {dialog === 'details' && active && (
        <ChannelDetails channel={active} title={title} people={people} me={me} companyRole={companyRole}
          onClose={() => setDialog(null)} onChanged={loadHome}
          onLeft={() => { setDialog(null); router.push('/dashboard/discuss', undefined, { shallow: true }); }} />
      )}

      <Drawer open={showPins && !!active} title="Pinned messages" subtitle={active ? `${active.kind === 'channel' ? '#' : ''}${title}` : undefined} onClose={() => setShowPins(false)}>
        {pinned.length === 0 ? (
          <EmptyState compact icon="star" title="Nothing pinned yet" line="Pin a message to keep it handy for everyone here. Hover a message and choose the pin." />
        ) : (
          <ul className={s.pinList}>
            {pinned.map((m) => (
              <li key={m.id} className={s.pinItem}>
                <div className={s.pinHead}>
                  <Avatar name={nameOf(people, m.user_id)} size={22} />
                  <strong>{nameOf(people, m.user_id)}</strong>
                  <time dateTime={m.created_at} className="muted">{dayLabel(m.created_at)}, {timeLabel(m.created_at)}</time>
                </div>
                <div className={s.text}><Body body={m.body} people={people} me={me} /></div>
                <div style={{ display: 'flex', gap: 8 }}>
                  <button type="button" className="small" onClick={() => jumpTo(m.id)}>Show in conversation</button>
                  {active && !active.archived && (
                    <button type="button" className="small ghost" onClick={async () => {
                      try { replaceMessage(await rpc<Message>('discuss', 'set_pin', { p_message: m.id, p_pinned: false })); toast.success('Unpinned'); } catch (err: any) { toast.error('Could not unpin', { detail: err.message }); }
                    }}>Unpin</button>
                  )}
                </div>
              </li>
            ))}
          </ul>
        )}
      </Drawer>

      {threadId && active && (() => {
        const parent = stream?.list.find((m) => m.id === threadId) || pinned.find((m) => m.id === threadId);
        return parent ? (
          <Thread key={threadId} channel={active} parent={parent} people={people} me={me}
            isAdmin={companyRole === 'owner' || companyRole === 'admin'} incoming={threadIncoming}
            onClose={() => setThreadId(null)} onParent={replaceMessage} />
        ) : null;
      })()}
    </div>
  );
}

function Head({ onCreate, status }: { onCreate: () => void; status?: ReactNode }) {
  return (
    <div className="page-head">
      <div>
        <h1>Team chat</h1>
        <p className="muted">Talk with your team in channels and direct messages.</p>
      </div>
      <div style={{ display: 'flex', gap: 8, alignItems: 'center', flexWrap: 'wrap' }}>
        {status}
        <button type="button" onClick={onCreate}><Icon name="plus" size={15} /> New channel</button>
      </div>
    </div>
  );
}

// ---------- Side list ----------

function SideGroup({ label, action, children }: { label: string; action?: { label: string; onClick: () => void }; children: ReactNode }) {
  return (
    <div className={s.group}>
      <div className={s.groupHead}>
        <span>{label}</span>
        {action && <button type="button" className={s.iconButton} aria-label={action.label} title={action.label} onClick={action.onClick}><Icon name="plus" size={14} /></button>}
      </div>
      <ul className={s.rows}>{children}</ul>
    </div>
  );
}

function SideRow({ channel, title, active, people, me }: { channel: Channel; title: string; active: boolean; people: Map<string, Person>; me: string }) {
  const unread = channel.muted ? 0 : channel.unread;
  const other = channel.kind === 'dm' ? people.get(channel.member_ids.find((id) => id !== me) || '') : undefined;
  const label = `${channel.kind === 'channel' ? `${title} channel` : title}${unread ? `, ${unread} unread` : ''}${channel.mentions ? `, ${channel.mentions} mentioning you` : ''}${channel.muted ? ', muted' : ''}`;
  return (
    <li>
      <Link href={`/dashboard/discuss?c=${channel.id}`} shallow scroll={false} aria-label={label} aria-current={active ? 'page' : undefined}
        className={`${s.row} ${active ? s.rowActive : ''} ${unread ? s.rowUnread : ''} ${channel.muted ? s.rowMuted : ''}`}>
        <span className={s.rowIcon} aria-hidden="true">
          {channel.kind === 'channel' ? <Glyph name={channel.is_private ? 'lock' : 'hash'} size={15} />
            : channel.kind === 'dm' ? (
              <span className={s.dmFace}>
                <Avatar name={title} size={20} />
                <i className={`${s.presence} ${other?.presence === 'online' ? s.online : other?.presence === 'away' ? s.away : ''}`} />
              </span>
            ) : <Glyph name="people" size={15} />}
        </span>
        <span className={s.rowName}>{title}{other && <StatusBadge person={other} />}</span>
        {channel.muted && <span aria-hidden="true"><Glyph name="mute" size={13} /></span>}
        {channel.mentions > 0 ? <span className={s.mentionBadge} aria-hidden="true">@{channel.mentions}</span>
          : unread > 0 ? <span className={s.unreadBadge} aria-hidden="true">{unread > 99 ? '99+' : unread}</span> : null}
      </Link>
    </li>
  );
}

function NotJoined({ channelId, onBack, onJoined }: { channelId: string; onBack: () => void; onJoined: () => Promise<void> }) {
  const { busy, run } = useSubmit();
  const join = () => run(async () => {
    try {
      await rpc('discuss', 'join_channel', { p_channel: channelId });
      await onJoined();
    } catch (err: any) {
      toast.error('Could not open that channel', { detail: err.message });
    }
  });
  return (
    <div className={s.center}>
      <EmptyState icon="chat" title="You’re not in this conversation" line="Join the channel to read and post. Private channels need an invite."
        action={{ label: busy ? 'Joining…' : 'Join channel', onClick: join }} secondary={{ label: 'Back to your list', onClick: onBack }} />
    </div>
  );
}

// ---------- Conversation ----------

function Conversation({ channel, title, stream, pinned, people, me, companyRole, readMark, flash, onBack, onOlder, onLatest, onSend, onSchedule, onRetry, onReplace, onPins, onDetails, onUnarchived, onThread, channels }: {
  channel: Channel; title: string; stream: Stream | null; pinned: Message[]; people: Map<string, Person>; me: string; companyRole: string;
  readMark: number; flash: number | null;
  onBack: () => void; onOlder: () => void; onLatest: () => void; onSend: (text: string, files: FileRef[]) => void; onRetry: (m: Message) => void;
  onReplace: (m: Message) => void; onPins: () => void; onDetails: () => void; onUnarchived: () => Promise<void>;
  onThread: (m: Message) => void; onSchedule: (text: string, files: FileRef[], at: string) => Promise<boolean>; channels: Channel[];
}) {
  const [forwarding, setForwarding] = useState<Message | null>(null);
  const [history, setHistory] = useState<Message | null>(null);
  const [pollOpen, setPollOpen] = useState(false);
  const [tasking, setTasking] = useState<Message | null>(null);
  const [canvasOpen, setCanvasOpen] = useState(false);
  const [botsOpen, setBotsOpen] = useState(false);
  const [helpOpen, setHelpOpen] = useState(false);
  const [guestsOpen, setGuestsOpen] = useState(false);
  const createPoll = async (question: string, options: string[], multi: boolean) => {
    try {
      const m = await rpc<Message>('discuss', 'create_poll', { p_channel: channel.id, p_question: question, p_options: options, p_multi: multi });
      onReplace(m);
    } catch (err: any) {
      toast.error('The poll wasn’t posted', { detail: err.message });
      throw err;
    }
  };
  const scroller = useRef<HTMLDivElement>(null);
  const stick = useRef(true);
  const prevHeight = useRef<number | null>(null);
  const lastCount = useRef(0);
  const [below, setBelow] = useState(0);
  const [editing, setEditing] = useState<number | null>(null);
  const [selected, setSelected] = useState<number | null>(null);
  const [confirmDelete, setConfirmDelete] = useState<Message | null>(null);
  const isAdmin = companyRole === 'owner' || companyRole === 'admin';
  const canManage = channel.my_role === 'admin' || isAdmin;
  const list = stream?.list || [];
  const prefix = channel.kind === 'channel' ? '#' : '';
  const huddles = useHuddles(channel.id, me);

  const onScroll = () => {
    const el = scroller.current;
    if (!el) return;
    stick.current = el.scrollHeight - el.scrollTop - el.clientHeight < 120;
    if (stick.current) setBelow(0);
    if (el.scrollTop < 60 && stream?.hasMore && !stream.loading) {
      prevHeight.current = el.scrollHeight - el.scrollTop;
      onOlder();
    }
  };

  // Keep the reader's place: stay at the bottom for new messages, hold still when older ones load above
  useLayoutEffect(() => {
    const el = scroller.current;
    if (!el) return;
    const grew = list.length - lastCount.current;
    lastCount.current = list.length;
    if (prevHeight.current !== null) {
      el.scrollTop = el.scrollHeight - prevHeight.current;
      prevHeight.current = null;
      return;
    }
    const last = list[list.length - 1];
    if (stick.current || last?.user_id === me && last?.pending) {
      el.scrollTop = el.scrollHeight;
      stick.current = true;
    } else if (grew > 0) {
      setBelow((n) => n + grew);
    }
  }, [list]);

  useEffect(() => {
    if (!flash) return;
    const el = document.getElementById(`msg-${flash}`);
    if (el) {
      stick.current = false;
      el.scrollIntoView({ block: 'center', behavior: 'smooth' });
    }
  }, [flash, list]);

  const toBottom = () => {
    if (stream?.hasLater) onLatest();
    const el = scroller.current;
    if (el) el.scrollTo({ top: el.scrollHeight, behavior: 'smooth' });
    stick.current = true;
    setBelow(0);
  };

  const act = async (fn: string, params: Record<string, unknown>, done?: string) => {
    try {
      const result = await rpc<any>('discuss', fn, params);
      onReplace(result.message || result);
      if (done) toast.success(done);
    } catch (err: any) {
      toast.error('That didn’t work', { detail: err.message });
    }
  };

  // Messages you've saved for later in this conversation. Stays null (and the save button hidden)
  // if saving isn't available, e.g. before migration 1615 is applied.
  const [saved, setSaved] = useState<Set<number> | null>(null);
  const router = useRouter();
  useEffect(() => {
    let live = true;
    setSaved(null);
    rpc<number[]>('discuss', 'saved_in', { p_channel: channel.id })
      .then((ids) => { if (live) setSaved(new Set((ids || []).map(Number))); })
      .catch(() => { if (live) setSaved(null); });
    return () => { live = false; };
  }, [channel.id]);
  const toggleSaved = async (m: Message) => {
    if (!saved) return;
    const was = saved.has(m.id);
    try {
      await rpc('discuss', was ? 'unsave_message' : 'save_message', { p_message: m.id });
      setSaved((cur) => {
        const next = new Set(cur || []);
        if (was) next.delete(m.id); else next.add(m.id);
        return next;
      });
      toast.success(was ? 'Removed from Saved' : 'Saved for later', was ? undefined : { action: { label: 'Open Saved', onClick: () => { router.push('/dashboard/discuss/saved'); } } });
    } catch (err: any) {
      toast.error('That didn’t work', { detail: err.message });
    }
  };

  const remind = async (m: Message, at: string) => {
    try {
      await rpc('discuss', 'save_message', { p_message: m.id, p_remind_at: at });
      setSaved((cur) => new Set(cur || []).add(m.id));
      toast.success(`I’ll remind you ${reminderTime(at)}`, { action: { label: 'Open Saved', onClick: () => { router.push('/dashboard/discuss/saved'); } } });
    } catch (err: any) {
      toast.error('That didn’t work', { detail: err.message });
    }
  };

  const lastMine = [...list].reverse().find((m) => m.user_id === me && m.kind === 'text' && m.id > 0);
  const firstUnread = list.find((m) => m.id > readMark && m.kind === 'text' && m.user_id !== me && m.id > 0)?.id;

  return (
    <div className={s.conversation}>
      <header className={s.convHead}>
        <button type="button" className={`${s.iconButton} ${s.back}`} aria-label="Back to conversations" onClick={onBack}><Icon name="chevron-left" size={18} /></button>
        <div className={s.convTitleBox}>
          <h2 className={s.convTitle}>
            {channel.kind === 'channel' ? <Glyph name={channel.is_private ? 'lock' : 'hash'} size={17} /> : null}
            <span>{title}</span>
            {channel.archived && <span className="badge">Archived</span>}
          </h2>
          {(channel.topic || channel.kind === 'channel') && (
            <p className={s.topic}>{channel.topic || <button type="button" className="link" onClick={onDetails}>Add a topic</button>}</p>
          )}
        </div>
        <div className={s.convActions}>
          <HuddleButton huddles={huddles} disabled={!!channel.archived} />
          {!channel.archived && <button type="button" className="ghost small" onClick={() => setPollOpen(true)} aria-label="Start a poll"><Glyph name="poll" size={15} /> Poll</button>}
          <CatchUpButton channelId={channel.id} />
          <button type="button" className="ghost small" onClick={() => setCanvasOpen(true)}>Canvas</button>
          {channel.kind === 'channel' && <button type="button" className="ghost small" onClick={() => setBotsOpen(true)}>Bots</button>}
          {channel.kind === 'channel' && <button type="button" className="ghost small" onClick={() => setGuestsOpen(true)}>Guests</button>}
          <button type="button" className="ghost small" onClick={onDetails} aria-label={`${channel.member_count} members. Open details`}>
            <Glyph name="people" size={15} /> {channel.member_count}
          </button>
          <button type="button" className="ghost small" onClick={onPins} aria-label={`${pinned.length} pinned messages`}>
            <Glyph name="pin" size={15} /> {pinned.length}
          </button>
          <button type="button" className={s.iconButton} aria-label="Conversation details" title="Details" onClick={onDetails}><Icon name="settings" size={16} /></button>
        </div>
      </header>

      <div className={s.stream} ref={scroller} onScroll={onScroll} role="log" aria-live="polite" aria-relevant="additions" aria-label={`Messages in ${prefix}${title}`}>
        {!stream || (stream.loading && !list.length) ? (
          <div style={{ padding: 20, display: 'grid', gap: 18 }} aria-hidden="true">
            {[1, 2, 3, 4].map((i) => (
              <div key={i} style={{ display: 'flex', gap: 12 }}><Skeleton width={36} height={36} radius={10} /><div style={{ flex: 1, display: 'grid', gap: 6 }}><Skeleton width="30%" height={12} /><Skeleton width={`${50 + i * 9}%`} height={14} /></div></div>
            ))}
          </div>
        ) : (
          <>
            {stream.hasMore ? (
              <div className={s.olderRow}><button type="button" className="small ghost" disabled={stream.loading} onClick={() => { const el = scroller.current; if (el) prevHeight.current = el.scrollHeight - el.scrollTop; onOlder(); }}>{stream.loading ? 'Loading…' : 'Load earlier messages'}</button></div>
            ) : (
              <div className={s.intro}>
                <span className={s.introIcon} aria-hidden="true">{channel.kind === 'channel' ? <Glyph name={channel.is_private ? 'lock' : 'hash'} size={22} /> : <Avatar name={title} size={44} />}</span>
                <h3>{channel.kind === 'channel' ? `Welcome to #${title}` : title}</h3>
                <p className="muted">
                  {channel.kind === 'channel'
                    ? channel.is_default ? 'Everyone in the company is here. Share news and say hello.' : `This is the very start of #${title}.${channel.topic ? ` ${channel.topic}.` : ''}`
                    : 'This is the start of your conversation. Only the people here can see it.'}
                </p>
              </div>
            )}
            {list.map((m, i) => {
              const prev = list[i - 1];
              const newDay = !prev || !sameDay(prev.created_at, m.created_at);
              const grouped = !newDay && prev && prev.kind === 'text' && m.kind === 'text' && prev.user_id === m.user_id
                && new Date(m.created_at).getTime() - new Date(prev.created_at).getTime() < GROUP_MS && m.id !== firstUnread;
              return (
                <div key={m.client_id && m.pending ? m.client_id : m.id}>
                  {newDay && <div className={s.day} role="separator" aria-label={dayLabel(m.created_at)}><span>{dayLabel(m.created_at)}</span></div>}
                  {m.id === firstUnread && <div className={s.newLine} role="separator" aria-label="New messages"><span>New</span></div>}
                  {m.kind === 'system' ? (
                    <div className={s.system}><strong>{nameOf(people, m.user_id)}</strong> {m.body} · <time dateTime={m.created_at} title={fullTime(m.created_at)}>{timeLabel(m.created_at)}</time></div>
                  ) : (<>
                    <MessageRow
                      message={m}
                      grouped={!!grouped}
                      people={people}
                      me={me}
                      flash={flash === m.id}
                      selected={selected === m.id}
                      editing={editing === m.id}
                      canAct={!channel.archived && m.id > 0}
                      canDelete={m.user_id === me || isAdmin}
                      onSelect={() => setSelected((cur) => (cur === m.id ? null : m.id))}
                      onReact={(emoji) => act('toggle_reaction', { p_message: m.id, p_emoji: emoji })}
                      onPin={() => act('set_pin', { p_message: m.id, p_pinned: !m.pinned }, m.pinned ? 'Unpinned' : 'Pinned to this conversation')}
                      saved={saved ? saved.has(m.id) : null}
                      onToggleSaved={() => toggleSaved(m)}
                      onRemind={(at) => remind(m, at)}
                      onEdit={() => setEditing(m.id)}
                      onCancelEdit={() => setEditing(null)}
                      onSaveEdit={async (text) => { await act('edit_message', { p_message: m.id, p_body: toWire(text, Array.from(people.values())) }); setEditing(null); }}
                      onDelete={() => setConfirmDelete(m)}
                      onRetry={() => onRetry(m)}
                      onThread={() => onThread(m)}
                      onForward={() => setForwarding(m)}
                      onHistory={() => setHistory(m)}
                      onChange={onReplace}
                      onTask={() => setTasking(m)}
                    />
                    {huddles.byMessage.get(m.id) && <HuddleCard huddle={huddles.byMessage.get(m.id)!} huddles={huddles} nameOf={(id) => nameOf(people, id)} />}
                  </>)}
                </div>
              );
            })}
            {stream.hasLater && <div className={s.olderRow}><button type="button" className="small" onClick={toBottom}>Show newest messages</button></div>}
          </>
        )}
      </div>

      {(below > 0 || stream?.hasLater) && (
        <button type="button" className={s.jump} onClick={toBottom}>
          <Icon name="chevron-down" size={14} /> {below > 0 ? `${below} new ${below === 1 ? 'message' : 'messages'}` : 'Jump to newest'}
        </button>
      )}

      {channel.archived ? (
        <div className={s.archived}>
          <span>This channel is archived. You can read it, but nobody can post.</span>
          {canManage && (
            <button type="button" className="small" onClick={async () => {
              try { await rpc('discuss', 'archive_channel', { p_channel: channel.id, p_archive: false }); toast.success('Channel brought back'); await onUnarchived(); } catch (err: any) { toast.error('Could not unarchive', { detail: err.message }); }
            }}>Unarchive</button>
          )}
        </div>
      ) : (
        <Composer
          key={channel.id}
          draftKey={channel.id}
          channelId={channel.id}
          placeholder={`Message ${prefix}${title}`}
          people={Array.from(people.values()).filter((p) => p.user_id !== me)}
          allowChannel={channel.kind === 'channel'}
          onSend={async (text, files) => {
            stick.current = true;
            if (text.startsWith('/') && !files.length) {
              try {
                const r = await runSlash(text, channel.id, onReplace);
                if (r?.kind === 'done') return;
                if (r?.kind === 'open') { (r.what === 'canvas' ? setCanvasOpen : r.what === 'bots' ? setBotsOpen : setHelpOpen)(true); return; }
                if (r?.kind === 'send') { onSend(r.text, files); return; }
              } catch (err: any) {
                toast.error('That command didn’t work', { detail: err.message });
                return;
              }
            }
            onSend(text, files);
          }}
          onSchedule={onSchedule}
          onEditLast={lastMine ? () => setEditing(lastMine.id) : undefined}
        />
      )}

      {forwarding && <ForwardDialog message={forwarding} channels={channels} people={people} me={me} onClose={() => setForwarding(null)} />}
      {history && <HistoryDialog message={history} people={people} me={me} onClose={() => setHistory(null)} />}
      {canvasOpen && <CanvasDialog channelId={channel.id} onClose={() => setCanvasOpen(false)} />}
      {botsOpen && <BotsDialog channelId={channel.id} onClose={() => setBotsOpen(false)} />}
      {guestsOpen && <GuestsDialog channelId={channel.id} onClose={() => setGuestsOpen(false)} />}
      {helpOpen && <SlashHelp onClose={() => setHelpOpen(false)} />}
      {tasking && <TaskDialog message={tasking} onClose={() => setTasking(null)} onDone={onReplace} />}
      {pollOpen && <PollDialog onClose={() => setPollOpen(false)} onCreate={createPoll} />}
      {confirmDelete && (
        <Modal title="Delete this message?" onClose={() => setConfirmDelete(null)}>
          <p className="muted" style={{ marginTop: 0 }}>It will be removed for everyone. This can’t be undone.</p>
          <blockquote className={s.quote}><Body body={confirmDelete.body} people={people} me={me} /></blockquote>
          <div className="form-actions">
            <button type="button" autoFocus onClick={() => setConfirmDelete(null)}>Cancel</button>
            <button type="button" className="danger primary always" onClick={async () => {
              const m = confirmDelete;
              setConfirmDelete(null);
              await act('delete_message', { p_message: m.id }, 'Message deleted');
            }}>Delete</button>
          </div>
        </Modal>
      )}
    </div>
  );
}

function MessageRow({ message: m, grouped, people, me, flash, selected, editing, canAct, canDelete, onSelect, onReact, onPin, saved, onToggleSaved, onRemind, onEdit, onCancelEdit, onSaveEdit, onDelete, onRetry, onThread, onForward, onHistory, onChange, onTask }: {
  message: Message; grouped: boolean; people: Map<string, Person>; me: string; flash: boolean; selected: boolean; editing: boolean;
  canAct: boolean; canDelete: boolean; saved: boolean | null; onToggleSaved: () => void; onRemind: (at: string) => void;
  onSelect: () => void; onReact: (emoji: string) => void; onPin: () => void; onEdit: () => void; onCancelEdit: () => void;
  onSaveEdit: (text: string) => Promise<void>; onDelete: () => void; onRetry: () => void; onThread: () => void;
  onForward: () => void; onHistory: () => void; onChange: (m: Message) => void; onTask: () => void;
}) {
  const [picking, setPicking] = useState(false);
  const author = nameOf(people, m.user_id);
  const mine = m.user_id === me;
  const mentionsMe = m.mentions?.includes(me);
  const reactedNames = (users: string[]) => users.map((id) => (id === me ? 'You' : nameOf(people, id))).join(', ');

  return (
    <article id={m.id > 0 ? `msg-${m.id}` : undefined}
      className={`${s.msg} ${grouped ? s.msgGrouped : ''} ${flash ? s.msgFlash : ''} ${selected ? s.msgSelected : ''} ${m.pinned ? s.msgPinned : ''} ${mentionsMe ? s.msgMention : ''} ${m.pending ? s.msgPending : ''}`}
      aria-label={`${author}, ${timeLabel(m.created_at)}`}
      onClick={(e) => { if ((e.target as HTMLElement).closest('button, a, textarea')) return; onSelect(); }}>
      <div className={s.gutter}>
        {grouped ? <time className={s.hoverTime} dateTime={m.created_at} title={fullTime(m.created_at)}>{timeLabel(m.created_at)}</time> : <Avatar name={author} size={36} />}
      </div>
      <div className={s.msgMain}>
        {!grouped && (
          <div className={s.msgHead}>
            <strong>{author}</strong><StatusBadge person={m.user_id ? people.get(m.user_id) : undefined} />
            <time dateTime={m.created_at} title={fullTime(m.created_at)}>{timeLabel(m.created_at)}</time>
            {m.pinned && <span className={s.pinTag}><Glyph name="pin" size={12} /> Pinned</span>}
          </div>
        )}
        {grouped && m.pinned && <span className={s.pinTag}><Glyph name="pin" size={12} /> Pinned</span>}
        {editing ? (
          <EditBox initial={toDisplay(m.body, people)} onCancel={onCancelEdit} onSave={onSaveEdit} />
        ) : (
          m.body && !m.poll ? (
            <div className={s.text}>
              <Body body={m.body} people={people} me={me} />
              {m.edited_at && <button type="button" className={`link ${s.edited}`} title={`Edited ${fullTime(m.edited_at)}. See earlier versions`} onClick={onHistory}> (edited)</button>}
            </div>
          ) : null
        )}
        {m.forwarded && <ForwardedCard f={m.forwarded} people={people} me={me} />}
        {m.poll && <PollCard message={m} poll={m.poll} people={people} me={me} onChange={onChange} />}
        {!m.poll && !editing && m.body && <LinkPreview body={m.body} />}
        <FileList files={m.attachments} />
        <MessageLinks links={m.links} />
        {m.pending && <span className={s.status}>Sending…</span>}
        {m.failed && <span className={`${s.status} ${s.statusBad}`}>Not sent. <button type="button" className="link" onClick={onRetry}>Try again</button></span>}
        {m.reply_count > 0 && (
          <button type="button" className={s.replies} onClick={onThread} aria-label={`${m.reply_count} ${m.reply_count === 1 ? 'reply' : 'replies'}. Open thread`}>
            <Glyph name="thread" size={14} /> {m.reply_count} {m.reply_count === 1 ? 'reply' : 'replies'}
            {m.last_reply_at && <span className="muted">Last reply {dayLabel(m.last_reply_at).toLowerCase() === 'today' ? timeLabel(m.last_reply_at) : dayLabel(m.last_reply_at)}</span>}
          </button>
        )}
        {m.reactions.length > 0 && (
          <div className={s.reactions}>
            {m.reactions.map((r) => (
              <button key={r.emoji} type="button" className={s.reaction} aria-pressed={r.mine} disabled={!canAct}
                title={`${reactedNames(r.users)} reacted with ${r.emoji}`} aria-label={`${r.emoji} ${r.count}. ${reactedNames(r.users)}. ${r.mine ? 'Remove your reaction' : 'Add yours'}`}
                onClick={() => onReact(r.emoji)}>
                <span aria-hidden="true">{r.emoji}</span><span className={s.reactionCount}>{r.count}</span>
              </button>
            ))}
          </div>
        )}
      </div>

      {canAct && !editing && (
        <div className={s.tools} role="toolbar" aria-label={`Actions for message from ${author}`}>
          {QUICK_EMOJI.slice(0, 3).map((emoji) => (
            <button key={emoji} type="button" className={s.tool} aria-label={`React with ${emoji}`} onClick={() => onReact(emoji)}><span aria-hidden="true">{emoji}</span></button>
          ))}
          <span className={s.pickerWrap}>
            <button type="button" className={s.tool} aria-label="More reactions" aria-expanded={picking} onClick={() => setPicking((v) => !v)}><Glyph name="smile" size={16} /></button>
            {picking && (
              <span className={s.picker} role="menu" onKeyDown={(e) => { if (e.key === 'Escape') setPicking(false); }}>
                {QUICK_EMOJI.map((emoji) => (
                  <button key={emoji} type="button" role="menuitem" className={s.tool} aria-label={`React with ${emoji}`} onClick={() => { setPicking(false); onReact(emoji); }}><span aria-hidden="true">{emoji}</span></button>
                ))}
              </span>
            )}
          </span>
          <button type="button" className={s.tool} aria-label="Reply in thread" title="Reply in thread" onClick={onThread}><Glyph name="thread" size={16} /></button>
          <button type="button" className={s.tool} aria-label={m.pinned ? 'Unpin message' : 'Pin message'} title={m.pinned ? 'Unpin' : 'Pin'} onClick={onPin}><Glyph name="pin" size={16} /></button>
          {saved !== null && (
            <button type="button" className={s.tool} aria-pressed={saved} aria-label={saved ? 'Remove from Saved' : 'Save for later'} title={saved ? 'Remove from Saved' : 'Save for later'} onClick={onToggleSaved}>
              <Glyph name={saved ? 'bookmarkFilled' : 'bookmark'} size={16} />
            </button>
          )}
          {saved !== null && <RemindButton onPick={onRemind} />}
          <button type="button" className={s.tool} aria-label="Forward message" title="Forward" onClick={onForward}><Glyph name="forward" size={16} /></button>
          {!!m.body && <button type="button" className={s.tool} aria-label="Make a task from this message" title="Make a task" onClick={onTask}><Glyph name="task" size={16} /></button>}
          {mine && <button type="button" className={s.tool} aria-label="Edit message" title="Edit" onClick={onEdit}><Glyph name="pencil" size={16} /></button>}
          {canDelete && <button type="button" className={`${s.tool} ${s.toolDanger}`} aria-label="Delete message" title="Delete" onClick={onDelete}><Glyph name="trash" size={16} /></button>}
        </div>
      )}
    </article>
  );
}

function EditBox({ initial, onCancel, onSave }: { initial: string; onCancel: () => void; onSave: (text: string) => Promise<void> }) {
  const [text, setText] = useState(initial);
  const { busy, run } = useSubmit();
  const box = useRef<HTMLTextAreaElement>(null);
  useEffect(() => {
    const el = box.current;
    if (el) { el.focus(); el.setSelectionRange(el.value.length, el.value.length); }
  }, []);
  const save = () => (text.trim() ? run(() => onSave(text)) : undefined);
  return (
    <div className={s.editBox}>
      <textarea ref={box} aria-label="Edit message" value={text} rows={Math.min(8, text.split('\n').length + 1)} onChange={(e) => setText(e.target.value)}
        onKeyDown={(e) => {
          if (e.key === 'Escape') { e.preventDefault(); onCancel(); }
          if (e.key === 'Enter' && !e.shiftKey && !e.nativeEvent.isComposing) { e.preventDefault(); save(); }
        }} />
      <div className={s.editActions}>
        <span className="muted">Escape to cancel · Enter to save</span>
        <button type="button" className="small" onClick={onCancel}>Cancel</button>
        <button type="button" className="small primary always" disabled={busy || !text.trim()} onClick={save}>Save</button>
      </div>
    </div>
  );
}
