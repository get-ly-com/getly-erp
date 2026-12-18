import Link from 'next/link';
import { useEffect, useMemo, useState } from 'react';
import Modal from '@/components/Modal';
import { toast } from '@/components/Toast';
import { Body, Channel, Forwarded, Message, Person, Poll, channelTitle, fullTime, nameOf } from '@/components/DiscussParts';
import { getSupabase } from '@/lib/supabase';
import { rpc } from '@/lib/db';
import s from '@/styles/discuss.module.css';

// Polls, forwarded messages, edit history and link previews in Team chat.

// ---------- Forwarded message ----------
export function ForwardedCard({ f, people, me }: { f: Forwarded; people: Map<string, Person>; me: string }) {
  const where = f.channel_kind === 'channel' ? `#${f.channel_name || 'channel'}` : f.channel_kind === 'group' ? 'a group message' : 'a direct message';
  const href = `/dashboard/discuss?c=${f.channel_id}&m=${f.parent_id || f.message_id}${f.parent_id ? `&t=${f.parent_id}` : ''}`;
  return (
    <blockquote className={s.forwarded}>
      <small className="muted">Forwarded from <strong>{f.author}</strong> in {where} · {new Date(f.created_at).toLocaleDateString(undefined, { day: 'numeric', month: 'short' })}</small>
      {f.body && <div className={s.text}><Body body={f.body} people={people} me={me} /></div>}
      {f.files > 0 && <small className="muted">{f.files} file{f.files === 1 ? '' : 's'} in the original message</small>}
      <Link href={href} className="small">View original</Link>
    </blockquote>
  );
}

// ---------- Poll ----------
export function PollCard({ message, poll, people, me, onChange }: { message: Message; poll: Poll; people: Map<string, Person>; me: string; onChange: (m: Message) => void }) {
  const [busy, setBusy] = useState(false);
  const max = Math.max(1, ...poll.options.map((o) => o.votes));
  const vote = async (i: number) => {
    if (poll.closed || busy || message.id < 0) return;
    setBusy(true);
    try { onChange(await rpc<Message>('discuss', 'vote_poll', { p_message: message.id, p_option: i })); }
    catch (err: any) { toast.error('Your vote didn’t count', { detail: err.message }); }
    finally { setBusy(false); }
  };
  const close = async () => {
    try { onChange(await rpc<Message>('discuss', 'close_poll', { p_message: message.id })); toast.success('Poll closed'); }
    catch (err: any) { toast.error('That didn’t work', { detail: err.message }); }
  };
  return (
    <div className={s.poll} role="group" aria-label={`Poll: ${poll.question}`}>
      <strong>{poll.question}</strong>
      <small className="muted">{poll.closed ? 'Closed' : poll.multi ? 'Pick any' : 'Pick one'} · {poll.voters} {poll.voters === 1 ? 'vote' : 'votes'}</small>
      {poll.options.map((o, i) => {
        const who = o.users.map((id) => (id === me ? 'You' : nameOf(people, id))).join(', ');
        return (
          <button key={i} type="button" className={`${s.pollOption} ${o.mine ? s.pollMine : ''}`} disabled={poll.closed || busy}
            aria-pressed={o.mine} onClick={() => vote(i)} title={who || 'No votes yet'}>
            <span className={s.pollBar} style={{ width: `${(o.votes / max) * 100}%` }} aria-hidden="true" />
            <span className={s.pollText}>{o.mine ? '✓ ' : ''}{o.text}</span>
            <span className={s.pollCount}>{o.votes}</span>
          </button>
        );
      })}
      {!poll.closed && message.user_id === me && message.id > 0 && <button type="button" className="link small" onClick={close}>Close poll</button>}
    </div>
  );
}

