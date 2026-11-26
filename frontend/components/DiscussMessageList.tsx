import Link from 'next/link';

// A list of messages found across conversations (search results, mentions). Each one opens
// the conversation at that message.

export type FoundMessage = {
  id: number; channel_id: string; parent_id: number | null; body: string; created_at: string;
  channel_name: string | null; channel_kind: string; author: string | null; reply_count?: number;
};

const where = (m: FoundMessage) => (m.channel_kind === 'channel' ? `#${m.channel_name || 'channel'}` : m.channel_kind === 'group' ? 'Group message' : 'Direct message');

const when = (iso: string) => {
  const d = new Date(iso);
  const today = new Date();
  return d.toDateString() === today.toDateString()
    ? d.toLocaleTimeString(undefined, { hour: 'numeric', minute: '2-digit' })
    : d.toLocaleDateString(undefined, { day: 'numeric', month: 'short', year: d.getFullYear() === today.getFullYear() ? undefined : 'numeric' });
};

export default function DiscussMessageList({ messages, highlight }: { messages: FoundMessage[]; highlight?: string }) {
  const words = (highlight || '').toLowerCase().match(/[A-Za-z0-9_À-￿]+/g) || [];
  const mark = (text: string) => {
    if (!words.length) return text;
    const re = new RegExp(`(${words.map((w) => w.replace(/[.*+?^${}()|[\]\\]/g, '\\$&')).join('|')})`, 'gi');
    return text.split(re).map((part, i) => (i % 2 ? <mark key={i}>{part}</mark> : part));
  };
  return (
    <ul className="card list" style={{ listStyle: 'none', padding: 0, margin: 0 }}>
      {messages.map((m) => (
        <li key={m.id} style={{ padding: '12px 16px', borderBottom: '1px solid var(--border, #e5e7eb)' }}>
          <Link href={`/dashboard/discuss?c=${m.channel_id}&m=${m.parent_id || m.id}`} style={{ display: 'block', color: 'inherit', textDecoration: 'none' }}>
            <div className="muted small"><strong>{m.author || 'Someone'}</strong> · {where(m)} · {when(m.created_at)}{m.parent_id ? ' · in a thread' : ''}</div>
            <div style={{ marginTop: 4, whiteSpace: 'pre-wrap', overflowWrap: 'anywhere' }}>{mark(m.body.length > 400 ? `${m.body.slice(0, 400)}…` : m.body)}</div>
          </Link>
        </li>
      ))}
    </ul>
  );
}
