import { useEffect, useLayoutEffect, useRef, useState } from 'react';
import { confirmDialog } from '@/components/ConfirmDialog';
import Drawer from '@/components/Drawer';
import { Avatar } from '@/components/ProjectForms';
import Skeleton from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import Composer from '@/components/DiscussComposer';
import { FileList, FileRef } from '@/components/DiscussFiles';
import { Body, Channel, Glyph, Message, Person, QUICK_EMOJI, fullTime, nameOf, timeLabel, toWire } from '@/components/DiscussParts';
import { rpc } from '@/lib/db';
import s from '@/styles/discuss.module.css';

// A thread: one message and the replies under it, in a side panel.
// Replies are posted with p_parent set; the database counts them on the parent.

const REPLY_PAGE = 100;
const newClientId = () => (typeof crypto !== 'undefined' && 'randomUUID' in crypto ? crypto.randomUUID() : `${Date.now()}-${Math.random()}`);

const mergeReplies = (list: Message[], incoming: Message[]) => {
  const byId = new Map<number, Message>(list.map((m) => [m.id, m]));
  incoming.forEach((m) => {
    const old = byId.get(m.id);
    if (!old || (m.seq || 0) >= (old.seq || 0)) byId.set(m.id, m);
  });
  const clientIds = new Set(incoming.map((m) => m.client_id).filter(Boolean));
  return Array.from(byId.values())
    .filter((m) => !(m.pending && m.client_id && clientIds.has(m.client_id) && m.id < 0))
    .filter((m) => !m.deleted)
    .sort((a, b) => (a.id < 0 ? Infinity : a.id) - (b.id < 0 ? Infinity : b.id));
};

export default function Thread({ channel, parent, people, me, isAdmin, incoming, onClose, onParent }: {
  channel: Channel; parent: Message; people: Map<string, Person>; me: string; isAdmin: boolean;
  // Replies to this thread that arrived through live updates
  incoming: Message[];
  onClose: () => void; onParent: (m: Message) => void;
}) {
  const [replies, setReplies] = useState<Message[] | null>(null);
  const [hasMore, setHasMore] = useState(false);
  const scroller = useRef<HTMLDivElement>(null);
  const stick = useRef(true);

  useEffect(() => {
    let live = true;
    setReplies(null);
    rpc<any>('discuss', 'messages', { p_channel: channel.id, p_parent: parent.id, p_before: null, p_around: null, p_limit: REPLY_PAGE })
      .then((page) => { if (live) { setReplies(mergeReplies([], page.messages)); setHasMore(!!page.has_more); } })
      .catch((err) => { if (live) { setReplies([]); toast.error('Could not open the thread', { detail: err.message }); } });
    return () => { live = false; };
  }, [channel.id, parent.id]);

  useEffect(() => {
    if (incoming.length) setReplies((cur) => (cur ? mergeReplies(cur, incoming) : cur));
  }, [incoming]);

  useLayoutEffect(() => {
    const el = scroller.current;
    if (el && stick.current) el.scrollTop = el.scrollHeight;
  }, [replies]);

  const loadOlder = async () => {
    const first = replies?.find((m) => m.id > 0);
    if (!first) return;
    try {
      const page = await rpc<any>('discuss', 'messages', { p_channel: channel.id, p_parent: parent.id, p_before: first.id, p_around: null, p_limit: REPLY_PAGE });
      stick.current = false;
      setReplies((cur) => mergeReplies(cur || [], page.messages));
      setHasMore(!!page.has_more);
    } catch (err: any) {
      toast.error('Could not load earlier replies', { detail: err.message });
    }
  };

  const send = async (text: string, files: FileRef[]) => {
    const body = toWire(text, Array.from(people.values()));
    const clientId = newClientId();
    const stub: Message = {
      id: -Date.now(), channel_id: channel.id, parent_id: parent.id, user_id: me, kind: 'text', body, attachments: files, mentions: [],
      client_id: clientId, created_at: new Date().toISOString(), edited_at: null, deleted: false, pinned: false, pinned_by: null,
      reply_count: 0, seq: 0, reactions: [], pending: true
    };
    stick.current = true;
    setReplies((cur) => [...(cur || []), stub]);
    try {
      const saved = await rpc<Message>('discuss', 'post_message', {
        p_channel: channel.id, p_body: body, p_parent: parent.id, p_attachments: files, p_client_id: clientId
      });
      setReplies((cur) => mergeReplies((cur || []).filter((m) => m.client_id !== clientId), [saved]));
      onParent({ ...parent, reply_count: parent.reply_count + 1, last_reply_at: saved.created_at } as Message);
    } catch (err: any) {
      setReplies((cur) => (cur || []).map((m) => (m.client_id === clientId ? { ...m, pending: false, failed: true } : m)));
      toast.error('Your reply wasn’t sent', { detail: err.message });
    }
  };

  const act = async (fn: string, params: Record<string, unknown>) => {
    try {
      const result = await rpc<any>('discuss', fn, params);
      const message: Message = result.message || result;
      setReplies((cur) => mergeReplies(cur || [], [message]));
      if (message.deleted) onParent({ ...parent, reply_count: Math.max(0, parent.reply_count - 1) });
    } catch (err: any) {
      toast.error('That didn’t work', { detail: err.message });
    }
  };

  const count = replies ? replies.filter((m) => m.id > 0).length : parent.reply_count;
  const prefix = channel.kind === 'channel' ? '#' : '';

  return (
    <Drawer open title="Thread" subtitle={`${prefix}${channel.name || 'Direct message'}`} onClose={onClose}>
      <div className={s.thread}>
        <div className={s.threadScroll} ref={scroller} role="log" aria-label="Replies"
          onScroll={() => { const el = scroller.current; if (el) stick.current = el.scrollHeight - el.scrollTop - el.clientHeight < 80; }}>
          <Reply message={parent} people={people} me={me} root />
          <div className={s.threadCount} role="separator">
            <span>{count === 0 ? 'No replies yet' : `${count} ${count === 1 ? 'reply' : 'replies'}`}</span>
          </div>
          {hasMore && <div className={s.olderRow}><button type="button" className="small ghost" onClick={loadOlder}>Load earlier replies</button></div>}
          {!replies ? (
            <div style={{ display: 'grid', gap: 14 }} aria-hidden="true">{[1, 2].map((i) => <Skeleton key={i} height={36} />)}</div>
          ) : replies.map((m) => (
            <Reply key={m.client_id && m.pending ? m.client_id : m.id} message={m} people={people} me={me}
              canAct={!channel.archived && m.id > 0} canDelete={m.user_id === me || isAdmin}
              onReact={(emoji) => act('toggle_reaction', { p_message: m.id, p_emoji: emoji })}
              onDelete={async () => { if (await confirmDialog('Delete this reply for everyone? This can’t be undone.')) act('delete_message', { p_message: m.id }); }} />
          ))}
        </div>
        {channel.archived ? (
          <p className="muted">This channel is archived, so the thread is read only.</p>
        ) : (
          <Composer draftKey={`thread-${parent.id}`} channelId={channel.id} placeholder="Reply…"
            people={Array.from(people.values()).filter((p) => p.user_id !== me)} allowChannel={false} onSend={send} />
        )}
      </div>
    </Drawer>
  );
}

