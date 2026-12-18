import Link from 'next/link';
import { useEffect, useState } from 'react';
import Modal from '@/components/Modal';
import { toast } from '@/components/Toast';
import { Message } from '@/components/DiscussParts';
import { rpc } from '@/lib/db';
import s from '@/styles/discuss.module.css';

// Team chat tier 4: slash commands, channel bots, the canvas, and phone alerts.

// ---------- Slash commands ----------
export const SLASH_HELP = [
  ['/status 🌴 On holiday', 'set your status'],
  ['/away', 'pause alerts for 1 hour'],
  ['/back', 'clear your status'],
  ['/poll Lunch? | Pizza | Sushi', 'start a poll'],
  ['/me is running late', 'say it about yourself'],
  ['/shrug', 'add ¯\\_(ツ)_/¯'],
  ['/canvas', 'open this conversation’s canvas'],
  ['/bots', 'set up bots for this channel'],
  ['/help', 'list these commands']
] as const;

export type SlashResult =
  | { kind: 'send'; text: string }
  | { kind: 'done' }
  | { kind: 'open'; what: 'canvas' | 'bots' | 'help' };

const EMOJI_START = /^(\p{Extended_Pictographic}️?)\s*/u;

// Runs a slash command. Returns what the composer should do next. Unknown commands are sent as text.
export async function runSlash(raw: string, channelId: string, onPoll: (m: Message) => void): Promise<SlashResult | null> {
  const m = raw.match(/^\/([a-z]+)\b\s*([\s\S]*)$/i);
  if (!m) return null;
  const cmd = m[1].toLowerCase();
  const arg = m[2].trim();
  switch (cmd) {
    case 'status': {
      const e = arg.match(EMOJI_START);
      const text = e ? arg.slice(e[0].length) : arg;
      await rpc('discuss', 'set_status', { p_text: text || null, p_emoji: e?.[1] || (text ? '💬' : null), p_until: null });
      toast.success(text || e ? 'Status saved' : 'Status cleared');
      return { kind: 'done' };
    }
    case 'back':
      await rpc('discuss', 'set_status', { p_text: null, p_emoji: null, p_until: null });
      toast.success('Welcome back. Status cleared');
      return { kind: 'done' };
    case 'away':
      await rpc('discuss', 'set_dnd', { p_from: null, p_to: null, p_tz: Intl.DateTimeFormat().resolvedOptions().timeZone || 'UTC', p_minutes: 60 });
      toast.success('Alerts paused for 1 hour');
      return { kind: 'done' };
    case 'poll': {
      const parts = arg.split('|').map((x) => x.trim()).filter(Boolean);
      if (parts.length < 3) { toast.error('Write it like: /poll Lunch? | Pizza | Sushi'); return { kind: 'done' }; }
      const poll = await rpc<Message>('discuss', 'create_poll', { p_channel: channelId, p_question: parts[0], p_options: parts.slice(1, 11), p_multi: false });
      onPoll(poll);
      return { kind: 'done' };
    }
    case 'me': return arg ? { kind: 'send', text: `_${arg}_` } : { kind: 'done' };
    case 'shrug': return { kind: 'send', text: `${arg ? `${arg} ` : ''}¯\\_(ツ)_/¯` };
    case 'canvas': return { kind: 'open', what: 'canvas' };
    case 'bots': return { kind: 'open', what: 'bots' };
    case 'help': return { kind: 'open', what: 'help' };
    default: return null;
  }
}

export function SlashHelp({ onClose }: { onClose: () => void }) {
  return (
    <Modal title="Shortcuts you can type" onClose={onClose}>
      <table className={s.slashTable}><tbody>
        {SLASH_HELP.map(([c, d]) => <tr key={c}><td><code>{c}</code></td><td>{d}</td></tr>)}
      </tbody></table>
    </Modal>
  );
}

// ---------- Bots ----------
type Bot = { id: number; trigger: 'keyword' | 'join'; match: string | null; reply: string; active: boolean };

