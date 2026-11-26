import Link from 'next/link';
import { FormEvent, useCallback, useEffect, useRef, useState } from 'react';
import AppShell from '@/components/AppShell';
import ErrorNotice from '@/components/ErrorNotice';
import EmptyState from '@/components/EmptyState';
import ShopNav from '@/components/ShopNav';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';

// Shop > Live chat (1550): conversations from the chat button on the web shop. Shoppers see replies while
// their shop page is open. Turn chat and the answer bot on in Shop > Grow > Chat.

export default function ShopChat() {
  return <AppShell><ChatApp /></AppShell>;
}

type Thread = { id: string; name: string | null; email: string | null; page: string | null; status: 'open' | 'closed'; needs_reply: boolean; last_at: string; created_at: string; last: string | null; count: number };
type Inbox = { live_on: boolean; bot_on: boolean; threads: Thread[] };
type Msg = { id: number; sender: 'shopper' | 'staff' | 'bot'; body: string; at: string };
type Full = { id: string; name: string | null; email: string | null; page: string | null; status: string; messages: Msg[] };

const when = (v: string) => new Date(v).toLocaleString(undefined, { day: 'numeric', month: 'short', hour: '2-digit', minute: '2-digit' });
const WHO: Record<Msg['sender'], string> = { shopper: 'Shopper', staff: 'You', bot: 'Answer bot' };

