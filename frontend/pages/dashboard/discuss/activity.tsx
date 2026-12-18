import Head from 'next/head';
import Link from 'next/link';
import { useRouter } from 'next/router';
import { useEffect, useMemo, useState } from 'react';
import AppShell from '@/components/AppShell';
import DiscussNav from '@/components/DiscussNav';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import Skeleton from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import Segmented from '@/components/ui/Segmented';
import { reminderTime } from '@/components/DiscussRemind';
import { api } from '@/lib/api';
import { rpc } from '@/lib/db';

// One place for everything in Team chat that's for you: mentions, thread replies,
// direct messages, reminders and reactions to your messages, plus messages you've
// scheduled to send later.

type Item = { key: string; notification_id?: string; kind: string; title: string; body: string | null; link: string | null; read: boolean; at: string };
type Scheduled = { id: number; channel_id: string; body: string; attachments: any[]; send_at: string; error: string | null; channel_kind: string; channel_name: string | null };

const TABS = [
  { value: 'all', label: 'All' },
  { value: 'mention', label: 'Mentions' },
  { value: 'reply', label: 'Threads' },
  { value: 'reaction', label: 'Reactions' },
  { value: 'reminder', label: 'Reminders' },
  { value: 'scheduled', label: 'Scheduled' }
];
const KIND_LABEL: Record<string, string> = { mention: 'Mention', reply: 'Thread', message: 'Message', reminder: 'Reminder', reaction: 'Reaction' };
const when = (iso: string) => new Date(iso).toLocaleString(undefined, { day: 'numeric', month: 'short', hour: 'numeric', minute: '2-digit' });
const plain = (body: string) => body.replace(/<@[0-9a-f-]{36}>/g, '@someone').replace(/<!channel>/g, '@channel');
const where = (s: Scheduled) => (s.channel_kind === 'channel' ? `#${s.channel_name || 'channel'}` : s.channel_kind === 'group' ? 'Group message' : 'Direct message');

export default function Activity() {
  const router = useRouter();
  const tab = TABS.some((t) => t.value === router.query.tab) ? String(router.query.tab) : 'all';
  const [items, setItems] = useState<Item[] | null>(null);
  const [scheduled, setScheduled] = useState<Scheduled[] | null>(null);
  const [error, setError] = useState('');

  const load = () => Promise.all([
    rpc<Item[]>('discuss', 'my_activity').then((l) => setItems(l || [])),
    rpc<Scheduled[]>('discuss', 'my_scheduled').then((l) => setScheduled(l || []))
  ]).then(() => setError('')).catch((e) => setError(e.message));
  useEffect(() => { load(); }, []);

  const shown = useMemo(() => (items || []).filter((i) => tab === 'all' || i.kind === tab || (tab === 'mention' && i.kind === 'message')), [items, tab]);
  const unread = (items || []).filter((i) => !i.read && i.notification_id);

  const setTab = (value: string) => router.replace({ pathname: router.pathname, query: value === 'all' ? {} : { tab: value } }, undefined, { shallow: true });

  const open = async (i: Item) => {
    if (!i.read && i.notification_id) await api.post('/api/crm/notifications/read', { ids: [i.notification_id] }).catch(() => undefined);
    if (i.link) router.push(i.link);
  };
  const markAll = async () => {
    try {
      await api.post('/api/crm/notifications/read', { ids: unread.map((i) => i.notification_id) });
      setItems((cur) => (cur || []).map((i) => ({ ...i, read: true })));
    } catch (err: any) {
      toast.error('That didn’t work', { detail: err.message });
    }
  };
  const cancel = async (s: Scheduled) => {
    try {
      await rpc('discuss', 'cancel_scheduled', { p_id: s.id });
      setScheduled((cur) => (cur || []).filter((x) => x.id !== s.id));
      toast.success('Scheduled message cancelled');
    } catch (err: any) {
      toast.error('That didn’t work', { detail: err.message });
    }
  };

  return (
    <AppShell>
      <Head><title>Activity • Team chat • ErpJoy</title></Head>
      <div className="stack">
        <div className="page-head">
          <div>
            <h1>Activity</h1>
            <p className="muted">Mentions, thread replies, reminders and reactions to your messages from the last 30 days.</p>
          </div>
          {unread.length > 0 && tab !== 'scheduled' && <button type="button" onClick={markAll}>Mark all read</button>}
        </div>
        <DiscussNav />
        <Segmented label="Show" value={tab} onChange={setTab}
          options={TABS.map((t) => ({ value: t.value, label: t.value === 'scheduled' && scheduled?.length ? `${t.label} (${scheduled.length})` : t.label }))} />
        {error && <ErrorNotice title="Activity didn’t load" message={error} onRetry={load} />}
        {!error && !items && <div role="status" aria-label="Loading activity"><Skeleton height={64} /><Skeleton height={64} /></div>}

        {items && tab !== 'scheduled' && (shown.length === 0
          ? <div className="card"><EmptyState icon="discuss" title="Nothing here yet" line="When someone mentions you, replies in your thread or reacts to your message, it shows here." /></div>
          : (
            <ul className="card" style={{ listStyle: 'none', margin: 0, padding: 0 }}>
              {shown.map((i) => (
                <li key={i.key} style={{ borderBottom: '1px solid var(--border, #e5e7eb)' }}>
                  <button type="button" className="always" onClick={() => open(i)}
                    style={{ display: 'grid', gap: 2, width: '100%', textAlign: 'left', padding: '12px 16px', background: 'none', border: 0, font: 'inherit', color: 'inherit', cursor: 'pointer', fontWeight: i.read ? 400 : 600 }}>
                    <span>{!i.read && <span aria-label="Unread">● </span>}{i.title}</span>
                    {i.body && <span className="muted" style={{ fontWeight: 400 }}>{plain(i.body)}</span>}
                    <small className="muted" style={{ fontWeight: 400 }}>{KIND_LABEL[i.kind] || 'Alert'} · {when(i.at)}</small>
                  </button>
                </li>
              ))}
            </ul>
          ))}

        {scheduled && tab === 'scheduled' && (scheduled.length === 0
          ? <div className="card"><EmptyState icon="discuss" title="Nothing scheduled" line="Write a message, then use the clock beside Send to send it later." /></div>
          : (
            <ul className="card" style={{ listStyle: 'none', margin: 0, padding: 0 }}>
              {scheduled.map((s) => (
                <li key={s.id} style={{ display: 'flex', gap: 12, alignItems: 'center', padding: '12px 16px', borderBottom: '1px solid var(--border, #e5e7eb)', flexWrap: 'wrap' }}>
                  <div style={{ flex: 1, minWidth: 200, display: 'grid', gap: 2 }}>
                    <span>{plain(s.body) || `${s.attachments.length} file${s.attachments.length === 1 ? '' : 's'}`}</span>
                    <small className="muted">
                      {where(s)} · {s.error ? <span style={{ color: 'var(--danger, #b91c1c)' }}>Not sent: {s.error}</span> : `Sends ${reminderTime(s.send_at)}`}
                    </small>
                  </div>
                  <Link href={`/dashboard/discuss?c=${s.channel_id}`} className="button small ghost">Open conversation</Link>
                  <button type="button" className="small" onClick={() => cancel(s)}>{s.error ? 'Remove' : 'Cancel'}</button>
                </li>
              ))}
            </ul>
          ))}
      </div>
    </AppShell>
  );
}
