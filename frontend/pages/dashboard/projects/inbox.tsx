import Link from 'next/link';
import { useRouter } from 'next/router';
import { useEffect, useMemo, useState } from 'react';
import AppShell from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import ProjectsNav from '@/components/ProjectsNav';
import { SkeletonTable } from '@/components/Skeleton';
import Segmented from '@/components/ui/Segmented';
import { api, formatDate, today } from '@/lib/api';
import s from '@/styles/projects.module.css';

export default function Inbox() {
  return <AppShell><InboxApp /></AppShell>;
}

type Show = 'all' | 'unread' | 'mention' | 'assigned';
const FILTERS: { key: Show; label: string }[] = [
  { key: 'all', label: 'All' },
  { key: 'unread', label: 'Unread' },
  { key: 'mention', label: 'Mentions' },
  { key: 'assigned', label: 'Assigned to me' }
];
const KIND_WORD: Record<string, string> = { mention: 'Mention', assigned: 'Assigned' };

// Everything on projects that is waiting for you: mentions, tasks handed to you, and what is due
function InboxApp() {
  const router = useRouter();
  const [inbox, setInbox] = useState<{ unread: number; items: any[] } | null>(null);
  const [tasks, setTasks] = useState<any[]>([]);
  const [error, setError] = useState('');
  const [show, setShow] = useState<Show>('all');

  const load = () => {
    setError('');
    api.get('/api/projects/inbox').then(setInbox).catch((err) => setError(err.message));
    api.get('/api/projects/my-tasks').then(setTasks).catch(() => setTasks([]));
  };
  useEffect(load, []);

  const now = today();
  const due = useMemo(() => tasks
    .filter((task) => task.due_date && task.due_date <= now && !task.is_done)
    .sort((a, b) => a.due_date.localeCompare(b.due_date)), [tasks, now]);
  const items = inbox?.items || [];
  const test: Record<Show, (item: any) => boolean> = {
    all: () => true,
    unread: (item) => !item.read_at,
    mention: (item) => item.kind === 'mention',
    assigned: (item) => item.kind === 'assigned'
  };
  const counts = Object.fromEntries(FILTERS.map((f) => [f.key, items.filter(test[f.key]).length])) as Record<Show, number>;
  const shown = items.filter(test[show]);

  const markRead = (ids: string[] | null) => api.post('/api/crm/notifications/read', { ids }).catch(() => undefined);
  const open = async (item: any) => {
    if (!item.read_at) await markRead([item.id]);
    if (item.link) router.push(item.link);
  };
  const readAll = async () => {
    await markRead(null);
    load();
  };

  return (
    <div className="stack">
      <ProjectsNav />
      <div className="page-head">
        <div>
          <h1>Inbox</h1>
          <p className="muted">Mentions, tasks handed to you, and what is due. Turn these off in notification settings.</p>
        </div>
        {inbox && inbox.unread > 0 && <button type="button" className="ghost always" onClick={readAll}>Mark all read</button>}
      </div>
      <ErrorNotice message={error} onRetry={load} />

      {due.length > 0 && (
        <div className={`${s.callout} ${due.some((task) => task.due_date < now) ? s.calloutDanger : ''}`} role="status" style={{ display: 'block' }}>
          <b>Needs you now: {due.length} task{due.length === 1 ? '' : 's'} due today or late</b>
          <ul style={{ margin: '6px 0 0', paddingLeft: 18 }}>
            {due.slice(0, 6).map((task) => (
              <li key={task.id}>
                <Link href={`/dashboard/projects/${task.project_id}?task=${task.id}`}>{task.title}</Link>
                <span className="muted"> · {task.project_name} · due {formatDate(task.due_date)}</span>
              </li>
            ))}
          </ul>
          {due.length > 6 && <Link href="/dashboard/projects/my-tasks?show=overdue" className="muted">See all in My tasks</Link>}
        </div>
      )}

      {inbox && items.length > 0 && (
        <div className={s.toolbar}>
          <Segmented label="Show alerts" value={show} onChange={setShow}
            options={FILTERS.map((f) => ({ value: f.key, label: `${f.label} ${counts[f.key]}` }))} />
          <span className={s.toolbarEnd} aria-live="polite">{shown.length} of {items.length}</span>
        </div>
      )}

      {!inbox ? (error ? null : <SkeletonTable rows={4} columns={3} />) : items.length === 0 ? (
        <div className="card">
          <EmptyState tone="done" icon="inbox" title="Nothing waiting for you" line="When someone mentions you on a task or puts you on one, it shows up here."
            action={{ label: 'See my tasks', href: '/dashboard/projects/my-tasks' }} />
        </div>
      ) : shown.length === 0 ? (
        <div className="card"><EmptyState compact icon="search" title="Nothing matches" line="Try another filter." action={{ label: 'Show all', onClick: () => setShow('all') }} /></div>
      ) : (
        <div className="card">
          <ul style={{ listStyle: 'none', margin: 0, padding: 0 }}>
            {shown.map((item) => (
              <li key={item.id} style={{ borderBottom: '1px solid var(--border)' }}>
                <button type="button" className="ghost always" onClick={() => open(item)}
                  style={{ display: 'block', width: '100%', textAlign: 'left', padding: '12px 14px', border: 0, background: 'none' }}>
                  <span style={{ display: 'flex', gap: 8, alignItems: 'baseline', flexWrap: 'wrap' }}>
                    {!item.read_at && <span aria-label="Unread" style={{ width: 8, height: 8, borderRadius: 4, background: 'var(--accent)', display: 'inline-block' }} />}
                    <strong style={{ fontWeight: item.read_at ? 500 : 700 }}>{item.title}</strong>
                    <span className="muted">{KIND_WORD[item.kind] || ''} · {new Date(item.created_at).toLocaleString(undefined, { dateStyle: 'medium', timeStyle: 'short' })}</span>
                  </span>
                  {item.body && <span className="muted" style={{ display: 'block', marginTop: 2 }}>{item.body}</span>}
                </button>
              </li>
            ))}
          </ul>
        </div>
      )}
    </div>
  );
}