function ChatApp() {
  const [inbox, setInbox] = useState<Inbox | null>(null);
  const [status, setStatus] = useState<'open' | 'closed' | ''>('open');
  const [openId, setOpenId] = useState('');
  const [thread, setThread] = useState<Full | null>(null);
  const [reply, setReply] = useState('');
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  const box = useRef<HTMLDivElement>(null);

  const load = useCallback(async () => {
    try { setInbox(await rpc<Inbox>('commerce', 'chat_inbox', { p_status: status || null })); setError(''); } catch (err: any) { setError(err.message); }
  }, [status]);
  const loadThread = useCallback(async (id: string) => {
    if (!id) { setThread(null); return; }
    try { setThread(await rpc<Full>('commerce', 'chat_thread', { p_id: id })); } catch (err: any) { toast.error('Chat didn’t load', { detail: err.message }); }
  }, []);
  useEffect(() => { load(); }, [load]);
  useEffect(() => { loadThread(openId); }, [openId, loadThread]);
  // New messages arrive without a reload
  useEffect(() => {
    const t = window.setInterval(() => { load(); if (openId) loadThread(openId); }, 10000);
    return () => window.clearInterval(t);
  }, [load, loadThread, openId]);
  useEffect(() => { box.current?.scrollTo({ top: box.current.scrollHeight }); }, [thread?.messages.length]);

  const send = (e: FormEvent) => {
    e.preventDefault();
    if (!reply.trim() || !openId) return;
    run(async () => {
      try { setThread(await rpc<Full>('commerce', 'chat_reply', { p_id: openId, p_body: reply.trim() })); setReply(''); load(); }
      catch (err: any) { toast.error('Not sent', { detail: err.message }); }
    });
  };
  const setThreadStatus = (s: 'open' | 'closed') => run(async () => {
    try { await rpc('commerce', 'chat_set_status', { p_id: openId, p_status: s }); toast.success(s === 'closed' ? 'Chat closed' : 'Chat opened again'); loadThread(openId); load(); }
    catch (err: any) { toast.error('Not changed', { detail: err.message }); }
  });

  const head = (
    <div className="page-head">
      <div>
        <h1>Live chat</h1>
        <p className="muted">Messages from the chat button on your web shop.</p>
      </div>
      <Link href="/dashboard/shop/grow" className="button">Chat settings</Link>
    </div>
  );
  if (error) return <div className="stack"><ShopNav />{head}<ErrorNotice title="Chats didn’t load" message={error} onRetry={load} /></div>;
  if (!inbox) return <div className="stack"><ShopNav />{head}<SkeletonTable rows={5} columns={3} /></div>;

  return (
    <div className="stack">
      <ShopNav />
      {head}
      {!inbox.live_on && !inbox.bot_on && <p className="notice">Chat is off on your shop. <Link href="/dashboard/shop/grow">Turn it on in Grow &gt; Chat</Link>.</p>}
      {!inbox.live_on && inbox.bot_on && <p className="notice">Only the answer bot is on, so shoppers are not expecting a live reply. You can still answer here.</p>}
      <div style={{ display: 'grid', gap: 16, gridTemplateColumns: 'repeat(auto-fit, minmax(min(100%, 300px), 1fr))', alignItems: 'start' }}>
        <section className="card stack">
          <label className="small">Show
            <select value={status} onChange={(e) => setStatus(e.target.value as typeof status)}>
              <option value="open">Open chats</option><option value="closed">Closed chats</option><option value="">All chats</option>
            </select>
          </label>
          {inbox.threads.length === 0 ? <EmptyState compact icon="chat" title="No chats here" line="When a shopper writes from your shop, the chat shows up here." /> : (
            <ul style={{ listStyle: 'none', margin: 0, padding: 0, display: 'grid', gap: 4 }}>
              {inbox.threads.map((t) => (
                <li key={t.id}>
                  <button type="button" onClick={() => setOpenId(t.id)} aria-current={openId === t.id ? 'true' : undefined}
                    style={{ width: '100%', textAlign: 'left', display: 'grid', gap: 2, padding: 10, borderRadius: 10, border: '1px solid var(--border)', background: openId === t.id ? 'var(--sunken, #f3f3f5)' : 'var(--surface, #fff)' }}>
                    <span style={{ display: 'flex', justifyContent: 'space-between', gap: 8 }}>
                      <strong>{t.name || t.email || 'Shopper'}</strong>
                      {t.needs_reply && t.status === 'open' && <span className="badge due">Needs a reply</span>}
                    </span>
                    <span className="muted small" style={{ overflow: 'hidden', textOverflow: 'ellipsis', whiteSpace: 'nowrap' }}>{t.last}</span>
                    <span className="muted small">{when(t.last_at)} · {t.count} {t.count === 1 ? 'message' : 'messages'}</span>
                  </button>
                </li>
              ))}
            </ul>
          )}
        </section>
        <section className="card stack" aria-label="Conversation">
          {!thread ? <p className="muted" style={{ margin: 0 }}>Pick a chat to read it and reply.</p> : (
            <>
              <div style={{ display: 'flex', justifyContent: 'space-between', gap: 8, flexWrap: 'wrap' }}>
                <div>
                  <strong>{thread.name || thread.email || 'Shopper'}</strong>
                  <div className="muted small">{thread.email ? <a href={`mailto:${thread.email}`}>{thread.email}</a> : 'No email given'}{thread.page ? ` · on ${thread.page}` : ''}</div>
                </div>
                {thread.status === 'open'
                  ? <button type="button" onClick={() => setThreadStatus('closed')} disabled={busy}>Close chat</button>
                  : <button type="button" onClick={() => setThreadStatus('open')} disabled={busy}>Open again</button>}
              </div>
              <div ref={box} style={{ maxHeight: 420, overflowY: 'auto', display: 'grid', gap: 8 }}>
                {thread.messages.map((m) => (
                  <div key={m.id} style={{ justifySelf: m.sender === 'shopper' ? 'start' : 'end', maxWidth: '85%', padding: '8px 12px', borderRadius: 12,
                    background: m.sender === 'shopper' ? 'var(--sunken, #f1f1f4)' : m.sender === 'bot' ? 'var(--surface, #fff)' : 'var(--accent-soft, #e8eefc)', border: '1px solid var(--border)' }}>
                    <div className="muted small">{WHO[m.sender]} · {when(m.at)}</div>
                    <div style={{ whiteSpace: 'pre-line' }}>{m.body}</div>
                  </div>
                ))}
              </div>
              <form onSubmit={send} className="stack">
                <label>Reply<textarea rows={3} maxLength={2000} value={reply} onChange={(e) => setReply(e.target.value)} placeholder="Write your reply" /></label>
                <p className="muted small" style={{ margin: 0 }}>The shopper sees it while their shop page is open.{thread.email ? ' If they have left, email them instead.' : ''}</p>
                <div><button type="submit" className="primary" disabled={busy || !reply.trim()}>Send reply</button></div>
              </form>
            </>
          )}
        </section>
      </div>
    </div>
  );
}