export function BotsDialog({ channelId, onClose }: { channelId: string; onClose: () => void }) {
  const [data, setData] = useState<{ can_manage: boolean; bots: Bot[] } | null>(null);
  const [error, setError] = useState('');
  const [trigger, setTrigger] = useState<'keyword' | 'join'>('keyword');
  const [match, setMatch] = useState('');
  const [reply, setReply] = useState('');
  const [busy, setBusy] = useState(false);

  useEffect(() => { rpc<any>('discuss', 'list_bots', { p_channel: channelId }).then(setData).catch((e) => setError(e.message)); }, [channelId]);

  const call = async (fn: string, params: Record<string, unknown>) => {
    setBusy(true);
    try { setData(await rpc<any>('discuss', fn, { p_channel: channelId, ...params })); return true; }
    catch (err: any) { toast.error('That didn’t work', { detail: err.message }); return false; }
    finally { setBusy(false); }
  };
  const add = async () => {
    if (await call('save_bot', { p_id: null, p_trigger: trigger, p_match: match, p_reply: reply, p_active: true })) { setMatch(''); setReply(''); }
  };

  return (
    <Modal title="Bots for this channel" onClose={onClose}>
      {error && <p role="alert">{error}</p>}
      {!data && !error && <p className="muted" role="status">Loading…</p>}
      {data && (
        <div style={{ display: 'grid', gap: 14 }}>
          <p className="muted small">Bots answer by themselves: a reply when someone writes certain words, or a welcome when someone joins.</p>
          {!data.bots.length && <p className="muted">No bots yet.</p>}
          {data.bots.map((b) => (
            <div key={b.id} className={s.botRow}>
              <div>
                <strong>{b.trigger === 'join' ? 'When someone joins' : `When someone writes “${b.match}”`}</strong>
                <div className="small">🤖 {b.reply}</div>
              </div>
              {data.can_manage && (
                <div style={{ display: 'flex', gap: 6 }}>
                  <button type="button" className="ghost small" disabled={busy}
                    onClick={() => call('save_bot', { p_id: b.id, p_trigger: b.trigger, p_match: b.match, p_reply: b.reply, p_active: !b.active })}>{b.active ? 'Pause' : 'Turn on'}</button>
                  <button type="button" className="ghost small" disabled={busy} onClick={() => call('delete_bot', { p_id: b.id })}>Remove</button>
                </div>
              )}
            </div>
          ))}
          {data.can_manage ? (
            <form style={{ display: 'grid', gap: 8, borderTop: '1px solid var(--border, #e5e7eb)', paddingTop: 12 }} onSubmit={(e) => { e.preventDefault(); add(); }}>
              <label>When
                <select value={trigger} onChange={(e) => setTrigger(e.target.value as 'keyword' | 'join')}>
                  <option value="keyword">someone writes certain words</option>
                  <option value="join">someone joins the channel</option>
                </select>
              </label>
              {trigger === 'keyword' && <label>Words to listen for<input maxLength={100} value={match} onChange={(e) => setMatch(e.target.value)} placeholder="wifi password" /></label>}
              <label>The bot says<textarea maxLength={1000} rows={3} value={reply} onChange={(e) => setReply(e.target.value)} placeholder={trigger === 'join' ? 'Start with the pinned messages, and say hello!' : 'It’s on the board by reception.'} /></label>
              <div style={{ display: 'flex', justifyContent: 'flex-end' }}>
                <button type="submit" className="primary" disabled={busy || !reply.trim() || (trigger === 'keyword' && match.trim().length < 2)}>Add bot</button>
              </div>
            </form>
          ) : <p className="muted small">Only the channel’s admins can add bots.</p>}
        </div>
      )}
    </Modal>
  );
}

// ---------- Canvas ----------
export function CanvasDialog({ channelId, onClose }: { channelId: string; onClose: () => void }) {
  const [body, setBody] = useState<string | null>(null);
  const [base, setBase] = useState<string | null>(null);
  const [error, setError] = useState('');
  const [busy, setBusy] = useState(false);
  const [dirty, setDirty] = useState(false);
  useEffect(() => {
    rpc<any>('discuss', 'get_canvas', { p_channel: channelId })
      .then((c) => { setBody(c.body || ''); setBase(c.updated_at || null); })
      .catch((e) => setError(e.message));
  }, [channelId]);
  const save = async () => {
    setBusy(true);
    try {
      const c = await rpc<any>('discuss', 'save_canvas', { p_channel: channelId, p_body: body || '', p_base: base });
      setBase(c.updated_at || null); setDirty(false);
      toast.success('Canvas saved');
    } catch (err: any) {
      toast.error('The canvas wasn’t saved', { detail: err.message });
    } finally {
      setBusy(false);
    }
  };
  const close = () => { if (!dirty || window.confirm('Close without saving your changes?')) onClose(); };
  return (
    <Modal title="Canvas" onClose={close}>
      {error && <p role="alert">{error}</p>}
      {body === null && !error && <p className="muted" role="status">Loading…</p>}
      {body !== null && (
        <form style={{ display: 'grid', gap: 10 }} onSubmit={(e) => { e.preventDefault(); save(); }}>
          <p className="muted small">One shared page for this conversation: agendas, how-tos, links, decisions. Everyone in it can edit.</p>
          <textarea className={s.canvas} aria-label="Canvas" value={body} maxLength={50000} rows={16}
            onChange={(e) => { setBody(e.target.value); setDirty(true); }} placeholder={'# Team handbook\n\n- Where things live\n- Who to ask'} />
          <div style={{ display: 'flex', justifyContent: 'space-between', alignItems: 'center' }}>
            <span className="muted small">{base ? `Last saved ${new Date(base).toLocaleString()}` : 'Not saved yet'}</span>
            <div style={{ display: 'flex', gap: 8 }}>
              <button type="button" className="ghost" onClick={close}>Close</button>
              <button type="submit" className="primary" disabled={busy || !dirty}>Save</button>
            </div>
          </div>
        </form>
      )}
    </Modal>
  );
}

// ---------- Phone alerts (the push set-up already lives on the Mobile page) ----------
export function PhoneAlertsLink() {
  return <Link href="/dashboard/mobile" className="small">📱 Get chat alerts on your phone</Link>;
}
