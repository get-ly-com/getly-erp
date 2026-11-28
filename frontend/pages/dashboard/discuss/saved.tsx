import Head from 'next/head';
import Link from 'next/link';
import { useEffect, useState } from 'react';
import AppShell from '@/components/AppShell';
import DiscussNav from '@/components/DiscussNav';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import Skeleton from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import Segmented from '@/components/ui/Segmented';
import { rpc } from '@/lib/db';

// Messages you saved for later (hover a message in Team chat and choose the bookmark).
// Only you see your list. A message only shows while you're still in its conversation.
// A reminder time moves the item to the top as "Due" once it passes; nothing is sent.

type SavedMessage = {
  id: number; channel_id: string; parent_id: number | null; body: string; created_at: string; deleted: boolean;
  channel_name: string | null; channel_kind: string; author: string | null;
  saved_at: string; remind_at: string | null; done_at: string | null; due: boolean;
};

const where = (m: SavedMessage) => (m.channel_kind === 'channel' ? `#${m.channel_name || 'channel'}` : m.channel_kind === 'group' ? 'Group message' : 'Direct message');
const when = (iso: string) => new Date(iso).toLocaleString(undefined, { day: 'numeric', month: 'short', hour: 'numeric', minute: '2-digit' });
// Mentions are stored as <@user-id>; show them as a plain @ in this list
const plain = (body: string) => body.replace(/<@[0-9a-f-]{36}>/g, '@someone').replace(/<!channel>/g, '@channel');

const inHours = (h: number) => new Date(Date.now() + h * 3600_000).toISOString();
const tomorrowNine = () => { const d = new Date(); d.setDate(d.getDate() + 1); d.setHours(9, 0, 0, 0); return d.toISOString(); };
const nextMondayNine = () => { const d = new Date(); d.setDate(d.getDate() + (((8 - d.getDay()) % 7) || 7)); d.setHours(9, 0, 0, 0); return d.toISOString(); };
const REMIND = [
  { value: '1h', label: 'In 1 hour', at: () => inHours(1) },
  { value: '3h', label: 'In 3 hours', at: () => inHours(3) },
  { value: 'tomorrow', label: 'Tomorrow at 9:00', at: tomorrowNine },
  { value: 'week', label: 'Next Monday at 9:00', at: nextMondayNine }
];

export default function Saved() {
  const [view, setView] = useState<'open' | 'done'>('open');
  const [list, setList] = useState<SavedMessage[] | null>(null);
  const [error, setError] = useState('');
  const [busy, setBusy] = useState<number | null>(null);

  const load = (v = view) => rpc<SavedMessage[]>('discuss', 'my_saved', { p_done: v === 'done' })
    .then((l) => { setList(l || []); setError(''); })
    .catch((e) => setError(e.message));
  useEffect(() => { setList(null); load(view); }, [view]);

  const run = async (m: SavedMessage, fn: string, params: Record<string, unknown>, done: string) => {
    setBusy(m.id);
    try {
      await rpc('discuss', fn, { p_message: m.id, ...params });
      toast.success(done);
      await load();
    } catch (err: any) {
      toast.error('That didn’t work', { detail: err.message });
    } finally {
      setBusy(null);
    }
  };

  const remind = (m: SavedMessage, choice: string) => {
    if (choice === 'clear') return run(m, 'save_message', { p_remind_at: null }, 'Reminder cleared');
    const opt = REMIND.find((o) => o.value === choice);
    if (opt) return run(m, 'save_message', { p_remind_at: opt.at() }, `Reminder set for ${when(opt.at())}`);
    return undefined;
  };

  const dueCount = list?.filter((m) => m.due).length || 0;

  return (
    <AppShell>
      <Head><title>Saved • Team chat • Get-ly</title></Head>
      <div className="stack">
        <div className="page-head">
          <div>
            <h1>Saved</h1>
            <p className="muted">Messages you saved for later. Only you can see this list. Add a reminder and the message moves to the top when it’s due.</p>
          </div>
        </div>
        <DiscussNav />
        <Segmented label="Show saved messages" value={view} onChange={setView} size="sm"
          options={[{ value: 'open', label: view === 'open' && dueCount ? `In progress · ${dueCount} due` : 'In progress' }, { value: 'done', label: 'Done' }]} />
        {error && <ErrorNotice title="Saved messages didn’t load" message={error} onRetry={() => load()} />}
        {!error && !list && <div role="status" aria-label="Loading saved messages"><Skeleton height={64} /><Skeleton height={64} /></div>}
        {!error && list?.length === 0 && (
          <div className="card">
            {view === 'open'
              ? <EmptyState icon="discuss" title="Nothing saved" line="Hover a message in Team chat and choose the bookmark to keep it here for later." />
              : <EmptyState icon="discuss" title="Nothing done yet" line="When you mark a saved message done, it moves here." />}
          </div>
        )}
        {!error && !!list?.length && (
          <ul className="card list" style={{ listStyle: 'none', padding: 0, margin: 0 }}>
            {list.map((m) => (
              <li key={m.id} style={{ padding: '12px 16px', borderBottom: '1px solid var(--border, #e5e7eb)' }}>
                <div className="muted small">
                  <strong>{m.author || 'Someone'}</strong> · {where(m)} · {when(m.created_at)}{m.parent_id ? ' · in a thread' : ''}
                  {m.due && <> · <span className="badge">Due</span></>}
                  {!m.due && m.remind_at && !m.done_at && <> · Reminder {when(m.remind_at)}</>}
                  {m.done_at && <> · Done {when(m.done_at)}</>}
                </div>
                <Link href={`/dashboard/discuss?c=${m.channel_id}&m=${m.parent_id || m.id}`} style={{ display: 'block', color: 'inherit', textDecoration: 'none', marginTop: 4 }}>
                  {m.deleted
                    ? <em className="muted">This message was removed.</em>
                    : <span style={{ whiteSpace: 'pre-wrap', overflowWrap: 'anywhere' }}>{(() => { const t = plain(m.body); return t.length > 400 ? `${t.slice(0, 400)}…` : t; })()}</span>}
                </Link>
                <div className="row" style={{ gap: 8, marginTop: 8, flexWrap: 'wrap' }}>
                  <Link href={`/dashboard/discuss?c=${m.channel_id}&m=${m.parent_id || m.id}`} className="button ghost small">Open</Link>
                  {!m.done_at && !m.deleted && (
                    <select aria-label="Remind me" className="small" value="" disabled={busy === m.id} onChange={(e) => remind(m, e.target.value)}>
                      <option value="" disabled>{m.remind_at ? 'Change reminder' : 'Remind me'}</option>
                      {REMIND.map((o) => <option key={o.value} value={o.value}>{o.label}</option>)}
                      {m.remind_at && <option value="clear">No reminder</option>}
                    </select>
                  )}
                  {m.done_at
                    ? <button type="button" className="ghost small" disabled={busy === m.id} onClick={() => run(m, 'set_saved_done', { p_done: false }, 'Moved back to In progress')}>Move back</button>
                    : <button type="button" className="ghost small" disabled={busy === m.id} onClick={() => run(m, 'set_saved_done', { p_done: true }, 'Marked done')}>Mark done</button>}
                  <button type="button" className="ghost small" disabled={busy === m.id} onClick={() => run(m, 'unsave_message', {}, 'Removed from Saved')}>Remove</button>
                </div>
              </li>
            ))}
          </ul>
        )}
      </div>
    </AppShell>
  );
}