export function PollDialog({ onClose, onCreate }: { onClose: () => void; onCreate: (q: string, options: string[], multi: boolean) => Promise<void> }) {
  const [question, setQuestion] = useState('');
  const [options, setOptions] = useState(['', '']);
  const [multi, setMulti] = useState(false);
  const [busy, setBusy] = useState(false);
  const filled = options.map((o) => o.trim()).filter(Boolean);
  const submit = async () => {
    setBusy(true);
    try { await onCreate(question, filled, multi); onClose(); } catch { /* the caller shows the error */ } finally { setBusy(false); }
  };
  return (
    <Modal title="New poll" onClose={onClose}>
      <form style={{ display: 'grid', gap: 12 }} onSubmit={(e) => { e.preventDefault(); submit(); }}>
        <label>Question<input autoFocus maxLength={300} value={question} onChange={(e) => setQuestion(e.target.value)} placeholder="Where should we go for the team lunch?" /></label>
        {options.map((o, i) => (
          <div key={i} style={{ display: 'flex', gap: 6 }}>
            <input aria-label={`Choice ${i + 1}`} placeholder={`Choice ${i + 1}`} maxLength={100} value={o} style={{ flex: 1 }}
              onChange={(e) => setOptions((cur) => cur.map((x, j) => (j === i ? e.target.value : x)))} />
            {options.length > 2 && <button type="button" className="ghost small" aria-label={`Remove choice ${i + 1}`} onClick={() => setOptions((cur) => cur.filter((_, j) => j !== i))}>✕</button>}
          </div>
        ))}
        {options.length < 10 && <button type="button" className="ghost small" onClick={() => setOptions((cur) => [...cur, ''])}>+ Add a choice</button>}
        <label style={{ display: 'flex', gap: 8, alignItems: 'center' }}><input type="checkbox" checked={multi} onChange={(e) => setMulti(e.target.checked)} /> People can pick more than one</label>
        <div style={{ display: 'flex', justifyContent: 'flex-end', gap: 8 }}>
          <button type="button" className="ghost" onClick={onClose}>Cancel</button>
          <button type="submit" className="primary" disabled={busy || !question.trim() || filled.length < 2}>Post poll</button>
        </div>
      </form>
    </Modal>
  );
}

// ---------- Forward ----------
export function ForwardDialog({ message, channels, people, me, onClose }: { message: Message; channels: Channel[]; people: Map<string, Person>; me: string; onClose: () => void }) {
  const [to, setTo] = useState('');
  const [note, setNote] = useState('');
  const [filter, setFilter] = useState('');
  const [busy, setBusy] = useState(false);
  const list = useMemo(() => channels.filter((c) => !c.archived)
    .map((c) => ({ c, title: `${c.kind === 'channel' ? '#' : ''}${channelTitle(c, people, me)}` }))
    .filter((x) => !filter.trim() || x.title.toLowerCase().includes(filter.trim().toLowerCase()))
    .sort((a, b) => a.title.localeCompare(b.title)), [channels, people, me, filter]);
  const send = async () => {
    setBusy(true);
    try {
      await rpc('discuss', 'forward_message', { p_message: message.id, p_channel: to, p_note: note });
      toast.success('Message forwarded');
      onClose();
    } catch (err: any) {
      toast.error('That wasn’t forwarded', { detail: err.message });
    } finally {
      setBusy(false);
    }
  };
  return (
    <Modal title="Forward message" onClose={onClose}>
      <div style={{ display: 'grid', gap: 12 }}>
        <input aria-label="Find a conversation" placeholder="Find a channel or person" value={filter} onChange={(e) => setFilter(e.target.value)} autoFocus />
        <div role="radiogroup" aria-label="Forward to" style={{ maxHeight: 220, overflow: 'auto', display: 'grid', gap: 2 }}>
          {list.map(({ c, title }) => (
            <label key={c.id} style={{ display: 'flex', gap: 8, alignItems: 'center', padding: '6px 4px' }}>
              <input type="radio" name="forward-to" checked={to === c.id} onChange={() => setTo(c.id)} /> {title}
            </label>
          ))}
          {list.length === 0 && <span className="muted">No conversation matches.</span>}
        </div>
        <textarea aria-label="Add a note (optional)" placeholder="Add a note (optional)" rows={2} maxLength={4000} value={note} onChange={(e) => setNote(e.target.value)} />
        <small className="muted">Files stay in the original conversation. People there can open them with “View original”.</small>
        <div style={{ display: 'flex', justifyContent: 'flex-end', gap: 8 }}>
          <button type="button" className="ghost" onClick={onClose}>Cancel</button>
          <button type="button" className="primary" disabled={busy || !to} onClick={send}>Forward</button>
        </div>
      </div>
    </Modal>
  );
}