function Reply({ message: m, people, me, root, canAct, canDelete, onReact, onDelete }: {
  message: Message; people: Map<string, Person>; me: string; root?: boolean;
  canAct?: boolean; canDelete?: boolean; onReact?: (emoji: string) => void; onDelete?: () => void;
}) {
  const author = nameOf(people, m.user_id);
  return (
    <article className={`${s.reply} ${root ? s.replyRoot : ''} ${m.pending ? s.msgPending : ''}`} aria-label={`${author}, ${timeLabel(m.created_at)}`}>
      <Avatar name={author} size={30} />
      <div className={s.msgMain}>
        <div className={s.msgHead}>
          <strong>{author}</strong>
          <time dateTime={m.created_at} title={fullTime(m.created_at)}>{timeLabel(m.created_at)}</time>
        </div>
        {m.body && <div className={s.text}><Body body={m.body} people={people} me={me} />{m.edited_at && <span className={s.edited}> (edited)</span>}</div>}
        <FileList files={m.attachments} />
        {m.pending && <span className={s.status}>Sending…</span>}
        {m.failed && <span className={`${s.status} ${s.statusBad}`}>Not sent</span>}
        {(m.reactions.length > 0 || canAct) && !root && (
          <div className={s.reactions}>
            {m.reactions.map((r) => (
              <button key={r.emoji} type="button" className={s.reaction} aria-pressed={r.mine} disabled={!canAct} onClick={() => onReact?.(r.emoji)}
                aria-label={`${r.emoji} ${r.count}. ${r.mine ? 'Remove your reaction' : 'Add yours'}`}>
                <span aria-hidden="true">{r.emoji}</span><span className={s.reactionCount}>{r.count}</span>
              </button>
            ))}
            {canAct && QUICK_EMOJI.slice(0, 2).filter((e) => !m.reactions.some((r) => r.emoji === e)).map((emoji) => (
              <button key={emoji} type="button" className={`${s.reaction} ${s.reactionAdd}`} aria-label={`React with ${emoji}`} onClick={() => onReact?.(emoji)}>
                <span aria-hidden="true">{emoji}</span>
              </button>
            ))}
            {canAct && canDelete && (
              <button type="button" className={`${s.reaction} ${s.reactionAdd}`} aria-label="Delete reply" title="Delete" onClick={onDelete}><Glyph name="trash" size={13} /></button>
            )}
          </div>
        )}
      </div>
    </article>
  );
}
