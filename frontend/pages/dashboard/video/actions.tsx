import Head from 'next/head';
import Link from 'next/link';
import { useEffect, useMemo, useState } from 'react';
import AppShell from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import MeetingsNav from '@/components/MeetingsNav';
import Skeleton from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import Segmented from '@/components/ui/Segmented';
import { rpc } from '@/lib/db';

// What was agreed in every meeting, in one list: tick things off here instead of opening
// each meeting's notes. Actions are added from a meeting's "Notes and actions".

type Action = {
  id: string; title: string; due_on: string | null; done_at: string | null; contact_id: string | null; contact: string | null;
  meeting_id: string; meeting: string; meeting_at: string; mine: boolean;
};

const today = () => new Date().toISOString().slice(0, 10);
const dateLabel = (d: string) => new Date(`${d}T00:00:00Z`).toLocaleDateString(undefined, { timeZone: 'UTC', day: 'numeric', month: 'short' });

export default function MeetingActions() {
  const [list, setList] = useState<Action[] | null>(null);
  const [error, setError] = useState('');
  const [show, setShow] = useState<'open' | 'mine' | 'all'>('open');
  const [saving, setSaving] = useState('');

  const load = () => rpc<Action[]>('scheduler', 'all_meeting_actions', { p_open: show !== 'all' })
    .then((l) => { setList(l || []); setError(''); }).catch((e) => setError(e.message));
  useEffect(() => { setList(null); load(); }, [show]);

  const shown = useMemo(() => (list || []).filter((a) => show !== 'mine' || a.mine), [list, show]);
  const overdue = shown.filter((a) => !a.done_at && a.due_on && a.due_on < today()).length;

  const toggle = async (a: Action) => {
    setSaving(a.id);
    try {
      const out = await rpc<{ done_at: string | null }>('scheduler', 'set_meeting_action_done', { p_action: a.id, p_done: !a.done_at });
      setList((cur) => (cur || []).map((x) => (x.id === a.id ? { ...x, done_at: out.done_at } : x)));
      if (out.done_at) toast.success('Marked done', { detail: a.title });
    } catch (err: any) { toast.error('Couldn’t update that action', { detail: err.message }); }
    setSaving('');
  };

  return (
    <AppShell>
      <Head><title>Action items • Meetings • Get-ly</title></Head>
      <div className="stack">
        <div className="page-head">
          <div>
            <h1>Action items</h1>
            <p className="muted">
              {list ? `${shown.filter((a) => !a.done_at).length} still to do${overdue ? ` · ${overdue} overdue` : ''}` : 'Everything agreed in your meetings'}
            </p>
          </div>
        </div>
        <MeetingsNav />
        <Segmented label="Which actions" value={show} onChange={setShow}
          options={[{ value: 'open', label: 'To do' }, { value: 'mine', label: 'Mine' }, { value: 'all', label: 'All, including done' }]} />
        {error && <ErrorNotice title="Action items didn’t load" message={error} onRetry={load} />}
        {!error && !list && <div role="status" aria-label="Loading action items"><Skeleton height={52} /><Skeleton height={52} /></div>}
        {list && shown.length === 0 && (
          <div className="card">
            <EmptyState icon="meetings" tone={show === 'all' ? 'plain' : 'done'}
              title={show === 'all' ? 'No action items yet' : 'Nothing left to do'}
              line={<>Add actions from a meeting’s <strong>Notes and actions</strong> on <Link href="/dashboard/video">Meetings</Link>.</>} />
          </div>
        )}
        {shown.length > 0 && (
          <ul className="card" style={{ listStyle: 'none', padding: 0, margin: 0 }}>
            {shown.map((a) => {
              const late = !a.done_at && a.due_on && a.due_on < today();
              return (
                <li key={a.id} style={{ display: 'flex', gap: 12, alignItems: 'flex-start', padding: '12px 16px', borderBottom: '1px solid var(--border, #e5e7eb)' }}>
                  <input type="checkbox" checked={!!a.done_at} disabled={saving === a.id} onChange={() => toggle(a)}
                    aria-label={`${a.done_at ? 'Mark not done' : 'Mark done'}: ${a.title}`} style={{ marginTop: 4 }} />
                  <div style={{ flex: 1, minWidth: 0 }}>
                    <div style={{ textDecoration: a.done_at ? 'line-through' : undefined, overflowWrap: 'anywhere' }} className={a.done_at ? 'muted' : ''}>{a.title}</div>
                    <div className="muted small">
                      From <strong>{a.meeting}</strong> on {new Date(a.meeting_at).toLocaleDateString(undefined, { day: 'numeric', month: 'short' })}
                      {a.contact && a.contact_id && <> · with <Link href={`/dashboard/crm/contact/${a.contact_id}`}>{a.contact}</Link></>}
                    </div>
                  </div>
                  {a.due_on && <span className={`badge ${late ? 'overdue' : 'draft'}`}>{late ? 'Overdue · ' : 'Due '}{dateLabel(a.due_on)}</span>}
                </li>
              );
            })}
          </ul>
        )}
      </div>
    </AppShell>
  );
}