// ---------- Edit history ----------
export function HistoryDialog({ message, people, me, onClose }: { message: Message; people: Map<string, Person>; me: string; onClose: () => void }) {
  const [list, setList] = useState<{ body: string; written_at: string }[] | null>(null);
  const [error, setError] = useState('');
  useEffect(() => {
    rpc<{ body: string; written_at: string }[]>('discuss', 'message_history', { p_message: message.id })
      .then((l) => setList(l || [])).catch((e) => setError(e.message));
  }, [message.id]);
  return (
    <Modal title="Edit history" onClose={onClose}>
      <div style={{ display: 'grid', gap: 12 }}>
        <div><small className="muted">Now · edited {message.edited_at ? fullTime(message.edited_at) : ''}</small><div className={s.text}><Body body={message.body} people={people} me={me} /></div></div>
        {error && <p className="muted">{error}</p>}
        {!list && !error && <p className="muted">Loading…</p>}
        {list?.map((v, i) => (
          <div key={i} style={{ borderTop: '1px solid var(--border, #e5e7eb)', paddingTop: 10 }}>
            <small className="muted">Written {fullTime(v.written_at)}</small>
            <div className={s.text}><Body body={v.body} people={people} me={me} /></div>
          </div>
        ))}
        {list?.length === 0 && <p className="muted">Earlier versions are kept from now on, so this message has none yet.</p>}
      </div>
    </Modal>
  );
}

// ---------- Link preview ----------
// ErpJoy links show where they go in the app; other links get the page's title and summary.
const APP_HOSTS = /^(app\.erpjoy\.com|localhost(:\d+)?)$/i;
const firstLink = (body: string) => /(https?:\/\/[^\s<]+[^\s<.,:;"')\]!?])/.exec(body)?.[1] || null;
const words = (seg: string) => decodeURIComponent(seg).replace(/[-_]+/g, ' ').replace(/^\w/, (c) => c.toUpperCase());
const cache = new Map<string, Promise<any>>();

export function LinkPreview({ body }: { body: string }) {
  const link = firstLink(body);
  const [card, setCard] = useState<any>(null);
  const url = useMemo(() => { try { return link ? new URL(link) : null; } catch { return null; } }, [link]);
  const inApp = !!url && APP_HOSTS.test(url.host) && /^\/(dashboard|saas)\//.test(url.pathname);

  useEffect(() => {
    if (!url || inApp) return;
    let live = true;
    const key = url.toString();
    if (!cache.has(key)) {
      cache.set(key, (async () => {
        const { data } = await getSupabase().auth.getSession();
        const r = await fetch(`/api/discuss/unfurl?url=${encodeURIComponent(key)}`, { headers: { Authorization: `Bearer ${data.session?.access_token || ''}` } });
        return r.ok ? r.json() : null;
      })().catch(() => null));
    }
    cache.get(key)!.then((c) => { if (live) setCard(c); });
    return () => { live = false; };
  }, [url?.toString(), inApp]);

  if (!url) return null;
  if (inApp) {
    const segs = url.pathname.split('/').filter(Boolean).slice(1);
    const id = segs.length > 1 && /^[0-9a-f-]{8,}$|^\d+$/i.test(segs[segs.length - 1]) ? segs.pop() : null;
    return (
      <Link href={`${url.pathname}${url.search}`} className={s.preview}>
        <small className="muted">ErpJoy</small>
        <strong>{segs.map(words).join(' › ') || 'Home'}</strong>
        {id && <small className="muted">Record {id.length > 12 ? `${id.slice(0, 8)}…` : id}</small>}
      </Link>
    );
  }
  if (!card) return null;
  return (
    <a href={card.url || url.toString()} target="_blank" rel="noopener noreferrer" className={s.preview}>
      <small className="muted">{card.site}</small>
      <strong>{card.title}</strong>
      {card.description && <span className="muted">{card.description}</span>}
      {card.image && <img src={card.image} alt="" loading="lazy" referrerPolicy="no-referrer" onError={(e) => { (e.target as HTMLImageElement).style.display = 'none'; }} />}
    </a>
  );
}
